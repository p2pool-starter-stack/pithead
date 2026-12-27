import base64
import json

import pytest
from aiohttp import web

from mining_dashboard.service import control_service
from mining_dashboard.service.storage_service import StateManager
from mining_dashboard.web import auth
from mining_dashboard.web.server import create_app

CURRENT = "correct horse"
NEW = "a brand new passphrase"
RID = "11111111-1111-4111-8111-111111111111"


def verifier_app(calls):
    async def verify(request):
        calls.append(request.headers.get("Authorization", ""))
        expected = "Basic " + base64.b64encode(f"admin:{CURRENT}".encode()).decode()
        if request.headers.get("Authorization") == expected:
            return web.Response(status=204)
        return web.Response(status=401)

    app = web.Application()
    app.router.add_get("/", verify)
    return app


@pytest.fixture
async def verifier_calls():
    return []


@pytest.fixture
def password_spool(tmp_path, monkeypatch):
    (tmp_path / "config.json").write_text(
        json.dumps({"dashboard": {"auth": {"username": "admin"}}})
    )
    (tmp_path / "requests").mkdir()
    (tmp_path / "results").mkdir()
    monkeypatch.setattr(control_service.config, "DASHBOARD_CONTROL_ENABLED", True)
    monkeypatch.setattr(control_service.config, "HOST_CONFIG_PATH", str(tmp_path / "config.json"))
    monkeypatch.setattr(
        control_service.config, "HOST_REFERENCE_PATH", str(tmp_path / "no-reference.json")
    )
    monkeypatch.setattr(control_service.config, "CONTROL_REQUESTS_DIR", str(tmp_path / "requests"))
    monkeypatch.setattr(control_service.config, "CONTROL_RESULTS_DIR", str(tmp_path / "results"))
    monkeypatch.setattr(control_service.config, "CONTROL_WAIT_S", 0.1)
    return tmp_path


@pytest.fixture
async def stack(aiohttp_client, password_spool, verifier_calls):
    verifier = await aiohttp_client(verifier_app(verifier_calls))
    sm = StateManager(db_path=":memory:")
    app = create_app(sm, {"shares": [], "workers": []})
    app["auth"]["verify_url"] = str(verifier.make_url("/"))
    client = await aiohttp_client(app)
    yield client
    sm.close()


def change(client, current=CURRENT, new=NEW, confirm=NEW, **headers):
    return client.post(
        "/api/auth/change-password",
        json={"current": current, "new": new, "confirm": confirm},
        headers={"X-Pithead-Control": "1", "X-Auth-User": "admin", **headers},
    )


def fake_flow(monkeypatch, results):
    submitted = []

    def submit(action, cfg=None, actor="", intent_id=None, **kw):
        submitted.append(
            {"action": action, "cfg": cfg, "actor": actor, "intent_id": intent_id, **kw}
        )
        return intent_id or RID

    async def wait_result(rid, done=None, timeout_s=None):
        return results.pop(0) if results else None

    monkeypatch.setattr(control_service, "submit", submit)
    monkeypatch.setattr(control_service, "wait_result", wait_result)
    return submitted


class TestValidatePasswordChange:
    def test_accepts_a_good_password(self):
        assert auth.validate_password_change(CURRENT, NEW, NEW) == ""

    def test_short_password_is_refused(self):
        assert auth.validate_password_change(CURRENT, "short", "short")

    def test_overlong_password_is_refused(self):
        assert auth.validate_password_change(CURRENT, "x" * 129, "x" * 129)

    def test_over_byte_limit_is_refused(self):
        assert auth.validate_password_change(CURRENT, "é" * 37, "é" * 37)

    def test_double_quote_is_refused(self):
        assert auth.validate_password_change(CURRENT, 'pass"word1', 'pass"word1')

    def test_control_character_is_refused(self):
        assert auth.validate_password_change(CURRENT, "pass\x01word1", "pass\x01word1")

    def test_same_as_current_is_refused(self):
        assert auth.validate_password_change(CURRENT, CURRENT, CURRENT)

    def test_mismatch_is_refused(self):
        assert auth.validate_password_change(CURRENT, NEW, NEW + "!")


