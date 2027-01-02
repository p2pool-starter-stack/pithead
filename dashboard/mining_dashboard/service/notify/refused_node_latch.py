from mining_dashboard.config.remote_node_migration import refused_node_message

_NODES = ("monero", "tari")


def _key(node):
    return f"refused_{node}_alerted"


class RefusedNodeLatchMixin:
    def _held_down(self, node, down, healthy, readmitted=True):
        prev_attr = f"_prev_{node}_down"
        if getattr(self, prev_attr) is None and self._latch_stored(node):
            self._refused_held[node] = False
            setattr(self, prev_attr, True)
        if node not in self._refused_held:
            return down
        self._refused_held[node] |= bool(healthy)
        new_outage = down and self._refused_held[node]
        if healthy is not None and not new_outage and not (healthy and readmitted):
            return True
        del self._refused_held[node]
        self._kv_set(_key(node), "0")
        if healthy is None or new_outage:
            setattr(self, prev_attr, False)
        return down

    def _latch_stored(self, node):
        return self._kv_get is not None and self._kv_get(_key(node)) == "1"

    def _drop_latches(self):
        for node in _NODES:
            if self._latch_stored(node):
                self._kv_set(_key(node), "0")

    async def _deliver(self, alerts):
        for event, text in await self._outbox.send(alerts, self._event_sinks):
            for node in _NODES:
                if event == self.EVT_NODE_DOWN and refused_node_message(node) in text:
                    if self._kv_set is not None:
                        self._kv_set(_key(node), "1")
