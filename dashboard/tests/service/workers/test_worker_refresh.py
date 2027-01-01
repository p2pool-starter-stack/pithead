"""The #1233 bounded out-of-cycle worker refresh: fires on a worker-upgrade result meaning the rig
rebuilt, never on one meaning it didn't, and gives up cleanly within its attempt cap.

Mutation-kill notes:
  - dropping the ``entry.get("ip")`` guard would try to probe a worker with no address — the
    "no ip -> no-op" test kills that.
  - inverting ``_UPGRADE_REFRESH_STATUSES`` membership (or the ``in`` to ``not in``) would fire the
    refresh on a rejected/failed upgrade, or skip a genuinely successful one — the paired
    "fires on applied/accepted" / "does not fire on rejected/failed/rolled_back/throttled/noop"
    tests kill either direction.
  - removing the attempt cap (or the sleep-then-probe ordering) would spin forever on a rig that
    never reports the target version — the "gives up after N attempts" test bounds the call count.
  - dropping the version-match early exit would burn every attempt even after a match lands —
    the "stops on first matching version" test asserts the call count stops short of the cap.
"""

import asyncio
from datetime import UTC, datetime, timedelta
from unittest.mock import AsyncMock, Mock, call

import pytest

from mining_dashboard.service.workers import worker_refresh


async def _fake_sleep(_):
    return None


class FakeWorkerClient:
    def __init__(self, versions):
        # One scripted /1/summary-shaped response per call; extra calls repeat the last one.
        self._versions = list(versions)
        self.calls = []

    async def get_stats(self, ip, name):
        self.calls.append((ip, name))
        version = self._versions.pop(0) if self._versions else self._versions_last()
        if version is None:
            return {}
        return {
            "generated_at": datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "rigforge": {"version": version},
        }

    def _versions_last(self):
        return None


