import pytest

from mining_dashboard.service.xvb.earnings import MICRO_PER_XTM, confirmed_payouts_summary

NOW = 1_800_000_000


def _payouts(*atomic):
    return [
        {"ts": NOW - 86_400 * (i + 1) * 40, "amount_atomic": value}
        for i, value in enumerate(atomic)
    ]


@pytest.mark.parametrize(
    ("kwargs", "field"),
    [({}, "xmr_all"), ({"divisor": MICRO_PER_XTM, "unit": "xtm"}, "xtm_all")],
)
def test_all_time_total_is_the_sum_of_every_confirmed_incoming_payout(kwargs, field):
    rows = _payouts(1_000_000, 2_500_000, 750_000)
    summary = confirmed_payouts_summary(rows, now=NOW, **kwargs)
    divisor = kwargs.get("divisor", 1_000_000_000_000)
    assert summary[field] == sum(r["amount_atomic"] for r in rows) / divisor
    assert summary["count"] == 3


def test_total_is_absent_without_a_view_key():
    assert confirmed_payouts_summary(None, now=NOW) == {"enabled": False}
