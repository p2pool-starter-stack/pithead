import json

import pytest
from aiohttp.test_utils import TestClient, TestServer

from mining_dashboard.config.defaults import TABLE, effective_defaults
from mining_dashboard.wizard import server as wizard


@pytest.fixture
def spool(tmp_path, monkeypatch):
    monkeypatch.setenv("WIZARD_SPOOL", str(tmp_path))
    monkeypatch.setenv("WIZARD_TOKEN", "pit-X7KM2Q")
    ref = effective_defaults()
    ref["monero"]["wallet_address"] = ref["tari"]["wallet_address"] = ""
    tmp_path.joinpath("config.reference.json").write_text(json.dumps(ref))
    return tmp_path


@pytest.fixture
async def client(spool):
    c = TestClient(TestServer(wizard.make_app()))
    await c.start_server()
    await c.post("/auth", data={"token": "pit-X7KM2Q"}, allow_redirects=False)
    yield c
    await c.close()


def _attempt(spool, profile):
    attempt = {"profile": profile, "monero": {"wallet_address": "4" + "A" * 94}}
    spool.joinpath("last-attempt.json").write_text(json.dumps(attempt))


async def _page(client):
    return (await (await client.get("/api/wizard-state")).json())["config"]


async def _submit(client, spool, cfg):
    resp = await client.post("/submit", data={"config": json.dumps(cfg)})
    assert resp.status == 200, await resp.text()
    return json.loads(spool.joinpath("config.json").read_text())


def _governed(written):
    return {
        path: written[path.split(".")[0]][path.split(".")[1]]
        for path in TABLE["profiles"]["balance"]
        if path.split(".")[1] in written.get(path.split(".")[0], {})
    }


@pytest.mark.parametrize("profile", ["performance", "balance", "privacy"])
async def test_the_untouched_page_writes_no_governed_key(client, spool, profile):
    _attempt(spool, profile)
    assert _governed(await _submit(client, spool, await _page(client))) == {}


@pytest.mark.parametrize(
    ("profile", "key", "value"),
    [
        ("performance", "xvb.tor", True),
        ("performance", "tor.auto_heal", True),
        ("privacy", "p2pool.stratum_tls", False),
        ("privacy", "workers.api_auth", "none"),
    ],
)
async def test_an_explicit_value_equal_to_balance_is_written(client, spool, profile, key, value):
    _attempt(spool, profile)
    cfg = await _page(client)
    block, name = key.split(".")
    cfg[block][name] = value
    assert _governed(await _submit(client, spool, cfg)) == {key: value}


async def test_a_resubmit_after_a_refused_probe_writes_no_governed_key(client, spool, monkeypatch):
    reports = [False, True]

    async def probe(cfg):
        ok = reports.pop(0)
        row = {"ok": ok, "target": "monero", "detail": "unreachable"}
        return {"ok": ok, "configured": 1, "probed": 1, "probes": [row]}

    monkeypatch.setattr(wizard, "probe_remote_nodes", probe)
    cfg = await _page(client)
    cfg["profile"] = "performance"
    cfg["monero"]["wallet_address"] = "4" + "A" * 94
    resp = await client.post("/submit", data={"config": json.dumps(cfg)})
    assert resp.status == 400
    assert _governed(await _submit(client, spool, (await resp.json())["config"])) == {}
