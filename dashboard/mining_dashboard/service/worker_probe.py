"""Which proxy-listed workers get a direct XMRig-API probe each poll (#2466)."""

import asyncio


class WorkerProber:
    def __init__(self):
        self._answered = set()

    async def probe(self, client, workers):
        wanted = [
            w.get("status") == "online" or (w["name"], w["ip"]) in self._answered for w in workers
        ]
        probes = [
            client.get_stats(w["ip"], w["name"])
            for w, ok in zip(workers, wanted, strict=True)
            if ok
        ]
        probed = iter(await asyncio.gather(*probes))
        results = [next(probed) if ok else {} for ok in wanted]
        for w, r in zip(workers, results, strict=True):
            if client.is_local_miner(w["ip"], w["name"]):
                r["local_miner"] = True
            else:
                r.pop("local_miner", None)
            address = None if "endpoint" in r else client.api_address(w["ip"], w["name"])
            if address:
                r["endpoint"] = address
        self._answered = {
            (w["name"], w["ip"]) for w, r in zip(workers, results, strict=True) if r.get("api_ok")
        }
        return results
