"""Enkel TODO-lista med enbart standardbiblioteket. Ändra här, pusha, låt ArgoCD synka."""
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TITLE = os.environ.get("APP_TITLE", "TODO")
todos = [
    {"id": 1, "text": "Visa ArgoCD", "done": True},
    {"id": 2, "text": "Ändra koden i files/app.py", "done": False},
    {"id": 3, "text": "Pusha och se podden rullas", "done": False},
]
next_id = 4

with open(os.path.join(os.path.dirname(__file__), "index.html"), encoding="utf-8") as f:
    PAGE = f.read().replace("__TITLE__", TITLE)


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body, ctype="application/json"):
        data = body.encode() if isinstance(body, str) else body
        self.send_response(code)
        self.send_header("Content-Type", ctype + "; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(n) or b"{}")

    def do_GET(self):
        if self.path == "/api/todos":
            self._send(200, json.dumps(todos))
        elif self.path == "/healthz":
            self._send(200, "ok", "text/plain")
        else:
            self._send(200, PAGE, "text/html")

    def do_POST(self):
        global next_id
        if self.path != "/api/todos":
            return self._send(404, "{}")
        text = str(self._body().get("text", "")).strip()
        if not text:
            return self._send(400, '{"error":"text saknas"}')
        todo = {"id": next_id, "text": text, "done": False}
        next_id += 1
        todos.append(todo)
        self._send(201, json.dumps(todo))

    def do_PUT(self):  # växla klar/ej klar
        todo = self._find()
        if not todo:
            return self._send(404, "{}")
        todo["done"] = not todo["done"]
        self._send(200, json.dumps(todo))

    def do_DELETE(self):
        todo = self._find()
        if not todo:
            return self._send(404, "{}")
        todos.remove(todo)
        self._send(200, "{}")

    def _find(self):
        try:
            tid = int(self.path.rsplit("/", 1)[1])
        except ValueError:
            return None
        return next((t for t in todos if t["id"] == tid), None)

    def log_message(self, fmt, *args):
        print(self.address_string(), fmt % args, flush=True)


if __name__ == "__main__":
    print("Lyssnar på :8080", flush=True)
    ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
