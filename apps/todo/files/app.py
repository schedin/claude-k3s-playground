"""Minimal webbserver: serverar bara sidan. TODO-listan bor i webbläsaren (localStorage).
Ändra här eller i index.html, pusha, låt ArgoCD synka."""
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TITLE = os.environ.get("APP_TITLE", "TODO")
with open(os.path.join(os.path.dirname(__file__), "index.html"), encoding="utf-8") as f:
    PAGE = f.read().replace("__TITLE__", TITLE).encode()


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        body = b"ok" if self.path == "/healthz" else PAGE
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


print("Lyssnar på :8080", flush=True)
ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
