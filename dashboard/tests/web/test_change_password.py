import base64
import json
from pathlib import Path

import pytest
from aiohttp import web

from mining_dashboard.service import control_service
from mining_dashboard.service.storage_service import StateManager
from mining_dashboard.web import auth
from mining_dashboard.web.server import create_app

CURRENT = "correct horse"
NEW = "a brand new passphrase"
RID = "11111111-1111-4111-8111-111111111111"
REFERENCE = Path(__file__).parents[3] / "config.reference.json"
HOST_CONFIG = {
    "monero": {"mode": "local", "wallet_address": "4planted"},
    "tari": {"mode": "off"},
    "dashboard": {"auth": {"username": "admin", "password": {"__secret__": True}}},
}
PASSWORD_PREVIEW = {
    "status": "previewed",
    "changes": [{"flag": "DEST", "key": "DASHBOARD_AUTH_HASH_B64"}],
    "preview_values": [],
}
APPLIED_BY_HOST = [PASSWORD_PREVIEW]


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
    (tmp_path / "config.json").write_text(json.dumps(HOST_CONFIG))
    (tmp_path / "requests").mkdir()
    (tmp_path / "results").mkdir()
    monkeypatch.setattr(control_service.config, "DASHBOARD_CONTROL_ENABLED", True)
    monkeypatch.setattr(control_service.config, "HOST_CONFIG_PATH", str(tmp_path / "config.json"))
    monkeypatch.setattr(control_service.config, "HOST_REFERENCE_PATH", str(REFERENCE))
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


def change(client, current=CURRENT, new=NEW, confirm=NEW, rid=None, **headers):
    return client.post(
        "/api/auth/change-password",
        json={"current": current, "new": new, "confirm": confirm, **({"id": rid} if rid else {})},
        headers={"X-Pithead-Control": "1", "X-Auth-User": "admin", **headers},
    )


