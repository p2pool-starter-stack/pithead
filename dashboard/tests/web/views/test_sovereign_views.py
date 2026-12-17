# ruff: noqa: F403, F405
import pytest

from mining_dashboard.config import config
from tests.web._server_support import *

SOVEREIGN = "/static/sovereign/main.mjs"
LEGACY = "/static/dashboard.js"


@pytest.fixture
def ui(monkeypatch):
    def choose(value):
        monkeypatch.setattr(config, "DASHBOARD_UI", value)

    return choose


async def test_default_serves_the_sovereign_ui(client, ui):
    ui("sovereign")
    body = await (await client.get("/")).text()
    assert SOVEREIGN in body
    assert LEGACY not in body


async def test_unset_environment_defaults_to_sovereign(monkeypatch):
    import importlib

    monkeypatch.delenv("DASHBOARD_UI", raising=False)
    try:
        assert importlib.reload(config).DASHBOARD_UI == "sovereign"
    finally:
        importlib.reload(config)


async def test_legacy_setting_serves_the_legacy_ui_at_root(client, ui):
    ui("legacy")
    body = await (await client.get("/")).text()
    assert LEGACY in body
    assert SOVEREIGN not in body


@pytest.mark.parametrize("setting", ["sovereign", "legacy"])
async def test_each_ui_stays_on_its_fixed_path(client, ui, setting):
    ui(setting)
    sovereign = await client.get("/ui/sovereign")
    assert sovereign.status == 200
    assert sovereign.headers["Cache-Control"] == "no-store"
    assert SOVEREIGN in await sovereign.text()
    legacy = await client.get("/ui/legacy")
    assert legacy.status == 200
    assert LEGACY in await legacy.text()


async def test_switching_the_setting_flips_root_both_ways(client, ui):
    ui("legacy")
    assert LEGACY in await (await client.get("/")).text()
    ui("sovereign")
    assert SOVEREIGN in await (await client.get("/")).text()
    ui("legacy")
    assert LEGACY in await (await client.get("/")).text()


async def test_unknown_value_serves_the_default_not_an_error(client, ui):
    ui("classic")
    assert SOVEREIGN in await (await client.get("/")).text()


async def test_preview_route_and_flag_are_retired(client):
    assert (await client.get("/ui-preview")).status == 404
