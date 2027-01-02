import os

REMOTE_NODE_MIGRATION_REASON = (
    "hostname no longer allowed, use an IP literal (a private address only)"
)
REMOTE_NODE_MIGRATION_ADVICE = (
    "set the node's private IP address on the Configuration view and apply the change, "
    "or edit config.json and run './pithead apply'"
)
REMOTE_NODE_MIGRATION_VERDICT = {
    "level": "red",
    "reasons": [REMOTE_NODE_MIGRATION_REASON],
    "advice": REMOTE_NODE_MIGRATION_ADVICE,
    "refused": True,
}


def remote_node_migrated(node: str) -> bool:
    return node in os.environ.get("REMOTE_NODE_MIGRATION", "").split(",")


def tari_health(data: dict) -> dict | None:
    if remote_node_migrated("tari"):
        return dict(REMOTE_NODE_MIGRATION_VERDICT)
    return (data.get("tari_sync") or {}).get("health")


def refused_node_message(node: str) -> str:
    return f"{node}.remote.host: {REMOTE_NODE_MIGRATION_REASON}; {REMOTE_NODE_MIGRATION_ADVICE}."


def refused_node_reading() -> dict:
    return {"is_syncing": False, "reachable": False, "refused": True}
