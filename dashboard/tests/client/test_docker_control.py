import asyncio
import logging
import subprocess
import sys
import threading
from unittest.mock import MagicMock, patch

import pytest

import mining_dashboard.client.docker.docker_control as dc_mod
from mining_dashboard.client.docker.docker_control import DockerControl
from mining_dashboard.helper.http import MAX_RESPONSE_BYTES


class _AsyncCM:
    def __init__(self, value):
        self._value = value

    async def __aenter__(self):
        return self._value

    async def __aexit__(self, *exc):
        return False


class _BlockingCM(_AsyncCM):
    def __init__(self, value, entered, release):
        super().__init__(value)
        self.entered = entered
        self.release = release

    async def __aenter__(self):
        self.entered.set()
        await self.release.wait()
        return self._value


class _Stream:
    """An aiohttp ``StreamReader``. ``read(n)`` is a SHORT read — it hands back what is buffered,
    never necessarily ``n`` bytes — and modelling that is the whole point: a bounded read written as
    a single ``read(cap)`` passes a fake that returns everything at once, then truncates any real
    body that arrives split across TCP reads. Same idiom as tests/client/test_summary_size_cap.py."""

    def __init__(self, raw, chunk=1024):
        self._raw, self._pos, self._chunk = raw, 0, chunk
        self.bytes_read = 0

    async def read(self, n=-1):
        end = len(self._raw) if n < 0 else min(len(self._raw), self._pos + min(n, self._chunk))
        chunk, self._pos = self._raw[self._pos : end], end
        self.bytes_read += len(chunk)
        return chunk


class _FakeResp:
    def __init__(self, status, text="", chunk=1024):
        self.status = status
        self._text = text
        self.content = _Stream(text.encode(), chunk)

    async def text(self):
        """Kept, though ``_post`` no longer calls it (#1360): it is what the unbounded read used,
        so the oversized test below goes red if the bounding is removed."""
        return self._text


def _session_returning(resp):
    """A mock aiohttp session whose .post(...) yields `resp` as an async context manager."""
    session = MagicMock()
    session.post.return_value = _AsyncCM(resp)
    return session


def _control(tmp_path, proxy_url="tcp://h:2375"):
    lock = tmp_path / "pithead.lock"
    lock.touch()
    return DockerControl(proxy_url=proxy_url, lock_file=lock)


def _open_lock(path):
    return open(path, "rb")


class TestUrl:
    def test_tcp_scheme_rewritten_to_http(self):
        c = DockerControl(proxy_url="tcp://172.28.0.30:2375")
        assert c.base_url == "http://172.28.0.30:2375"
        assert c.lock_file == "/pithead-lock"


