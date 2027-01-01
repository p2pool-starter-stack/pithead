import ipaddress
import re

NAME_RE = re.compile(r"^[!-~]{1,128}$")
HOST_RE = re.compile(r"^[A-Za-z0-9._-]{1,253}$")
TOKEN_RE = re.compile(r"^[!-~]{1,128}$")
RIG_ID_RE = re.compile(r"^[0-9a-f]{32}$")

DEFAULT_API_PORT = 8081
DEFAULT_CONTROL_PORT = 8082


def validate_worker_descriptor(entry):
    """Return an error string for a malformed new ``workers.list[]`` entry, else ``""``.

    Unlike pithead's own per-field validation (where host/port/token are each individually
    optional), an ADOPTED entry must carry all three — a descriptor with a name but no host/token
    is not a write target (``resolve_worker_target`` would refuse it anyway), so refusing it here
    gives the operator an immediate, specific reason instead of a spooled request that could only
    ever come back rejected.
    """
    if not isinstance(entry, dict):
        return "a new worker entry must be an object."
    name = entry.get("name")
    if not isinstance(name, str) or not NAME_RE.fullmatch(name):
        return "a new worker needs a name of 1-128 printable, non-space characters."
    host = entry.get("host")
    if not isinstance(host, str) or not HOST_RE.fullmatch(host):
        return (
            f"worker '{name}': host must be a hostname or IPv4 address "
            "(letters, digits, and . _ - only — no port or path)."
        )
    control_port = entry.get("control_port", DEFAULT_CONTROL_PORT)
    api_port = entry.get("port", DEFAULT_API_PORT)
    if isinstance(api_port, bool) or not isinstance(api_port, int) or not 1 <= api_port <= 65535:
        return f"worker '{name}': port must be an integer between 1 and 65535."
    if (
        isinstance(control_port, bool)
        or not isinstance(control_port, int)
        or not 1 <= control_port <= 65535
    ):
        return f"worker '{name}': control_port must be an integer between 1 and 65535."
    token = entry.get("token")
    if not isinstance(token, str) or not TOKEN_RE.fullmatch(token):
        return f"worker '{name}': a control token is required — the rig's control API is bearer-mandatory."
    if "rig_id" in entry:
        rig_id = entry["rig_id"]
        if not isinstance(rig_id, str) or not RIG_ID_RE.fullmatch(rig_id):
            return (
                f"worker '{name}': rig_id must be the rig's 32-character lowercase hex "
                "identity id (RigForge rig_id)."
            )
    return ""


_DEFAULT_SUBNET = "172.28.0.0/24"
_THIS_NETWORK = ipaddress.ip_network("0.0.0.0/8")


_LOOPBACK_ALIASES = frozenset(
    {"localhost", "localhost.localdomain", "ip6-localhost", "ip6-loopback"}
)