class TestRefreshWorkerAfterUpgrade:
    async def test_no_ip_is_a_noop(self):
        data = {"workers": [{"name": "rig1"}]}
        client = FakeWorkerClient(["1.12.0"])
        ok = await worker_refresh.refresh_worker_after_upgrade(
            data, "rig1", "v1.12.0", worker_client=client, sleep=_fake_sleep
        )
        assert ok is False
        assert client.calls == []

    async def test_unknown_worker_is_a_noop(self):
        data = {"workers": [{"name": "other", "ip": "10.0.0.5"}]}
        client = FakeWorkerClient(["1.12.0"])
        ok = await worker_refresh.refresh_worker_after_upgrade(
            data, "rig1", "v1.12.0", worker_client=client, sleep=_fake_sleep
        )
        assert ok is False
        assert client.calls == []

    async def test_production_call_probes_through_its_own_session(self, monkeypatch):
        data = {"workers": [{"name": "rig1", "ip": "10.0.0.1", "rigforge": {"version": "1.11.0"}}]}
        client = FakeWorkerClient(["1.11.0", "1.12.0"])
        sessions = []

        def open_client(session):
            assert not session.closed
            sessions.append(session)
            return client

        monkeypatch.setattr(worker_refresh, "XMRigWorkerClient", open_client)
        sleep = AsyncMock()
        ok = await worker_refresh.refresh_worker_after_upgrade(
            data, "rig1", "v1.12.0", attempts=2, delay_s=0, sleep=sleep
        )
        assert ok is True
        assert client.calls == [("10.0.0.1", "rig1")] * 2
        assert sleep.await_args_list == [call(0), call(0)]
        assert data["workers"][0]["rigforge"]["version"] == "1.12.0"
        assert [s.closed for s in sessions] == [True]

    async def test_default_wait_is_a_real_sleep_of_ten_seconds_six_times(self):
        data = {"workers": [{"name": "rig1", "ip": "10.0.0.5"}]}
        assert await worker_refresh.refresh_worker_after_upgrade(
            data, "rig1", "v1.12.0", worker_client=FakeWorkerClient(["1.12.0"]), delay_s=0
        )
        sleep = AsyncMock()
        assert not await worker_refresh.refresh_worker_after_upgrade(
            data, "rig1", "v1.12.0", worker_client=FakeWorkerClient([]), sleep=sleep
        )
        assert sleep.await_args_list == [call(10.0)] * 6

    async def test_stops_on_first_matching_version(self):
        entry = {"name": "rig1", "ip": "10.0.0.5"}
        data = {"workers": [entry]}
        client = FakeWorkerClient(["1.11.0", "1.12.0", "1.12.0", "1.12.0"])
        ok = await worker_refresh.refresh_worker_after_upgrade(
            data, "rig1", "v1.12.0", worker_client=client, attempts=6, sleep=_fake_sleep
        )
        assert ok is True
        assert len(client.calls) == 2  # one stale read, then the match — not all 6 attempts
        assert entry["rigforge"]["version"] == "1.12.0"

    async def test_gives_up_after_attempts_when_version_never_matches(self):
        entry = {"name": "rig1", "ip": "10.0.0.5"}
        data = {"workers": [entry]}
        client = FakeWorkerClient(["1.11.0", "1.11.0", "1.11.0"])
        ok = await worker_refresh.refresh_worker_after_upgrade(
            data, "rig1", "v1.12.0", worker_client=client, attempts=3, sleep=_fake_sleep
        )
        assert ok is False
        assert len(client.calls) == 3  # bounded, not unbounded
        assert entry["rigforge"]["version"] == "1.11.0"  # last reachable read still merged

    async def test_unreachable_probe_is_tolerated_and_retried(self):
        entry = {"name": "rig1", "ip": "10.0.0.5"}
        data = {"workers": [entry]}

        class FlakyClient:
            def __init__(self):
                self.calls = 0

            async def get_stats(self, ip, name):
                self.calls += 1
                if self.calls == 1:
                    raise TimeoutError("no route to host")
                return {
                    "generated_at": datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
                    "rigforge": {"version": "1.12.0"},
                }

        client = FlakyClient()
        ok = await worker_refresh.refresh_worker_after_upgrade(
            data, "rig1", "v1.12.0", worker_client=client, attempts=3, sleep=_fake_sleep
        )
        assert ok is True
        assert client.calls == 2

    async def test_reachable_but_no_rigforge_block_is_tolerated_and_retried(self):
        # A reachable read that isn't from a RigForge rig (or reports nothing yet) parses to
        # `None` — must keep polling, not treat a plain-xmrig response as a terminal failure.
        entry = {"name": "rig1", "ip": "10.0.0.5"}
        data = {"workers": [entry]}
        client = FakeWorkerClient([None, "1.12.0"])
        ok = await worker_refresh.refresh_worker_after_upgrade(
            data, "rig1", "v1.12.0", worker_client=client, attempts=3, sleep=_fake_sleep
        )
        assert ok is True
        assert len(client.calls) == 2

    async def test_matching_version_with_stale_stamp_is_not_success(self):
        entry = {"name": "rig1", "ip": "10.0.0.5"}

        class StaleClient:
            async def get_stats(self, ip, name):
                return {
                    "generated_at": "2000-01-01T00:00:00Z",
                    "rigforge": {"version": "1.12.0"},
                }

        ok = await worker_refresh.refresh_worker_after_upgrade(
            {"workers": [entry]},
            "rig1",
            "v1.12.0",
            worker_client=StaleClient(),
            attempts=1,
            sleep=_fake_sleep,
        )
        assert ok is False
        assert entry["rigforge"]["stale"] is True


