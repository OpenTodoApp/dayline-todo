"""Run Dayline's opt-in test of an owner's project after a server restore (issue #81).

Usage on macOS: python3 scripts/qa/owner_restore_loopback.py /path/to/verified/opentodo [...more versions]
Pass trusted executables, never a server URL. No existing server or user data is needed.

The Swift suite OwnerRestoreLoopbackTests drives real Dayline clients with databases on disk. For
each of its cases this launcher runs one disposable OpenTodo on 127.0.0.1 and does what Dayline
cannot do itself, whenever the test asks for it:
- start:   a new server with two synthetic accounts that share an unrelated project
- backup:  an archive made by the server's own backup route
- share:   the owner invites the member to a project, and the member accepts
- restore: stop the server, `opentodo restore` with that archive, start it again
- view:    what each account can reach, read with tokens and a device ID Dayline never sees
The kernel refuses every connection of the servers that does not stay on this machine.

The cases: the backup holds the project as the owner's private one, or does not have it at all. Then
it has to stay on the owner's devices, complete and unsent, also after the warning is dismissed on one
of them and after the same backup is restored again. In both, either the former member or the owner
syncs first. Without --skip-build the tests are built first.
No token or password is printed. The servers and their data are removed.
"""

import argparse
import http.cookiejar
import json
import os
from pathlib import Path
import secrets
import shutil
import signal
import socket
import subprocess
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid


ROOT = Path(__file__).resolve().parents[2]
HOST = "127.0.0.1"
FIXTURE_VARIABLE = "DAYLINE_OWNER_RESTORE_FIXTURE"
CASES = {"member-first", "owner-first", "not-in-backup-member-first", "not-in-backup-owner-first"}
SANDBOX = (
    '(version 1)(allow default)(deny network-outbound)'
    '(allow network-outbound (remote ip "localhost:*"))(allow network-outbound (remote unix-socket))'
    '(deny network-bind)(allow network-bind (local ip "localhost:*"))'
    '(deny network-inbound)(allow network-inbound (local ip "localhost:*"))'
)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


class Http:
    """Requests with an API token, or with the cookies of a web session."""

    def __init__(self, base, token=None):
        self.base, self.token = base, token
        self.client = urllib.request.build_opener(
            urllib.request.ProxyHandler({}), NoRedirect,
            urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()),
        )

    def answer(self, method, path, body=None):
        """Status and JSON of one request, whatever the status is."""
        headers = {"Origin": self.base, "Content-Type": "application/json"}
        if self.token:
            headers["Authorization"] = "Bearer " + self.token
        request = urllib.request.Request(
            f"{self.base}/api/v1/{path}", method=method, headers=headers,
            data=None if body is None else json.dumps(body).encode(),
        )
        try:
            with self.client.open(request, timeout=30) as response:
                status, raw = response.status, response.read()
        except urllib.error.HTTPError as error:
            status, raw = error.code, error.read()
        try:
            return status, json.loads(raw)
        except ValueError:
            return status, None

    def __call__(self, method, path, body=None):
        status, value = self.answer(method, path, body)
        if status not in (200, 201, 202):
            raise RuntimeError(f"Unexpected status {status} for {method} {path.split('/')[0]}")
        return value


class Account:
    def __init__(self, base, email, door):
        self.email = email
        self.session = Http(base)
        self.id = self.session("POST", "auth/register", {
            "email": email, "name": "Synthetic " + email.split("@")[0],
            "password": secrets.token_urlsafe(32), **door,
        })["user"]["id"]
        self.audit = Http(base, self.token("Audit"))

    def token(self, name):
        return self.session("POST", "tokens", {"name": name, "scope": "full"})["secret"]


def invitation(owner, project, email):
    link = owner.session("POST", f"projects/{project}/invites", {
        "role": "editor", "email": email, "send": False,
    })["link"]
    return urllib.parse.urlsplit(link).path.rstrip("/").rsplit("/", 1)[-1]