def host_is_internal(host, live_cfg):
    """BEST-EFFORT, PREVIEW-TIME UX ONLY — this is NOT the security boundary. #893 round 5: an
    earlier version of this function (and its bash/JS mirrors) classified a host purely by STRING
    SHAPE, and an independent review found that a spelling denylist can never answer "does this
    hostname resolve to my own loopback": this host's own machine-name self-entry (Debian gives
    every box's own hostname a loopback ``/etc/hosts`` entry, e.g. ``127.0.1.1``) and an
    attacker-controlled DNS name pointed at ``127.0.0.1`` both looked like "a genuine hostname,
    therefore safe" — verified live with curl. The actual fix is RESOLVE-AND-CHECK, but that needs
    a real (and here, synchronous-request-blocking) DNS round trip, which does not belong in this
    module's fast, synchronous, dependency-free preview-time validation path. So this function
    keeps doing what it always could: refuse a value that is ALREADY numeric (an IP literal,
    including the ambiguous encodings below) or matches a KNOWN loopback spelling, purely to give
    the operator immediate, in-browser feedback on the obvious cases. A hostname it doesn't
    recognize — including ``gouda`` or any other name that would resolve to loopback — passes HERE
    and is still caught by the actual authority: ``pithead``'s ``_control_host_is_internal``, which
    runs at commit time on the host and genuinely resolves the name before deciding (see
    ``tests/service/workers/test_worker_adopt.py``'s ``test_a_hostname_that_would_resolve_elsewhere_is_not_caught_here_by_design``,
    which pins this limitation as a test rather than leaving it as a comment-only claim).

    What IS still caught here: loopback, "this network", link-local, multicast/reserved,
    ``localhost`` (and its standard ``/etc/hosts`` aliases and root-terminated spelling — see
    below), or the stack's own docker-bridge subnet (``network.subnet``, read from the SAME live
    config the caller already has). An ordinary LAN/public rig address is unaffected.

    A trailing dot is DNS's "FQDN root" marker — resolvers (and curl) treat ``localhost.`` exactly
    like ``localhost`` — so it is stripped before any hostname comparison, or the root-terminated
    spelling sails past a literal-string match untouched. ``localhost.localdomain`` /
    ``ip6-localhost`` / ``ip6-loopback`` are the standard ``/etc/hosts`` loopback aliases on
    Debian/RHEL-family Linux (this stack's own target OS) — refused explicitly, not just the bare
    ``localhost`` family.

    A string this host's own dial (curl, in the runner) would treat as numeric must be recognized
    as one here too, or an alternate encoding of the very addresses above — a bare decimal integer
    ("2130706433"), an octal-leading-zero octet ("0177.0.0.1"), hex ("0x7f000001"), or a
    short/collapsed form ("127.1") all resolve to a real address curl accepts — sails through
    misclassified as "just a hostname". So: any letter (other than a literal "0x"/"0X" hex marker)
    means a real hostname, never re-resolved here (the same accepted, pre-existing limit the
    read-path guard has, ``_safe_probe_host``); anything else — digits, dots, or a hex marker — is
    a numeric-address ATTEMPT, and Python's own strict ``ipaddress`` parse (which, unlike curl,
    already refuses all of the ambiguous forms above) failing to recognize it means REFUSE, never
    "must be a hostname after all"."""
    h = host.strip().lower()
    if h.endswith("."):
        h = h[:-1]
    if h in _LOOPBACK_ALIASES or h.endswith(".localhost"):
        return True
    if any(c.isalpha() for c in h):
        return "0x" in h  # a hex literal is still numeric-shaped; anything else is a real hostname
    try:
        addr = ipaddress.ip_address(h)
    except ValueError:
        return True  # numeric-shaped (digits/dots only) but not a valid canonical address
    if addr.is_loopback or addr.is_link_local or addr.is_unspecified or addr.is_multicast:
        return True
    if addr.is_reserved or (addr.version == 4 and addr in _THIS_NETWORK):
        return True
    subnet = ((live_cfg or {}).get("network") or {}).get("subnet") or _DEFAULT_SUBNET
    try:
        network = ipaddress.ip_network(subnet, strict=False)
    except ValueError:
        network = ipaddress.ip_network(_DEFAULT_SUBNET)
    return addr.version == network.version and addr in network


def new_worker_entries(live_cfg, staged_cfg):
    live_list = ((live_cfg or {}).get("workers") or {}).get("list")
    staged_list = ((staged_cfg or {}).get("workers") or {}).get("list")
    live_list = live_list if isinstance(live_list, list) else []
    if not isinstance(staged_list, list):
        return []

    def endpoint(entry):
        return tuple(entry.get(k) for k in ("host", "port", "control_port"))

    live_by_name = {}
    for entry in live_list:
        if isinstance(entry, dict) and isinstance(entry.get("name"), str):
            live_by_name.setdefault(entry["name"], entry)
    changed = []
    for entry in staged_list:
        if not isinstance(entry, dict):
            changed.append(entry)
            continue
        live = live_by_name.get(entry.get("name"))
        if live is None or endpoint(live) != endpoint(entry):
            changed.append(entry)
    return changed


