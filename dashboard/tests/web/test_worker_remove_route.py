# ruff: noqa: F403, F405
from mining_dashboard.web.views import worker_remove_views
from tests.web._server_support import *  # noqa: F403

URL = "/api/control/worker-remove"
BODY = {"worker": "rig1", "confirm": "APPLY"}


def _answer(monkeypatch, result):
    async def wait_result(rid, done=None, timeout_s=None):
        return result if result is None or done(result) else None

    monkeypatch.setattr(control_service, "wait_result", wait_result)


class TestWorkerRemove:
    async def test_requires_control_header(self, worker_client):
        assert (await worker_client.post(URL, json=BODY)).status == 403

    async def test_rejects_missing_worker_confirmation_or_json(self, worker_client):
        for body in ({"confirm": "APPLY"}, {"worker": "", "confirm": "APPLY"}, {"worker": "rig1"}):
            resp = await worker_client.post(URL, json=body, headers=CONTROL_HEADERS)
            assert resp.status == 400, body
        resp = await worker_client.post(URL, data=b"not json", headers=CONTROL_HEADERS)
        assert resp.status == 400

    async def test_spools_name_only_and_returns_the_host_outcome(
        self, worker_client, control_spool, monkeypatch
    ):
        outcome = {"status": "removed-not-revoked", "release": "unsupported", "revoked": False}
        _answer(monkeypatch, outcome)
        resp = await worker_client.post(URL, json=BODY, headers=CONTROL_HEADERS)
        assert resp.status == 200
        body = await resp.json()
        assert {k: body[k] for k in outcome} == outcome
        req = json.loads((control_spool / "requests" / f"{body['id']}.json").read_text())
        assert req["action"] == "worker-remove" and req["worker"] == "rig1"
        assert not {"host", "port", "token"} & set(req)

    async def test_a_slow_removal_is_pending(self, worker_client, control_spool, monkeypatch):
        for result in (None, {"status": "running"}):
            _answer(monkeypatch, result)
            resp = await worker_client.post(URL, json=BODY, headers=CONTROL_HEADERS)
            assert resp.status == 202
            assert (await resp.json())["status"] == "pending"

    async def test_submit_failure_is_a_500_without_detail(self, worker_client, monkeypatch):
        def boom(*a, **k):
            raise OSError("spool dir gone")

        monkeypatch.setattr(worker_remove_views, "submit_worker_remove", boom)
        resp = await worker_client.post(URL, json=BODY, headers=CONTROL_HEADERS)
        assert resp.status == 500
        assert "spool dir gone" not in await resp.text()
