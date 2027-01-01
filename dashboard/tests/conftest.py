import asyncio
import os
import sqlite3
from types import SimpleNamespace

import pytest

if not os.environ.get("TOR_SOCKS_PROXY", "").strip():
    os.environ["TOR_SOCKS_PROXY"] = "socks5h://127.0.0.1:9050"

from mining_dashboard.config import config
from mining_dashboard.web import auth


@pytest.fixture(autouse=True)
def _isolate_db(tmp_path, monkeypatch):
    """Safety net: any StateManager() built without an explicit path uses a throwaway temp
    file instead of the production /data location."""
    db_file = str(tmp_path / "test.db")
    monkeypatch.setattr(
        "mining_dashboard.service.storage_service.DB_FILE_PATH", db_file, raising=False
    )


@pytest.fixture(autouse=True)
def _prune_sampler_off(monkeypatch):
    """Pin the stores' probabilistic retention sampler OFF by default (#1814).

    Every ``DELETE FROM`` in the storage mixins is gated on ``random.random() < 0.05`` — the only
    thing ``random.random`` is used for in this package. Fixtures all over the suite stamp FIXED
    calendar timestamps, which age out of their table's retention window as the real clock moves
    past them, so a sampler that happened to fire would delete rows a test had just written and
    fail it at random. Pinning it high makes the whole suite deterministic; a test that is about
    retention re-patches this to 0.0 and asserts the delete."""
    monkeypatch.setattr("random.random", lambda: 1.0)


@pytest.fixture
def state_manager():
    """A real StateManager backed by an in-memory SQLite database."""
    from mining_dashboard.service.storage_service import StateManager

    sm = StateManager(db_path=":memory:")
    yield sm
    sm.close()


@pytest.fixture(autouse=True)
def _fast_control_result_poll(monkeypatch):
    async def yield_poll(_delay):
        event = asyncio.Event()
        asyncio.get_running_loop().call_soon(event.set)
        await event.wait()

    monkeypatch.setattr(
        "mining_dashboard.service.control_service.asyncio", SimpleNamespace(sleep=yield_poll)
    )


@pytest.fixture
def full_disk(monkeypatch):
    def make(store, statements=("INSERT", "UPDATE", "DELETE", "CREATE"), message=None):
        if isinstance(statements, str):
            statements = (statements,)
        inner = store._conn

        class FullDiskConnection:
            def execute(self, sql, *args, **kwargs):
                if sql.lstrip().upper().startswith(tuple(statements)):
                    if message:
                        raise sqlite3.DatabaseError(message)
                    raise sqlite3.OperationalError("database or disk is full")
                return inner.execute(sql, *args, **kwargs)

            def cursor(self):
                return inner.cursor()

            def close(self):
                return inner.close()

            def __enter__(self):
                inner.__enter__()
                return self

            def __exit__(self, *exc):
                return inner.__exit__(*exc)

        monkeypatch.setattr(store, "_conn", FullDiskConnection())

    return make


PROXY_SECRET = "test-proxy-secret"


@pytest.fixture
def aiohttp_client(aiohttp_client, monkeypatch):
    monkeypatch.setattr(config, "DASHBOARD_PROXY_SECRET", PROXY_SECRET)
    front = {"Host": "127.0.0.1:8000", auth.FRONT_HEADER: PROXY_SECRET}

    async def client(app, *, front_headers=True, **kwargs):
        if front_headers:
            kwargs["headers"] = {**front, **kwargs.get("headers", {})}
        return await aiohttp_client(app, **kwargs)

    return client
