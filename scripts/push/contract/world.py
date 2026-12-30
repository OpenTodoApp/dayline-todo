"""A disposable OpenTodo 1.34.0, its synthetic people and the certificates of the stub relay."""

import base64
import hashlib
import http.cookiejar
import json
import os
from pathlib import Path
import platform
import secrets
import socket
import sqlite3
import subprocess
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid


# GitHub's digests of the v1.34.0 release files (commit bdb3190b60dcc1d21e438ae09ea1486bfb071ba3).
RELEASE = {
    "arm64": "fbe7d65c2e1e250a1b1c76e4bbdedbfcb2bd592a85c9b7fe5acecd8987157c54",
    "x86_64": "11e2103870431a7a042f76800baef1b1a731dc93386b55663e1fdbbcbe57a2c9",
}
HOST = "127.0.0.1"
# The kernel refuses the server every connection that does not stay on this machine.
SANDBOX = (
    '(version 1)(allow default)(deny network-outbound)'
    '(allow network-outbound (remote ip "localhost:*"))(allow network-outbound (remote unix-socket))'
    '(deny network-bind)(allow network-bind (local ip "localhost:*"))'
    '(deny network-inbound)(allow network-inbound (local ip "localhost:*"))'
)


def verified(path):
    binary = Path(path).resolve(strict=True)
    if platform.system() != "Darwin":
        raise SystemExit("This check needs macOS: it confines the server with sandbox-exec.")
    if hashlib.sha256(binary.read_bytes()).hexdigest() != RELEASE.get(platform.machine()):
        raise SystemExit("Not the pinned OpenTodo 1.34.0 release binary for this Mac.")
    return binary


def random_token():
    """32 random bytes as base64url without padding, the shape of a due token."""
    return base64.urlsafe_b64encode(secrets.token_bytes(32)).rstrip(b"=").decode()


class Authority:
    """A certificate authority that exists only in a temporary folder and is in no keychain."""

    def __init__(self, folder, name):
        self.folder, self.name = folder, name
        self.certificate = folder / f"{name}.pem"
        self.key = folder / f"{name}.key"
        config = folder / f"{name}.cnf"
        config.write_text("[req]\ndistinguished_name=dn\nx509_extensions=ca\nprompt=no\n"
                          f"[dn]\nCN=Dayline push contract {name}\n"
                          "[ca]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign\n")
        self.openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "2",
                     "-config", config, "-keyout", self.key, "-out", self.certificate)

    def openssl(self, *arguments):
        subprocess.run(["/usr/bin/openssl", *map(str, arguments)], check=True, stdin=subprocess.DEVNULL,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)

    def issue(self, name, address):
        """Certificate and key for a server at this address, such as IP:127.0.0.1."""
        certificate, key, request, extensions = (
            self.folder / f"{self.name}-{name}.{end}" for end in ("pem", "key", "csr", "ext"))
        extensions.write_text(f"subjectAltName={address}\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n")
        self.openssl("req", "-new", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=stub relay",
                     "-keyout", key, "-out", request)
        self.openssl("x509", "-req", "-in", request, "-CA", self.certificate, "-CAkey", self.key,
                     "-set_serial", secrets.randbits(63), "-sha256", "-days", "2",
                     "-extfile", extensions, "-out", certificate)
        return certificate, key


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


class Client:
    """One HTTP client: a web session with its own cookies, or a bearer token."""

    def __init__(self, base, bearer=None):
        self.base, self.bearer, self.cookies = base, bearer, http.cookiejar.CookieJar()
        self.opener = urllib.request.build_opener(
            urllib.request.ProxyHandler({}), NoRedirect, urllib.request.HTTPCookieProcessor(self.cookies))

    def __call__(self, method, path, body=None, origin=True, content=True):
        """Status, JSON and headers. origin: True for the server's own, None to leave it out."""
        headers = {"Accept": "application/json"}
        if body is not None and content:
            headers["Content-Type"] = "application/json"
        if self.bearer:
            headers["Authorization"] = "Bearer " + self.bearer
        elif origin:
            headers["Origin"] = self.base if origin is True else origin
        url = self.base + (path if path.startswith("/") else "/api/v1/" + path)
        request = urllib.request.Request(
            url, method=method, headers=headers, data=None if body is None else json.dumps(body).encode())
        try:
            with self.opener.open(request, timeout=30) as response:
                status, raw, got = response.status, response.read(), response.headers
        except urllib.error.HTTPError as error:
            status, raw, got = error.code, error.read(), error.headers
        try:
            return status, json.loads(raw), got
        except ValueError:
            return status, None, got

    def must(self, method, path, body=None):
        status, value, _ = self(method, path, body)
        if status not in (200, 201, 204):
            raise RuntimeError(f"{method} {path.split('?')[0]} answered {status}: {code(value)}")
        return value

    def cookie(self):
        return next(item for item in self.cookies if item.name == "opentodo_session")


def code(value):
    """The error code in an answer of OpenTodo."""
    error = value.get("error") if isinstance(value, dict) else None
    return error.get("code") if isinstance(error, dict) else error


