import time
from collections import OrderedDict

from mining_dashboard.config import config

IDENTITY_WINDOW_POLLS = 3
IDENTITY_WINDOW_S = IDENTITY_WINDOW_POLLS * config.UPDATE_INTERVAL
_MAX_TRACKED_RIGS = 1024
_MAX_SOURCES_PER_RIG = 8
_MAX_REMEMBERED = 4096
MOVED_EVENT_INTERVAL_S = 3600

_faulted_names = frozenset()


def stamp(request):
    if request.get("worker") in _faulted_names:
        request["duplicate_identity"] = True
    return request


class RigIdentityTracker:
    def __init__(self, window_s=IDENTITY_WINDOW_S):
        self._window_s = window_s
        self._rigs = {}
        self._fingerprints = OrderedDict()
        self._moved_at = OrderedDict()

    def _live(self, rec, now):
        return {s: t for s, t in rec["sources"].items() if now - t <= self._window_s}

    def sweep(self, now):
        for rig_id in list(self._rigs):
            rec = self._rigs[rig_id]
            rec["sources"] = self._live(rec, now)
            if not rec["sources"]:
                del self._rigs[rig_id]

    def _moved(self, rig_id, source, fingerprint, credential, now):
        key = (rig_id, credential, source)
        last = self._fingerprints.pop(key, None)
        moved = bool(last and fingerprint and last != fingerprint)
        moved = moved and now - self._moved_at.get(rig_id, float("-inf")) >= MOVED_EVENT_INTERVAL_S
        if moved:
            self._moved_at.pop(rig_id, None)
            self._moved_at[rig_id] = now
            while len(self._moved_at) > _MAX_REMEMBERED:
                self._moved_at.popitem(last=False)
        if fingerprint or last:
            self._fingerprints[key] = fingerprint or last
            while len(self._fingerprints) > _MAX_REMEMBERED:
                self._fingerprints.popitem(last=False)
        return moved

    def observe(self, rig_id, source, fingerprint, credential, now):
        moved = self._moved(rig_id, source, fingerprint, credential, now)
        rec = self._rigs.get(rig_id)
        if rec is None:
            if len(self._rigs) >= _MAX_TRACKED_RIGS:
                return moved
            rec = self._rigs[rig_id] = {"credential": credential, "sources": {}}
        if rec["credential"] != credential:
            rec["credential"], rec["sources"] = credential, {}
        rec["sources"] = self._live(rec, now)
        if source not in rec["sources"] and len(rec["sources"]) >= _MAX_SOURCES_PER_RIG:
            return moved
        rec["sources"][source] = now
        return moved

    def faulted(self, rig_id, now):
        rec = self._rigs.get(rig_id)
        return bool(rec) and len(self._live(rec, now)) >= 2


def mark_duplicates(svc, workers, now=None):
    global _faulted_names
    now = time.time() if now is None else now
    for w in workers:
        rig_id = (w.get("rigforge") or {}).get("rig_id")
        w["duplicate_identity"] = bool(rig_id) and svc._identity.faulted(rig_id, now)
    _faulted_names = frozenset(w.get("name") for w in workers if w["duplicate_identity"])
    return workers
