"""The Worker Inspect payload (#185) — one rig's telemetry, its writable config, and its change
history — assembled for ``/api/worker/{name}``.

Split out of ``views.py`` when #1345 added the config-provenance keys below. The direction of the
import is deliberate and one-way: this module reads ``views``' formatting helpers, and ``views``
never reads this one, so the split cannot become a cycle. Everything here still obeys the view
layer's rule from Issue #61 — format at the edge, emit tokens and display strings, never HTML.

**Provenance (#1345).** ``rig_config_meta`` is the rig's own account of when its writable config
last changed and what changed it, already validated against RigForge's vocabulary in
``client/rig_config_meta.py``. ``config_origin`` is the verdict the operator actually wants: did
this change come from here, or did something change it underneath me? Answering that needs one
fact only this side holds — whether the rig's ``last_change_id`` matches a change *this* dashboard
spooled *for this rig*. The rig mints those ids in its control server and hands them back in the
202, so an id in this rig's own history is an id we asked for.

The comparison is evidence, not proof, and one case escapes it. RigForge serves ``revision``
recomputed live but takes the other three from a marker file it writes only when a change is
*recorded* (``_stamp_config_meta``), and the marker's own stored revision is overwritten by the live
one before it goes on the wire. So a config hand-edited underneath RigForge moves the revision while
the provenance stays stale, and ``config_origin`` reports the change before it — reading as "here"
over a config we did not set.

**``config_drift`` (#1367) answers that one directly, and without the persistence this module was
once expected to need.** Both halves of a value comparison are already in this payload —
``last_applied`` from our own history, ``rig_config`` from the rig's feed (#1235) — so asking "is
the rig running what we applied?" needs no revision hash reproduced byte for byte, no new column and
no RigForge change. It answers on keys we have set; a hand-edit to a key we never applied still
moves only the revision, and still needs the observed-revision persistence to catch.

A rig that is lying can also replay an id we really did send it. Within what a rig reports honestly,
the dashboard's own half errs one way only: every input it cannot vouch for lands on "not ours".

This is not a new capability from nothing: #530 already notices a rig-applied change, but only
while a poll is watching a terminal report go by, and only ever as a change_id. The keys here make
the same answer persistent and specific — it survives a restart, and it survives nobody watching.
"""

from mining_dashboard.client.rig_config_meta import config_origin
from mining_dashboard.client.xmrig_client import strip_credentials
from mining_dashboard.config import config
from mining_dashboard.helper.utils import format_hashrate, format_time_abs
from mining_dashboard.service.control_service import WORKER_WRITABLE_KEYS
from mining_dashboard.service.worker_history_row import _WORKER_HISTORY_CAPTURE_SEC
from mining_dashboard.web.views.charts import _filter_events
from mining_dashboard.web.views.infra_views import _rigforge_display, rigforge_update_for
from mining_dashboard.web.views.series_views import _gauge_series

# How far back the provenance match may look. Named rather than left to the storage layer's default
# because the verdict depends on it TWICE: once to find the id, and once to know whether not finding
# it meant anything (#1369). A bare call would leave the second use comparing against a number
# written down somewhere else, which is how the two drift apart.
_HISTORY_LIMIT = 50


# RigForge fixes the JSON type of every writable scalar as it builds the config it serves
# (``_writable_config_canonical``): ``--argjson`` for ``DONATION`` and ``watchdog_interval_min``,
# ``--arg`` for ``autotune`` and ``watchdog``, and ``max_temp_c`` through ``tonumber`` unless it is
# unset, which serves a literal ``null``. Our own side has no such discipline: nothing between the
# editor and the DB coerces anything — ``validate_worker_changes`` checks key names only — and four
# reachable editor paths store a string where the rig serves a number (#1367). Comparing the two
# raw would report drift on a rig running exactly what we applied, which is the same false alarm
# this feature exists to avoid, arriving through a different door.
_CANONICAL_NUMBER = frozenset({"DONATION", "watchdog_interval_min", "max_temp_c"})
_CANONICAL_STRING = frozenset({"autotune", "watchdog"})

# Statuses that mean a change is still in flight. Deliberately the complement of a terminal outcome
# rather than a list of terminal ones: a status we do not recognise is not evidence that a change
# settled, and reading it as settled is what would compare against a config mid-write.
_UNSETTLED_STATUSES = ("accepted", "running")