class Person:
    def __init__(self, base, email, door):
        self.base, self.email, self.password = base, email, secrets.token_urlsafe(24)
        self.web = Client(base)
        self.id = self.web.must("POST", "auth/register", {
            "email": email, "name": "Synthetic person", "password": self.password, **door})["user"]["id"]

    def sign_in(self):
        """A new web session, made only because this person typed their password."""
        session = Client(self.base)
        session.must("POST", "auth/login", {"email": self.email, "password": self.password})
        return session

    def api(self, scope="full"):
        return Client(self.base, self.web.must("POST", "tokens", {"name": "Dayline", "scope": scope})["secret"])


class Server:
    def __init__(self, binary, folder, trust, **settings):
        self.folder, self.people, self.seen, self.lock = folder, 0, set(), threading.Lock()
        folder.mkdir()
        with socket.socket() as sock:
            sock.bind((HOST, 0))
            port = sock.getsockname()[1]
        self.base, setup = f"http://{HOST}:{port}", secrets.token_urlsafe(32)
        # Nothing is inherited: no OpenTodo settings, proxies or credentials.
        # Go verifies the relay's certificate as always, but against this one authority instead of
        # the Mac's. Go 1.27 does that for SSL_CERT_FILE by default. This release was built with
        # the older default, so GODEBUG names it. No keychain is changed.
        environment = {
            "HOME": str(folder), "OPENTODO_DATA_DIR": str(folder / "data"),
            "OPENTODO_ADDR": f"{HOST}:{port}", "OPENTODO_BASE_URL": self.base,
            "OPENTODO_SETUP_TOKEN": setup, "OPENTODO_ALLOW_SIGNUP": "false",
            "OPENTODO_BACKUP_SCHEDULE": "off", "SSL_CERT_FILE": str(trust),
            "GODEBUG": "x509sslcertoverrideplatform=1", **settings,
        }
        self.log = (folder / "server.log").open("wb")
        self.process = subprocess.Popen(
            ["/usr/bin/nice", "-n", "18", "/usr/bin/sandbox-exec", "-p", SANDBOX, str(binary)],
            cwd=folder, env=environment, stdin=subprocess.DEVNULL, stdout=self.log, stderr=self.log)
        try:
            self.wait()
            self.owner = Person(self.base, "owner@example.test", {"setupToken": setup})
        except BaseException:
            self.stop()
            raise

    def wait(self):
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            if self.process.poll() is not None:
                raise RuntimeError("The disposable server exited during startup")
            try:
                if Client(self.base)("GET", "health")[0] == 200 and self.process.poll() is None:
                    return
            except OSError:
                pass
            time.sleep(0.1)
        raise TimeoutError("The disposable server did not start")

    def stop(self):
        if self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(timeout=20)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
        self.log.close()

    def person(self):
        """A normal member. Sign-up stays closed: a project of the owner invites them."""
        with self.lock:
            self.people += 1
            number = self.people
        email = f"member{number}@example.test"
        project = self.owner.web.must("POST", "projects", {"name": f"Shared {number}"})["id"]
        link = self.owner.web.must("POST", f"projects/{project}/invites", {
            "role": "editor", "email": email, "send": False})["link"]
        invite = urllib.parse.urlsplit(link).path.rstrip("/").rsplit("/", 1)[-1]
        person = Person(self.base, email, {"projectInvite": invite})
        self.seen |= {email, person.id}
        return person

    def database(self, statement, *arguments):
        """The instance's own file. Only to look, and to let a session run out."""
        with sqlite3.connect(str(next((self.folder / "data").glob("*.db"))), timeout=20) as db:
            return db.execute(statement, arguments).fetchall()


class Device:
    """What Dayline's sync does for one installation, with an API token as today."""

    def __init__(self, person, name=None):
        self.api = person.api()
        self.name = name or "opentodo-apple:" + str(uuid.uuid4())

    def sync(self, ops=()):
        cursor, ops = 0, list(ops)
        while True:
            page = self.api.must("POST", "sync", {"device": self.name, "cursor": cursor, "ops": ops})
            if page.get("rejected"):
                raise RuntimeError(f"The server rejected a change: {page['rejected']}")
            cursor, ops = page["cursor"], []
            if not page["hasMore"]:
                return cursor

    def write(self, entity, identifier, **fields):
        now = int(time.time() * 1000)
        return self.sync({"id": str(uuid.uuid4()), "entity": entity, "entityId": identifier, "field": field,
                          "value": value, "ts": now, "device": self.name} for field, value in fields.items())

    def remind(self, title, fire_at):
        """A task with one reminder. Returns the IDs and the cursor that contains both."""
        task, reminder, now = str(uuid.uuid4()), str(uuid.uuid4()), int(time.time() * 1000)
        self.write("task", task, title=title, project_id=None, created_at=now, completed_at=None, deleted_at=None)
        cursor = self.write("reminder", reminder, task_id=task, fire_at=fire_at, created_at=now, deleted_at=None)
        return task, reminder, cursor
