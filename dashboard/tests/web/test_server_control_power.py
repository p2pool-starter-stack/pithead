# ruff: noqa: F403, F405

from tests.web._server_support import *  # noqa: F403


class TestControlPowerRoute:
    async def test_reboot_submits_typed_intent_and_returns_pending(
        self, control_client, control_spool
    ):
        resp = await control_client.post(
            "/api/control/power",
            json={"action": "reboot", "confirm": "REBOOT"},
            headers={**CONTROL_HEADERS, "X-Auth-User": "admin"},
        )
        assert resp.status == 202
        body = await resp.json()
        assert body["status"] == "pending"
        req = json.loads((control_spool / "requests" / f"{body['id']}.json").read_text())
        assert req == {
            "id": body["id"],
            "action": "power-reboot",
            "actor": "admin",
            "confirm": "REBOOT",
        }

    async def test_shutdown_submits_typed_intent(self, control_client, control_spool):
        resp = await control_client.post(
            "/api/control/power",
            json={"action": "shutdown", "confirm": "SHUTDOWN"},
            headers=CONTROL_HEADERS,
        )
        assert resp.status == 202
        body = await resp.json()
        req = json.loads((control_spool / "requests" / f"{body['id']}.json").read_text())
        assert req == {
            "id": body["id"],
            "action": "power-shutdown",
            "actor": "",
            "confirm": "SHUTDOWN",
        }

    @pytest.mark.parametrize(
        "action", ["", "os-reboot", "format-disk", "reboot; rm", 42, None, [], {}]
    )
    async def test_rejects_unknown_action_before_the_spool(
        self, control_client, control_spool, action
    ):
        resp = await control_client.post(
            "/api/control/power", json={"action": action}, headers=CONTROL_HEADERS
        )
        assert resp.status == 400
        assert list((control_spool / "requests").iterdir()) == []

    @pytest.mark.parametrize("confirm", [None, 1, ["REBOOT"]])
    async def test_rejects_a_missing_or_non_text_word(self, control_client, control_spool, confirm):
        resp = await control_client.post(
            "/api/control/power",
            json={"action": "reboot", "confirm": confirm},
            headers=CONTROL_HEADERS,
        )
        assert resp.status == 400
        assert list((control_spool / "requests").iterdir()) == []

    async def test_requires_the_control_header(self, control_client):
        resp = await control_client.post("/api/control/power", json={"action": "reboot"})
        assert resp.status == 403

    async def test_rejects_non_json_body(self, control_client):
        resp = await control_client.post(
            "/api/control/power", data=b"not json", headers=CONTROL_HEADERS
        )
        assert resp.status == 400

    @pytest.mark.parametrize("body", [None, [], "reboot", 42])
    async def test_rejects_non_object_json_body(self, control_client, control_spool, body):
        resp = await control_client.post("/api/control/power", json=body, headers=CONTROL_HEADERS)
        assert resp.status == 400
        assert list((control_spool / "requests").iterdir()) == []

    async def test_spool_failure_is_sanitized(self, control_client, monkeypatch):
        monkeypatch.setattr(control_service.config, "CONTROL_REQUESTS_DIR", "/nonexistent/requests")
        resp = await control_client.post(
            "/api/control/power",
            json={"action": "reboot", "confirm": "REBOOT"},
            headers=CONTROL_HEADERS,
        )
        assert resp.status == 500
        assert "nonexistent" not in json.dumps(await resp.json())
