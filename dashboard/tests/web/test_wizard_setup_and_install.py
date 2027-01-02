# ruff: noqa: F403, F405
from pathlib import Path

import pytest

from mining_dashboard.config.defaults import default_of
from tests.web._wizard_support import *  # noqa: F403


async def test_shell_serves_without_auth_and_identifies_itself(client):
    # The tier-4 harness (and any curl) recognizes the page without executing the module.
    body = await (await client.get("/")).text()
    assert "Pithead setup" in body
    assert "/static/wizard/wizard.mjs" in body
    assert "/static/dashboard.css" in body  # same skin as the dashboard


async def test_bookmarked_steps_serve_the_same_shell(client):
    for path in ("/setup", "/install"):
        body = await (await client.get(path)).text()
        assert "/static/wizard/wizard.mjs" in body


async def test_static_assets_serve_with_module_mime(client):
    r = await client.get("/static/config/configsync.mjs")
    assert r.status == 200
    assert "javascript" in r.headers["Content-Type"]


def test_main_requires_token(monkeypatch):
    monkeypatch.delenv("WIZARD_TOKEN", raising=False)
    with pytest.raises(SystemExit) as e:
        wizard.main()
    assert e.value.code == 2


async def test_state_requires_auth(client):
    assert (await client.get("/api/wizard-state")).status == 401


async def test_state_carries_the_effective_config_and_mode(client, seeded):
    await _auth(client)
    s = await (await client.get("/api/wizard-state")).json()
    assert s["mode"] == "setup"
    assert s["config"]["monero"]["prune"] is True  # defaults filled in
    assert s["reference"]["p2pool"]["pool"] == "mini"
    assert s["error"] is None


async def test_state_switches_to_installer_mode_and_parses_disks(client, installer):
    await _auth(client)
    s = await (await client.get("/api/wizard-state")).json()
    assert s["mode"] == "installer"
    assert s["disks"][0] == {
        "name": "nvme0n1",
        "size": "931.5G",
        "model": "Samsung SSD 990",
        "serial": "S6P1NF0T",
        "state": "empty",
    }
    assert s["disks"][1]["state"] == "pithead-with-data"


async def test_disk_fields_with_markup_stay_data(client, spool):
    # The client renders objects via preact interpolation (auto-escaped); the server's job is
    # to keep hostile strings intact as DATA, not to sanitize them into something else.
    spool.joinpath("disks.tsv").write_text("sda\t1T\tACME <Turbo> & Co\tSN&1\tempty\n")
    await _auth(client)
    s = await (await client.get("/api/wizard-state")).json()
    assert s["disks"][0]["model"] == "ACME <Turbo> & Co"


async def test_a_rejected_attempt_comes_back_in_the_state(client, seeded):
    # No retyping a 95-character address to fix one field: the last attempt merges over the
    # defaults, and the host's rejection reason rides beside it.
    await _auth(client)
    cfg = {"monero": {"wallet_address": "4TYPO"}, "tari": {"wallet_address": "t"}}
    await client.post("/submit", data={"config": json.dumps(cfg)})
    seeded.joinpath("error.txt").write_text("bad wallet")
    s = await (await client.get("/api/wizard-state")).json()
    assert s["config"]["monero"]["wallet_address"] == "4TYPO"
    assert s["error"] == "bad wallet"


async def test_submitted_json_is_what_gets_written(client, seeded):
    await _auth(client)
    cfg = {"monero": {"wallet_address": "4XYZ"}, "tari": {"wallet_address": "t"}}
    r = await client.post("/submit", data={"config": json.dumps(cfg)})
    assert r.status == 200
    written = json.loads((seeded / "config.json").read_text())
    assert written["monero"]["wallet_address"] == "4XYZ"
    cfg["tari"]["mode"] = "off"
    assert json.loads((seeded / "last-attempt.json").read_text()) == cfg
    assert not [p for p in seeded.iterdir() if p.name.startswith(".")]


