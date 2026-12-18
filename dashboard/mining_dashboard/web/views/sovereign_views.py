from pathlib import Path

from aiohttp import web

from mining_dashboard.config import config
from mining_dashboard.web.views.views import get_shell_html

TEMPLATE = Path(__file__).resolve().parents[1] / "templates" / "sovereign.html"
HEADERS = {"Cache-Control": "no-store", "Content-Type": "text/html"}


def _sovereign():
    return web.FileResponse(TEMPLATE, headers=HEADERS)


def _legacy():
    return web.Response(text=get_shell_html(), content_type="text/html")


async def handle_index(request):
    if config.DASHBOARD_UI == "legacy":
        return _legacy()
    return _sovereign()


async def handle_sovereign(request):
    return _sovereign()


async def handle_legacy(request):
    return _legacy()
