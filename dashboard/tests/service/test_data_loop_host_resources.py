from mining_dashboard.collector import system
from tests.service.test_data_loop_counter import _run_for_polls, _service_with_payout_gate_open


async def test_a_poll_samples_swap_and_temperature(monkeypatch):
    monkeypatch.setattr(system, "_resource_samples", {})
    svc = _service_with_payout_gate_open()
    await _run_for_polls(svc, 1)
    assert {"swap", "temperature"} <= set(svc.latest_data["system"]["host_resources"])