async def test_keys_at_their_default_are_not_written(client, seeded):
    # A config that pins every default would freeze them; the appliance receives improved
    # defaults through OS updates. Effective configuration is identical either way.
    await _auth(client)
    cfg = {
        "monero": {"wallet_address": "4XYZ", "prune": True, "mode": "local"},
        "tari": {"wallet_address": "t"},
        "p2pool": {"pool": "mini"},
        "tor": {"auto_heal": False},
    }
    await client.post("/submit", data={"config": json.dumps(cfg)})
    written = json.loads((seeded / "config.json").read_text())
    assert "prune" not in written["monero"]
    assert "mode" not in written["monero"]
    assert "p2pool" not in written
    assert written["monero"]["wallet_address"] == "4XYZ"


async def test_a_changed_default_is_written(client, seeded):
    await _auth(client)
    cfg = {"monero": {"wallet_address": "4XYZ", "prune": False}, "tari": {"wallet_address": "t"}}
    await client.post("/submit", data={"config": json.dumps(cfg)})
    assert json.loads((seeded / "config.json").read_text())["monero"]["prune"] is False


async def test_malformed_json_is_refused_without_spooling(client, seeded):
    await _auth(client)
    r = await client.post("/submit", data={"config": "{not json"})
    assert r.status == 400
    assert "Not valid JSON" in (await r.json())["error"]
    assert not (seeded / "config.json").exists()


async def test_a_bare_json_array_is_refused(client, seeded):
    await _auth(client)
    assert (await client.post("/submit", data={"config": "[1,2,3]"})).status == 400
    assert not (seeded / "config.json").exists()


async def test_submit_unauthed_redirects_and_writes_nothing(client, seeded):
    r = await client.post("/submit", data={"config": "{}"}, allow_redirects=False)
    assert r.status == 302
    assert not (seeded / "config.json").exists()


async def test_submit_clears_a_previous_error(client, seeded):
    seeded.joinpath("error.txt").write_text("old error")
    await _auth(client)
    cfg = {"monero": {"wallet_address": "4XYZ"}, "tari": {"wallet_address": "t"}}
    await client.post("/submit", data={"config": json.dumps(cfg)})
    assert not (seeded / "error.txt").exists()


async def test_form_fields_still_work_without_the_pane(client, seeded):
    await _auth(client)
    r = await client.post(
        "/submit",
        data={"monero_wallet": "4" + "A" * 94, "tari_wallet": "t", "pool": "mini", "config": ""},
    )
    assert r.status == 200
    cfg = json.loads((seeded / "config.json").read_text())
    assert cfg["monero"]["wallet_address"].startswith("4")


def test_an_unanswered_tari_question_is_written_off_explicitly():
    cfg = wizard.build_config({"monero_wallet": "4" + "A" * 94, "tari_wallet": ""})
    assert cfg["tari"] == {"mode": "off"}
    assert cfg["profile"] == "balance"


def test_remote_monero_carries_ports_and_defaults_them():
    cfg = wizard.build_config(
        {
            "monero_wallet": "4" + "A" * 94,
            "tari_wallet": "t",
            "monero_mode": "remote",
            "monero_remote_host": "10.0.0.5",
            "monero_remote_rpc": "1234",
        }
    )
    assert cfg["monero"]["remote"] == {"host": "10.0.0.5", "rpc_port": 1234, "zmq_port": 18083}


def test_non_numeric_ports_fall_back_rather_than_crash():
    cfg = wizard.build_config(
        {
            "monero_wallet": "4" + "A" * 94,
            "tari_wallet": "t",
            "monero_mode": "remote",
            "monero_remote_host": "h",
            "monero_remote_rpc": "not-a-port",
        }
    )
    assert cfg["monero"]["remote"]["rpc_port"] == 18081


def test_prune_is_ignored_for_a_remote_node():
    # The chain lives on someone else's machine; claiming a shape for it is a lie.
    cfg = wizard.build_config(
        {
            "monero_wallet": "4" + "A" * 94,
            "tari_wallet": "t",
            "monero_mode": "remote",
            "monero_remote_host": "h",
            "prune": "false",
        }
    )
    assert "prune" not in cfg["monero"]


