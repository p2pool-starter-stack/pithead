import ipaddress

from aiohttp import web

from mining_dashboard.collector import host_facts
from mining_dashboard.config import config
from mining_dashboard.web import auth


def from_stack_network(request):
    try:
        address = ipaddress.ip_address(auth.client_key(request))
        return address in ipaddress.ip_network(config.MINING_NET_CIDR, strict=False)
    except ValueError:
        return False


def serves_external_apis(request):
    return config.DASHBOARD_MODE in ("api", "both") and not from_stack_network(request)


async def handle_system(request):
    if not serves_external_apis(request):
        raise web.HTTPNotFound()
    return web.json_response(host_facts.system_info(), headers={"Cache-Control": "no-store"})


def routes():
    return [web.get("/api/system", handle_system)]