class TestMaybeRefreshAfterUpgrade:
    """The gate deciding WHICH worker-upgrade terminal results deserve the refresh above."""

    async def test_fires_on_applied(self, monkeypatch):
        called = AsyncMock(return_value=True)
        monkeypatch.setattr(worker_refresh, "refresh_worker_after_upgrade", called)
        await worker_refresh.maybe_refresh_after_upgrade(
            {}, "rig1", "v1.0.0", {"status": "applied"}
        )
        called.assert_awaited_once()

    async def test_fires_on_accepted(self, monkeypatch):
        called = AsyncMock(return_value=True)
        monkeypatch.setattr(worker_refresh, "refresh_worker_after_upgrade", called)
        await worker_refresh.maybe_refresh_after_upgrade(
            {}, "rig1", "v1.0.0", {"status": "accepted"}
        )
        called.assert_awaited_once()

    @pytest.mark.parametrize(
        "status", ["rejected", "failed", "rolled_back", "throttled", "noop", "superseded"]
    )
    async def test_does_not_fire_on_non_success(self, monkeypatch, status):
        called = AsyncMock(return_value=True)
        monkeypatch.setattr(worker_refresh, "refresh_worker_after_upgrade", called)
        await worker_refresh.maybe_refresh_after_upgrade({}, "rig1", "v1.0.0", {"status": status})
        called.assert_not_awaited()

    async def test_uses_the_hosts_reported_version_over_the_proposal(self, monkeypatch):
        # The host re-derives the real tag (control_upgrade); res["version"] is the authoritative
        # one, not the client's original proposal — a regression that swapped the args back to the
        # proposal would still pass every OTHER test here, so this pins the argument explicitly.
        called = AsyncMock(return_value=True)
        monkeypatch.setattr(worker_refresh, "refresh_worker_after_upgrade", called)
        await worker_refresh.maybe_refresh_after_upgrade(
            {}, "rig1", "v1.0.0", {"status": "applied", "version": "v1.2.0"}
        )
        called.assert_awaited_once_with({}, "rig1", "v1.2.0")


async def test_donation_refresh_waits_for_exact_applied_report_and_updates_shared_worker():
    stamp = datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")
    reports = [
        {
            "generated_at": stamp,
            "rigforge": {
                "config": {"DONATION": 1},
                "control": {"change_id": "abc", "status": "applied"},
            },
        },
        {
            "generated_at": stamp,
            "rigforge": {
                "config": {"DONATION": 0},
                "control": {"change_id": "other", "status": "applied"},
            },
        },
        {
            "generated_at": stamp,
            "rigforge": {
                "config": {"DONATION": 0},
                "control": {"change_id": "abc", "status": "applied"},
            },
        },
    ]

    class Client:
        async def get_stats(self, ip, name):
            assert (ip, name) == ("10.0.0.5", "rig1")
            return reports.pop(0)

    data = {
        "workers": [{"name": "rig1", "ip": "10.0.0.5", "rigforge": {"config": {"DONATION": 1}}}]
    }
    state = Mock()
    ok = await worker_refresh.refresh_donation_after_apply(
        data, state, "rig1", "abc", 0, worker_client=Client(), attempts=3, sleep=_fake_sleep
    )
    assert ok is True and reports == []
    assert data["workers"][0]["rigforge"]["config"]["DONATION"] == 0
    state.reconcile_worker_config_status.assert_called_once_with("abc", "applied", None)


async def test_donation_refresh_retries_failed_probe_then_records_exact_rollback():
    stamp = datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")

    class Client:
        calls = 0

        async def get_stats(self, ip, name):
            self.calls += 1
            if self.calls == 1:
                raise TimeoutError("probe failed")
            return {
                "generated_at": stamp,
                "rigforge": {
                    "config": {"DONATION": 1},
                    "control": {
                        "change_id": "abc",
                        "status": "rolled_back",
                        "reason": "miner down",
                    },
                },
            }

    data = {"workers": [{"name": "rig1", "ip": "10.0.0.5"}]}
    state = Mock()
    client = Client()
    assert not await worker_refresh.refresh_donation_after_apply(
        data, state, "rig1", "abc", 0, worker_client=client, attempts=3, sleep=_fake_sleep
    )
    assert client.calls == 2
    state.reconcile_worker_config_status.assert_called_once_with("abc", "rolled_back", "miner down")


