import pytest

from mining_dashboard.service.health.node_alert import (
    REFUSED_REASON,
    TITLE,
    build_node_alert,
    tor_heal_status,
)
from mining_dashboard.service.health.tor_heal import (
    BROKEN_AFTER_SEC,
    COOLDOWN_SEC,
    DISRUPTIVE_SPACING_SEC,
    DISRUPTIVE_WINDOW_SEC,
    MAX_ATTEMPTS,
    MAX_DISRUPTIVE_PER_DAY,
    TorEgressHealer,
)

RED = {"level": "red", "reasons": ["0 outgoing peers for 12 min"]}


class _Clock:
    t = 1000.0

    def __call__(self):
        return self.t


def _healer(enabled=True):
    clock = _Clock()
    return TorEgressHealer(None, enabled=enabled, clock=clock, restart_monerod=False), clock


def _data(health=None, heal=None):
    return {"monero_sync": {"health": health or {"level": "green"}}, "tor_heal": heal or {}}


def test_disabled_healer_reports_only_that():
    healer, _ = _healer(enabled=False)
    assert tor_heal_status(healer) == {"enabled": False}


def test_green_monero_and_healthy_tor_raise_nothing():
    assert build_node_alert(_data()) is None
    assert build_node_alert({}) is None


def test_refused_reason_names_config_json_and_apply():
    assert "config.json" in REFUSED_REASON
    assert "./pithead apply" in REFUSED_REASON
    assert "Configuration view" in REFUSED_REASON


def test_refused_address_alongside_broken_tor_names_both_reasons():
    healer, clock = _healer()
    healer.decide(False, clock.t)
    clock.t += BROKEN_AFTER_SEC
    healer.decide(False, clock.t)
    clock.t += 60
    alert = build_node_alert(_data({"level": "green", "refused": True}, tor_heal_status(healer)))
    assert alert["reasons"] == [
        "Tor clearnet egress has failed for 16 min",
        f"{REFUSED_REASON}.",
    ]


def test_refused_address_alongside_red_monero_names_both_reasons():
    alert = build_node_alert(_data({**RED, "refused": True}))
    assert alert["reasons"] == [*RED["reasons"], f"{REFUSED_REASON}."]


def test_red_monero_verdict_names_the_node_offline_with_its_reasons():
    alert = build_node_alert(_data(RED))
    assert alert["title"] == TITLE == "Monero node offline"
    assert alert["reasons"] == RED["reasons"]
    assert alert["heal"] == []


def test_enabled_heal_with_no_action_says_so():
    healer, _ = _healer()
    alert = build_node_alert(_data(RED, tor_heal_status(healer)))
    assert alert["heal"] == ["Tor auto-heal: no action taken yet."]


def test_short_egress_failure_is_not_yet_an_alert():
    healer, clock = _healer()
    healer.decide(False, clock.t)
    clock.t += BROKEN_AFTER_SEC - 1
    healer.decide(False, clock.t)
    assert build_node_alert(_data(heal=tor_heal_status(healer))) is None


def test_egress_failure_past_the_broken_window_alerts_without_a_monero_verdict():
    healer, clock = _healer()
    healer.decide(False, clock.t)
    clock.t += BROKEN_AFTER_SEC
    assert healer.decide(False, clock.t) == "heal"
    healer._recovery_step = "NEWNYM"
    clock.t += 60
    alert = build_node_alert(_data(heal=tor_heal_status(healer)))
    assert alert["reasons"] == ["Tor clearnet egress has failed for 16 min"]
    assert alert["heal"] == [
        f"Tor auto-heal last action: NEWNYM, 1 min ago (attempt 1 of {MAX_ATTEMPTS}).",
        f"Next action after a {COOLDOWN_SEC // 60 - 1} min cooldown.",
    ]


