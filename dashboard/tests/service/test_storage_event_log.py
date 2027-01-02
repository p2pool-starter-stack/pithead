import sqlite3
from string import Formatter

import pytest

from mining_dashboard.service import event_log_store
from mining_dashboard.service.event_log_store import EVENT_TEXT_TEMPLATES

BASE_TS = 1_780_000_000.0
PAYOUT_SLOTS = {"amount": 1.0, "chain": "XMR"}
PAYOUT_TEXT = "Payout received: 1 XMR reached your wallet"


@pytest.fixture
def fake_clock(monkeypatch):
    clock = {"t": BASE_TS}
    monkeypatch.setattr(event_log_store.time, "time", lambda: clock["t"])
    return clock


def stored_rows(sm):
    return [dict(r) for r in sm._conn.execute("SELECT * FROM event_log ORDER BY id").fetchall()]


class TestForbiddenValuesNeverInStoredText:
    @pytest.mark.parametrize(
        "sample",
        [
            "4AdUndXHHZ6cfufTMvppY6JwXNouMBzSkbLYfpAV5Usx3skxNgYeYTRj5Jz64hAhReYK3oJF7C5PmFYdmbd8s8gBUb5QKgw",
            "pithead7hx4amqji7hr4ryfzba4hq6ks3uq7zokipyqirh7hgt3d2yd.onion",
            "ab" * 32,
            "fe" * 32,
            "correcthorsebattery",
            "ghp_zH8kQ2tVbNwLcX4rYsTf",
            "10.13.37.4",
            "admin",
            "rig-kitchen",
            "ConnectionResetError",
            "wallet.payout_address",
            "https://example.com/onion-pool",
        ],
    )
    def test_forbidden_values_never_reach_the_stored_text(self, state_manager, fake_clock, sample):
        attempts = (
            lambda: state_manager.record_event(
                "payout",
                "monero",
                "Payouts",
                "info",
                "payout_received",
                {"amount": sample, "chain": "XMR"},
            ),
            lambda: state_manager.record_event(
                "payout",
                "monero",
                "Payouts",
                "info",
                "payout_received",
                {"amount": 1.0, "chain": sample},
            ),
            lambda: state_manager.record_event(
                "payout", "monero", "Payouts", "info", sample, dict(PAYOUT_SLOTS)
            ),
            lambda: state_manager.record_event(
                sample, "monero", "Payouts", "info", "payout_received", dict(PAYOUT_SLOTS)
            ),
            lambda: state_manager.record_event(
                "payout", sample, "Payouts", "info", "payout_received", dict(PAYOUT_SLOTS)
            ),
            lambda: state_manager.record_event(
                "payout", "monero", sample, "info", "payout_received", dict(PAYOUT_SLOTS)
            ),
            lambda: state_manager.record_event(
                "payout", "monero", "Payouts", sample, "payout_received", dict(PAYOUT_SLOTS)
            ),
        )
        for attempt in (*attempts[:3], attempts[6]):
            with pytest.raises(ValueError):
                attempt()
        for attempt in attempts[3:6]:
            try:
                attempt()
            except ValueError:
                pass
        texts = {row["text"] for row in stored_rows(state_manager)}
        assert texts <= {PAYOUT_TEXT}
        assert all(sample not in text for text in texts)

    def test_free_text_slot_names_rejected(self, state_manager, fake_clock):
        with pytest.raises(ValueError):
            state_manager.record_event(
                "payout",
                "monero",
                "Payouts",
                "info",
                "payout_received",
                {"amount": 1.0, "chain": "XMR", "detail": "anything"},
            )
        with pytest.raises(ValueError):
            state_manager.record_event(
                "payout", "monero", "Payouts", "info", "payout_received", {"amount": 1.0}
            )
        assert stored_rows(state_manager) == []

    def test_amount_slot_rejects_non_numbers(self, state_manager, fake_clock):
        for bad in ["1.5", True, None, -1.5, float("inf"), float("nan"), "0", 10**400]:
            with pytest.raises(ValueError):
                state_manager.record_event(
                    "payout",
                    "monero",
                    "Payouts",
                    "info",
                    "payout_received",
                    {"amount": bad, "chain": "XMR"},
                )
        assert stored_rows(state_manager) == []

    def test_chain_slot_is_an_allowlist(self, state_manager, fake_clock):
        for bad in ["xmr", "XBT", "Monero", "", 1, None]:
            with pytest.raises(ValueError):
                state_manager.record_event(
                    "payout",
                    "monero",
                    "Payouts",
                    "info",
                    "payout_received",
                    {"amount": 1.0, "chain": bad},
                )
        assert stored_rows(state_manager) == []

    def test_unknown_template_rejected(self, state_manager, fake_clock):
        with pytest.raises(ValueError):
            state_manager.record_event(
                "payout", "monero", "Payouts", "info", "My pool paid {amount}", dict(PAYOUT_SLOTS)
            )
        assert stored_rows(state_manager) == []

    @pytest.mark.parametrize("bad_template", [None, 7, ["payout_received"]])
    def test_non_string_template_rejected(self, state_manager, fake_clock, bad_template):
        with pytest.raises(ValueError):
            state_manager.record_event(
                "payout", "monero", "Payouts", "info", bad_template, dict(PAYOUT_SLOTS)
            )
        assert stored_rows(state_manager) == []

    @pytest.mark.parametrize(
        ("kind", "subject", "label"),
        [
            ("Bad_Kind", "monero", "Payouts"),
            ("payout", "rig-kitchen.local", "Payouts"),
            ("payout", "monero", "wallet.payout_address"),
            ("-lead", "monero", "Payouts"),
            ("payout", "a" * 33, "Payouts"),
            ("payout", "monero", "404"),
            ("payout", "monero", "l" * 41),
            ("payout", "monero", ""),
        ],
    )
    def test_identifiers_are_bounded_slugs(self, state_manager, fake_clock, kind, subject, label):
        with pytest.raises(ValueError):
            state_manager.record_event(
                kind, subject, label, "info", "payout_received", dict(PAYOUT_SLOTS)
            )
        assert stored_rows(state_manager) == []

    @pytest.mark.parametrize("severity", ["FATAL", "fatal", "warn", "", "debug"])
    def test_severity_is_a_three_value_set(self, state_manager, fake_clock, severity):
        with pytest.raises(ValueError):
            state_manager.record_event(
                "payout", "monero", "Payouts", severity, "payout_received", dict(PAYOUT_SLOTS)
            )
        assert stored_rows(state_manager) == []

    def test_templates_match_their_declared_slots(self):
        for sentence, slot_types in EVENT_TEXT_TEMPLATES.values():
            placeholders = {name for _, name, _, _ in Formatter().parse(sentence) if name}
            assert placeholders == set(slot_types)
            assert set(slot_types.values()) <= set(event_log_store._SLOT_TYPES)


