"""Run Dayline's opt-in two-server isolation test with two disposable local OpenTodo servers.

Usage on macOS: python3 scripts/qa/multi_server_loopback.py /path/to/verified/opentodo
Pass a trusted executable, never a server URL. No existing server or user data is needed.
To test two releases together, pass the older executable first and --second-binary PATH for
the newer release. Only the second disposable copy will be upgraded.

One server is seeded and stopped, and its data directory is copied. Both copies then run at the
same time on 127.0.0.1, on different ports, so user and task IDs really are identical on the two.
API tokens are created after the copy: each server knows only its own. The Swift test signs in
to both, queues offline edits, reopens the accounts and reconnects one after the other.
It also checks an offline Quick Add and completion on a second client, then revokes one token.
A second test keeps one account open and checks the other one, which is not (issue #60): tasks from
Siri and the share sheet with reminders off, also once their workspace is deleted and before Dayline
has heard of that, one plan for the time reminders of both with identical IDs and times, hidden
titles, the notification buttons, a shared project whose owner removes the account, and a revoked
token. Its notification centre is in memory.
With --recurrence, server A runs a day ahead of the client calendar for completion and skip.
They repair a split across a two-year interval, then recover a lost completion reply for a split weekly series and an annual one.
No token, cookie or password is printed. The servers and their data are removed.
"""

import argparse
import contextlib
import http.cookiejar
import json
import os
from pathlib import Path
import secrets
import shutil
import socket
import subprocess
import tempfile
import time
import urllib.parse
import urllib.request


ROOT = Path(__file__).resolve().parents[2]
HOST = "127.0.0.1"
FIXTURE_VARIABLE = "DAYLINE_MULTI_SERVER_FIXTURE"
SEEDED_TITLE = "Seeded on both servers"


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


class Browser:
    """The synthetic owner's cookie session. It works on both copies of the seeded server."""

    def __init__(self):
        self.cookies = http.cookiejar.CookieJar()
        self.client = urllib.request.build_opener(
            urllib.request.ProxyHandler({}), NoRedirect, urllib.request.HTTPCookieProcessor(self.cookies),
        )

    def request(self, port, method, path, body=None, status=200):
        base = f"http://{HOST}:{port}"
        request = urllib.request.Request(
            f"{base}/api/v1/{path}", method=method, data=None if body is None else json.dumps(body).encode(),
            headers={"Origin": base, "Content-Type": "application/json"},
        )
        with self.client.open(request, timeout=10) as response:
            if response.status != status:
                raise RuntimeError(f"Unexpected status {response.status} for {method} {path}")
            return json.load(response)

    def cookie_header(self):
        return "; ".join(f"{cookie.name}={cookie.value}" for cookie in self.cookies)


def free_ports(count):
    """Distinct free loopback ports: all are held until every one is known."""
    with contextlib.ExitStack() as held:
        sockets = [held.enter_context(socket.socket()) for _ in range(count)]
        for sock in sockets:
            sock.bind((HOST, 0))
        return [sock.getsockname()[1] for sock in sockets]


def stop(server):
    if server.poll() is None:
        server.terminate()
        try:
            server.wait(timeout=10)
        except subprocess.TimeoutExpired:
            server.kill()
            server.wait()


