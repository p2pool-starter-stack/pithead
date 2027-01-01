"""On-chain payout confirmation for both chains (#381, #462), and the poll-step guard (#1644).

Split out of ``data_service`` for a budget reason that is also a design one. ``data_service.py``
sits one line under its recorded ceiling, so the per-step ``try``/``except`` #1644 needs did not
fit inline; and these two steps are the only ones in the poll body proven independent enough to
isolate, which makes them a coherent thing to own rather than an arbitrary slice. Each step now
returns whether its wallet answered, for the faster wallet-health probe.

**What #1644 is about.** ``DataService.run()``'s poll body is 33 awaited steps under a single
``except Exception``, so any one of them raising skips every step below it for that poll. A
malformed body out of the Monero wallet took the Tari payout sync, the release check and the price
feed down with it — steps that have nothing to do with Monero payouts.

**Why only these two are guarded here.** ``_sync_payouts`` and ``_sync_tari_payouts`` take no poll
locals and write no ``self`` attribute: DB and alert side-effects only. Isolating them creates no
cross-iteration edge. That is NOT true of the rest of the body, and :func:`run_isolated` is
deliberately not applied more widely — the XvB block reads poll locals (``shares_list``,
``p2pool_stats``) sourced by earlier collectors and must keep skipping as a unit, and the remaining
steps have not been cleared. Widening this guard is a separate change that owes that clearing
first; a guard whose correctness nobody has established is worse than the skip it replaces,
because it looks like the work is done.
"""

import asyncio
import logging
import time

from mining_dashboard.config import config
from mining_dashboard.config.config import (
    MONERO_WALLET_ADDRESS,
    TARI_WALLET_ADDRESS,
    monero_is_local,
)
from mining_dashboard.service.payout_identity import configured_wallet_id

logger = logging.getLogger("DataService")

DOWN_ALERT_ATTEMPTS = 3
SCAN_LAG_BLOCKS = 10
PAYOUT_ALERT_RETRY_SEC = 7 * 86400


async def run_isolated(label, step):
    """Run one poll step so that its failure cannot skip the steps after it (#1644).

    The loop's own ``except Exception`` already keeps the service alive across a failed poll; what
    it cannot do is keep the REST OF THAT POLL running, because it sits at the bottom of the body.
    This is the same catch moved up to one step, so the poll continues past it.

    ``label`` names the step in the log. It is not cosmetic: the loop's handler logs one
    undifferentiated "Data Collection Error", and a step that now fails without ending the poll
    would otherwise be quieter than it was before it was guarded.
    """
    try:
        await step()
    except Exception as e:
        logger.error("Poll step failed, continuing with the rest of the poll — %s: %s", label, e)


async def _send_payout_alert(alert_service, chain, txid, amount):
    try:
        result = await alert_service.payout_confirmed_alert(chain, amount, txid)
    except Exception as e:  # noqa: BLE001
        logger.error("%s payout alert for %s… raised: %s", chain, txid[:8], e)
        result = False
    return result is not False


async def _retry_payout_alerts(state_manager, alert_service, chain, wallet_id):
    pending = await asyncio.to_thread(state_manager.get_payout_alert_retries, chain, wallet_id)
    for p in pending:
        if time.time() - p["first_ts"] > PAYOUT_ALERT_RETRY_SEC:
            await asyncio.to_thread(
                state_manager.clear_payout_alert_retry, chain, wallet_id, p["txid"]
            )
            continue
        if not await _send_payout_alert(alert_service, chain, p["txid"], p["amount_atomic"]):
            break
        await asyncio.to_thread(state_manager.clear_payout_alert_retry, chain, wallet_id, p["txid"])


async def sync_monero(state_manager, wallet_client, alert_service):
    chain = "monero"
    wallet_id = configured_wallet_id(chain)
    if wallet_id is None:
        return False
    addresses = await asyncio.to_thread(wallet_client.payout_addresses)
    if addresses is None:
        return False
    if config.MONERO_WALLET_ADDRESS.strip() not in addresses:
        return True
    min_height = await asyncio.to_thread(state_manager.get_payout_max_height, chain, wallet_id)
    payouts, answered = await asyncio.to_thread(wallet_client.scan, min_height)
    new_rows = []
    if answered and payouts:
        new_rows = await asyncio.to_thread(
            state_manager.add_payouts, chain, wallet_id, payouts, True
        )
    for r in new_rows:
        logger.info(
            "Payout confirmed on-chain: %.6f XMR (tx %s…) at height %d (#381)",
            r["amount_atomic"] / 1e12,
            r["txid"][:8],
            r["height"],
        )
    await _retry_payout_alerts(state_manager, alert_service, chain, wallet_id)
    return answered


