import sys

from mining_dashboard.client.xmrig_proxy_client import XMRigProxyClient
from mining_dashboard.config.config import PROXY_API_PORT, PROXY_AUTH_TOKEN, PROXY_HOST
from mining_dashboard.helper import http

client = XMRigProxyClient(PROXY_HOST, PROXY_API_PORT, PROXY_AUTH_TOKEN)
url = client.base_url + "/1/workers"
try:
    response = http.bounded_request("GET", url, timeout=5, session=client.session)
except http.ResponseTooLarge:
    print("over-cap", http.MAX_RESPONSE_BYTES)
    sys.exit(3)
response.raise_for_status()
workers = response.json().get("workers")
if not isinstance(workers, list):
    print("workers-not-a-list")
    sys.exit(4)
print(len(response.content), len(workers), http.MAX_RESPONSE_BYTES)