async def test_donation_refresh_is_bounded_without_exact_applied_report():
    data = {"workers": [{"name": "rig1", "ip": "10.0.0.5"}]}
    client = FakeWorkerClient(["1.12.0"])
    state = Mock()
    assert not await worker_refresh.refresh_donation_after_apply(
        data, state, "missing", "abc", 0, worker_client=client, sleep=_fake_sleep
    )
    assert not await worker_refresh.refresh_donation_after_apply(
        data, state, "rig1", "abc", 0, worker_client=client, attempts=2, sleep=_fake_sleep
    )
    assert len(client.calls) == 2
    state.reconcile_worker_config_status.assert_not_called()


async def test_donation_refresh_does_not_publish_to_replaced_worker():
    stamp = datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")
    data = {"workers": [{"name": "rig1", "ip": "10.0.0.5"}]}

    class Client:
        async def get_stats(self, ip, name):
            data["workers"] = [{"name": "rig1", "ip": "10.0.0.6"}]
            return {
                "generated_at": stamp,
                "rigforge": {
                    "config": {"DONATION": 0},
                    "control": {"change_id": "abc", "status": "applied"},
                },
            }

    state = Mock()
    assert not await worker_refresh.refresh_donation_after_apply(
        data, state, "rig1", "abc", 0, worker_client=Client(), attempts=1, sleep=_fake_sleep
    )
    assert "rigforge" not in data["workers"][0]
    state.reconcile_worker_config_status.assert_not_called()


@pytest.mark.parametrize("age_seconds", [0, 10])
async def test_older_targeted_read_finishing_last_preserves_newer_report_and_reconciles_history(
    age_seconds,
):
    now = datetime.now(UTC)
    newer = {"generated_at": now.strftime("%Y-%m-%dT%H:%M:%SZ"), "config": {"DONATION": 0}}
    older = {
        "generated_at": (now - timedelta(seconds=age_seconds)).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "rigforge": {
            "config": {"DONATION": 1},
            "control": {"change_id": "abc", "status": "applied"},
        },
    }
    started, release = asyncio.Event(), asyncio.Event()

    class Client:
        async def get_stats(self, ip, name):
            started.set()
            await release.wait()
            return older

    data = {"workers": [{"name": "rig1", "ip": "10.0.0.5"}]}
    state = Mock()
    task = asyncio.create_task(
        worker_refresh.refresh_donation_after_apply(
            data, state, "rig1", "abc", 1, worker_client=Client(), attempts=1, sleep=_fake_sleep
        )
    )
    await started.wait()
    data["workers"][0]["rigforge"] = newer
    release.set()
    assert await task is True
    assert data["workers"][0]["rigforge"] is newer
    state.reconcile_worker_config_status.assert_called_once_with("abc", "applied", None)


def test_main_poll_cannot_overwrite_newer_targeted_report():
    current = [
        {
            "name": "rig1",
            "ip": "10.0.0.5",
            "rigforge": {"generated_at": "2026-09-29T22:01:00Z", "config": {"DONATION": 0}},
        }
    ]
    next_workers = [
        {
            "name": "rig1",
            "ip": "10.0.0.5",
            "rigforge": {"generated_at": "2026-09-29T22:00:30Z", "config": {"DONATION": 1}},
        }
    ]
    worker_refresh.preserve_newer_reports(current, next_workers)
    assert next_workers[0]["rigforge"]["config"]["DONATION"] == 0
    changed_ip = [
        {
            "name": "rig1",
            "ip": "10.0.0.6",
            "rigforge": {"generated_at": "2026-09-29T22:00:30Z", "config": {"DONATION": 1}},
        }
    ]
    worker_refresh.preserve_newer_reports(current, changed_ip)
    assert changed_ip[0]["rigforge"]["config"]["DONATION"] == 1
