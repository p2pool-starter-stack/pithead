# ruff: noqa: F403, F405
from tests.service._data_service_support import *  # noqa: F403


class TestTelemetryBackboneHooks:
    """v1.7 telemetry backbone (#196 Wave-0): the blocks/disk_growth/network_history/
    worker_history capture hooks wired into run(), verified end-to-end against a real in-memory
    StateManager so "a row landed" is provable, not just "the mock was called". (xvb_history's
    hook lives on ``_sync_xvb_stats`` and is covered directly in TestXvbStatsSync above.)"""

    def _svc(self):
        from mining_dashboard.service.storage_service import StateManager

        sm = StateManager(db_path=":memory:")
        proxy = MagicMock()
        svc = DataService(sm, proxy, MagicMock())
        svc.docker_control = MagicMock()
        svc.docker_control.stop = AsyncMock(return_value=True)
        svc.docker_control.start = AsyncMock(return_value=True)
        return svc, sm, proxy

    async def _run_one(
        self,
        svc,
        *,
        p2pool_stats=None,
        network_stats=None,
        disk_usage=None,
        monero_sync=None,
        worker_stats=None,
    ):
        worker_client = MagicMock()
        worker_client.get_stats = AsyncMock(return_value=worker_stats or {})
        worker_client.is_local_miner = MagicMock(return_value=False)
        tari_client = MagicMock()
        tari_client.get_sync_status = AsyncMock(
            return_value={"is_syncing": False, "reachable": True}
        )
        tari_client.close = AsyncMock()

        with (
            patch.object(ds_mod, "ClientSession", _FakeClientSession),
            patch.object(ds_mod, "XMRigWorkerClient", return_value=worker_client),
            patch.object(ds_mod, "TariClient", return_value=tari_client),
            patch.object(ds_mod, "get_stratum_stats", return_value={}),
            patch.object(
                ds_mod, "get_network_stats", return_value=network_stats or {"height": 100}
            ),
            patch.object(
                ds_mod, "get_tari_stats", return_value={"active": True, "status": "OK", "height": 3}
            ),
            patch.object(
                ds_mod,
                "get_p2pool_stats",
                return_value=p2pool_stats
                or {"pool": {"last_share_time": 0, "difficulty": 0, "blocks_found": 0}},
            ),
            patch.object(
                ds_mod,
                "get_monero_sync_status",
                AsyncMock(return_value=monero_sync or {"is_syncing": False, "reachable": True}),
            ),
            patch.object(ds_mod, "get_disk_usage", return_value=disk_usage or {}),
            patch.object(ds_mod, "get_hugepages_status", return_value=("Enabled", "ok", "1/2")),
            patch.object(ds_mod, "get_memory_usage", return_value={}),
            patch.object(ds_mod, "get_load_average", return_value="0"),
            patch.object(ds_mod, "get_cpu_usage", return_value="0%"),
            patch.object(ds_mod, "get_cpu_avx2", return_value=True),
            patch("asyncio.sleep", AsyncMock(side_effect=StopAsyncIteration)),
        ):
            with pytest.raises(StopAsyncIteration):
                await svc.run()

    async def test_block_hook_baselines_without_backfill_on_first_poll(self):
        # First-ever poll must never backfill the whole historical block count as one event.
        svc, sm, proxy = self._svc()
        proxy.get_workers.return_value = {"workers": []}
        await self._run_one(
            svc, p2pool_stats={"pool": {"last_share_time": 0, "difficulty": 0, "blocks_found": 3}}
        )
        assert sm.get_blocks() == []
        assert svc._last_blocks_found == 3

    async def test_block_hook_writes_a_row_on_a_new_block(self):
        svc, sm, proxy = self._svc()
        proxy.get_workers.return_value = {"workers": []}
        svc._last_blocks_found = 5  # a prior poll already baselined
        await self._run_one(
            svc,
            p2pool_stats={
                "pool": {
                    "last_share_time": 0,
                    "difficulty": 0,
                    "blocks_found": 6,
                    "last_block_found": 3_100_000,
                }
            },
            network_stats={"height": 100, "difficulty": 999.0},
        )
        rows = sm.get_blocks()
        assert len(rows) == 1
        assert rows[0]["height"] == 3_100_000
        assert rows[0]["difficulty"] == 999.0

    async def test_block_hook_quiet_when_counter_unchanged(self):
        svc, sm, proxy = self._svc()
        proxy.get_workers.return_value = {"workers": []}
        svc._last_blocks_found = 6
        await self._run_one(
            svc, p2pool_stats={"pool": {"last_share_time": 0, "difficulty": 0, "blocks_found": 6}}
        )
        assert sm.get_blocks() == []

    async def test_hourly_hooks_write_disk_growth_and_network_history_on_first_poll(self):
        # `_last_hourly_capture` starts at 0.0, so the first poll is always due.
        svc, sm, proxy = self._svc()
        proxy.get_workers.return_value = {"workers": []}
        await self._run_one(
            svc,
            network_stats={"height": 100, "difficulty": 1e9, "reward": 0.6},
            disk_usage={"used_gb": 100.0, "total_gb": 500.0},
            monero_sync={"is_syncing": False, "reachable": True, "db_size": 123456},
        )
        disk_rows = sm.get_disk_growth()
        assert len(disk_rows) == 1
        assert disk_rows[0]["monero_db_bytes"] == 123456
        assert disk_rows[0]["disk_used_gb"] == 100.0
        assert disk_rows[0]["disk_total_gb"] == 500.0
        net_rows = sm.get_network_history()
        assert len(net_rows) == 1
        assert net_rows[0]["difficulty"] == 1e9
        assert net_rows[0]["reward"] == 0.6

    async def test_hourly_hooks_suppressed_when_gate_not_due(self):
        svc, sm, proxy = self._svc()
        proxy.get_workers.return_value = {"workers": []}
        svc._last_hourly_capture = time.time()  # just captured — not due for another hour
        await self._run_one(svc)
        assert sm.get_disk_growth() == []
        assert sm.get_network_history() == []

    async def test_worker_history_hook_writes_a_row_for_each_online_worker(self):
        # proxy list row: connections=1 (online), idx8=1.0 kH/s (h10), idx9=2.0 kH/s (h15).
        svc, sm, proxy = self._svc()
        worker_row = ["rig1", "10.0.0.1", 1, 0, 0, 0, 0, 0, 1.0, 2.0, 0, 0, 0]
        proxy.get_workers.return_value = {"workers": [worker_row]}
        proxy.get_summary.return_value = {"results": {}}
        await self._run_one(svc)
        rows = sm.get_worker_history()
        assert len(rows) == 1
        assert rows[0]["name"] == "rig1"
        assert rows[0]["h15"] == 2000.0
        assert rows[0]["rate"] == 2000.0
        assert rows[0]["source"] == "proxy"

    async def test_worker_history_hook_names_a_fresh_rig_report(self):
        svc, sm, proxy = self._svc()
        worker_row = ["rig1", "10.0.0.1", 1, 0, 0, 0, 0, 0, 1.0, 2.0, 0, 0, 0]
        proxy.get_workers.return_value = {"workers": [worker_row]}
        proxy.get_summary.return_value = {"results": {}}
        await self._run_one(
            svc,
            worker_stats={
                "api_ok": True,
                "kind": "mine",
                "generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                "hashrate": {"total": [3100.0, 2900.0, 3000.0]},
                "rigforge": {"version": "1.0.0"},
            },
        )
        rows = sm.get_worker_history()
        assert len(rows) == 1
        assert rows[0]["h15"] == 2000.0
        assert rows[0]["rate"] == 3000.0
        assert rows[0]["source"] == "rig"

    async def test_worker_history_hook_marks_a_stale_feed_proxy(self):
        svc, sm, proxy = self._svc()
        worker_row = ["rig1", "10.0.0.1", 1, 0, 0, 0, 0, 0, 1.0, 2.0, 0, 0, 0]
        proxy.get_workers.return_value = {"workers": [worker_row]}
        proxy.get_summary.return_value = {"results": {}}
        await self._run_one(
            svc,
            worker_stats={
                "api_ok": True,
                "kind": "mine",
                "hashrate": {"total": [3100.0, 2900.0, 3000.0]},
                "rigforge": {"version": "1.0.0"},
            },
        )
        rows = sm.get_worker_history()
        assert rows[0]["source"] == "proxy"
        assert rows[0]["rate"] == 2000.0

    async def test_worker_history_hook_ages_a_frozen_feed_by_its_own_stamp(self):
        svc, sm, proxy = self._svc()
        worker_row = ["rig1", "10.0.0.1", 1, 0, 0, 0, 0, 0, 1.0, 2.0, 0, 0, 0]
        proxy.get_workers.return_value = {"workers": [worker_row]}
        proxy.get_summary.return_value = {"results": {}}
        frozen = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 300))
        first_read = {"generated_at": frozen, "stale": False, "version": "1.0.0"}
        svc.latest_data["workers"] = [
            {"name": "rig1", "ip": "10.0.0.1", "rigforge": first_read},
        ]
        await self._run_one(
            svc,
            worker_stats={
                "api_ok": True,
                "kind": "mine",
                "generated_at": frozen,
                "hashrate": {"total": [3100.0, 2900.0, 3000.0]},
                "rigforge": {"version": "1.0.0"},
            },
        )
        assert svc.latest_data["workers"][0]["rigforge"]["stale"] is False
        assert [(r["source"], r["rate"]) for r in sm.get_worker_history()] == [("proxy", 2000.0)]

    async def test_worker_history_hook_reads_h60_while_h15_is_still_zero(self):
        svc, sm, proxy = self._svc()
        worker_row = ["rig1", "10.0.0.1", 1, 0, 0, 0, 0, 0, 0.0, 0.0, 0, 0, 0]
        proxy.get_workers.return_value = {"workers": [worker_row]}
        proxy.get_summary.return_value = {"results": {}}
        await self._run_one(
            svc,
            worker_stats={
                "api_ok": True,
                "kind": "mine",
                "generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                "hashrate": {"total": [500.0, 400.0, 0.0]},
                "rigforge": {"version": "1.0.0"},
            },
        )
        rows = sm.get_worker_history()
        assert rows[0]["h15"] == 0.0
        assert rows[0]["rate"] == 400.0
        assert rows[0]["source"] == "rig"

    @pytest.mark.parametrize(
        ("connection", "recorded"),
        [
            ({"pool": "192.168.1.5:3333", "uptime": 600}, [("rig", 3000.0)]),
            ({"pool": "10.9.9.9:3333", "uptime": 600}, []),
            ({"pool": "", "uptime": 0}, []),
        ],
        ids=["mining here", "on a backup pool", "not connected"],
    )
    async def test_worker_history_hook_leaves_a_gap_while_a_rig_mines_elsewhere(
        self, monkeypatch, connection, recorded
    ):
        monkeypatch.setattr(
            "mining_dashboard.service.mining_verdict.local_stratum_hosts", lambda: {"192.168.1.5"}
        )
        svc, sm, proxy = self._svc()
        worker_row = ["rig1", "10.0.0.1", 1, 0, 0, 0, 0, 0, 1.0, 2.0, 0, 0, 0]
        proxy.get_workers.return_value = {"workers": [worker_row]}
        proxy.get_summary.return_value = {"results": {}}
        await self._run_one(
            svc,
            worker_stats={
                "api_ok": True,
                "kind": "mine",
                "connection": connection,
                "generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                "hashrate": {"total": [3100.0, 2900.0, 3000.0]},
                "rigforge": {"version": "1.0.0"},
            },
        )
        assert [(r["source"], r["rate"]) for r in sm.get_worker_history()] == recorded

    async def test_worker_history_hook_skips_offline_workers(self):
        svc, sm, proxy = self._svc()
        offline_row = ["rig1", "10.0.0.1", 0, 0, 0, 0, 0, 0, 1.0, 2.0, 0, 0, 0]  # connections=0
        proxy.get_workers.return_value = {"workers": [offline_row]}
        await self._run_one(svc)
        assert sm.get_worker_history() == []

    async def test_worker_history_hook_suppressed_when_gate_not_due(self):
        svc, sm, proxy = self._svc()
        worker_row = ["rig1", "10.0.0.1", 1, 0, 0, 0, 0, 0, 1.0, 2.0, 0, 0, 0]
        proxy.get_workers.return_value = {"workers": [worker_row]}
        svc._last_worker_capture = time.time()
        await self._run_one(svc)
        assert sm.get_worker_history() == []

    async def test_table_health_reflects_a_forced_block_write_failure(self):
        # The whole poll loop is one try/except, so a hook that starts failing must be visible
        # via the per-table health signal, not just swallowed silently.
        svc, sm, proxy = self._svc()
        proxy.get_workers.return_value = {"workers": []}
        with sm._db_lock:
            sm._conn.execute("DROP TABLE blocks")
        svc._last_blocks_found = 5
        await self._run_one(
            svc, p2pool_stats={"pool": {"last_share_time": 0, "difficulty": 0, "blocks_found": 6}}
        )
        assert sm.get_table_health()["blocks"]["healthy"] is False


