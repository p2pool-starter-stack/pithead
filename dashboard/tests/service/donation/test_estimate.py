from types import SimpleNamespace

import pytest

from mining_dashboard.config import config
from mining_dashboard.service.donation.estimate import MONTH_SECONDS, build_estimate
from mining_dashboard.service.xvb.earnings import confirmed_payouts_summary
from mining_dashboard.web.views import donation_views

NOW = 1_800_000_000.0
DATA = {"timestamp": NOW - 30, "network": {"timestamp": NOW - 100}}
OLD_AND_RECENT = [
    {"ts": NOW - 40 * 86400, "amount_atomic": 5 * 10**12},
    {"ts": NOW - 5 * 86400, "amount_atomic": 2 * 10**12},
]
REACHABLE = {"reachable": True, "address_match": True}


def _confirmed(payouts=OLD_AND_RECENT, status=REACHABLE):
    return confirmed_payouts_summary(payouts, now=NOW, wallet_status=status)


def _estimate(percent=1, data=DATA, hashrate=10_000, coeff_day=1e-6, confirmed=None, rows=()):
    earnings = {"coeff_day": coeff_day, "confirmed": confirmed or {"enabled": False}}
    return build_estimate(percent, data, hashrate, earnings, list(rows), 600, NOW)


def test_payouts_basis_scales_for_the_share_already_donated():
    rows = [{"routed_fraction": 0.5, "ok": 1}] * int(MONTH_SECONDS / 600 / 5)
    out = _estimate(
        percent=2, confirmed=_confirmed(), rows=[*rows, {"routed_fraction": 1, "ok": 0}]
    )
    assert out["basis"] == "payouts"
    assert out["xmr_month"] == pytest.approx(0.02 * 2 / (1 - 0.1))
    assert out["as_of"] == NOW - 30


@pytest.mark.parametrize(
    "confirmed",
    [
        {"enabled": False},
        _confirmed(payouts=OLD_AND_RECENT[1:]),
        _confirmed(payouts=OLD_AND_RECENT[:1]),
        _confirmed(status={"reachable": False}),
        _confirmed(status={**REACHABLE, "address_match": False}),
        _confirmed(status={**REACHABLE, "tracking": {"complete": False}}),
    ],
)
def test_payouts_that_do_not_cover_the_month_fall_to_the_model(confirmed):
    out = _estimate(confirmed=confirmed)
    assert out["basis"] == "model"
    assert out["xmr_month"] == pytest.approx(0.01 * 10_000 * 1e-6 * 30)
    assert out["as_of"] == NOW - 30


@pytest.mark.parametrize("percent", [1, 2, 5, 10])
def test_percentages_scale_linearly(percent):
    assert _estimate(percent=percent)["xmr_month"] == pytest.approx(
        percent * _estimate()["xmr_month"]
    )


@pytest.mark.parametrize(
    "inputs",
    [
        {"coeff_day": 0},
        {"hashrate": 0},
        {"data": {"timestamp": NOW, "network": {}}},
        {"data": {**DATA, "network": {"timestamp": NOW - config.XVB_STATS_STALE_AFTER_S - 1}}},
        {"data": {**DATA, "timestamp": NOW - config.XVB_STATS_STALE_AFTER_S - 1}},
    ],
)
def test_missing_or_stale_inputs_give_no_number(inputs):
    out = _estimate(**inputs)
    assert out["basis"] == "unknown"
    assert out["xmr_month"] is None


def test_the_state_block_carries_the_estimate_while_the_feature_is_off(monkeypatch):
    class Mgr:
        def get_kv(self, key):
            return None

        def get_donation_history(self, since, until):
            return []

    monkeypatch.setattr(config, "DONATION_ENABLED", False)
    monkeypatch.setattr(config, "DONATION_PERCENT", 5.0)
    destination = {
        "available": True,
        "recipient": "r",
        "project_address": "4",
        "kind": "onion",
    }
    block = donation_views.build_donation(
        Mgr(),
        NOW,
        destination,
        data=DATA,
        metrics=SimpleNamespace(p2pool_1h=10_000),
        earnings={"coeff_day": 1e-6},
    )
    assert block["enabled"] is False
    assert block["estimate"]["xmr_month"] == pytest.approx(0.015)
