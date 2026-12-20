"""The stack's topology graph: the zones each component sits in, the fixed node list, the route
vocabulary every hop is coloured by, and the per-request marking of which nodes are this
machine's own (#1040).

Split out of ``egress.py`` because that module sits at its file-budget ceiling and this is the
part of it that is data rather than logic. ``egress`` and ``topology`` import from here; the
dependency runs one way. The route constants live here because ``node_route`` needs them, and
``egress`` re-exports them, so every existing importer of ``egress.LOCAL`` and friends keeps
working unchanged.
"""

import ipaddress

# Zones, left-to-right: incoming clients, the host's container bridge, the Tor hub, the Internet.
ZONE_CLIENTS = "clients"
ZONE_HOST = "host"
ZONE_REMOTE = "remote"
ZONE_TOR = "tor"
ZONE_NET = "internet"

# Routes a hop can take. INCOMING records direction without claiming where the client is; LOCAL is
# this machine (loopback or the container bridge); LAN is a hop that leaves the host but provably
# stays on the operator's own network; CLEARNET leaves it for the internet; UNKNOWN is an address
# we cannot classify without resolving it, and we never do.
TOR = "tor"
CLEARNET = "clearnet"
INCOMING = "incoming"
LOCAL = "local"
LAN = "lan"
UNKNOWN = "unknown"
INACTIVE = "inactive"

# Exactly the routes ``node_route`` can return, in increasing order of exposure. Named so the
# sweep in test_egress and the frontend's palette contract both pin against one list instead of
# each restating it — a new route added here fails both until it is coloured and labelled.
NODE_ROUTES = (LOCAL, LAN, CLEARNET, UNKNOWN)

# Nodes bracket the host components with the external actors they actually talk to. ``internal``
# nodes (the socket proxies) only appear when the operator expands the internal mesh.
TOPOLOGY_NODES = [
    {"id": "rigs", "label": "External rigs", "zone": ZONE_CLIENTS},
    {"id": "browser", "label": "Browser", "zone": ZONE_CLIENTS},
    {"id": "xmrig-proxy", "label": "xmrig-proxy", "zone": ZONE_HOST},
    {"id": "local-miner", "label": "Built-in miner", "zone": ZONE_HOST},
    {"id": "caddy", "label": "caddy", "zone": ZONE_HOST},
    {"id": "dashboard", "label": "dashboard", "zone": ZONE_HOST},
    {"id": "p2pool", "label": "p2pool", "zone": ZONE_HOST},
    {"id": "monerod", "label": "monerod", "zone": ZONE_HOST},
    {"id": "tari", "label": "tari", "zone": ZONE_HOST},
    {"id": "docker", "label": "docker-proxy", "zone": ZONE_HOST, "internal": True},
    {"id": "host-time-sync", "label": "time sync", "zone": ZONE_HOST, "scope": "host"},
    {"id": "host-updates", "label": "OS + release fetches", "zone": ZONE_HOST, "scope": "host"},
    {"id": "host-containers", "label": "image pulls", "zone": ZONE_HOST, "scope": "host"},
    {"id": "tor", "label": "tor", "zone": ZONE_TOR},
    {"id": "internet", "label": "Tor network", "zone": ZONE_NET},
]


def edge(src, dst, route, label, kind):
    """One hop in the diagram. Lives here, not in ``egress``, for the same reason the route
    constants do: ``egress`` sits at its file-budget ceiling and this is graph vocabulary."""
    return {"from": src, "to": dst, "route": route, "label": label, "kind": kind}


def ext_node(route):
    # Where a component's external link lands in the diagram: a Tor-routed link terminates at the
    # `tor` hub; a clearnet link goes STRAIGHT to the internet node, so a leak visibly bypasses Tor.
    return "internet" if route == CLEARNET else "tor"


def _xvb_route(xvb_enabled, xvb_tor):
    if not xvb_enabled:
        return INACTIVE
    return TOR if xvb_tor else CLEARNET


PROJECT_DONATION_ONION_UNREACHABLE = "onion endpoint unreachable while donation.tor is false"


def _project_donation_route(destination, enabled, tor):
    if not destination.get("available"):
        return None
    if not enabled:
        return INACTIVE
    if tor:
        return TOR
    return INACTIVE if destination.get("kind") == "onion" else CLEARNET


def _project_donation_note(destination, enabled, tor):
    if destination.get("available") and enabled and not tor and destination.get("kind") == "onion":
        return PROJECT_DONATION_ONION_UNREACHABLE
    return ""


def _notify_route(enabled, tor, private):
    if not enabled:
        return INACTIVE
    if tor:
        return TOR
    return LOCAL if private else CLEARNET


def node_route(address, *, is_local):
    """Route of a hop to a relocatable node, from its configured address SHAPE alone (#1350).

    ``address`` is a bare host or a ``host:port`` pair — the two forms the node knobs come in
    (``MONERO_NODE_HOST`` and ``TARI_GRPC_ADDRESS`` respectively), so the caller never has to
    split one and the two call sites cannot drift in how they do it.

    Same #160 reasoning as ``egress._xvb_standby_route`` and ``egress._sinks_all_private``, and
    deliberately the same shape: only an IP literal can be *proven* to stay on the operator's
    network. A private/loopback/link-local literal is a LAN hop; any other literal is clearnet.

    **A hostname is never resolved.** A DNS lookup at diagram-build time would itself be an
    egress, so in a Tor-routed stack the diagram would cause the exact exposure it exists to warn
    about, on every render. An address we cannot classify is therefore ``UNKNOWN`` — its own
    visible state, never quietly borrowing LAN's or CLEARNET's colour. Allowlist-shaped, so an
    address nobody anticipated fails to the state that admits we do not know.
    """
    if is_local:
        return LOCAL
    host = (address or "").strip()
    if host.count(":") == 1:  # host:port — a bare IPv6 literal has more, so it keeps its colons
        host = host.rsplit(":", 1)[0]
    try:
        ip = ipaddress.ip_address(host)
    except ValueError:  # not an IP literal (a hostname) — unprovable, and we will not resolve it
        return UNKNOWN
    return LAN if (ip.is_private or ip.is_loopback or ip.is_link_local) else CLEARNET


def topology_nodes(*, monero_route, tari_route, tari_enabled=True, local_miner_enabled=False):
    """``TOPOLOGY_NODES`` with the two relocatable nodes marked local or remote (#1040).

    monerod and tari are the only nodes an operator can run somewhere else; every other node in
    the graph is always this machine's own, so it carries no ``remote`` key at all rather than a
    redundant ``False`` the diagram would then have to decide not to draw.

    Takes the hop's ROUTE rather than a bool (#1350): "remote" is now every route that is not
    ``LOCAL``, so a LAN or unclassifiable node still reads as remote in the caption while the
    edge carries the finer distinction.

    Returns a COPY. The graph is built per request and the node list is a module-level constant —
    marking it in place would leak one call's topology into the next.
    """
    relocatable = {"monerod": monero_route, "tari": tari_route}
    return [
        {
            **n,
            "zone": ZONE_REMOTE if relocatable[n["id"]] != LOCAL else n["zone"],
            "remote": relocatable[n["id"]] != LOCAL,
            "route": relocatable[n["id"]],
        }
        if n["id"] in relocatable
        else n
        for n in TOPOLOGY_NODES
        if (local_miner_enabled or n["id"] != "local-miner") and (tari_enabled or n["id"] != "tari")
    ]
