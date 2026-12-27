from mining_dashboard.web.views.infra_views import build_workers


class TestWorkerRows:
    def test_unnamed_proxy_client_gets_a_labelled_row_with_its_address(self):
        rows = build_workers(
            [
                {"name": "-", "ip": "10.0.0.9", "status": "online", "h60": 2500, "accepted": 4},
                {"name": "", "ip": "10.0.0.8", "status": "online"},
                {"name": "rig-a", "ip": "10.0.0.7", "status": "online"},
            ]
        )
        by_ip = {r["ip"]: r for r in rows}
        assert by_ip["10.0.0.9"]["name"] == "unnamed proxy worker (10.0.0.9)"
        assert by_ip["10.0.0.9"]["unnamed"] is True
        assert by_ip["10.0.0.9"]["h60_str"] == "2.50 kH/s"
        assert by_ip["10.0.0.8"]["unnamed"] is True
        assert by_ip["10.0.0.7"]["name"] == "rig-a"
        assert by_ip["10.0.0.7"]["unnamed"] is False

    def _row(self, **kw):
        base = {"name": "a", "ip": "1.1.1.1", "status": "online"}
        return build_workers([{**base, **kw}])[0]

    def test_fresh_rig_reading_replaces_a_zero_proxy_one_when_mining_here(self):
        row = self._row(
            h60=0, h15=0, telemetry_h60=36000, telemetry_h15=35000, mining={"state": "mining_here"}
        )
        assert (row["h60_str"], row["h15_str"]) == ("36.00 kH/s", "35.00 kH/s")
        assert "Rig's own 60s" in row["h60_title"]
        assert "Rig's own 15m" in row["h15_title"]

    def test_rig_one_minute_wins_over_a_nonzero_proxy_one_but_proxy_ten_minute_wins(self):
        row = self._row(
            h60=30000,
            h15=33000,
            telemetry_h60=36000,
            telemetry_h15=35000,
            mining={"state": "mining_here"},
        )
        assert (row["h60"], row["h15"]) == (36000, 33000)
        assert "Proxy 10m" in row["h15_title"]

    def test_missing_rig_reading_falls_back_to_the_proxy(self):
        row = self._row(h60=30000, h15=33000, mining={"state": "mining_here"})
        assert (row["h60_str"], row["h15_str"]) == ("30.00 kH/s", "33.00 kH/s")
        assert "Proxy 1m" in row["h60_title"]

    def test_proxy_zero_without_a_rig_reading_is_a_dash_not_zero(self):
        row = self._row(h60=0, h15=0)
        assert (row["h60"], row["h60_str"], row["h15_str"]) == (None, "—", "—")
        assert "No usable 1m" in row["h60_title"]

    def test_young_connection_shows_one_minute_and_a_dash_for_ten(self):
        row = self._row(h60=30000, h15=0, uptime=120)
        assert (row["h60_str"], row["h15_str"]) == ("30.00 kH/s", "—")

    def test_rig_that_truly_reports_zero_shows_zero(self):
        row = self._row(
            h60=5000, h15=0, telemetry_h60=0, telemetry_h15=0, mining={"state": "mining_here"}
        )
        assert (row["h60_str"], row["h15_str"]) == ("0.00 H/s", "0.00 H/s")

    def test_rig_windows_not_filled_yet_fall_back_to_the_proxy(self):
        row = self._row(
            h60=30000,
            h15=0,
            telemetry_h60=None,
            telemetry_h15=None,
            mining={"state": "mining_here"},
        )
        assert (row["h60_str"], row["h15_str"]) == ("30.00 kH/s", "—")

    def test_offline_worker_with_a_decaying_proxy_rate_says_offline(self):
        row = self._row(status="offline", h60=900, h15=0)
        assert row["h60_str"] == "900.00 H/s"
        assert row["h60_title"].startswith("Worker is offline")

    def test_offline_worker_is_labelled_offline(self):
        row = self._row(status="offline", h60=0, h15=0)
        assert row["h60_str"] == "—"
        assert row["h60_title"] == "Worker is offline"

    def test_rig_mining_elsewhere_never_fills_a_cell(self):
        for state in ("on_backup", "not_connected", "unknown"):
            row = self._row(h60=0, h15=0, telemetry_h60=31000, mining={"state": state})
            assert (row["h60_str"], row["h15_str"]) == ("—", "—")
            assert "31.00 kH/s but is not confirmed mining here" in row["h60_title"]

    def test_rig_mining_elsewhere_keeps_the_proxy_figure_and_its_own_rate_in_the_tooltip(self):
        for state in ("on_backup", "not_connected"):
            row = self._row(h60=900, h15=0, telemetry_h60=31000, mining={"state": state})
            assert (row["h60"], row["h60_str"]) == (900, "900.00 H/s")
            assert row["h60_title"].startswith("Proxy 1m reading")
            assert "31.00 kH/s but is not confirmed mining here" in row["h60_title"]

    def test_offline_rig_with_telemetry_does_not_fill_a_cell(self):
        row = self._row(
            status="offline", h60=0, telemetry_h60=31000, mining={"state": "mining_here"}
        )
        assert row["h60_str"] == "—"
        assert row["h60_title"] == "Worker is offline"

    def test_a_null_proxy_name_does_not_abort_the_table(self):
        rows = build_workers(
            [
                {"name": None, "ip": "10.0.0.8", "status": "online"},
                {"name": "rig-a", "ip": "10.0.0.7", "status": "online"},
            ]
        )
        assert len(rows) == 2
