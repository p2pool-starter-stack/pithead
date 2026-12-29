class RefusedNodeLatchMixin:
    def _held_down(self, node, down, refused, recovered):
        prev_attr = f"_prev_{node}_down"
        key = f"refused_{node}_alerted"
        prev = getattr(self, prev_attr)
        if prev is None and self._kv_get is not None and self._kv_get(key) == "1":
            self._refused_latched.add(node)
            setattr(self, prev_attr, True)
        if node in self._refused_latched:
            if recovered is False:
                return True
            self._refused_latched.discard(node)
            self._save_latch(key, "0")
            if recovered is None:
                setattr(self, prev_attr, None)
        elif down and refused and prev is False:
            self._refused_latched.add(node)
            self._save_latch(key, "1")
        return down

    def _save_latch(self, key, value):
        if self._kv_set is not None:
            self._kv_set(key, value)
