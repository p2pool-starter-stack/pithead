_NODE_TRIGGERS = ("p2pool_zmq", "p2pool_monerod", "p2pool_container")


class RefusedEdgesMixin:
    def _refused_edges(self, refused, guard_active, workers_rejected):
        if self._refused_alerted:
            if workers_rejected:
                return []
            self._refused_alerted = False
            return [
                (
                    self.EVT_NODE_RECOVERED,
                    self._fmt(
                        "\U0001f7e2 ⛓️ Mining resumes — workers readmitted after the Monero node outage."
                    ),
                )
            ]
        causes = [guard_active[k]["label"] for k in _NODE_TRIGGERS if k in guard_active]
        if not (refused and workers_rejected and causes):
            return []
        self._refused_alerted = True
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