def test_alerts_are_omitted_unless_filled_in():
    base = {"monero_wallet": "4" + "A" * 94, "tari_wallet": "t"}
    cfg = wizard.build_config(base)
    assert "healthchecks" not in cfg and "telegram" not in cfg
    # Telegram needs both halves or neither — a half pair cannot deliver anything.
    assert "telegram" not in wizard.build_config({**base, "telegram_token": "123:ABC"})
    both = wizard.build_config({**base, "telegram_token": "123:ABC", "telegram_chat": "999"})
    assert both["telegram"] == {"bot_token": "123:ABC", "chat_id": "999"}


def test_timezone_auto_is_the_default_and_never_pinned():
    base = {"monero_wallet": "4" + "A" * 94, "tari_wallet": "t"}
    assert "timezone" not in wizard.build_config({**base, "timezone": "auto"})["dashboard"]
    berlin = wizard.build_config({**base, "timezone": "Europe/Berlin"})
    assert berlin["dashboard"]["timezone"] == "Europe/Berlin"


async def test_target_must_be_one_the_host_offered(client, installer):
    await _auth(client)
    r = await _submit_install(client, disk="sdz")
    assert r.status == 400
    assert not (installer / "install-request").exists()
    # A rejected disk must not half-accept the config either — one page, one atomic answer.
    assert not (installer / "config.json.candidate").exists()


async def test_confirmation_must_match_the_chosen_disk(client, installer):
    await _auth(client)
    r = await _submit_install(client, confirm="nvme0n")
    assert r.status == 400
    assert not (installer / "install-request").exists()


async def test_unauthed_install_writes_nothing(client, installer):
    r = await client.post(
        "/submit",
        data={"config": _CFG, "disk": "nvme0n1", "confirm": "nvme0n1"},
        allow_redirects=False,
    )
    assert r.status == 302
    assert not (installer / "install-request").exists()


async def test_valid_request_is_written_and_carries_the_wipe_mode(client, installer):
    await _auth(client)
    r = await _submit_install(client, disk="sda", wipe="data")
    assert r.status == 200
    assert (installer / "install-request").read_text() == "sda\tdata"


async def test_wipe_mode_defaults_to_keep_and_rejects_inventions(client, installer):
    await _auth(client)
    assert (await _submit_install(client, disk="sda")).status == 200
    assert (installer / "install-request").read_text() == "sda\tkeep"
    for name in (
        "config.json",
        "install-attempt.json",
        "install-request",
        "submission-staging",
        "submission-active",
    ):
        (installer / name).unlink(missing_ok=True)
    r = await _submit_install(client, disk="sda", wipe="everything")
    assert r.status == 400


async def test_keep_everything_submits_no_config_and_gets_no_handoff_machinery(client, installer):
    # The preserved config wins, so a keep reinstall writes only the install request.
    await _auth(client)
    r = await client.post("/submit", data={"disk": "sda", "confirm": "sda", "wipe": "keep"})
    assert r.status == 200
    assert (installer / "install-request").read_text() == "sda\tkeep"
    assert not (installer / "config.json").exists()
    assert not (installer / "last-attempt.json").exists()


async def test_installer_state_serves_a_published_prefill(client, seeded, installer):
    # A reinstall's pre-fill: the HOST mounts the target's previous /data read-only, strips
    # the secrets and publishes the remainder as last-attempt.json — the state API is the only
    # channel to the page, and it must merge that pre-fill over the defaults exactly as the
    # pre-seed path's does.
    installer.joinpath("last-attempt.json").write_text(
        json.dumps({"monero": {"wallet_address": "4PREV"}, "tari": {"mode": "remote"}})
    )
    await _auth(client)
    s = await (await client.get("/api/wizard-state")).json()
    assert s["stage"] == "installer"
    assert s["config"]["monero"]["wallet_address"] == "4PREV"
    assert s["config"]["tari"]["mode"] == "remote"
    assert s["config"]["monero"]["prune"] is True  # the defaults still fill the gaps


async def test_a_broken_prefill_degrades_to_defaults_not_an_error(client, seeded, installer):
    # The pre-fill is pure convenience: an unparseable file means the form opens on the
    # documented defaults, with no error shown and nothing blocked.
    installer.joinpath("last-attempt.json").write_text("{not json")
    await _auth(client)
    r = await client.get("/api/wizard-state")
    assert r.status == 200
    s = await r.json()
    assert s["config"]["monero"]["wallet_address"] == ""
    assert s["error"] is None


