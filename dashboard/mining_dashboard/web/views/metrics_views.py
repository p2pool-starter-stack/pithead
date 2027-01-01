import logging

from aiohttp import web

from mining_dashboard.collector import host_facts
from mining_dashboard.service.host_resources import build_host_resources
from mining_dashboard.service.metrics import build_metrics, share_reject_pct
from mining_dashboard.web.views.prometheus import (
    CONTENT_TYPE,
    render_host_prometheus,
    render_prometheus,
)
from mining_dashboard.web.views.system_views import serves_external_apis

logger = logging.getLogger("WebServer")


async def handle_metrics(request):
    app = request.app
    data = app["latest_data"]
    state_mgr = app["state_manager"]
    try:
        data = data or {}
        metrics = build_metrics(data, state_mgr)
        disk_percent = (data.get("system", {}).get("disk", {}) or {}).get("percent", 0) or 0
        summary = data.get("proxy_summary", {}) or {}
        pool_local = (data.get("pool", {}) or {}).get("pool", {}) or {}
        body = render_prometheus(
            metrics,
            disk_percent,
            state_mgr.is_db_healthy(),
            reject_pct_1h=share_reject_pct(state_mgr.get_share_stats(), 3600),
            shares_accepted=summary.get("accepted", 0) or 0,
            shares_rejected=summary.get("rejected", 0) or 0,
            pool_blocks_found=pool_local.get("blocks_found", 0) or 0,
            snapshot_ts=data.get("timestamp", 0) or 0,
        )
        if serves_external_apis(request):
            samples = data.get("system", {}).get("host_resources", {})
            body += render_host_prometheus(
                build_host_resources(samples, []),
                host_facts.filesystems(),
                host_facts.network(),
                host_facts.uptime_seconds(),
            )
        response = web.Response(text=body)
        response.headers["Content-Type"] = CONTENT_TYPE
        return response
    except Exception:
        logger.exception("Error rendering Prometheus metrics")
        return web.Response(text="Failed to render metrics.", status=500, content_type="text/plain")