class TestChangePassword:
    async def test_success_stages_preview_then_commits_with_apply(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, [{"status": "previewed"}, {"status": "applied"}])
        resp = await change(stack)
        assert resp.status == 200
        assert (await resp.json()) == {"id": RID, "status": "applied"}
        assert [s["action"] for s in submitted] == ["preview", "commit"]
        preview, commit = submitted
        assert preview["actor"] == "admin"
        assert preview["cfg"]["dashboard"]["auth"]["password"] == NEW
        assert commit["actor"] == "admin"
        assert commit["intent_id"] == RID
        assert commit["confirm"] == "APPLY"
        assert commit["approval"] == {"payout_suffixes": {}}

    async def test_wrong_current_password_is_401_and_stages_nothing(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, [{"status": "previewed"}, {"status": "applied"}])
        resp = await change(stack, current="not the password")
        assert resp.status == 401
        assert (await resp.json())["error"] == "The current password is incorrect."
        assert submitted == []

    async def test_mismatched_new_passwords_are_400(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, [{"status": "previewed"}, {"status": "applied"}])
        resp = await change(stack, confirm=NEW + "!")
        assert resp.status == 400
        assert submitted == []

    async def test_weak_new_password_is_400(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, [{"status": "previewed"}, {"status": "applied"}])
        resp = await change(stack, new="short", confirm="short")
        assert resp.status == 400
        assert submitted == []

    async def test_new_password_equal_to_current_is_400(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, [{"status": "previewed"}, {"status": "applied"}])
        resp = await change(stack, new=CURRENT, confirm=CURRENT)
        assert resp.status == 400
        assert submitted == []

    async def test_new_equal_to_a_wrong_current_is_401_not_400(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, [{"status": "previewed"}, {"status": "applied"}])
        resp = await change(stack, current="wrong-guess", new="wrong-guess", confirm="wrong-guess")
        assert resp.status == 401
        assert submitted == []

    async def test_oversized_field_is_400(self, stack, monkeypatch):
        fake_flow(monkeypatch, [{"status": "previewed"}, {"status": "applied"}])
        assert (await change(stack, current="x" * 257)).status == 400

    async def test_missing_control_header_is_403(self, stack, monkeypatch):
        fake_flow(monkeypatch, [{"status": "previewed"}, {"status": "applied"}])
        resp = await stack.post(
            "/api/auth/change-password",
            json={"current": CURRENT, "new": NEW, "confirm": NEW},
            headers={"X-Auth-User": "admin"},
        )
        assert resp.status == 403

    async def test_preview_rejection_surfaces_without_commit(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, [{"status": "rejected", "error": "host says no"}])
        resp = await change(stack)
        assert resp.status == 200
        assert (await resp.json())["status"] == "rejected"
        assert [s["action"] for s in submitted] == ["preview"]

    async def test_pending_commit_returns_202(self, stack, monkeypatch):
        fake_flow(monkeypatch, [{"status": "previewed"}, None])
        resp = await change(stack)
        assert resp.status == 202
        assert (await resp.json()) == {"id": RID, "status": "pending"}

    async def test_repeated_wrong_current_passwords_are_rate_limited(self, stack, monkeypatch):
        fake_flow(monkeypatch, [{"status": "previewed"}, {"status": "applied"}])
        for _ in range(auth.FAILURE_LIMIT):
            assert (await change(stack, current="nope")).status == 401
        assert (await change(stack, current="nope")).status == 429

    async def test_verifier_down_is_503(self, stack, monkeypatch):
        fake_flow(monkeypatch, [{"status": "previewed"}, {"status": "applied"}])
        stack.app["auth"]["verify_url"] = "http://127.0.0.1:9/"
        assert (await change(stack)).status == 503

    @pytest.mark.parametrize(
        "body",
        [
            "not json",
            "[]",
            json.dumps({"current": CURRENT, "new": NEW, "confirm": 1}),
            "x" * (auth.MAX_LOGIN_BYTES + 1),
        ],
    )
    async def test_malformed_body_is_400(self, stack, monkeypatch, verifier_calls, body):
        submitted = fake_flow(monkeypatch, [])
        resp = await stack.post(
            "/api/auth/change-password",
            data=body,
            headers={"X-Pithead-Control": "1", "X-Auth-User": "admin"},
        )
        assert resp.status == 400
        assert verifier_calls == []
        assert submitted == []

    async def test_missing_actor_is_401(self, stack, monkeypatch, verifier_calls):
        submitted = fake_flow(monkeypatch, [])
        resp = await stack.post(
            "/api/auth/change-password",
            json={"current": CURRENT, "new": NEW, "confirm": NEW},
            headers={"X-Pithead-Control": "1"},
        )
        assert resp.status == 401
        assert verifier_calls == []
        assert submitted == []

    async def test_unreadable_config_is_500(self, stack, monkeypatch, password_spool):
        submitted = fake_flow(monkeypatch, [])
        (password_spool / "config.json").write_text("{")
        assert (await change(stack)).status == 500
        assert submitted == []

    async def test_pending_preview_returns_202_without_commit(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, [None])
        resp = await change(stack)
        assert resp.status == 202
        assert (await resp.json()) == {"id": RID, "status": "pending"}
        assert [s["action"] for s in submitted] == ["preview"]

    @pytest.mark.parametrize("failing", ["preview", "commit"])
    async def test_failed_submit_is_500(self, stack, monkeypatch, failing):
        fake_flow(monkeypatch, [{"status": "previewed"}])
        submit = control_service.submit

        def broken(action, *args, **kw):
            if action == failing:
                raise OSError("spool unwritable")
            return submit(action, *args, **kw)

        monkeypatch.setattr(control_service, "submit", broken)
        assert (await change(stack)).status == 500
