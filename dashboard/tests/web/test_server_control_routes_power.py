# ruff: noqa: F403, F405
from tests.web._server_support import *  # noqa: F403


class TestPowerRoute:
    @pytest.mark.parametrize(
        ("action", "word"), [("power-reboot", "REBOOT"), ("power-shutdown", "SHUTDOWN")]
    )
    async def test_power_submits_exactly_the_keys_the_host_accepts(
        self, control_client, control_spool, action, word
    ):
        resp = await control_client.post(
            "/api/control/power",
            json={"action": action, "confirm": word, "version": "v9.9.9"},
            headers={**CONTROL_HEADERS, "X-Auth-User": "admin"},
        )
        assert resp.status == 202
        body = await resp.json()
        assert body["status"] == "pending"
        req = json.loads((control_spool / "requests" / f"{body['id']}.json").read_text())
        assert req == {"id": body["id"], "action": action, "actor": "admin", "confirm": word}

    async def test_power_leaves_the_typed_word_for_the_host_to_judge(
        self, control_client, control_spool
    ):
        resp = await control_client.post(
            "/api/control/power",
            json={"action": "power-shutdown", "confirm": "REBOOT"},
            headers=CONTROL_HEADERS,
        )
        assert resp.status == 202
        rid = (await resp.json())["id"]
        req = json.loads((control_spool / "requests" / f"{rid}.json").read_text())
        assert req["confirm"] == "REBOOT"

    @pytest.mark.parametrize(
        "body",
        [
            ["power-reboot"],
            "power-reboot",
            {"confirm": "REBOOT"},
            {"action": "reboot", "confirm": "REBOOT"},
            {"action": ["power-reboot"], "confirm": "REBOOT"},
            {"action": "power-reboot"},
            {"action": "power-reboot", "confirm": True},
        ],
    )
    async def test_power_rejects_a_malformed_body(self, control_client, control_spool, body):
        resp = await control_client.post("/api/control/power", json=body, headers=CONTROL_HEADERS)
        assert resp.status == 400
        assert list((control_spool / "requests").iterdir()) == []

    async def test_power_rejects_non_json_body(self, control_client, control_spool):
        resp = await control_client.post(
            "/api/control/power", data=b"not json", headers=CONTROL_HEADERS
        )
        assert resp.status == 400
        assert list((control_spool / "requests").iterdir()) == []

    async def test_power_requires_the_control_header(self, control_client, control_spool):
        resp = await control_client.post(
            "/api/control/power", json={"action": "power-reboot", "confirm": "REBOOT"}
        )
        assert resp.status == 403
        assert list((control_spool / "requests").iterdir()) == []

    async def test_power_spool_failure_is_sanitized(self, control_client, monkeypatch):
        monkeypatch.setattr(control_service.config, "CONTROL_REQUESTS_DIR", "/nonexistent/requests")
        resp = await control_client.post(
            "/api/control/power",
            json={"action": "power-reboot", "confirm": "REBOOT"},
            headers=CONTROL_HEADERS,
        )
        assert resp.status == 500
        assert "nonexistent" not in json.dumps(await resp.json())
