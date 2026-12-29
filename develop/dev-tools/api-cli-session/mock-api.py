#!/usr/bin/env python3
"""mock-api.py — 会话型 API 的本地假服务端，用于自测 api-cli-session.sh。

行为刻意贴近真实「Swagger + 表单登录 + CSRF + Session Cookie」的服务:
  GET  /login        -> 返回带隐藏 csrf_token 的登录表单, 并下发 csrf_token cookie
  POST /login        -> 校验 csrf_token / username / password, 成功下发 sessionid (302)
  GET  /api/orders   -> 需要有效 sessionid, 否则 401
  POST /api/orders   -> 需要有效 sessionid 且 X-CSRF-Token 命中, 否则 401 / 403

启动:  python3 mock-api.py            # 默认 127.0.0.1:8765
        PORT=9000 python3 mock-api.py  # 指定端口
账号:  username=demo  password=s3cret
"""
import json
import os
import secrets
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

USERNAME = os.environ.get("MOCK_USER", "demo")
PASSWORD = os.environ.get("MOCK_PASS", "s3cret")
PORT = int(os.environ.get("PORT", "8765"))

SESSIONS = {}   # sessionid -> username
CSRF = {}       # csrf_token -> True


class Handler(BaseHTTPRequestHandler):
    server_version = "MockAPI/1.0"

    # ---------- helpers ----------
    def _cookies(self):
        raw = self.headers.get("Cookie", "")
        out = {}
        for part in raw.split(";"):
            if "=" in part:
                k, v = part.split("=", 1)
                out[k.strip()] = v.strip()
        return out

    def _send(self, code, body=b"", ctype="application/json", extra_headers=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in (extra_headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if body:
            self.wfile.write(body)

    def _json(self, code, obj, extra_headers=None):
        self._send(code, json.dumps(obj).encode(), "application/json", extra_headers)

    def log_message(self, fmt, *args):
        print("%s - %s" % (self.address_string(), fmt % args))

    # ---------- routes ----------
    def do_GET(self):
        path = urlparse(self.path).path.rstrip("/") or "/"

        if path == "/login":
            token = "csrf-" + secrets.token_hex(8)
            CSRF[token] = True
            html = (
                "<html><body><form method=\"post\" action=\"/login\">"
                "<input type=\"hidden\" name=\"csrf_token\" value=\"" + token + "\">"
                "<input name=\"username\"><input name=\"password\" type=\"password\">"
                "<button type=\"submit\">Login</button></form></body></html>"
            ).encode()
            self._send(200, html, "text/html; charset=utf-8",
                       {"Set-Cookie": "csrf_token=%s; Path=/" % token})
            return

        if path == "/api/orders":
            if self._cookies().get("sessionid") not in SESSIONS:
                self._json(401, {"error": "unauthorized"})
                return
            self._json(200, {"orders": [{"id": 1, "item": "widget"}]})
            return

        self._json(404, {"error": "not found"})

    def do_POST(self):
        path = urlparse(self.path).path.rstrip("/") or "/"
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length).decode() if length else ""

        if path == "/login":
            form = {k: v[0] for k, v in parse_qs(raw).items()}
            if form.get("csrf_token") not in CSRF:
                self._json(403, {"error": "bad csrf token"})
                return
            if form.get("username") != USERNAME or form.get("password") != PASSWORD:
                self._json(401, {"error": "bad credentials"})
                return
            sid = "sess-" + secrets.token_hex(8)
            SESSIONS[sid] = form.get("username")
            self._send(302, b"", "text/plain",
                       {"Set-Cookie": "sessionid=%s; Path=/; HttpOnly" % sid,
                        "Location": "/api/orders"})
            return

        if path == "/api/orders":
            if self._cookies().get("sessionid") not in SESSIONS:
                self._json(401, {"error": "unauthorized"})
                return
            token = self.headers.get("X-CSRF-Token", "")
            if token not in CSRF:
                self._json(403, {"error": "csrf mismatch"})
                return
            self._json(200, {"created": True})
            return

        self._json(404, {"error": "not found"})


if __name__ == "__main__":
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    print("mock API listening on http://127.0.0.1:%d  (user=%s)" % (PORT, USERNAME))
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        srv.server_close()