def _comparable(key, value):
    """A comparison key for ``value`` in the JSON type RigForge would have served it as.

    Returns a ``(tag, value)`` PAIR rather than a bare coerced value, because Python's own equality
    would otherwise launder a difference back in: ``1 == 1.0`` and ``True == 1.0`` are both true,
    but only the first is a match the rig would agree with. ``bool`` is an ``int`` in Python and is
    not a value RigForge ever serves for these keys, so returning it uncoerced is not enough — it
    still compares equal to the number. The tag is what actually keeps the two apart.

    A value that refuses to coerce keeps the ``raw`` tag rather than being dropped. It is a real
    disagreement — the editor lets a non-numeric string through deliberately, for the rig to reject
    — and the rig is then running something else, so it must stay comparable and compare unequal.
    """
    if isinstance(value, bool) or not isinstance(value, (int, float, str)):
        return ("raw", value)
    if key in _CANONICAL_NUMBER:
        try:
            return ("num", float(value))
        except (TypeError, ValueError):
            return ("raw", value)
    if key in _CANONICAL_STRING:
        return ("str", str(value))
    return ("raw", value)


def config_drift(last_applied, rig_config, unsettled=False):
    """Keys where the rig's current writable config disagrees with what this dashboard last applied.

    The question #1367 asks — *is the rig running what we last applied?* — answered by comparing the
    two values already in this payload, with no revision hash to reproduce byte for byte, no new
    column and no RigForge change. #1345's provenance line reports the last change the rig
    **recorded**; a config edited underneath RigForge records nothing, so the line keeps reading
    "Last changed from this dashboard" over a config we did not set. This is the check that catches
    that, and it works on rigs already deployed.

    Returns a list of ``{key, applied, rig}`` — empty meaning checked and in agreement — or ``None``
    when the comparison could not honestly be made. The UI must keep those apart: ``[]`` is a
    finding, ``None`` is silence.

    Three things bound what it can claim, each a deliberate narrowing rather than an oversight:

    - **Only keys we have applied.** ``last_applied`` is a merge of DIFFS, not a config, so it holds
      exactly the keys this dashboard has ever set. A hand-edit to a writable key we never touched
      moves the rig's revision and is invisible here — that is option A's coverage, not this one's.
    - **Never the pool credentials.** ``strip_credentials`` runs over BOTH sides before comparing.
      RigForge's own ``_api_config_json`` serves a stored ``pass`` or ``tls-fingerprint`` as a
      ``{__secret__: true}`` sentinel, never the value, and deletes anything that is not a stored
      string value; our own ``_rig_writable_config`` masks any credential it receives set the same
      way (#1548), but never deletes one. A rig still serving that sentinel would compare it against
      our stripped value and read as permanent drift. Stripping our own side too closes the same gap
      the other way: a password we once applied would otherwise be permanent, uncloseable drift on
      our side alone. Stripping both sides costs the ability to notice a changed pool password,
      which nothing on this side can see anyway.
    - **Never mid-flight.** A submitted change sits at ``accepted`` until the reconciler settles it,
      and is not in ``last_applied`` while the rig may already be running it — so comparing inside
      that window reports drift on a key we ourselves just set. Judged on the NEWEST apply row
      rather than on whether any unsettled row exists anywhere: an old ``accepted`` row that never
      settled is a stuck record, not a change in flight, and letting one suppress this check forever
      would trade a false alarm for permanent silence.
    """
    if unsettled or not isinstance(rig_config, dict) or not isinstance(last_applied, dict):
        return None
    rig_config = strip_credentials(rig_config)
    drift = []
    for key, applied in sorted(strip_credentials(last_applied).items()):
        # ABSENT and ``None`` are different answers and must not be folded together. A rig with no
        # thermal cutoff serves ``max_temp_c: null`` — a real value, and real drift if we set one —
        # whereas a key missing outright is a rig too old to report it or a read we only got part
        # of, which cannot support an accusation either way.
        if key not in rig_config:
            continue
        rig = rig_config[key]
        if _comparable(key, applied) != _comparable(key, rig):
            drift.append({"key": key, "applied": applied, "rig": rig})
    return drift


def _has_unsettled_apply(history):
    """Whether this rig's most recent config apply is still in flight — see ``config_drift``."""
    for row in history or []:
        if row.get("type", "apply") != "apply":
            continue
        return row.get("status") in _UNSETTLED_STATUSES
    return False


