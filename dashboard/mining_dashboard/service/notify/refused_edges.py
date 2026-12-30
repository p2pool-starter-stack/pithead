_NODE_TRIGGERS = ("p2pool_zmq", "p2pool_monerod", "p2pool_container")
_LATCH_KEY = "refused_outage_alerted"


class RefusedEdgesMixin:
    def _latch_refused(self, alerted):
        self._refused_alerted = alerted
        if self._kv_set is not None:
            self._kv_set(_LATCH_KEY, "1" if alerted else "0")

    def _refused_edges(self, refused, guard_active, workers_rejected, fail_closed_held):
        if fail_closed_held:
            self._p2pool_held = True
        elif "p2pool_container" not in guard_active:
            self._p2pool_held = False
        if self._refused_alerted is None:
            self._refused_alerted = self._kv_get is not None and self._kv_get(_LATCH_KEY) == "1"
        if self._refused_alerted:
            if workers_rejected:
                return []
            self._latch_refused(False)
            return [
                (
                    self.EVT_NODE_RECOVERED,
                    self._fmt(
                        "\U0001f7e2 ⛓️ Mining resumes — workers readmitted after the Monero node outage."
                    ),
                )
            ]
        causes = [
            guard_active[k]["label"]
            for k in _NODE_TRIGGERS
            if k in guard_active and not (k == "p2pool_container" and self._p2pool_held)
        ]
        if not (refused and workers_rejected and causes):
            return []
        self._latch_refused(True)
        self._record_incident(self.EVT_NODE_DOWN)
        return [
            (
                self.EVT_NODE_DOWN,
                self._fmt(
                    f"\U0001f534 ⛓️ Mining stopped, workers rejected: {'; '.join(causes)}. "
                    "The dashboard cannot read the Monero node because monero.remote.host is not a "
                    "private IP address. Check that the node is running, then set its private IP "
                    "address on the Configuration view, or edit config.json and run './pithead apply'."
                ),
            )
        ]
