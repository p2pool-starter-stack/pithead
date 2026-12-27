# ruff: noqa: F403, F405
import asyncio

from mining_dashboard.service.workers import worker_identity
from tests.web._server_support import *  # noqa: F403


class TestWorkerRestart:
    async def test_requires_control_header(self, worker_client):
        resp = await worker_client.post("/api/control/worker-restart", json={"worker": "rig1"})
        assert resp.status == 403

    async def test_malformed_body_is_a_400(self, worker_client):
        for kwargs in (
            {"data": b"not json"},
            {"json": {}},
            {"json": {"worker": ""}},
            {"json": {"worker": 7}},
            {"json": ["rig1"]},
        ):
            resp = await worker_client.post(
                "/api/control/worker-restart", headers=CONTROL_HEADERS, **kwargs
            )
            assert resp.status == 400, kwargs

    async def test_rig_without_the_verb_is_refused_and_nothing_is_spooled(
        self, worker_client, control_spool
    ):
        resp = await worker_client.post(
            "/api/control/worker-restart", json={"worker": "rig1"}, headers=CONTROL_HEADERS
        )
        assert resp.status == 409
        assert "restart" in (await resp.json())["error"]
        assert not list((control_spool / "requests").glob("*.json"))

    async def test_unknown_rig_is_refused(self, worker_client):
        resp = await worker_client.post(
            "/api/control/worker-restart", json={"worker": "ghost"}, headers=CONTROL_HEADERS
        )
        assert resp.status == 409

    async def test_spools_the_name_only_and_returns_202(
        self, worker_client, control_spool, monkeypatch
    ):
        rid = str(uuid.uuid4())
        monkeypatch.setattr(control_service.uuid, "uuid4", lambda: uuid.UUID(rid))
        worker_client.app["latest_data"]["workers"][0]["rigforge"] = _fresh_version("1.21.0")
        resp = await worker_client.post(
            "/api/control/worker-restart", json={"worker": "rig1"}, headers=CONTROL_HEADERS
        )
        assert resp.status == 202
        assert await resp.json() == {"id": rid, "status": "pending"}
        req = json.loads((control_spool / "requests" / f"{rid}.json").read_text())
        assert req["action"] == "worker-restart"
        assert req["worker"] == "rig1"
        assert set(req) == {"id", "action", "actor", "worker"}

    async def test_submit_failure_is_a_500_without_detail(self, worker_client, monkeypatch):
        def boom(*a, **k):
            raise OSError("spool dir gone")

        worker_client.app["latest_data"]["workers"][0]["rigforge"] = _fresh_version("1.21.0")
        monkeypatch.setattr(control_service, "submit_worker_restart", boom)
        resp = await worker_client.post(
            "/api/control/worker-restart", json={"worker": "rig1"}, headers=CONTROL_HEADERS
        )
        assert resp.status == 500
        assert "spool dir gone" not in await resp.text()

    async def test_duplicate_identity_is_stamped_for_the_host_to_refuse(
        self, worker_client, control_spool, monkeypatch
    ):
        rid = str(uuid.uuid4())
        monkeypatch.setattr(control_service.uuid, "uuid4", lambda: uuid.UUID(rid))
        monkeypatch.setattr(worker_identity, "_faulted_names", frozenset({"rig1"}))
        worker_client.app["latest_data"]["workers"][0]["rigforge"] = _fresh_version("1.21.0")
        resp = await worker_client.post(
            "/api/control/worker-restart", json={"worker": "rig1"}, headers=CONTROL_HEADERS
        )
        assert resp.status == 202
        req = json.loads((control_spool / "requests" / f"{rid}.json").read_text())
        assert req["duplicate_identity"] is True

    async def test_the_settled_restart_is_recorded_as_one_this_dashboard_sent(
        self, worker_client, control_spool, monkeypatch
    ):
        rid = str(uuid.uuid4())
        monkeypatch.setattr(control_service.uuid, "uuid4", lambda: uuid.UUID(rid))
        worker_client.app["latest_data"]["workers"][0]["rigforge"] = _fresh_version("1.21.0")
        (control_spool / "results").mkdir(parents=True, exist_ok=True)
        (control_spool / "results" / f"{rid}.json").write_text(
            json.dumps({"status": "applied", "change_id": "0123456789abcdef"})
        )
        resp = await worker_client.post(
            "/api/control/worker-restart", json={"worker": "rig1"}, headers=CONTROL_HEADERS
        )
        assert resp.status == 202
        await asyncio.gather(*worker_client.app["_bg_tasks"])
        assert worker_client.sm.worker_config_change_known("0123456789abcdef")
        row = worker_client.sm.get_worker_config_history("rig1")[0]
        assert (row["type"], row["status"], row["changes"]) == ("restart", "applied", {})

    async def test_a_failing_result_wait_records_nothing(self, worker_client, monkeypatch):
        async def boom(*a, **k):
            raise OSError("spool gone")

        monkeypatch.setattr(control_service, "wait_result", boom)
        worker_client.app["latest_data"]["workers"][0]["rigforge"] = _fresh_version("1.21.0")
        resp = await worker_client.post(
            "/api/control/worker-restart", json={"worker": "rig1"}, headers=CONTROL_HEADERS
        )
        assert resp.status == 202
        await asyncio.gather(*worker_client.app["_bg_tasks"])
        assert not worker_client.sm.get_worker_config_history("rig1")