_HISTORY_GAP_SEC = _WORKER_HISTORY_CAPTURE_SEC * 2


def _bucket_source(point):
    if point["rig"] == 1:
        return "rig"
    return "proxy" if point["proxy"] else None


def build_worker_hashrate_history(state_mgr, worker, range_arg, window=None):
    rows = _filter_events(state_mgr.get_worker_history(name=worker), range_arg, window)
    values = [
        {
            "ts": row["ts"],
            "value": row["rate"] if row.get("rate") is not None else row.get("h15") or 0,
            "rig": row.get("source") == "rig",
            "proxy": row.get("source") == "proxy",
        }
        for row in rows
    ]
    points = [
        {"x": p["x"], "y": p["value"], "source": _bucket_source(p)}
        for p in _gauge_series(values, range_arg, window, ("value", "rig", "proxy"))
    ]
    gap_points = [
        {"x": int((prev["ts"] + cur["ts"]) / 2 * 1000), "y": None, "source": None}
        for prev, cur in zip(values, values[1:], strict=False)
        if cur["ts"] - prev["ts"] >= _HISTORY_GAP_SEC
    ]
    markers = [
        {
            "x": int(row["ts"] * 1000),
            "status": row.get("status"),
            "type": row.get("type", "apply"),
            "changes": row.get("changes") or {},
            "reason": row.get("reason"),
        }
        for row in _filter_events(
            state_mgr.get_worker_config_history(worker, limit=200) or [], range_arg, window
        )
    ]
    return {
        "hashrate": sorted(points + gap_points, key=lambda point: point["x"]),
        "markers": markers,
    }


