import asyncio
import threading
import time
from functools import partial
from unittest import mock

from aiohttp import web

from mining_dashboard import main as dashboard_main
from mining_dashboard.main import build_app
from mining_dashboard.service import data_loop_watch as dlw
from mining_dashboard.service.data_service import DataService
from mining_dashboard.service.notify import healthchecks as hc_mod
from tests.conftest import PROXY_SECRET
from tests.test_healthcheck_script import _run as run_healthcheck


def test_build_app_returns_wired_application():
    """build_app() must construct the full app graph with no network/DB side effects
    at import time (the DB is redirected to a temp file by the conftest fixture)."""
    app = build_app()
    try:
        assert isinstance(app, web.Application)
        assert app["state_manager"] is not None
        # The index route is registered.
        assert any(getattr(r, "handler", None) for r in app.router.routes())
        # Startup/cleanup hooks are wired for the background tasks.
        assert app.on_startup and app.on_cleanup
    finally:
        app["state_manager"].close()


def test_main_drains_connections_inside_the_engine_grace_period():
    """The default 60s aiohttp drain outlasts the engine's stop timeout, so a recreate SIGKILLs the
    dashboard and the stop API can answer 500 (#3300)."""
    with (
        mock.patch.object(dashboard_main, "build_app") as build,
        mock.patch.object(dashboard_main.web, "run_app") as run_app,
    ):
        dashboard_main.main()
    assert run_app.call_args.args == (build.return_value,)
    assert run_app.call_args.kwargs["shutdown_timeout"] == dashboard_main.SHUTDOWN_TIMEOUT
    assert dashboard_main.SHUTDOWN_TIMEOUT <= 5


async def test_ping_task_keeps_pinging_while_the_data_loop_is_dead():
    pings = []
    with (
        mock.patch.object(hc_mod, "HEALTHCHECKS_PING_URL", "https://hc-ping.com/abc"),
        mock.patch.object(hc_mod, "_PING_INTERVAL_SEC", 1),
        mock.patch.object(
            hc_mod.HealthchecksClient, "ping", autospec=True, side_effect=lambda c: pings.append(1)
        ),
        mock.patch.object(DataService, "run", side_effect=RuntimeError("loop dead")),
    ):
        app = build_app()
        for hook in app.on_startup:
            await hook(app)
        await asyncio.sleep(1.5)
        for hook in app.on_cleanup:
            await hook(app)
    assert app["data_task"].done()
    assert len(pings) >= 2


PAGE = {"X-Requested-With": "fetch"}


async def _while_storage_is_locked(state_manager, call):
    held, done = threading.Event(), threading.Event()

    def _hold():
        with state_manager._db_lock:
            held.set()
            done.wait(10)

    writer = threading.Thread(target=_hold)
    writer.start()
    assert held.wait(5)
    started = time.monotonic()
    try:
        return await call(), time.monotonic() - started
    finally:
        done.set()
        writer.join()


async def _get(cli, query="", headers=PAGE):
    resp = await cli.get("/api/state" + query, headers=headers)
    return resp.status, await resp.json()


def _texts(body):
    return [b["text"] for b in body["badges"]]


async def test_state_reports_a_dead_data_loop_even_while_storage_is_locked(aiohttp_client):
    now = [0.0]
    with mock.patch.object(DataService, "run", side_effect=RuntimeError("loop dead")):
        app = build_app()
        app["poll_clock"]._clock = lambda: now[0]
        app["poll_clock"].completed()
        cli = await aiohttp_client(app)
        sm = app["state_manager"]
        healthy = await _get(cli)
        now[0] = dlw.STALE_AFTER_SEC + 1
        stalled = await _get(cli)
        locked, elapsed = await _while_storage_is_locked(sm, lambda: _get(cli))
        other_range, _ = await _while_storage_is_locked(sm, lambda: _get(cli, "?range=24h"))
        cli_read, _ = await _while_storage_is_locked(sm, lambda: _get(cli, headers={}))
    assert app["data_task"].done()
    assert healthy[0] == 200 and "⚠ Data loop stalled" not in _texts(healthy[1])
    assert stalled[0] == 200 and _texts(stalled[1])[0] == "⚠ Data loop stalled"
    assert locked[0] == 200 and elapsed < 4
    assert _texts(locked[1]) == [
        "⚠ Data loop stalled",
        "⚠ Dashboard storage busy",
        *_texts(stalled[1])[1:],
    ]
    assert locked[1]["page_title"] == stalled[1]["page_title"]
    assert other_range[0] == 503 and _texts(other_range[1]) == ["⚠ Data loop stalled"]
    assert cli_read[0] == 503 and _texts(cli_read[1]) == ["⚠ Data loop stalled"]


async def test_container_healthcheck_fails_while_storage_is_locked(aiohttp_client):
    with mock.patch.object(DataService, "run", side_effect=RuntimeError("loop dead")):
        app = build_app()
        cli = await aiohttp_client(app)
        probe = partial(run_healthcheck, cli.server.port, DASHBOARD_PROXY_SECRET=PROXY_SECRET)
        assert (await cli.get("/api/state", headers=PAGE)).status == 200
        healthy = await asyncio.to_thread(probe)
        locked, _ = await _while_storage_is_locked(
            app["state_manager"], lambda: asyncio.to_thread(probe)
        )
        released = await asyncio.to_thread(probe)
    assert healthy == 0
    assert locked != 0
    assert released == 0