async def sync_tari(state_manager, tari_wallet_client, alert_service):
    chain = "tari"
    wallet_id = configured_wallet_id(chain)
    if wallet_id is None:
        return False
    addresses, match = await tari_wallet_client.payout_addresses(config.TARI_WALLET_ADDRESS)
    if addresses is None:
        return False
    if not match:
        return True
    min_height = await asyncio.to_thread(state_manager.get_payout_max_height, chain, wallet_id)
    payouts, answered = await tari_wallet_client.scan(min_height)
    new_rows = []
    if answered and payouts:
        new_rows = await asyncio.to_thread(
            state_manager.add_payouts, chain, wallet_id, payouts, True
        )
    for r in new_rows:
        logger.info(
            "Tari payout confirmed on-chain: %.6f XTM (tx %s…) at height %d (#462)",
            r["amount_atomic"] / 1e6,
            r["txid"][:8],
            r["height"],
        )
    await _retry_payout_alerts(state_manager, alert_service, chain, wallet_id)
    return answered


def remote_tracking(reachable, scan_answered, wallet_height, node):
    reason = None
    node = node or {}
    node_height = node.get("height") or node.get("target") or 0
    if not node:
        reason = "the remote node has not been read yet"
    elif not node.get("reachable"):
        reason = "the remote node is unreachable"
    elif node.get("is_syncing"):
        reason = "the remote node is still syncing"
    elif not reachable:
        reason = "the payout wallet is not answering"
    elif scan_answered is False:
        reason = "the payout scan failed"
    elif wallet_height is None:
        reason = "the wallet height is unavailable"
    elif node_height <= 0:
        reason = "the remote node height is unavailable"
    elif wallet_height + SCAN_LAG_BLOCKS < node_height:
        reason = f"the wallet has scanned {wallet_height} of {node_height} blocks"
    return {"complete": reason is None, "reason": reason}


async def observe_wallet(
    chain, client, monitor, expected, previous, alert_service, scan_answered=None, node=None
):
    """Probe each cycle; payout scans remain on their slower cadence."""
    if chain == "tari":
        addresses, match = await client.payout_addresses(expected)
    else:
        addresses = await asyncio.to_thread(client.payout_addresses)
        match = expected in addresses if addresses is not None else None
    reachable = addresses is not None and scan_answered is not False
    bad = not reachable or not match
    was_down = monitor.down
    monitor.update(not bad)
    since = (previous or {}).get("since") if bad or monitor.down else None
    if bad and since is None:
        since = time.time()
    # A sender that raises must not lose this status or the down edge: retry the edge on the
    # next cycles while the failure persists, up to DOWN_ALERT_ATTEMPTS sends in all.
    failures = (previous or {}).get("down_alert_failures", 0) if monitor.down else 0
    if bad and monitor.down and (not was_down or 0 < failures < DOWN_ALERT_ATTEMPTS):
        reason = (
            "unreachable" if not reachable else "address differs from configured payout address"
        )
        try:
            await alert_service.payout_wallet_down_alert(chain, reason)
            failures = 0
        except Exception as e:  # noqa: BLE001 — a sender fault must not discard the status
            failures += 1
            logger.error(
                "%s payout wallet down alert failed (attempt %d of %d): %s",
                chain,
                failures,
                DOWN_ALERT_ATTEMPTS,
                e,
            )
    status = {
        "reachable": reachable,
        "down": monitor.down,
        "since": since,
        "address_match": match,
        "configured_address": expected if match is False else None,
        "wallet_address": addresses[0] if match is False else None,
        "down_alert_failures": failures,
    }
    if node is not None:
        wallet_height = await asyncio.to_thread(client.height) if addresses is not None else None
        status["tracking"] = remote_tracking(reachable, scan_answered, wallet_height, node)
    return status


async def observe_enabled_wallets(service):
    """Fast wallet checks run every data cycle, separately from the five-minute payout scan."""
    health = service.latest_data.setdefault("payout_wallet", {})
    monero_node = None if monero_is_local() else service.latest_data.get("monero_sync") or {}
    for chain, client, monitor, expected, scan_answered, node in (
        (
            "monero",
            service.wallet_client,
            service.monero_wallet_health,
            MONERO_WALLET_ADDRESS,
            service.monero_wallet_scan_answered,
            monero_node,
        ),
        (
            "tari",
            service.tari_wallet_client,
            service.tari_wallet_health,
            TARI_WALLET_ADDRESS,
            service.tari_wallet_scan_answered,
            None,
        ),
    ):
        if client is None:
            health.pop(chain, None)
            continue
        try:
            health[chain] = await observe_wallet(
                chain,
                client,
                monitor,
                expected,
                health.get(chain),
                service.alert_service,
                scan_answered,
                node,
            )
        except Exception as e:  # noqa: BLE001 — one wallet must not skip the other or the poll
            logger.error("%s payout wallet probe failed: %s", chain, e)
