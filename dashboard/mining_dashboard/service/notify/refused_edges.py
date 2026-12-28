import time

from mining_dashboard.config.config import NODE_DOWN_AFTER_SEC


class RefusedEdgesMixin:
    def _refused_edges(self, refused, now=None):
        stamp = time.monotonic() if now is None else now
        if not refused:
            self._refused_since = None
            if not getattr(self, "_refused_alerted", False):
                return []
            self._refused_alerted = False
            return [
                (
                    self.EVT_NODE_RECOVERED,
                    self._fmt("\U0001f7e2 ⛓️ Monero node is readable again — workers readmitted."),
                )
            ]
        if getattr(self, "_refused_since", None) is None:
            self._refused_since = stamp
        if (
            getattr(self, "_refused_alerted", False)
            or stamp - self._refused_since < NODE_DOWN_AFTER_SEC
        ):
            return []
        self._refused_alerted = True
        self._record_incident(self.EVT_NODE_DOWN)
        return [
            (
                self.EVT_NODE_DOWN,
                self._fmt(
                    "\U0001f534 ⛓️ Monero node not read — monero.remote.host is not a private IP address, so the dashboard cannot read it. Set the node's private IP address on the Configuration view, or edit config.json and run './pithead apply'."
                ),
            )
        ]