def test_spent_attempt_cap_says_it_realerts():
    healer, clock = _healer()
    healer.decide(False, clock.t)
    for _ in range(MAX_ATTEMPTS):
        clock.t += BROKEN_AFTER_SEC if healer._attempts == 0 else 2 * COOLDOWN_SEC
        assert healer.decide(False, clock.t) == "heal"
    alert = build_node_alert(_data(RED, tor_heal_status(healer)))
    assert alert["heal"][0].startswith("Tor auto-heal last action: recovery attempt")
    assert alert["heal"][1].startswith(
        f"Tor auto-heal is past its cap after {MAX_ATTEMPTS} attempts"
    )
    assert "./pithead doctor" in alert["heal"][1]


def test_next_disruptive_rung_names_the_sixty_minute_spacing():
    healer, clock = _healer()
    healer.decide(False, clock.t)
    healer._attempts = 3
    healer._last_attempt = clock.t
    healer._disruptive = [clock.t]
    clock.t += COOLDOWN_SEC
    alert = build_node_alert(_data(heal=tor_heal_status(healer)))
    assert alert["heal"][1] == f"Next action after a {COOLDOWN_SEC // 60} min cooldown."


def test_the_first_disruptive_rung_waits_only_the_thirty_minute_cooldown():
    healer, clock = _healer()
    healer.decide(False, clock.t)
    healer._attempts = 2
    healer._last_attempt = clock.t
    clock.t += COOLDOWN_SEC + 60
    alert = build_node_alert(_data(heal=tor_heal_status(healer)))
    assert alert["heal"] == [
        f"Tor auto-heal last action: recovery attempt, 31 min ago (attempt 2 of {MAX_ATTEMPTS})."
    ]
    assert healer.decide(False, clock.t) == "heal"


@pytest.mark.parametrize("attempts", [2, 3])
def test_a_spent_daily_cap_promises_no_next_action(attempts):
    healer, clock = _healer()
    healer._failing_since = clock.t - 2 * BROKEN_AFTER_SEC
    healer._attempts = attempts
    healer._last_attempt = clock.t
    healer._disruptive = [clock.t - DISRUPTIVE_SPACING_SEC] * MAX_DISRUPTIVE_PER_DAY
    clock.t += 60
    alert = build_node_alert(_data(heal=tor_heal_status(healer)))
    assert len(alert["heal"]) == 2
    assert "has spent its 4 disruptive actions" in alert["heal"][1]
    clock.t += COOLDOWN_SEC
    assert healer.decide(False, clock.t) == "exhausted"
    clock.t += DISRUPTIVE_WINDOW_SEC
    assert "disruptive actions" not in str(
        build_node_alert(_data(heal=tor_heal_status(healer)))["heal"]
    )
    assert healer.decide(False, clock.t) == "heal"


@pytest.mark.parametrize("earlier", [0, MAX_DISRUPTIVE_PER_DAY - 1])
def test_an_unanswered_reset_request_promises_nothing(earlier):
    healer, clock = _healer()
    healer._failing_since = clock.t - 2 * BROKEN_AFTER_SEC
    healer._attempts = 3
    healer._last_attempt = clock.t
    healer._disruptive = [clock.t - DISRUPTIVE_SPACING_SEC] * earlier + [clock.t]
    healer._pending_recovery = "recovery"
    alert = build_node_alert(_data(heal=tor_heal_status(healer)))
    assert alert["heal"][1:] == [
        "Tor auto-heal waits for the host's answer to its Tor state reset request."
    ]


@pytest.mark.parametrize(
    "attempts, saturated, acts",
    [(1, False, True), (2, False, False), (2, True, True), (3, True, False)],
)
def test_the_banner_promises_an_action_after_a_guard_rotation_only_if_one_follows(
    attempts, saturated, acts
):
    healer, clock = _healer()
    healer._failing_since = clock.t - 2 * BROKEN_AFTER_SEC
    healer._attempts = attempts
    healer._last_attempt = clock.t
    healer._guard_rotated, healer.saturated_history = True, saturated
    clock.t += 60
    alert = build_node_alert(_data(heal=tor_heal_status(healer)))
    assert alert["heal"][1:] == [
        "Next action after a 29 min cooldown."
        if acts
        else "Tor auto-heal does not restart Tor after a guard rotation; it waits for egress."
    ]
