import json
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith("/api/auth/basic"):
            authorization = self.headers.get("Authorization", "")
            request = urllib.request.Request(
                "http://127.0.0.1:8001/", headers={"Authorization": authorization}
            )
            try:
                urllib.request.urlopen(request, timeout=5).close()  # noqa: S310
            except urllib.error.HTTPError:
                self.send_response(401)
            else:
                self.send_response(204)
                self.send_header("X-Auth-User", "admin")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if self.path.startswith("/api/auth/check"):
            self.send_response(401)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        body = json.dumps({"actor": self.headers.get("X-Auth-User")}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_args):
        pass


HTTPServer(("127.0.0.1", 8000), Handler).serve_forever()
