import time

CONTENT_TYPE = "text/plain; version=0.0.4; charset=utf-8"


def _fmt(value):
    if isinstance(value, bool):
        return "1" if value else "0"
    if isinstance(value, int):
        return str(value)
    return repr(float(value))


def _expose(gauges, counters):
    lines = []
    typed = set()
    for family, metric_type in ((gauges, "gauge"), (counters, "counter")):
        for name, labels, value in family:
            if name not in typed:
                typed.add(name)
                lines.append(f"# TYPE {name} {metric_type}")
            lines.append(f"{name}{labels} {_fmt(value)}")
    return "\n".join(lines) + "\n"


def render_host_prometheus(resources, filesystems, network, uptime):
    values = {
        name: resources[name]["value"] for name in ("cpu", "load", "memory", "swap", "temperature")
    }
    up = {name: value is not None for name, value in values.items()}
    up.update(filesystem=bool(filesystems), network=bool(network), uptime=uptime is not None)
    samples = []
    if up["cpu"]:
        samples.append(("pithead_host_cpu_used_percent", "", values["cpu"]))
    if up["load"]:
        for minutes, value in zip((1, 5, 15), values["load"], strict=True):
            samples.append((f"pithead_host_load{minutes}", "", value))
    for name, fields in (("memory", ("total", "available")), ("swap", ("total", "used"))):
        if up[name]:
            for field in fields:
                samples.append((f"pithead_host_{name}_{field}_bytes", "", values[name][field]))
    for index, field in enumerate(("size", "avail")):
        for mount, sizes in filesystems.items():
            labels = f'{{mount="{mount}"}}'
            samples.append((f"pithead_host_filesystem_{field}_bytes", labels, sizes[index]))
    if up["temperature"]:
        for sensor, value in values["temperature"].items():
            labels = f'{{sensor="{sensor}"}}'
            samples.append(("pithead_host_temperature_celsius", labels, value))
    if up["uptime"]:
        samples.append(("pithead_host_uptime_seconds", "", uptime))
    for name, ok in up.items():
        samples.append(("pithead_host_collector_up", f'{{collector="{name}"}}', ok))
    counters = []
    for index, direction in enumerate(("receive", "transmit")):
        for interface, totals in (network or {}).items():
            labels = f'{{interface="{interface}"}}'
            counters.append(
                (f"pithead_host_network_{direction}_bytes_total", labels, totals[index])
            )
    return _expose(samples, counters)


def render_prometheus(
    metrics,
    disk_percent,
    db_healthy,
    *,
    reject_pct_1h=None,
    shares_accepted=0,
    shares_rejected=0,
    pool_blocks_found=0,
    snapshot_ts=0.0,
    now=None,
):
    m = metrics
    age = max(0.0, (now if now is not None else time.time()) - (snapshot_ts or 0))
    samples = [
        ("pithead_hashrate_15m_hs", "", m.total_h15),
        ("pithead_p2pool_hashrate_hs", '{window="1h"}', m.p2pool_1h),
        ("pithead_p2pool_hashrate_hs", '{window="24h"}', m.p2pool_24h),
        ("pithead_xvb_routed_hashrate_hs", '{window="1h"}', m.xvb_routed_1h),
        ("pithead_xvb_routed_hashrate_hs", '{window="24h"}', m.xvb_routed_24h),
        ("pithead_xvb_credited_hashrate_hs", '{window="1h"}', m.xvb_1h),
        ("pithead_xvb_credited_hashrate_hs", '{window="24h"}', m.xvb_24h),
        ("pithead_stratum_hashrate_hs", '{window="15m"}', m.stratum_h15),
        ("pithead_stratum_hashrate_hs", '{window="1h"}', m.stratum_h1h),
        ("pithead_stratum_hashrate_hs", '{window="24h"}', m.stratum_h24h),
        ("pithead_workers_online", "", m.workers_online),
        ("pithead_workers_total", "", m.workers_total),
        ("pithead_shares_in_window", "", m.shares_in_window),
        ("pithead_pplns_window_blocks", "", m.pplns_window),
        ("pithead_pool_hashrate_hs", "", m.pool_hashrate),
        ("pithead_pool_difficulty", "", m.pool_difficulty),
        ("pithead_network_difficulty", "", m.network_difficulty),
        ("pithead_network_height", "", m.network_height),
        *(
            []
            if m.monero.refused
            else [("pithead_node_sync_percent", '{chain="monero"}', m.monero.percent)]
        ),
        ("pithead_node_sync_percent", '{chain="tari"}', m.tari.percent),
        ("pithead_node_down", '{chain="monero"}', m.monero.down),
        ("pithead_node_down", '{chain="tari"}', m.tari.down),
        ("pithead_syncing", "", m.global_syncing),
        ("pithead_tari_mining", "", m.tari_mining),
        ("pithead_xvb_stale", "", m.xvb_stale),
        ("pithead_xvb_enabled", "", m.xvb_enabled),
        ("pithead_disk_used_percent", "", disk_percent),
        ("pithead_db_healthy", "", db_healthy),
        ("pithead_luck_pct", "", m.luck_pct),
        ("pithead_expected_share_seconds", "", m.expected_share_sec),
        ("pithead_snapshot_age_seconds", "", age),
    ]
    if reject_pct_1h is not None:
        samples.append(("pithead_share_reject_pct", '{window="1h"}', reject_pct_1h))
    counters = [
        ("pithead_shares_accepted_total", "", shares_accepted),
        ("pithead_shares_rejected_total", "", shares_rejected),
        ("pithead_pool_blocks_found_total", "", pool_blocks_found),
    ]
    return _expose(samples, counters)
