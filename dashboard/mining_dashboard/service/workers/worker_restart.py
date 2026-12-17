from mining_dashboard.client.rigforge_freshness import feed_stale
from mining_dashboard.service.health.update_checker import parse_semver

RESTART_MIN_RIGFORGE = (1, 21, 0)


def supports_restart(rigforge) -> bool:
    if not isinstance(rigforge, dict) or feed_stale(rigforge):
        return False
    version = parse_semver(rigforge.get("version"))
    return version is not None and version >= RESTART_MIN_RIGFORGE