class TestWorkerHistoryRow:
    def _row(self, worker, now_ts=1000.0):
        from mining_dashboard.service.data_service import _worker_history_row

        return _worker_history_row(worker, now_ts)

    def _probed(self, report_age=0, **fields):
        stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(1000 - report_age))
        rigforge = {"generated_at": stamp, "stale": False}
        return self._row({"name": "rig1", "api_ok": True, "rigforge": rigforge, **fields})

    def _sample(self, row):
        return (row["source"], row["rate"], row["h15"])

    def test_fresh_rig_report_is_sourced_to_the_rig(self):
        row = self._probed(telemetry_h15=3000.0, telemetry_h60=2900.0, h15=2000.0, h60=1000.0)
        assert self._sample(row) == ("rig", 3000.0, 2000.0)

    def test_aged_report_is_sourced_to_the_proxy_whatever_its_stored_flag_says(self):
        figures = {"telemetry_h15": 3000.0, "telemetry_h60": 2900.0}
        row = self._probed(report_age=61, **figures, h15=2000.0, h60=1000.0)
        assert self._sample(row) == ("proxy", 2000.0, 2000.0)
        row = self._probed(report_age=61, **figures, h15=0, h60=1000.0)
        assert self._sample(row) == ("proxy", 1000.0, 0)
        row = self._probed(report_age=60, **figures, h15=2000.0, h60=1000.0)
        assert row["source"] == "rig"

    def test_plain_xmrig_without_a_rigforge_block_is_sourced_to_the_rig(self):
        row = self._row({"name": "rig1", "api_ok": True, "telemetry_h15": 3000.0, "h15": 2000.0})
        assert self._sample(row) == ("rig", 3000.0, 2000.0)

    def test_fresh_rig_without_a_reading_yet_records_the_proxy_figure(self):
        row = self._probed(telemetry_h15=None, telemetry_h60=None, h15=0, h60=1000.0)
        assert self._sample(row) == ("proxy", 1000.0, 0)

    def test_no_direct_probe_is_sourced_to_the_proxy(self):
        assert self._row({"name": "rig1", "h15": 1000.0})["source"] == "proxy"
        assert self._row({"name": "rig1", "api_ok": False, "h15": 1000.0})["source"] == "proxy"

    @pytest.mark.parametrize(
        ("windows", "rate"),
        [((None, 480.0, 470.0), 480.0), ((None, None, 470.0), 470.0), ((0.0, 0.0, 460.0), 460.0)],
        ids=["ten-minute window empty", "first minute", "downstream proxy, zero until filled"],
    )
    def test_young_rig_records_its_longest_filled_window(self, windows, rate):
        h15, h60, h10 = windows
        row = self._probed(telemetry_h15=h15, telemetry_h60=h60, telemetry_h10=h10, uptime=30)
        assert self._sample(row) == ("rig", rate, 0)

    def test_young_proxy_connection_records_the_minute_reading(self):
        row = self._row({"name": "rig1", "h15": 0, "h60": 470.0, "uptime": 90})
        assert self._sample(row) == ("proxy", 470.0, 0)

    def test_proxy_zero_is_never_a_sample_because_a_restarted_proxy_reads_zero_too(self):
        unfilled = {"h15": 0.0, "h60": 0.0, "uptime": 259200}
        assert self._row({"name": "rig1", **unfilled}) is None
        assert self._probed(report_age=61, telemetry_h15=3000.0, **unfilled) is None

    def test_rig_reported_zero_counts_once_its_ten_minute_window_can_have_filled(self):
        rig = {"telemetry_h15": 0.0, "telemetry_h60": 0.0, "h15": 2000.0, "h60": 1000.0}
        assert self._probed(**rig, uptime=599) is None
        assert self._sample(self._probed(**rig, uptime=600)) == ("rig", 0, 2000.0)

    def test_only_a_fresh_report_can_place_a_rig_elsewhere(self):
        away = {"mining": {"state": "not_connected", "pool": None}, "telemetry_h15": 3000.0}
        assert self._probed(**away, h15=2000.0) is None
        assert self._sample(self._probed(report_age=61, **away, h15=2000.0)) == (
            "proxy",
            2000.0,
            2000.0,
        )

    def test_row_still_carries_the_legacy_keys(self):
        row = self._row(
            {"name": "rig1", "h15": 10.0, "h60": 0, "accepted": 7, "rejected": 2}, now_ts=55.0
        )
        assert row["ts"] == 55.0
        assert row["name"] == "rig1"
        assert row["h15"] == 10.0
        assert row["accepted"] == 7
        assert row["rejected"] == 2


async def test_host_resource_metadata_is_persisted_by_existing_poll():
    tests = TestTelemetryBackboneHooks()
    svc, sm, proxy = tests._svc()
    proxy.get_workers.return_value = {"workers": []}
    samples = {"cpu": {"sampled_at": 123, "value": 50, "reason": None}}
    with patch.object(ds_mod, "get_host_resource_samples", return_value=samples) as getter:
        await tests._run_one(svc)
    getter.assert_called_once_with()
    assert svc.latest_data["system"]["host_resources"] == samples
    assert sm.load_snapshot()["system"]["host_resources"] == samples
