"""A local HTTPS stand-in for the push relay. It never contacts Apple.

It follows OpenTodo's relay protocol 1 (internal/pushrelay/PROTOCOL.md at v1.34.0) from the
server's side: strict bodies, opaque handles and signed wakes. Every request is recorded, so a
test can see all that a relay would. What it "sends" is only appended to `delivered`.
"""

import base64
import hashlib
import hmac
import http.server
import json
import re
import secrets
import ssl
import threading
import time


DAY = 24 * 60 * 60
# The only two payloads a relay may send (internal/pushrelay/apns.go).
PAYLOADS = {
    "refresh": {"aps": {"content-available": 1}, "v": 1},
    "due": {
        "aps": {
            "alert": {"title-loc-key": "PUSH_DUE_TITLE", "loc-key": "PUSH_DUE_BODY"},
            "mutable-content": 1, "sound": "default", "category": "opentodo.reminder",
        },
        "v": 1,
    },
}


def unpadded(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def decoded(text):
    """Base64url without padding, or None."""
    if not isinstance(text, str) or not re.fullmatch(r"[A-Za-z0-9_-]+", text):
        return None
    try:
        return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))
    except ValueError:
        return None


def signature(key, kind, stamp, handle):
    text = f"opentodo-push-relay/1\n{kind}\n{stamp}\n{handle}"
    return unpadded(hmac.new(key, text.encode(), hashlib.sha256).digest())


def strict_object(raw, fields):
    """The JSON object in raw, or None unless it has exactly these fields, each once."""
    def pairs(items):
        if len({name for name, _ in items}) != len(items):
            raise ValueError("a field given twice")
        return dict(items)

    try:
        body = json.loads(raw, object_pairs_hook=pairs)
    except ValueError:
        return None
    return body if isinstance(body, dict) and set(body) == fields else None


class StubRelay:
    def __init__(self, certificate, key):
        self.lock = threading.Lock()
        self.devices = {}     # handle -> token, environment, key, issued
        self.requests = []    # everything received: method, path, headers, raw body, answer
        self.delivered = []   # what Apple would have been asked to deliver
        self.handle_days = 30
        self.answers = {}     # path -> (status, body, headers), instead of the protocol's answer
        relay = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"
            timeout = 15

            def handle_one(self):
                raw = self.rfile.read(min(int(self.headers.get("Content-Length") or 0), 4097))
                with relay.lock:
                    status, body, headers = relay.answer(self.command, self.path, raw)
                    relay.requests.append({
                        "method": self.command, "path": self.path, "headers": dict(self.headers.items()),
                        "raw": raw.decode("utf-8", "replace"), "status": status,
                    })
                data = b"" if body is None else json.dumps(body).encode()
                self.send_response(status)
                for name, value in {"Content-Type": "application/json", **headers}.items():
                    self.send_header(name, value)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            do_GET = do_POST = do_PUT = do_DELETE = handle_one

            def log_message(self, *_):
                pass

        class Server(http.server.ThreadingHTTPServer):
            daemon_threads = True

            def handle_error(self, *_):
                pass  # A client that refuses the certificate is an expected case.

        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        context.load_cert_chain(certificate, key)
        self.server = Server(("127.0.0.1", 0), Handler)
        # The handshake belongs to the connection's thread, not to the one that accepts.
        self.server.socket = context.wrap_socket(
            self.server.socket, server_side=True, do_handshake_on_connect=False)
        self.port = self.server.server_address[1]
        self.url = f"https://127.0.0.1:{self.port}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def close(self):
        self.server.shutdown()
        self.server.server_close()

    def answer(self, method, path, raw):
        if path in self.answers:
            return self.answers[path]
        route = {"/v1/register": ("POST", self.register), "/v1/wake": ("POST", self.wake),
                 "/v1/health": ("GET", lambda _: (200, {"protocol": 1}, {}))}.get(path)
        if route is None:
            return 404, {"error": "not-found"}, {}
        if method != route[0]:
            return 405, {"error": "method"}, {}
        if len(raw) > 4096:
            return 400, {"error": "invalid"}, {}
        return route[1](raw)

    def register(self, raw):
        body = strict_object(raw, {"token", "environment", "wakeKey"})
        key = decoded(body["wakeKey"]) if body else None
        if (not body or key is None or len(key) != 32
                or not re.fullmatch(r"(?:[0-9a-fA-F]{2}){32,100}", str(body["token"]))
                or body["environment"] not in ("production", "development")):
            return 400, {"error": "invalid"}, {}
        handle, now = "h1." + unpadded(secrets.token_bytes(130)), int(time.time())
        self.devices[handle] = {"token": body["token"], "environment": body["environment"], "key": key, "issued": now}
        return 200, {"handle": handle, "expiresAt": now + self.handle_days * DAY}, {}

    def wake(self, raw):
        body = strict_object(raw, {"handle", "kind", "ts", "sig"})
        if not body or body["kind"] not in PAYLOADS or type(body["ts"]) is not int:
            return 400, {"error": "invalid"}, {}
        device = self.devices.get(body["handle"])
        if (device is None or abs(time.time() - body["ts"]) > 300 or not hmac.compare_digest(
                signature(device["key"], body["kind"], body["ts"], body["handle"]), str(body["sig"]))):
            return 401, {"error": "signature"}, {}
        self.delivered.append({"token": device["token"], "kind": body["kind"], "handle": body["handle"],
                               "at": time.time(), "payload": PAYLOADS[body["kind"]]})
        return 202, None, {}

    # What a test asks.

    def wakes(self, token, kind=None):
        with self.lock:
            return [wake for wake in self.delivered if wake["token"] == token and kind in (None, wake["kind"])]

    def count(self):
        with self.lock:
            return len(self.requests)
