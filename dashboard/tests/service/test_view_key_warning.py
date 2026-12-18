import json
from pathlib import Path

from mining_dashboard.service import config_operations, control_service


def _host(tmp_path, monkeypatch):
    host = tmp_path / "config.json"
    host.write_text(json.dumps({"p2pool": {"pool": "mini"}}))
    monkeypatch.setattr(control_service.config, "HOST_CONFIG_PATH", str(host))
    monkeypatch.setattr(
        control_service.config, "HOST_REFERENCE_PATH", str(tmp_path / "no-reference.json")
    )


def test_read_config_serves_the_shared_warning_text(tmp_path, monkeypatch):
    _host(tmp_path, monkeypatch)
    shared = Path(control_service.__file__).parents[1] / "config" / "view-key-remote-warning.txt"
    cfg = control_service.read_config()
    assert cfg["_view_key_remote_warning"] == shared.read_text().strip()
    assert "can hide or misreport payouts" in cfg["_view_key_remote_warning"]
    assert "only use a node you run or fully trust" in cfg["_view_key_remote_warning"].lower()


def test_warning_text_never_reaches_a_committed_candidate(tmp_path, monkeypatch):
    _host(tmp_path, monkeypatch)
    cfg = control_service.read_config()
    assert "_view_key_remote_warning" in cfg
    stripped = config_operations.strip_editor_metadata(cfg)
    assert not [key for key in stripped if key.startswith("_")]
