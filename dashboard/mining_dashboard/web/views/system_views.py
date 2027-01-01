from aiohttp import web

from mining_dashboard.collector import host_facts
from mining_dashboard.config import config

ONION_HEADER = "X-Pithead-Onion"


def serves_external_apis(request):
    return config.DASHBOARD_MODE in ("api", "both") and ONION_HEADER not in request.headers


async def handle_system(request):
    if not serves_external_apis(request):
        raise web.HTTPNotFound()
    return web.json_response(host_facts.system_info(), headers={"Cache-Control": "no-store"})


def routes():
    return [web.get("/api/system", handle_system)]
