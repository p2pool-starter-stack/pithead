import pytest

from mining_dashboard.config import config
from mining_dashboard.web.server import create_app
from mining_dashboard.wizard import server as wizard
from tests.web._server_support import StateManager

UI_PATHS = ("/", "/login", "/static/dashboard.css", "/ui-preview")
DATA_PATHS = ("/api/state", "/metrics", "/api/miner-connection", "/api/xvb-standby", "/api/access")
CONTROL_PATHS = ("/api/config", "/api/audit")


async def served(aiohttp_client, monkeypatch, mode, control=False):
    monkeypatch.setenv("DASHBOARD_UI_PREVIEW", "1")
    monkeypatch.setattr(config, "DASHBOARD_MODE", mode)
    monkeypatch.setattr(config, "DASHBOARD_CONTROL_ENABLED", control)
    sm = StateManager(db_path=":memory:")
    cli = await aiohttp_client(create_app(sm, {}))
    return cli, sm


class TestUiRoutesPerMode:
    async def test_api_mode_removes_the_ui_from_the_app(self, aiohttp_client, monkeypatch):
        cli, sm = await served(aiohttp_client, monkeypatch, "api")
        for path in UI_PATHS:
            assert (await cli.get(path)).status == 404, path
        sm.close()

    @pytest.mark.parametrize("mode", ["dashboard", "both"])
    async def test_other_modes_serve_the_ui(self, aiohttp_client, monkeypatch, mode):
        cli, sm = await served(aiohttp_client, monkeypatch, mode)
        for path in UI_PATHS:
            assert (await cli.get(path)).status == 200, path
        sm.close()

    @pytest.mark.parametrize("mode", ["dashboard", "api", "both"])
    async def test_data_routes_are_served_in_every_mode(self, aiohttp_client, monkeypatch, mode):
        cli, sm = await served(aiohttp_client, monkeypatch, mode)
        for path in DATA_PATHS:
            assert (await cli.get(path)).status == 200, path
        assert (await cli.head("/api/state")).status == 200
        sm.close()

    @pytest.mark.parametrize("mode", ["dashboard", "api", "both"])
    @pytest.mark.parametrize("control", [False, True])
    async def test_control_routes_follow_only_the_control_flag(
        self, aiohttp_client, monkeypatch, mode, control
    ):
        cli, sm = await served(aiohttp_client, monkeypatch, mode, control)
        for path in CONTROL_PATHS:
            expected_missing = not control
            assert ((await cli.get(path)).status == 404) is expected_missing, path
        sm.close()

    @pytest.mark.parametrize("mode", ["dashboard", "api", "both"])
    async def test_the_wizard_is_a_separate_app_that_ignores_the_mode(
        self, aiohttp_client, monkeypatch, tmp_path, mode
    ):
        monkeypatch.setenv("DASHBOARD_MODE", mode)
        monkeypatch.setenv("WIZARD_SPOOL", str(tmp_path))
        monkeypatch.setenv("WIZARD_TOKEN", "pit-X7KM2Q")
        cli = await aiohttp_client(wizard.make_app())
        assert (await cli.get("/setup", allow_redirects=False)).status == 200
        assert (await cli.get("/static/dashboard.css")).status == 200

    @pytest.mark.parametrize("mode, status", [("dashboard", 303), ("api", 401), ("both", 303)])
    async def test_a_locked_page_request_only_redirects_where_a_sign_in_page_exists(
        self, aiohttp_client, monkeypatch, mode, status
    ):
        cli, sm = await served(aiohttp_client, monkeypatch, mode)
        resp = await cli.get(
            "/api/auth/check",
            headers={"Accept": "text/html", "X-Forwarded-Uri": "/metrics"},
            allow_redirects=False,
        )
        assert resp.status == status
        sm.close()
