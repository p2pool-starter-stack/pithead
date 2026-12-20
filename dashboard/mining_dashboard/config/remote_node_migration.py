import os


def remote_node_migrated(node: str) -> bool:
    return node in os.environ.get("REMOTE_NODE_MIGRATION", "").split(",")


REMOTE_NODE_MIGRATION_VERDICT = {
    "level": "red",
    "reasons": ["hostname no longer allowed, use an IP literal (a private address only)"],
    "advice": "set the remote node host to its private IP address and apply the change",
}