def fake_flow(monkeypatch, results):
    submitted = []

    def submit(action, cfg=None, actor="", intent_id=None, **kw):
        submitted.append(
            {"action": action, "cfg": cfg, "actor": actor, "intent_id": intent_id, **kw}
        )
        return intent_id or RID

    async def wait_result(rid):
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
        submitted = fake_flow(monkeypatch, APPLIED_BY_HOST[:])
        resp = await change(stack)
        assert resp.status == 202
        assert (await resp.json()) == {"id": RID, "status": "committing"}
        assert [s["action"] for s in submitted] == ["preview", "commit"]
        preview, commit = submitted
        assert preview["actor"] == "admin"
        assert commit["actor"] == "admin"
        assert commit["intent_id"] == RID
        assert commit["confirm"] == "APPLY"
        assert commit["approval"] == {"payout_suffixes": {}}

    async def test_proposal_is_the_explicit_config_plus_the_password(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, APPLIED_BY_HOST[:])
        await change(stack)
        expected = json.loads(json.dumps(HOST_CONFIG))
        expected["dashboard"]["auth"]["password"] = NEW
        assert submitted[0]["cfg"] == expected

    @pytest.mark.parametrize(
        "extra",
        [
            {"changes": [*PASSWORD_PREVIEW["changes"], {"key": "DASHBOARD_SECURE"}]},
            {"changes": [{"key": "P2POOL_FLAGS"}]},
            {"changes": []},
            {"preview_values": [{"key": "p2pool.pool", "old": "mini", "new": "main"}]},
        ],
    )
    async def test_preview_with_any_other_change_is_not_committed(self, stack, monkeypatch, extra):
        submitted = fake_flow(monkeypatch, [{**PASSWORD_PREVIEW, **extra}])
        resp = await change(stack)
        assert resp.status == 409
        assert "Other configuration changes" in (await resp.json())["error"]
        assert [s["action"] for s in submitted] == ["preview"]

    async def test_config_changed_during_preview_is_not_committed(
        self, stack, monkeypatch, password_spool
    ):
        submitted = fake_flow(monkeypatch, [])

        async def refreshed_by_the_host(rid):
            moved = {**HOST_CONFIG, "healthchecks": {"ping_url": {"__secret__": True}}}
            (password_spool / "config.json").write_text(json.dumps(moved))
            return PASSWORD_PREVIEW

        monkeypatch.setattr(control_service, "wait_result", refreshed_by_the_host)
        resp = await change(stack)
        assert resp.status == 409
        assert [s["action"] for s in submitted] == ["preview"]

    async def test_slow_preview_is_committed_under_its_own_id(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, [None, None, PASSWORD_PREVIEW])
        first = await change(stack)
        assert first.status == 202
        assert (await first.json()) == {"id": RID, "status": "pending"}
        still = await change(stack, rid=RID)
        assert (await still.json()) == {"id": RID, "status": "pending"}
        done = await change(stack, rid=RID)
        assert (await done.json()) == {"id": RID, "status": "committing"}
        assert [s["action"] for s in submitted] == ["preview", "commit"]
        assert submitted[1]["intent_id"] == RID

    async def test_only_a_staged_id_with_the_same_password_resumes(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, [None])
        await change(stack)
        other = "22222222-2222-4222-8222-222222222222"
        assert (await change(stack, rid=other)).status == 409
        assert (await change(stack, rid=["list"])).status == 409
        different = NEW + " two"
        assert (await change(stack, new=different, confirm=different, rid=RID)).status == 409
        assert [s["action"] for s in submitted] == ["preview"]

    async def test_resume_needs_the_current_password(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, [None, PASSWORD_PREVIEW])
        await change(stack)
        assert (await change(stack, current="nope", rid=RID)).status == 401
        assert [s["action"] for s in submitted] == ["preview"]

    async def test_a_change_already_taken_by_another_request_is_409(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, [])

        async def taken(rid):
            stack.app["auth"]["staged"].pop(rid)
            return PASSWORD_PREVIEW

        monkeypatch.setattr(control_service, "wait_result", taken)
        assert (await change(stack)).status == 409
        assert [s["action"] for s in submitted] == ["preview"]

    async def test_staged_changes_are_bounded(self, stack, monkeypatch):
        fake_flow(monkeypatch, [])
        ids = iter(f"{n:08d}-1111-4111-8111-111111111111" for n in range(20))
        monkeypatch.setattr(control_service, "submit", lambda *a, **kw: next(ids))
        for _ in range(12):
            await change(stack)
        assert len(stack.app["auth"]["staged"]) == 8

    async def test_wrong_current_password_is_401_and_stages_nothing(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, APPLIED_BY_HOST[:])
        resp = await change(stack, current="not the password")
        assert resp.status == 401
        assert (await resp.json())["error"] == "The current password is incorrect."
        assert submitted == []

    async def test_mismatched_new_passwords_are_400(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, APPLIED_BY_HOST[:])
        resp = await change(stack, confirm=NEW + "!")
        assert resp.status == 400
        assert submitted == []

    async def test_weak_new_password_is_400(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, APPLIED_BY_HOST[:])
        resp = await change(stack, new="short", confirm="short")
        assert resp.status == 400
        assert submitted == []

    async def test_new_password_equal_to_current_is_400(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, APPLIED_BY_HOST[:])
        resp = await change(stack, new=CURRENT, confirm=CURRENT)
        assert resp.status == 400
        assert submitted == []

    async def test_new_equal_to_a_wrong_current_is_401_not_400(self, stack, monkeypatch):
        submitted = fake_flow(monkeypatch, APPLIED_BY_HOST[:])
        resp = await change(stack, current="wrong-guess", new="wrong-guess", confirm="wrong-guess")
        assert resp.status == 401
        assert submitted == []

    async def test_oversized_field_is_400(self, stack, monkeypatch):
        fake_flow(monkeypatch, APPLIED_BY_HOST[:])
        assert (await change(stack, current="x" * 257)).status == 400

    async def test_missing_control_header_is_403(self, stack, monkeypatch):
        fake_flow(monkeypatch, APPLIED_BY_HOST[:])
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

    async def test_repeated_wrong_current_passwords_are_rate_limited(self, stack, monkeypatch):
        fake_flow(monkeypatch, APPLIED_BY_HOST[:])
        for _ in range(auth.FAILURE_LIMIT):
            assert (await change(stack, current="nope")).status == 401
        assert (await change(stack, current="nope")).status == 429

    async def test_verifier_down_is_503(self, stack, monkeypatch):
        fake_flow(monkeypatch, APPLIED_BY_HOST[:])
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
        fake_flow(monkeypatch, APPLIED_BY_HOST[:])
        submit = control_service.submit

        def broken(action, *args, **kw):
            if action == failing:
                raise OSError("spool unwritable")
            return submit(action, *args, **kw)

        monkeypatch.setattr(control_service, "submit", broken)
        assert (await change(stack)).status == 500