class TestStopStart:
    async def test_stop_success_204(self, tmp_path):
        session = _session_returning(_FakeResp(204))
        c = _control(tmp_path)
        with patch.object(dc_mod.aiohttp, "ClientSession", return_value=_AsyncCM(session)):
            assert await c.stop("xmrig-proxy") is True
        # Hits the stop endpoint with a stop-timeout param.
        url = session.post.call_args.args[0]
        assert url == "http://h:2375/containers/xmrig-proxy/stop"
        assert session.post.call_args.kwargs["params"] == {"t": 10}

    async def test_already_stopped_304_is_success(self, tmp_path):
        session = _session_returning(_FakeResp(304))
        c = _control(tmp_path)
        with patch.object(dc_mod.aiohttp, "ClientSession", return_value=_AsyncCM(session)):
            assert await c.stop("xmrig-proxy") is True

    async def test_start_success(self, tmp_path):
        session = _session_returning(_FakeResp(204))
        c = _control(tmp_path)
        with patch.object(dc_mod.aiohttp, "ClientSession", return_value=_AsyncCM(session)):
            assert await c.start("xmrig-proxy") is True
        assert session.post.call_args.args[0] == "http://h:2375/containers/xmrig-proxy/start"

    async def test_error_status_returns_false(self, caplog, tmp_path):
        session = _session_returning(_FakeResp(403, "forbidden"))
        c = _control(tmp_path)
        with caplog.at_level(logging.ERROR):
            with patch.object(dc_mod.aiohttp, "ClientSession", return_value=_AsyncCM(session)):
                assert await c.stop("xmrig-proxy") is False
        # The bounded read still delivers a real error body — the point of #1360 is a ceiling on
        # it, not the loss of the one thing that says WHY the container refused to stop.
        assert "forbidden" in caplog.text

    async def test_an_oversized_error_body_is_refused(self, caplog, tmp_path):
        """The 200-char slice in the log line only ever trimmed what was PRINTED — the whole body
        was buffered first, so an error response was the one unbounded read here (#1360). Both
        versions return False, so the distinguishing evidence is the log: unbounded, the body
        reaches it; bounded, a size refusal does."""
        session = _session_returning(_FakeResp(403, "z" * (MAX_RESPONSE_BYTES + 1), chunk=65536))
        c = _control(tmp_path)
        with caplog.at_level(logging.ERROR):
            with patch.object(dc_mod.aiohttp, "ClientSession", return_value=_AsyncCM(session)):
                assert await c.stop("xmrig-proxy") is False
        assert "exceeded" in caplog.text
        assert "zzz" not in caplog.text

    async def test_connection_error_returns_false(self, tmp_path):
        c = _control(tmp_path)
        with patch.object(dc_mod.aiohttp, "ClientSession", side_effect=OSError("refused")):
            assert await c.start("xmrig-proxy") is False

    async def test_cli_hold_delays_dashboard_mutation(self, tmp_path):
        """An approved apply already holding the inode keeps the dashboard out of the engine."""
        c = _control(tmp_path)
        session = _session_returning(_FakeResp(204))
        holder = _open_lock(c.lock_file)
        real_flock = dc_mod.fcntl.flock
        real_flock(holder, dc_mod.fcntl.LOCK_EX)
        attempted = threading.Event()

        def observed_flock(lock, operation):
            if operation & dc_mod.fcntl.LOCK_EX:
                attempted.set()
            return real_flock(lock, operation)

        try:
            with (
                patch.object(dc_mod.fcntl, "flock", side_effect=observed_flock),
                patch.object(dc_mod.aiohttp, "ClientSession", return_value=_AsyncCM(session)),
            ):
                task = asyncio.create_task(c.start("p2pool"))
                assert await asyncio.to_thread(attempted.wait, 1)
                assert session.post.call_count == 0
                real_flock(holder, dc_mod.fcntl.LOCK_UN)
                assert await task is True
        finally:
            real_flock(holder, dc_mod.fcntl.LOCK_UN)
            holder.close()

    async def test_lock_wait_is_counted_only_while_a_host_operation_holds_the_lock(self, tmp_path):
        c = _control(tmp_path)
        now = [100.0]
        c._clock = lambda: now[0]
        session = _session_returning(_FakeResp(204))
        both_waiting = asyncio.Event()
        start_wait = c._start_wait

        def _counted_start():
            start_wait()
            if c._waiters == 2:
                both_waiting.set()

        c._start_wait = _counted_start
        with patch.object(dc_mod.aiohttp, "ClientSession", return_value=_AsyncCM(session)):
            assert await c.start("p2pool") is True
            assert c.lock_waited() == 0.0
            holder = _open_lock(c.lock_file)
            dc_mod.fcntl.flock(holder, dc_mod.fcntl.LOCK_EX)
            try:
                tasks = [asyncio.create_task(c.start(name)) for name in ("p2pool", "tor")]
                await asyncio.wait_for(both_waiting.wait(), 5)
                now[0] += 600
                assert c.lock_waited() == 600
            finally:
                dc_mod.fcntl.flock(holder, dc_mod.fcntl.LOCK_UN)
                holder.close()
            assert await asyncio.gather(*tasks) == [True, True]
        now[0] += 300
        assert c.lock_waited() == 600
        assert c._waiters == 0

    async def test_dashboard_hold_delays_cli_mutation(self, tmp_path):
        """A dashboard request holds the inode until the engine has answered, blocking apply."""
        c = _control(tmp_path)
        entered, release = asyncio.Event(), asyncio.Event()
        session = MagicMock()
        session.post.return_value = _BlockingCM(_FakeResp(204), entered, release)
        with patch.object(dc_mod.aiohttp, "ClientSession", return_value=_AsyncCM(session)):
            task = asyncio.create_task(c.stop("p2pool"))
            await asyncio.wait_for(entered.wait(), 1)
            contender = _open_lock(c.lock_file)
            blocked = False
            try:
                dc_mod.fcntl.flock(contender, dc_mod.fcntl.LOCK_EX | dc_mod.fcntl.LOCK_NB)
            except BlockingIOError:
                blocked = True
            assert blocked
            release.set()
            assert await task is True
            dc_mod.fcntl.flock(contender, dc_mod.fcntl.LOCK_EX | dc_mod.fcntl.LOCK_NB)
            dc_mod.fcntl.flock(contender, dc_mod.fcntl.LOCK_UN)
            contender.close()

    async def test_failed_request_releases_lock(self, tmp_path):
        c = _control(tmp_path)
        with patch.object(dc_mod.aiohttp, "ClientSession", side_effect=OSError("refused")):
            assert await c.start("p2pool") is False
        with _open_lock(c.lock_file) as contender:
            dc_mod.fcntl.flock(contender, dc_mod.fcntl.LOCK_EX | dc_mod.fcntl.LOCK_NB)
            dc_mod.fcntl.flock(contender, dc_mod.fcntl.LOCK_UN)

    async def test_cancelled_lock_wait_closes_file(self, tmp_path):
        c = _control(tmp_path)
        lock = MagicMock()
        attempted = asyncio.Event()

        def unavailable(*_args):
            attempted.set()
            raise BlockingIOError

        with (
            patch.object(c, "_open_lock", return_value=lock),
            patch.object(dc_mod.fcntl, "flock", side_effect=unavailable),
        ):
            task = asyncio.create_task(c.start("p2pool"))
            await asyncio.wait_for(attempted.wait(), 1)
            task.cancel()
            try:
                await task
            except asyncio.CancelledError:
                pass
        lock.close.assert_called_once()
        assert c._waiters == 0

    async def test_flock_error_closes_file(self, tmp_path):
        c = _control(tmp_path)
        lock = MagicMock()
        with (
            patch.object(c, "_open_lock", return_value=lock),
            patch.object(dc_mod.fcntl, "flock", side_effect=OSError("broken")),
        ):
            assert await c.start("p2pool") is False
        lock.close.assert_called_once()

    async def test_missing_lock_refuses_engine_mutation(self, tmp_path):
        c = DockerControl(proxy_url="tcp://h:2375", lock_file=tmp_path / "missing")
        session = _session_returning(_FakeResp(204))
        with patch.object(dc_mod.aiohttp, "ClientSession", return_value=_AsyncCM(session)):
            assert await c.start("p2pool") is False
        assert session.post.call_count == 0

    async def test_lock_held_by_another_process_times_out_without_acting(self, tmp_path, caplog):
        c = _control(tmp_path)
        session = _session_returning(_FakeResp(204))
        holder = _hold_lock(c.lock_file)
        try:
            assert holder.stdout.readline().strip() == b"held"
            with (
                patch.object(dc_mod, "LOCK_WAIT_SECONDS", 0.3),
                patch.object(dc_mod.aiohttp, "ClientSession", return_value=_AsyncCM(session)),
                caplog.at_level(logging.WARNING, logger="DockerControl"),
            ):
                assert await asyncio.wait_for(c.stop("p2pool"), 5) is False
                with pytest.raises(dc_mod.LockBusy):
                    await asyncio.wait_for(c.stop("p2pool", defer_if_busy=True), 5)
            assert session.post.call_count == 0
            assert "pithead lock still held" in caplog.text
        finally:
            holder.kill()
            holder.wait()
            holder.stdout.close()

    async def test_busy_start_is_sent_in_the_background_once_the_lock_is_free(self, tmp_path):
        c = _control(tmp_path)
        session = _session_returning(_FakeResp(204))
        holder = _hold_lock(c.lock_file)
        try:
            assert holder.stdout.readline().strip() == b"held"
            with (
                patch.object(dc_mod, "LOCK_WAIT_SECONDS", 0.1),
                patch.object(dc_mod.aiohttp, "ClientSession", return_value=_AsyncCM(session)),
            ):
                observed = MagicMock()
                queued = c.start("tor", queue_if_busy=True, on_identity=observed)
                assert await asyncio.wait_for(queued, 5) is False
                pending = c._pending_starts["tor"]
                assert await asyncio.wait_for(c.start("tor", queue_if_busy=True), 5) is False
                assert await asyncio.wait_for(c.start("tor"), 5) is False
                assert session.post.call_count == 0
                waited = c.lock_waited()
                c._clock = lambda: 600.0
                await asyncio.sleep(0.3)
                assert c._waiters == 0
                assert c.lock_waited() == waited
                holder.kill()
                holder.wait()
                assert await asyncio.wait_for(pending, 5) is True
            observed.assert_not_called()
            assert session.post.call_count == 1
            assert c._pending_starts == {}
        finally:
            holder.kill()
            holder.wait()
            holder.stdout.close()


def _hold_lock(path):
    return subprocess.Popen(  # noqa: S603
        [
            sys.executable,
            "-c",
            "import fcntl,sys,time;f=open(sys.argv[1],'rb');"
            "fcntl.flock(f,fcntl.LOCK_EX);print('held',flush=True);time.sleep(60)",
            str(path),
        ],
        stdout=subprocess.PIPE,
    )
