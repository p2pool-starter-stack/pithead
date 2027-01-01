import ipaddress


def limiter_key(address):
    try:
        ip = ipaddress.ip_address(address)
    except (ValueError, TypeError):
        return address or "unknown"
    if ip.version == 6 and ip.ipv4_mapped is not None:
        return str(ip.ipv4_mapped)
    if ip.version == 6:
        return str(ipaddress.ip_network(f"{ip}/64", strict=False))
    return str(ip)
