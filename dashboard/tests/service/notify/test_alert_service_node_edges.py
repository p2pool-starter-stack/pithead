# ruff: noqa: F403, F405

from mining_dashboard.service.metrics import SyncMetric, _sync_metric
from mining_dashboard.service.notify import telegram_formatters as tc
from tests.service.notify._alert_service_support import *  # noqa: F403
from tests.service.notify._telegram_commands_support import _metrics


class TestNodeEdges:
    def test_first_cycle_seeds_baseline_silently(self):
        svc = _svc()
        # Already-down at startup must not replay as a fresh alert (restart semantics).
        assert _ev(svc, monero_down=True) == []

    def test_down_then_recovered(self):
        svc = _svc()
        _ev(svc, monero_down=False)  # seed
        assert _keys(_ev(svc, monero_down=True)) == [AlertService.EVT_NODE_DOWN]
        assert _ev(svc, monero_down=True) == []  # no repeat while still down
        assert _keys(_ev(svc, monero_down=False)) == [AlertService.EVT_NODE_RECOVERED]

    def test_node_text_names_the_chain(self):
        svc = _svc()
        _ev(svc, monero_down=False)
        _, text = _ev(svc, monero_down=True)[0]
        assert "Monero" in text

    def test_refused_alert_after_down_delay_names_private_ip_fix_once(self):
        from mining_dashboard.config.config import NODE_DOWN_AFTER_SEC

        svc = _svc()
        _ev(svc, monero_refused=True, now=1000)
        assert _ev(svc, monero_refused=True, now=1000 + NODE_DOWN_AFTER_SEC - 1) == []
        alerts = _ev(svc, monero_refused=True, now=1000 + NODE_DOWN_AFTER_SEC)
        assert _keys(alerts) == [AlertService.EVT_NODE_DOWN]
        assert "private IP" in alerts[0][1]
        assert "monero.remote.host" in alerts[0][1]
        assert _ev(svc, monero_refused=True, now=1000 + NODE_DOWN_AFTER_SEC + 60) == []
        recovered = _ev(svc, monero_refused=False, now=1000 + NODE_DOWN_AFTER_SEC + 61)
        assert _keys(recovered) == [AlertService.EVT_NODE_RECOVERED]
        assert "readable again" in recovered[0][1]

    def test_refused_reading_is_not_done(self):
        metric = _sync_metric({"is_syncing": False, "reachable": True, "refused": True})
        assert metric.refused is True and metric.done is False

    def test_refused_node_is_not_read_in_status_and_sync(self):
        refused = SyncMetric(0, 0, 0, 0, False, True, False, refused=True)
        assert "Monero node: 🟠 not read" in tc.format_status(_metrics(monero=refused), False)
        assert "Monero: 🟠 not read" in tc.format_sync(_metrics(monero=refused))

    def test_monero_texts_are_unchanged(self):
        svc = _svc()
        _ev(svc)
        assert _ev(svc, monero_down=True)[0][1] == (
            "🔴 ⛓️ Monero node is DOWN — workers failing over to backup pools."
        )
        assert _ev(svc)[0][1] == "🟢 ⛓️ Monero node recovered — workers readmitted."
