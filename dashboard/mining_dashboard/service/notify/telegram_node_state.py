def node_state(sync):
    return (
        "\U0001f7e0 not read"
        if sync.refused
        else "\U0001f534 down"
        if sync.down
        else "\U0001f7e2 synced"
        if sync.done
        else f"⏳ syncing {sync.percent:.1f}%"
    )


def sync_line(name, sync):
    return (
        f"{name}: \U0001f7e0 not read"
        if sync.refused
        else f"{name}: \U0001f534 node down"
        if sync.down
        else f"{name}: \U0001f7e2 synced"
        if sync.done
        else f"{name}: ⏳ {sync.percent:.1f}% ({sync.current:,}/{sync.target:,})"
        if sync.has_target
        else f"{name}: ⏳ syncing {sync.percent:.1f}%"
    )