def build_worker_detail(name, data, state_mgr, range_arg="all", window=None):
    """Per-worker Inspect payload (#185): the rig's current enriched telemetry, the writable config (the editor
    prefills from the rig's own current values (#1235), falling back to Pithead's last-applied record when the
    rig has none), and the change history (each row's ``changes`` is a diff by construction, since we only ever
    record deltas we authored). ``hashrate_by_config`` (#492) is that same version timeline with each version's
    measured hashrate (worker_history) aggregated over its active window, so an operator can compare config
    versions empirically. ``hashrate_history`` (#1013) is the same rig's hashrate as a chartable time series,
    honoring the same ``range_arg``/``window`` ``/api/state`` already uses.
    ``editable`` is whether the worker has an operator-set ``host`` in ``workers.list[]`` — the
    precondition for the host-side write path. The rig's token is masked out of this container (#440),
    so the container cannot verify it; the host runner re-checks it and fails closed if it is missing.
    """
    workers = data.get("workers", []) if data else []
    worker = next((w for w in workers if w.get("name") == name), None)
    descriptor = next(
        (
            e
            for e in config.current_worker_endpoints()
            if e["name"] == name and not e.get("local_miner")
        ),
        None,
    )
    history = state_mgr.get_worker_config_history(name, limit=_HISTORY_LIMIT)
    # None means the read FAILED; [] means the rig genuinely has no recorded changes (#1409). The
    # two are the same object downstream, so the distinction has to be captured HERE or it is gone.
    history_unread = history is None
    history = history or []
    for row in history:
        ts = row.get("ts")
        row["applied_at"] = format_time_abs(ts) if ts else ""
    hashrate_by_config = state_mgr.get_worker_hashrate_by_config(name)
    for row in hashrate_by_config:
        ts = row.get("ts")
        row["applied_at"] = format_time_abs(ts) if ts else ""
        for key in ("avg_h15", "min_h15", "max_h15"):
            row[key] = format_hashrate(row[key]) if row[key] is not None else None
    # Already filtered to RigForge's own vocabulary by the client layer, so this is a read, not a
    # second parse — re-validating here would be a second place to get the allowlist wrong.
    rig_meta = (worker.get("rigforge") or {}).get("config_meta") if worker else None
    # Looked up by id against THIS rig's own ``worker_config`` rows, unbounded — NOT searched for
    # among the ``history`` rows already in hand (#1369). Those are the 50 the page renders, and a
    # rig with more changes than that pushed its own row off the end: past the window the verdict
    # stopped working in BOTH directions at once, unable to claim a change that was ours and
    # unable to name one that was not. The window is a rendering limit; it was never a fact about
    # what this dashboard spooled, and letting it bound the verdict made it one. The extra query
    # is an index seek on `worker` — `EXPLAIN QUERY PLAN` reports `SEARCH worker_config USING
    # INDEX idx_worker_config (worker=?)` — walking that rig's own rows in the order the index
    # already supplies, so it costs no sort. On a MISS it walks all of them, and the miss is the
    # foreign-change case this line exists to catch: bounded by one rig's history rather than by
    # nothing. Reusing a list already in hand was the only thing the old shape actually bought.
    #
    # Deliberately NOT ``worker_config_change_known``, which the #530 rig-edit audit uses. That
    # lookup is unscoped — it asks whether ANY rig's change carried this id — and it fails OPEN
    # (True) on a DB error, both correct for #530, where a false "known" merely declines to accuse
    # a rig. Here the same two properties invert into the one answer this feature must never give
    # wrongly: a change id spooled for a DIFFERENT rig, or a transient DB error, would print "Last
    # changed from this dashboard" over a change this dashboard never made.
    # ``get_worker_config_change`` is worker-scoped by construction and fails closed, returning a
    # ``None`` the verdict answers separately (#1409) rather than a ``{}`` it cannot tell from a miss.
    #
    # The matched ROW, not merely whether one exists: RigForge's rollback re-apply re-stamps the id
    # it just reverted, so a rolled-back change still matches by id. The row's status is the only
    # thing separating a change that held from one the rig threw away (``REVERTED_STATUSES``).
    last_change_id = (rig_meta or {}).get("last_change_id")
    matched = state_mgr.get_worker_config_change(name, last_change_id)
    last_applied = state_mgr.get_last_applied_worker_config(name)
    rig_config = (worker.get("rigforge") or {}).get("config") if worker else None
    return {
        "name": name,
        "snapshot_at": data.get("timestamp") if data else None,
        "found": worker is not None,
        "editable": bool(descriptor and descriptor.get("host")),
        "control_enabled": config.DASHBOARD_CONTROL_ENABLED,
        "local_miner": bool(worker and worker.get("local_miner")),
        "ip": worker.get("ip") if worker else None,
        "status": worker.get("status") if worker else None,
        "hashrate": format_hashrate(worker.get("h60", 0)) if worker else None,
        "rigforge": _rigforge_display(worker.get("rigforge"), worker.get("status") == "online")
        if worker
        else None,
        # {available, latest, url} | None — this rig runs an older RigForge (#596).
        "rigforge_update": rigforge_update_for(worker, (data or {}).get("rigforge_release")),
        "writable_keys": sorted(WORKER_WRITABLE_KEYS),
        # Rig's own current writable-key values (#1235); None means "could not read", not empty.
        "rig_config": rig_config,
        # The rig's own record of its last config change, and our verdict on it (#1345). Both None
        # for a rig that cannot answer — the client renders that as silence, not as "unknown".
        "rig_config_meta": rig_meta,
        # ``matched``: a row = found, ``{}`` = no such row, ``None`` = the lookup itself failed.
        # Either failed read still fails closed — the rendered list going unread does not make the
        # verdict trustworthy, and both come off the same handle, so they fail together in practice.
        "config_origin": config_origin(
            rig_meta,
            bool(matched),
            (matched or {}).get("status"),
            history_unread=matched is None or history_unread,
        ),
        "last_applied": last_applied,
        # Per-key disagreement between what we applied and what the rig is running (#1367) — the
        # case ``config_origin`` structurally cannot see, because nothing recorded the change.
        # ``[]`` means checked and in agreement; ``None`` means we could not honestly check.
        "config_drift": config_drift(
            last_applied, rig_config, unsettled=_has_unsettled_apply(history)
        ),
        # The unrecorded edit #1551 detects, served here while it is still the config the rig is
        # running (#1564). It is the case BOTH lines above are structurally blind to: a hand-edit
        # underneath RigForge stamps no new change id for `config_origin` to see, and a key we
        # never set has no left-hand side for `config_drift` to compare. Without it an operator
        # reads "Last changed from this dashboard" over a config the Security panel has flagged.
        # {worker, before, after} or None — never an all-clear; the store gates on currency.
        "config_revision_drift": state_mgr.get_worker_revision_drift(
            name, (rig_meta or {}).get("revision")
        ),
        "history": history,
        "rig_id": (worker.get("rigforge") or {}).get("rig_id") if worker else None,
        "hashrate_by_config": hashrate_by_config,
        "hashrate_history": build_worker_hashrate_history(state_mgr, name, range_arg, window),
    }