class World:
    """One disposable server, its two accounts and at most one backup."""

    def __init__(self, binary, folder):
        self.binary, self.folder = binary, folder
        self.server = self.archive = None
        with socket.socket() as sock:
            sock.bind((HOST, 0))
            self.port = sock.getsockname()[1]
        address = f"{HOST}:{self.port}"
        self.base = "http://" + address
        setup = secrets.token_urlsafe(32)
        # No inherited OpenTodo settings, host paths, proxy or cloud credentials.
        self.environment = {
            "HOME": str(folder), "OPENTODO_DATA_DIR": str(folder / "data"),
            "OPENTODO_ADDR": address, "OPENTODO_BASE_URL": self.base,
            "OPENTODO_SETUP_TOKEN": setup, "OPENTODO_ALLOW_SIGNUP": "false",
            "OPENTODO_BACKUP_SCHEDULE": "off", "OPENTODO_PUSH": "off",
        }
        self.launch()
        try:
            self.owner = Account(self.base, "owner@example.test", {"setupToken": setup})
            # Sign-up is closed. This project admits the member and stays shared throughout.
            self.common = self.owner.session("POST", "projects", {"name": "Shared before the backup"})["id"]
            code = invitation(self.owner, self.common, "member@example.test")
            self.member = Account(self.base, "member@example.test", {"projectInvite": code})
        except BaseException:
            self.stop()
            raise

    def command(self, *arguments):
        return ["/usr/bin/sandbox-exec", "-p", SANDBOX, str(self.binary), *map(str, arguments)]

    def launch(self):
        self.server = subprocess.Popen(
            self.command(), cwd=self.folder, env=self.environment, stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        try:
            deadline = time.monotonic() + 120
            while time.monotonic() < deadline:
                if self.server.poll() is not None:
                    raise RuntimeError("A disposable server exited during startup")
                try:
                    status, _ = Http(self.base).answer("GET", "health")
                    # Our process still has to run: another one could have taken the port.
                    if status == 200 and self.server.poll() is None:
                        return
                except OSError:
                    pass
                time.sleep(0.1)
            raise TimeoutError("A disposable server did not start")
        except BaseException:
            self.stop()
            raise

    def stop(self):
        if self.server.poll() is None:
            self.server.terminate()
            try:
                self.server.wait(timeout=30)
            except subprocess.TimeoutExpired:
                self.server.kill()
                self.server.wait()

    # What the Swift test asks for. Each returns the JSON of the answer.

    def start(self, _):
        def account(who, *devices):
            return {"id": who.id, "tokens": [who.token(device) for device in devices]}

        return {
            "port": self.port, "common": self.common,
            "owner": account(self.owner, "First device", "Second device"),
            "member": account(self.member, "Only device"),
        }

    def backup(self, _):
        self.owner.audit("POST", "backups/run", {})
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            last = self.owner.audit("GET", "backups").get("lastRun") or {}
            if last.get("status") == "failed":
                raise RuntimeError("The disposable backup failed")
            if last.get("status") == "succeeded":
                directory = (self.folder / "data" / "backups").resolve(strict=True)
                self.archive = (directory / last["archiveName"]).resolve(strict=True)
                if self.archive.parent != directory:
                    raise RuntimeError("Expected the archive in the disposable server's backup folder")
                shutil.copy2(self.archive, self.folder)  # For a second restore.
                return {}
            time.sleep(0.1)
        raise TimeoutError("The disposable server made no backup")

    def share(self, request):
        project = request["project"]
        code = invitation(self.owner, project, self.member.email)
        self.member.session("POST", f"project-invites/{code}/accept", {})
        return {}

    def restore(self, _):
        self.stop()
        if not self.archive.exists():  # An earlier restore replaced the folder it was in.
            self.archive.parent.mkdir(exist_ok=True)
            shutil.copy2(self.folder / self.archive.name, self.archive)
        subprocess.run(
            self.command("restore", "--data-dir", self.folder / "data", self.archive),
            cwd=self.folder, env=self.environment, stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True, timeout=120,
        )
        time.sleep(1)  # The database it keeps is named by the second. A restore in the same one would fail.
        self.launch()
        return {}

    def view(self, request):
        return {name: self.reach(account, request["project"], request["tasks"])
                for name, account in (("owner", self.owner), ("member", self.member))}

    def reach(self, account, project, tasks):
        """Everything the server gives this account, as a new installation would load it."""
        device, cursor, ops = "audit:" + str(uuid.uuid4()), 0, []
        while True:
            page = account.audit("POST", "sync", {"device": device, "cursor": cursor, "ops": []})
            ops += page["ops"]
            if not page["hasMore"]:
                break
            if page["cursor"] <= cursor:
                raise RuntimeError("The disposable server repeated a page")
            cursor = page["cursor"]
        # The winner rule of the sync contract: the later clock, then the higher device ID.
        winners = {}
        for op in ops:
            key = (op["entity"], op["entityId"], op["field"])
            if key not in winners or (op["ts"], op["device"]) > (winners[key]["ts"], winners[key]["device"]):
                winners[key] = op
        entities = {}
        for (kind, identifier, field), op in winners.items():
            entities.setdefault(kind, {}).setdefault(identifier, {})[field] = op["value"]
        status, members = account.audit.answer("GET", f"projects/{project}/members")
        return {
            "generation": page["generation"], "entities": entities, "ops": ops,
            "shared": [entry["projectId"] for entry in page.get("memberships") or []],
            "projectStatus": status,
            "projectRole": (members or {}).get("role") if status == 200 else None,
            "projectMembers": [entry["userId"] for entry in members["members"]] if status == 200 else [],
            "taskStatus": {task: account.audit.answer("GET", "tasks/" + task)[0] for task in tasks},
        }


class Desk:
    """Answers the requests the Swift test leaves in a folder, one after the other."""

    ACTIONS = {"start", "backup", "share", "restore", "view"}

    def __init__(self, binary, folder):
        self.binary, self.folder, self.worlds = binary, folder, {}
        self.box = folder / "requests"
        self.box.mkdir()

    def serve(self):
        for path in sorted(self.box.glob("*.request")):
            request = json.loads(path.read_text(encoding="utf-8"))
            path.unlink()
            try:
                answer = {"value": self.perform(request)}
            except Exception as error:  # The test reports it and stops the case.
                answer = {"error": f"{request.get('action')}: {type(error).__name__}: {error}"}
            draft = path.with_suffix(".draft")
            with draft.open("x", encoding="utf-8") as handle:
                os.fchmod(handle.fileno(), 0o600)  # The answer to "start" holds tokens.
                json.dump(answer, handle)
            draft.rename(path.with_suffix(".answer"))

    def perform(self, request):
        action, case = request["action"], request["case"]
        if action not in self.ACTIONS or case not in CASES:
            raise ValueError("Unknown request")
        if action == "start":
            if case in self.worlds:
                raise ValueError("This case is already running")
            home = self.folder / case
            home.mkdir()
            self.worlds[case] = World(self.binary, home)
        return getattr(self.worlds[case], action)(request)

    def close(self):
        for world in self.worlds.values():
            world.stop()


def stop_tests(swift):
    """End the test runner as well as SwiftPM before the servers and their data go."""
    if swift.poll() is None:
        try:
            os.killpg(swift.pid, signal.SIGTERM)
            swift.wait(timeout=30)
        except ProcessLookupError:
            pass
        except subprocess.TimeoutExpired:
            os.killpg(swift.pid, signal.SIGKILL)
            swift.wait()


def package_command(action, options):
    command = [
        "swift", *action, "--package-path", str(ROOT / "Packages/OpenTodoKit"),
        "--disable-automatic-resolution", "--jobs", str(options.jobs), "-Xswiftc", "-gnone",
    ]
    if options.scratch_path:
        command += ["--scratch-path", str(options.scratch_path)]
    return command


def test_environment(**extra):
    # Swift Testing reads its own SWT_ variables. A stray `S` or `SWT` must not reach it.
    inherited = {key: value for key, value in os.environ.items() if not "SWT_EXIT_TEST_ID".startswith(key)}
    return {**inherited, **extra}


def run(binary, folder, options):
    """Whether every case passed on this server version."""
    version = subprocess.run(
        [str(binary), "version"], env={"HOME": str(folder)}, stdin=subprocess.DEVNULL,
        capture_output=True, text=True, timeout=60,
    ).stdout.strip().splitlines()
    print(f"\n== {binary.name}: {version[0] if version else 'version unknown'}", flush=True)
    desk = Desk(binary, folder)
    fixture = folder / "fixture.json"
    fixture.write_text(json.dumps({"folder": str(folder)}), encoding="utf-8")
    command = package_command(["test", "--skip-build", "--filter", "OwnerRestoreLoopbackTests"], options)
    swift = subprocess.Popen(
        command, cwd=ROOT, env=test_environment(**{FIXTURE_VARIABLE: str(fixture)}), start_new_session=True)
    try:
        deadline = time.monotonic() + options.timeout
        while swift.poll() is None:
            if time.monotonic() > deadline:
                raise TimeoutError("The Swift tests did not finish in time")
            desk.serve()
            time.sleep(0.05)
    finally:
        stop_tests(swift)
        desk.close()
    # Distinguishes cases that ran to their end from a skipped suite or a filter that matches nothing.
    finished = {case for case in CASES if (folder / (case + ".finished")).is_file()}
    for case in sorted(CASES - finished):
        print(f"{case}: did not run to its end.")
    return swift.returncode == 0 and finished == CASES


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("binary", type=Path, nargs="+")
    parser.add_argument("--skip-build", action="store_true", help="Use an already built test bundle")
    parser.add_argument("--scratch-path", type=Path, help="SwiftPM build folder (default: the package's own)")
    parser.add_argument("--jobs", type=int, default=2, help="Parallel build jobs (default: 2)")
    parser.add_argument("--timeout", type=int, default=1800, help="Seconds for the tests of one version")
    options = parser.parse_args()
    binaries = [binary.resolve(strict=True) for binary in options.binary]
    if not options.skip_build:
        subprocess.run(package_command(["build", "--build-tests"], options), cwd=ROOT, env=test_environment(),
                       check=True)
    failed = []
    for binary in binaries:
        with tempfile.TemporaryDirectory(prefix="dayline-owner-restore-") as directory:
            if not run(binary, Path(directory).resolve(), options):
                failed.append(binary.name)
    if failed:
        raise SystemExit("An owner's project was not handled as required after the restore on: " + ", ".join(failed))
    print("The owner got the project back once, unsent changes included, and the former member nothing.")
    print("The project that the backup does not have stayed on the owner's devices and was not sent.")


if __name__ == "__main__":
    main()