def validate_new_worker_entries(live_cfg, staged_cfg):
    """The first validation error among the entries a staged config would newly append to
    ``workers.list[]``, or ``""`` if every new entry is well-formed (including "no new entries").
    Shape first (``validate_worker_descriptor``), then the #122 SSRF floor (``host_is_internal``)
    — a malformed entry gets the more specific shape message even if it also happens to parse as
    an internal address."""
    for entry in new_worker_entries(live_cfg, staged_cfg):
        err = validate_worker_descriptor(entry)
        if err:
            return err
        if host_is_internal(entry["host"], live_cfg):
            return (
                f"worker '{entry['name']}': host '{entry['host']}' resolves inside this host's "
                "own network — a rig's control address must be a distinct machine on your LAN."
            )
    return ""


_REPLACEABLE = frozenset({"rig_id", "host", "port", "control_port", "token", "api_token"})


def _worker_list(cfg):
    entries = ((cfg or {}).get("workers") or {}).get("list")
    return entries if isinstance(entries, list) else []


def _first_by_name(entries):
    return {
        e["name"]: e
        for e in reversed(entries)
        if isinstance(e, dict) and isinstance(e.get("name"), str)
    }


def validate_worker_replacement(live_cfg, staged_cfg):
    live, staged = _worker_list(live_cfg), _worker_list(staged_cfg)
    after = _first_by_name(staged)
    if not any(
        "rig_id" in old and name in after and after[name].get("rig_id") != old["rig_id"]
        for name, old in _first_by_name(live).items()
    ):
        return ""
    refused = "a rig's rig_id changes only to replace that one rig's boot stick, but "
    if len(live) != len(staged):
        return refused + "the rig list changes length."
    changed = [(old, new) for old, new in zip(live, staged, strict=True) if old != new]
    if len(changed) != 1:
        return refused + "more than one entry changes."
    old, new = changed[0]
    if not isinstance(new, dict) or not isinstance(old, dict) or old.get("name") != new.get("name"):
        return refused + "the name changes."
    fields = {
        k for k in old.keys() | new.keys() if k not in old or k not in new or old[k] != new[k]
    }
    if fields - _REPLACEABLE:
        return refused + f"other settings change too: {', '.join(sorted(fields - _REPLACEABLE))}."
    err = validate_worker_descriptor(new)
    if err:
        return err
    if "rig_id" not in new:
        return refused + "the new entry has no rig_id."
    if sum(isinstance(e, dict) and e.get("rig_id") == new["rig_id"] for e in staged) > 1:
        return refused + "another entry already has that rig_id."
    if new["token"] in (old.get("token"), old.get("api_token")):
        return refused + "the token is not the new stick's own."
    api_token = new.get("api_token")
    if api_token and (
        not isinstance(api_token, str) or api_token in (old.get("token"), old.get("api_token"))
    ):
        return refused + "api_token still carries the old stick's credential."
    if host_is_internal(new["host"], live_cfg):
        return (
            f"worker '{new['name']}': host '{new['host']}' resolves inside this host's "
            "own network — a rig's control address must be a distinct machine on your LAN."
        )
    return ""


def validate_worker_entries(live_cfg, staged_cfg):
    return validate_new_worker_entries(live_cfg, staged_cfg) or validate_worker_replacement(
        live_cfg, staged_cfg
    )


# The host's exact wording (``validate_worker_endpoints``), so both layers read the same.
FLEET_API_PORT_ERROR = (
    "workers.api_port must be an integer between 1 and 65535 (the fleet default worker API port)."
)


def validate_fleet_api_port(proposed):
    """Return ``FLEET_API_PORT_ERROR`` if a proposed fleet ``workers.api_port`` is not an integer in
    1-65535, else ``""`` (#3358). Mirrors the host so a bad port is refused at preview; absent or
    null means the 8080 default. An integer-valued float such as 8080.0 is refused too: the
    renderer would write it verbatim into ``XMRIG_API_PORT``."""
    workers = proposed.get("workers") if isinstance(proposed, dict) else None
    if not isinstance(workers, dict) or workers.get("api_port") is None:
        return ""
    port = workers["api_port"]
    if isinstance(port, bool) or not isinstance(port, int):
        return FLEET_API_PORT_ERROR
    return "" if 1 <= port <= 65535 else FLEET_API_PORT_ERROR
