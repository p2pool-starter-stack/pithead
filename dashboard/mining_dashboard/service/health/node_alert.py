from mining_dashboard.service.health.tor_heal import (
    BROKEN_AFTER_SEC,
    COOLDOWN_SEC,
    DISRUPTIVE_SPACING_SEC,
    DISRUPTIVE_WINDOW_SEC,
    EXHAUSTED_PROBE_SEC,
    MAX_ATTEMPTS,
    MAX_DISRUPTIVE_PER_DAY,
    NEWNYM_ATTEMPTS,
)

TITLE = "Monero node offline"
REFUSED_TITLE = "Monero node not read"
REFUSED_REASON = (
    "monero.remote.host is not a private IP address. "
    "Set the node's private IP address on the Configuration view, "
    "or edit config.json and run './pithead apply'"
)
DOCTOR_ADVICE = "Run './pithead doctor' for current evidence."


def _minutes(seconds):
    return max(int(seconds // 60), 0)


def tor_heal_status(healer):
    if not healer.enabled:
        return {"enabled": False}
    now = healer._clock()
    failing_since = healer._failing_since
    last_attempt = healer._last_attempt
    disruptive = [t for t in healer._disruptive if now - t < DISRUPTIVE_WINDOW_SEC]
    pending = healer._pending_recovery is not None and healer._trigger is None
    barred = (
        healer._guard_rotated
        and healer._attempts >= NEWNYM_ATTEMPTS
        and not (healer.saturated_history and healer._attempts == NEWNYM_ATTEMPTS)
    )
    capped = (
        NEWNYM_ATTEMPTS <= healer._attempts < MAX_ATTEMPTS
        and len(disruptive) >= MAX_DISRUPTIVE_PER_DAY
        and not pending
        and not barred
    )
    outcome, evidence, at = healer._trigger_outcome or (None, None, now)
    return {
        "enabled": True,
        "broken_sec": None if failing_since is None else int(now - failing_since),
        "attempts": healer._attempts,
        "last_action": healer._recovery_step,
        "last_action_age_sec": None if last_attempt is None else int(now - last_attempt),
        "last_disruptive_age_sec": int(now - disruptive[-1]) if disruptive else None,
        "reset_pending": pending,
        "restart_barred": barred,
        "cache_reset": outcome,
        "cache_reset_evidence": evidence,
        "cache_reset_age_sec": int(now - at),
        "cache_reset_capped": healer._trigger_capped or capped,
    }


def _cache_reset_lines(heal):
    lines = []
    if heal.get("cache_reset"):
        lines.append(
            f"Tor auto-heal: {heal['cache_reset']}, {_minutes(heal['cache_reset_age_sec'])} min "
            f"ago ({heal['cache_reset_evidence']})."
        )
    if heal.get("cache_reset_capped"):
        lines.append(
            f"Tor auto-heal has spent its {MAX_DISRUPTIVE_PER_DAY} disruptive actions of the last "
            f"24 hours: no automatic reset or restart until one of them is a day old. {DOCTOR_ADVICE}"
        )
    return lines


def _heal_lines(heal):
    if not heal.get("enabled"):
        return []
    cache_reset = _cache_reset_lines(heal)
    attempts = heal.get("attempts") or 0
    if not attempts:
        return cache_reset or ["Tor auto-heal: no action taken yet."]
    age = heal.get("last_action_age_sec")
    action = heal.get("last_action") or "recovery attempt"
    lines = [
        f"Tor auto-heal last action: {action}"
        + ("" if age is None else f", {_minutes(age)} min ago")
        + f" (attempt {attempts} of {MAX_ATTEMPTS})."
    ]
    if attempts >= MAX_ATTEMPTS:
        lines.append(
            f"Tor auto-heal is past its cap after {MAX_ATTEMPTS} attempts: no more disruptive "
            f"action this outage; it probes every {_minutes(EXHAUSTED_PROBE_SEC)} minutes and "
            f"re-alerts hourly until Tor recovers. {DOCTOR_ADVICE}"
        )
    elif heal.get("reset_pending"):
        lines.append("Tor auto-heal waits for the host's answer to its Tor state reset request.")
    elif heal.get("restart_barred"):
        lines.append(
            "Tor auto-heal does not restart Tor after a guard rotation; it waits for egress."
        )
    elif age is not None and not heal.get("cache_reset_capped"):
        wait = COOLDOWN_SEC - age
        disruptive_age = heal.get("last_disruptive_age_sec")
        if attempts >= NEWNYM_ATTEMPTS and disruptive_age is not None:
            wait = max(wait, DISRUPTIVE_SPACING_SEC - disruptive_age)
        if wait > 0:
            lines.append(f"Next action after a {_minutes(wait)} min cooldown.")
    return lines + cache_reset


def build_node_alert(data):
    health = (data.get("monero_sync") or {}).get("health") or {}
    heal = data.get("tor_heal") or {}
    reasons = []
    if health.get("level") == "red":
        reasons.extend(health.get("reasons") or [])
    broken = heal.get("broken_sec")
    if broken is not None and broken >= BROKEN_AFTER_SEC:
        reasons.append(f"Tor clearnet egress has failed for {_minutes(broken)} min")
    refused = bool(health.get("refused"))
    if refused:
        reasons.append(f"{REFUSED_REASON}.")
    if not reasons:
        return None
    if refused and len(reasons) == 1:
        return {"title": REFUSED_TITLE, "reasons": reasons, "heal": []}
    return {"title": TITLE, "reasons": reasons, "heal": _heal_lines(heal)}