class TestRecordEvent:
    def test_records_row_from_fixed_template(self, state_manager, fake_clock):
        state_manager.record_event(
            "payout",
            "monero_main",
            "Payouts",
            "info",
            "payout_received",
            {"amount": 1.5, "chain": "XTM"},
        )
        assert stored_rows(state_manager) == [
            {
                "id": 1,
                "ts": BASE_TS,
                "end_ts": BASE_TS,
                "count": 1,
                "kind": "payout",
                "subject": "monero_main",
                "label": "Payouts",
                "severity": "info",
                "text": "Payout received: 1.5 XTM reached your wallet",
            }
        ]

    @pytest.mark.parametrize("severity", ["info", "warning", "error"])
    def test_accepts_the_three_severities(self, state_manager, fake_clock, severity):
        state_manager.record_event(
            "sync", f"node_{severity}", "System", severity, "payout_received", dict(PAYOUT_SLOTS)
        )
        rows = stored_rows(state_manager)
        assert len(rows) == 1 and rows[0]["severity"] == severity

    @pytest.mark.parametrize(
        ("amount", "chain", "shown"),
        [
            (1.234567, "XTM", "1.234567"),
            (123456789012 / 1e12, "XMR", "0.123456789012"),
            (1 / 1e12, "XMR", "0.000000000001"),
            (2, "XMR", "2"),
            (0.1 + 0.2, "XMR", "0.3"),
            (-0.0, "XMR", "0"),
        ],
    )
    def test_amount_keeps_the_payout_precision(
        self, state_manager, fake_clock, amount, chain, shown
    ):
        state_manager.record_event(
            "payout",
            "monero",
            "Payouts",
            "info",
            "payout_received",
            {"amount": amount, "chain": chain},
        )
        assert stored_rows(state_manager)[0]["text"] == (
            f"Payout received: {shown} {chain} reached your wallet"
        )

    def test_schema_shape(self, state_manager):
        columns = {info[1] for info in state_manager._conn.execute("PRAGMA table_info(event_log)")}
        assert columns == {
            "id",
            "ts",
            "end_ts",
            "count",
            "kind",
            "subject",
            "label",
            "severity",
            "text",
        }
        with pytest.raises(sqlite3.IntegrityError):
            state_manager._conn.execute(
                "INSERT INTO event_log (ts, end_ts, count, kind, subject, label, severity, text) "
                "VALUES (1.0, 1.0, 1, 'k', 's', 'L', 'fatal', 'x')"
            )
