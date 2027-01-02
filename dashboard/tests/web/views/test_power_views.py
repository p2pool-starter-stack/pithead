import pytest

import mining_dashboard.web.views.power_views as power_views
import mining_dashboard.web.views.views as views


@pytest.mark.parametrize(("boot", "want"), [("boot-1\n", "boot-1"), (None, "")])
def test_state_carries_the_running_boot_id(tmp_path, monkeypatch, boot, want):
    state = tmp_path / "os-update-state.json"
    state.write_text('{"step": "idle", "boot_id": "from-the-file"}')
    boot_file = tmp_path / "boot_id"
    if boot is not None:
        boot_file.write_text(boot)
    monkeypatch.setattr(views.config, "OS_UPDATE_STATE_PATH", str(state))
    monkeypatch.setattr(power_views, "BOOT_ID_PATH", str(boot_file))
    assert views.read_os_update_state() == {"step": "idle", "boot_id": want}