@contextlib.contextmanager
def serving(binary, home, port, setup, timezone=None):
    """One disposable server with its own home and data directory, bound to loopback only."""
    address = f"{HOST}:{port}"
    # No inherited OpenTodo settings, host paths, proxy or cloud credentials.
    environment = {
        "HOME": str(home), "OPENTODO_DATA_DIR": str(home / "data"),
        "OPENTODO_ADDR": address, "OPENTODO_BASE_URL": "http://" + address,
        "OPENTODO_SETUP_TOKEN": setup, "OPENTODO_ALLOW_SIGNUP": "false",
        "OPENTODO_BACKUP_SCHEDULE": "off",
    }
    if timezone:
        environment["TZ"] = timezone
    server = subprocess.Popen(
        [str(binary)], cwd=home, env=environment, stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    try:
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            if server.poll() is not None:
                raise RuntimeError("A disposable server exited during startup")
            try:
                with socket.create_connection((HOST, port), timeout=0.25):
                    break
            except OSError:
                time.sleep(0.1)
        else:
            raise TimeoutError("A disposable server did not start")
        # The port could have been taken by another process while ours was failing to bind.
        time.sleep(0.2)
        if server.poll() is not None:
            raise RuntimeError("A disposable server exited after startup")
        yield server
    finally:
        stop(server)


def seed(browser, port, setup):
    """The account and the task that exist, with the same IDs, on both copies."""
    registration = browser.request(port, "POST", "auth/register", {
        "email": "owner@example.test", "name": "Synthetic Owner",
        "password": secrets.token_urlsafe(32), "setupToken": setup,
    }, status=201)
    task = browser.request(port, "POST", "tasks", {"title": SEEDED_TITLE}, status=201)
    return registration["user"]["id"], task["id"]


def token_ids(browser, port):
    """Token IDs by name. The list may be bare or wrapped in an object."""
    listed = browser.request(port, "GET", "tokens")
    if isinstance(listed, dict):
        listed = next((value for value in listed.values() if isinstance(value, list)), [])
    return {token["name"]: token["id"] for token in listed}


def provision(browser, port):
    """Tokens of one server, created after the copy, so the other server refuses them."""
    def token(name):
        return browser.request(port, "POST", "tokens", {"name": name, "scope": "full"}, status=201)["secret"]

    created = {
        "port": port,
        "token": token("Dayline"),
        "renewalToken": token("Dayline renewal"),
        "auditToken": token("Audit"),
        "captureToken": token("Dayline capture"),
    }
    ids = token_ids(browser, port)
    created["tokenID"] = ids["Dayline"]
    created["captureTokenID"] = ids["Dayline capture"]
    created["cookie"] = browser.cookie_header()
    return created


def share(owner, port):
    """A project of a second user that the synthetic owner may edit, and that user's session."""
    email = "peer@example.test"
    # Sign-up is closed: an invitation to a project of the owner admits the second user.
    door = owner.request(port, "POST", "projects", {"name": "Invitation"}, status=201)["id"]
    invite = owner.request(
        port, "POST", f"projects/{door}/invites", {"role": "editor", "email": email, "send": False}, status=201)
    peer = Browser()
    peer.request(port, "POST", "auth/register", {
        "email": email, "name": "Synthetic Peer", "password": secrets.token_urlsafe(32),
        "projectInvite": urllib.parse.urlsplit(invite["link"]).path.rstrip("/").rsplit("/", 1)[-1],
    }, status=201)
    project = peer.request(port, "POST", "projects", {"name": "Shared"}, status=201)["id"]
    # They share a project already, so the owner is a member at once.
    peer.request(
        port, "POST", f"projects/{project}/members", {"email": "owner@example.test", "role": "editor"}, status=201)
    return {"sharedProject": project, "peerCookie": peer.cookie_header()}


def run(binary, folder, skip_build, second_binary=None, recurrence=False):
    setup = secrets.token_urlsafe(32)
    browser = Browser()
    ports = free_ports(2)
    homes = [folder / "a", folder / "b"]
    homes[0].mkdir()
    with serving(binary, homes[0], ports[0], setup) as server:
        user, task = seed(browser, ports[0], setup)
        stop(server)
    # Copied only while stopped, so the copy is a consistent database.
    shutil.copytree(homes[0], homes[1])

    zone = "Pacific/Kiritimati" if recurrence else None
    with serving(binary, homes[0], ports[0], setup, zone), serving(second_binary or binary, homes[1], ports[1], setup):
        versions = [browser.request(port, "GET", "health").get("version") for port in ports]
        print(f"Two disposable OpenTodo servers are running (versions {versions[0]} and {versions[1]}).")
        series = relative_series = root = piece = long_root = long_piece = None
        if recurrence:
            series = browser.request(ports[0], "POST", "tasks", {
                "title": "Annual check", "due": {"date": "2031-03-20"}, "recurrence": "every year",
            }, status=201)["id"]
            relative_series = browser.request(ports[0], "POST", "tasks", {
                "title": "After completion", "due": {"date": "2031-03-20"},
                "recurrence": "every 2 days after completion",
            }, status=201)["id"]
            root = browser.request(ports[0], "POST", "tasks", {
                "title": "Original series", "due": {"date": "2031-03-23"},
                "recurrence": "every week until 2031-03-23",
            }, status=201)["id"]
            piece = browser.request(ports[0], "POST", "tasks", {
                "title": "Later piece", "due": {"date": "2031-03-23"}, "recurrence": "every week",
            }, status=201)["id"]
            long_root = browser.request(ports[0], "POST", "tasks", {
                "title": "Original inspection", "due": {"date": "2031-03-23"},
                "recurrence": "every 2 years until 2031-03-23",
            }, status=201)["id"]
            long_piece = browser.request(ports[0], "POST", "tasks", {
                "title": "Later inspection", "due": {"date": "2031-03-23"}, "recurrence": "every 2 years",
            }, status=201)["id"]
            if not all((series, relative_series, root, piece, long_root, long_piece)):
                raise RuntimeError("The test series was not created")
        # Only on A, beside its default workspace: new tasks go to its Inbox while B is open.
        workspace = browser.request(ports[0], "POST", "workspaces", {"name": "Side"}, status=201)["id"]
        fixture = folder / "fixture.json"
        with fixture.open("x", encoding="utf-8") as handle:
            os.fchmod(handle.fileno(), 0o600)
            json.dump({
                "user": user, "task": task, "title": SEEDED_TITLE, "series": series,
                "relativeSeries": relative_series, "root": root, "piece": piece,
                "longRoot": long_root, "longPiece": long_piece, "workspace": workspace, **share(browser, ports[0]),
                "a": provision(browser, ports[0]), "b": provision(browser, ports[1]),
            }, handle)
        command = [
            "swift", "test", "--package-path", str(ROOT / "Packages/OpenTodoKit"),
            "--filter", "MultiServerLoopbackTests", "--disable-automatic-resolution",
            "--jobs", "4", "-Xswiftc", "-gnone",
        ]
        if skip_build:
            command.append("--skip-build")
        subprocess.run(
            command, cwd=ROOT, check=True, timeout=1200, env=dict(os.environ, **{FIXTURE_VARIABLE: str(fixture)}),
        )
        # Distinguishes success from a skipped suite or a filter that matches no test.
        results = {
            "fixture.json.result": b"passed-with-split-series" if recurrence else b"passed",
            "fixture.json.closed-account.result": b"passed",
        }
        for name, expected in results.items():
            result = folder / name
            if not result.is_file() or result.read_bytes() != expected:
                raise RuntimeError("The Swift tests did not complete the two-server run")
        print("Two-server isolation, offline Quick Add and completion, reconnect and token revocation passed.")
        print("Capture and sharing into the workspace of an account that is not open, and reminders of both, passed.")
        print("A deleted default workspace, hidden titles and removed access to a shared task passed.")
        print("Capture and sharing after an unheard deletion of their workspace, online and offline, passed.")
        if recurrence:
            print("Weekly and biennial split repairs, leap-year projection, lost reply, retry, Undo, and cross-zone skip and completion passed.")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--second-binary", type=Path, help="Trusted newer executable for the second copy")
    parser.add_argument("--recurrence", action="store_true", help="Also test occurrence actions on a current server")
    parser.add_argument("--skip-build", action="store_true", help="Use an already built test bundle")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="dayline-multi-server-") as directory:
        second = args.second_binary.resolve(strict=True) if args.second_binary else None
        run(args.binary.resolve(strict=True), Path(directory), args.skip_build, second, args.recurrence)


if __name__ == "__main__":
    main()