async def test_keep_submit_leaves_a_published_prefill_alone(client, installer):
    # keep collapses the form and no config crosses. The pre-fill exists for the fresh/data
    # paths where the operator re-answers; an untouched keep must neither consume it nor
    # write anything beside the install request.
    installer.joinpath("last-attempt.json").write_text('{"monero": {"wallet_address": "4PREV"}}')
    await _auth(client)
    r = await client.post("/submit", data={"disk": "sda", "confirm": "sda", "wipe": "keep"})
    assert r.status == 200
    assert (installer / "install-request").read_text() == "sda\tkeep"
    assert not (installer / "config.json").exists()
    assert json.loads((installer / "last-attempt.json").read_text()) == {
        "monero": {"wallet_address": "4PREV"}
    }


async def test_keep_with_a_crafted_config_still_takes_the_keep_branch(client, installer):
    await _auth(client)
    r = await client.post(
        "/submit", data={"config": _CFG, "disk": "sda", "confirm": "sda", "wipe": "keep"}
    )
    assert r.status == 200
    assert not (installer / "config.json").exists()


async def test_fresh_disk_with_default_wipe_keep_is_a_normal_install(client, installer):
    await _auth(client)
    r = await _submit_install(client, disk="nvme0n1", wipe="keep")
    assert r.status == 200
    assert (installer / "install-request").read_text() == "nvme0n1\tkeep"
    assert (installer / "config.json").exists()


GOLDEN = Path(__file__).resolve().parents[1] / "fixtures/wizard-parity"
WANT = json.loads((GOLDEN / "three-answers.golden.json").read_text())
THREE_ANSWERS = {
    "monero_wallet": WANT["monero"]["wallet_address"],
    "tari_wallet": WANT["tari"]["wallet_address"],
    "profile": "balance",
}


def _without_generated(cfg):
    cfg = json.loads(json.dumps(cfg))
    cfg.get("dashboard", {}).pop("secure", None)
    cfg.get("dashboard", {}).get("auth", {}).pop("password", None)
    for key in ("node_username", "node_password"):
        cfg.get("monero", {}).pop(key, None)
    return {k: v for k, v in cfg.items() if v != {}}


def _leaves(cfg, prefix=""):
    if not isinstance(cfg, dict):
        return {prefix[:-1]: cfg}
    return {k: v for key, sub in cfg.items() for k, v in _leaves(sub, f"{prefix}{key}.").items()}


def test_the_three_answers_build_the_cli_golden_config():
    assert _without_generated(wizard.build_config(THREE_ANSWERS, platform="diy")) == WANT


async def test_submitting_only_the_three_answers_provisions_the_golden_defaults(client, seeded):
    await _auth(client)
    r = await client.post("/submit", data=THREE_ANSWERS)
    assert r.status == 200
    written = _leaves(_without_generated(json.loads((seeded / "config.json").read_text())))
    golden = _leaves(WANT)
    assert set(written) <= set(golden)
    for path, value in golden.items():
        assert (written[path] if path in written else default_of(path)) == value, path


def test_a_blank_tari_wallet_is_off_and_a_filled_one_is_the_bundled_node():
    off = wizard.build_config({**THREE_ANSWERS, "tari_wallet": ""}, platform="diy")
    assert off["tari"] == {"mode": "off"}
    assert wizard.build_config(THREE_ANSWERS, platform="diy")["tari"]["mode"] == "local"


@pytest.mark.parametrize("profile", ["performance", "balance", "privacy"])
def test_the_profile_answer_is_written_explicitly(profile):
    assert (
        wizard.build_config({**THREE_ANSWERS, "profile": profile}, platform="diy")["profile"]
        == profile
    )


def test_an_older_fuller_submission_without_a_profile_still_records_one():
    older = {k: v for k, v in THREE_ANSWERS.items() if k != "profile"}
    cfg = wizard.build_config({**older, "clearnet_sync": "true"}, platform="diy")
    assert cfg["profile"] == "balance"
    assert cfg["monero"]["clearnet_initial_sync"] is True
