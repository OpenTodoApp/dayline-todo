"""Run Dayline's opt-in encrypted sync test with a disposable local OpenTodo.

Usage on macOS: python3 scripts/qa/encrypted_loopback.py /path/to/verified/opentodo
Pass a trusted executable, never a server URL. No existing server or user data is needed.

With Node (found on PATH or given with --node), a browser-compatible client written against
standard WebCrypto (encrypted_loopback_webcrypto.mjs) first checks the upstream vectors, then
seals a synthetic task that Dayline must open, and finally opens Dayline's sealed revision.
The Swift test also loses one upload's answer, retries it, and resolves an offline conflict.
It moves a task with a subtask between two shared projects and back, after declining the
question and cancelling the move once each. The project owner and a second client check it.
Pass --playwright-core /path/to/playwright-core to use the bundled web UI as the other
editor in that conflict. This requires an already installed matching Chromium.
Pass --restore instead to test recovery after restoring a local backup. Only the server
and data directory created for this invocation are used. Node prepares a recurring task after the backup.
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
import urllib.parse
import urllib.request
import uuid


ROOT = Path(__file__).resolve().parents[2]
# Public, synthetic WebCrypto record from EncryptionTests at the production iteration count.
RECORD = {
    "version": 1,
    "kdf": 1,
    "iterations": 600000,
    "salt": "EBESExQVFhcYGRobHB0eHw",
    "wrappedByPassphrase": "jXCLEQv9tWytDNF5q8chmKuRFrlJooWCDwHCRApYsdC2hfTS2-wQDg",
    "wrappedByRecovery": "LCFihcp0aqAZBq7Cl9C3ZQbzk03iDPjbEPS6-nUmlKdywd1DzgriFw",
}
# The public synthetic passphrase of RECORD, decomposed on purpose (both sides apply NFC).
PASSPHRASE = "Dayline cafe\u0301 \U0001F50F"
WEBCRYPTO = Path(__file__).resolve().with_name("encrypted_loopback_webcrypto.mjs")
VECTORS = ROOT / "Packages/OpenTodoKit/Tests/OpenTodoAPITests/Fixtures/e2ee.json"


def webcrypto(node, folder, *args, request=None):
    """Run the helper with no inherited environment. Values travel over stdin and stdout."""
    result = subprocess.run(
        [str(node), "--no-warnings", str(WEBCRYPTO), *args], cwd=folder, env={"HOME": str(folder)},
        input=None if request is None else json.dumps(request), capture_output=True, text=True, timeout=120,
    )
    if result.returncode != 0:
        raise RuntimeError("WebCrypto helper failed: " + result.stderr.strip()[-200:])
    return json.loads(result.stdout)


def browser_task(node, folder, recurring=False):
    """A personal task as a WebCrypto client creates it: title v1, notes v2."""
    record = folder / "record.json"
    with record.open("x", encoding="utf-8") as handle:
        json.dump(RECORD, handle)
    checked = webcrypto(node, folder, "selftest", str(VECTORS), str(record))["checked"]
    print(f"WebCrypto helper reproduced {checked} upstream checks.")
    task = str(uuid.uuid4())
    title = "Browser synthetic title " + secrets.token_hex(8)
    notes = "Browser synthetic note \u00e9 " + secrets.token_hex(8)
    device = "browser-qa-" + secrets.token_hex(8)
    ts = int(time.time() * 1000)
    fields = [
        ("title", title, "v1"), ("description", notes, "v2"), ("project_id", None, None),
        ("parent_id", None, None), ("created_at", ts, None), ("completed_at", None, None),
        ("deleted_at", None, None),
    ]
    if recurring:
        fields.extend([("due", {"date": "2032-03-15"}, None), ("recurrence", "every day", None)])
    ops = []
    for field, value, sealing in fields:
        op = {"id": str(uuid.uuid4()), "entity": "task", "entityId": task, "field": field,
              "value": value, "ts": ts, "device": device}
        if sealing:
            op["seal"] = sealing
        ops.append(op)
    sealed = webcrypto(node, folder, "seal", request={"record": RECORD, "passphrase": PASSPHRASE, "ops": ops})
    wire = json.dumps(sealed)
    if title in wire or notes in wire:
        raise RuntimeError("The browser client leaked plaintext")
    return {"task": task, "title": title, "notes": notes, "device": device, "ops": sealed["ops"],
            "revisedTitle": "Dayline revision " + secrets.token_hex(8)}


def check_browser_reply(node, folder, web):
    served = (folder / "fixture.json.served").read_text(encoding="utf-8")
    if any(secret in served for secret in (web["title"], web["notes"], web["revisedTitle"])):
        raise RuntimeError("The server returned private plaintext")
    result = webcrypto(node, folder, "open", request={
        "record": RECORD, "passphrase": PASSPHRASE, "entityId": web["task"], "ops": json.loads(served),
        "expected": {"title": web["revisedTitle"], "description": web["notes"]},
    })
    if result["formats"] != {"title": "enc:v1", "description": "enc:v2"}:
        raise RuntimeError("Unexpected envelope formats from the server")
    print(f"WebCrypto opened {result['opened']} sealed values written by Dayline and the browser.")


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def session(base):
    client = urllib.request.build_opener(
        urllib.request.ProxyHandler({}), NoRedirect,
        urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()),
    )

    def create(path, body, method="POST", expected=201):
        request = urllib.request.Request(
            base + "/api/v1/" + path, method=method, data=json.dumps(body).encode(),
            headers={"Origin": base, "Content-Type": "application/json"},
        )
        with client.open(request, timeout=10) as response:
            if response.status != expected:
                raise RuntimeError(f"Expected HTTP {expected} for fixture setup")
            return json.load(response)

    return create


def provision(owner, create, setup, password, restore=False):
    owner("auth/register", {
        "email": "owner@example.test", "name": "Project Owner",
        "password": secrets.token_urlsafe(32), "setupToken": setup,
    })
    project = owner("projects", {"name": "Synthetic shared project"})["id"]
    original = {"title": "Shared original", "project_id": project}
    if restore:
        original["description"] = "Original shared note"
    task = owner("tasks", original)["id"]
    tree = owner("tasks", {"title": "Shared parent", "project_id": project})["id"]
    child = owner("tasks", {"title": "Shared child", "project_id": project, "parent_id": tree})["id"]
    invite = owner(f"projects/{project}/invites", {
        "role": "editor", "email": "dayline@example.test", "send": False,
    })
    link = urllib.parse.urlsplit(invite["link"])
    code = link.path.rstrip("/").rsplit("/", 1)[-1]
    registration = create("auth/register", {
        "email": "dayline@example.test", "name": "Dayline Test",
        "password": password, "projectInvite": code,
    })
    create("encryption/keys", RECORD, "PUT")
    def token(name):
        return create("tokens", {"name": name, "scope": "full"})["secret"]

    return {
        "ownerToken": owner("tokens", {"name": "Dayline owner", "scope": "full"})["secret"],
        "sharedTask": task,
        "tree": tree,
        "child": child,
        "sharedProject": project,
        "user": registration["user"]["id"],
        "firstToken": token("Dayline first client"),
        "secondToken": token("Dayline second client"),
    }


def provision_move(owner, member, source):
    """A task with a subtask in the shared project `source`, and a second one it can move to."""
    project = owner("projects", {"name": "Synthetic second project"})["id"]
    invite = owner(f"projects/{project}/invites", {
        "role": "editor", "email": "dayline@example.test", "send": False,
    })
    code = urllib.parse.urlsplit(invite["link"]).path.rstrip("/").rsplit("/", 1)[-1]
    member(f"project-invites/{code}/accept", {}, expected=200)
    task = owner("tasks", {
        "title": "Moved parent", "description": "Moved shared note", "project_id": source,
    })["id"]
    child = owner("tasks", {"title": "Moved child", "project_id": source, "parent_id": task})["id"]
    return {"moveProject": project, "moveTask": task, "moveChild": child}


def with_checkpoint(command, env, request, change):
    """Run a separate action while Swift waits with a local change queued."""
    with subprocess.Popen(command, cwd=ROOT, env=env, start_new_session=True) as swift:
        try:
            deadline = time.monotonic() + 1200
            while not request.is_file():
                if swift.poll() is not None:
                    raise RuntimeError("The Swift test ended before the external change")
                if time.monotonic() > deadline:
                    raise TimeoutError("Timed out waiting for the test checkpoint")
                time.sleep(0.1)
            change()
            if swift.wait(timeout=120):
                raise RuntimeError("The Swift test failed after the external change")
        finally:
            if swift.poll() is None:
                # Stop the test runner as well as SwiftPM before removing the fixture.
                try:
                    os.killpg(swift.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass


def with_web_ui(command, env, node, playwright, folder, base, password):
    """Wait for Dayline's offline edit, then make the newer title edit in OpenTodo."""
    request = folder / "fixture.json.edit"

    def browser(phase):
        data = dict(phase=phase, base=base, password=password, phrase=PASSPHRASE,
                    edit=json.loads(request.read_text(encoding="utf-8")))
        browser_env = {"HOME": str(folder), "TMPDIR": str(folder), "PATH": os.defpath}
        # Use the caller's installed browser binaries, never their browser profile.
        browser_env["PLAYWRIGHT_BROWSERS_PATH"] = os.environ.get(
            "PLAYWRIGHT_BROWSERS_PATH", str(Path.home() / "Library/Caches/ms-playwright"))
        subprocess.run(
            [node, Path(__file__).with_name("encrypted_loopback_ui.cjs"), playwright],
            input=json.dumps(data).encode(), cwd=folder, env=browser_env, check=True, timeout=75,
        )

    def edit_title():
        browser("edit")
        (folder / "fixture.json.edited").touch(exist_ok=False)

    with_checkpoint(command, env, request, edit_title)
    browser("verify")
    edit = json.loads(request.read_text(encoding="utf-8"))
    op = json.loads((folder / "fixture.json.offline").read_text(encoding="utf-8"))
    result = webcrypto(node, folder, "open", request={
        "record": RECORD, "passphrase": PASSPHRASE, "entityId": edit["id"], "ops": op,
        "expected": {"description": edit["offlineNote"]},
    })
    if result["opened"] != 1 or result["formats"] != {"description": "enc:v1"}:
        raise RuntimeError("The offline note was missing from the server log")
    print("The web title and document won. The earlier offline note was readable in the encrypted log.")


def backup(base, owner_token, folder):
    """Ask the disposable server to make its first backup, then verify its location."""
    client = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect)
    headers = {"Authorization": "Bearer " + owner_token, "Content-Type": "application/json"}
    url = base + "/api/v1/backups"
    with client.open(urllib.request.Request(url + "/run", data=b"{}", headers=headers), timeout=10) as r:
        if r.status != 202:
            raise RuntimeError("The server did not start a backup")
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline:
        with client.open(urllib.request.Request(url, headers=headers), timeout=10) as r:
            last = json.load(r).get("lastRun") or {}
        if last.get("status") == "succeeded":
            directory = folder / "data" / "backups"
            archive = (directory / last["archiveName"]).resolve(strict=True)
            if archive.parent != directory or not archive.is_file():
                raise RuntimeError("Expected an archive in the disposable server's backup folder")
            return archive
        if last.get("status") == "failed":
            raise RuntimeError("The disposable backup failed")
        time.sleep(0.1)
    raise TimeoutError("Timed out waiting for a local backup")


def stop(server):
    if server.poll() is None:
        server.terminate()
        try:
            server.wait(timeout=10)
        except subprocess.TimeoutExpired:
            server.kill()
            server.wait()


def run(binary, folder, skip_build, node, playwright=None, restore=False):
    host = "127.0.0.1"
    with socket.socket() as sock:
        sock.bind((host, 0))
        port = sock.getsockname()[1]
    address = f"{host}:{port}"
    base = "http://" + address
    setup = secrets.token_urlsafe(32)
    # No inherited OpenTodo settings, host paths, proxy or cloud credentials.
    environment = {
        "HOME": str(folder), "OPENTODO_DATA_DIR": str(folder / "data"),
        "OPENTODO_ADDR": address, "OPENTODO_BASE_URL": base,
        "OPENTODO_SETUP_TOKEN": setup, "OPENTODO_ALLOW_SIGNUP": "false",
        "OPENTODO_BACKUP_SCHEDULE": "off",
    }
    def launch():
        server = subprocess.Popen(
            [str(binary)], cwd=folder, env=environment, stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        return server

    def wait_for_server():
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            if server.poll() is not None:
                raise RuntimeError("The disposable server exited during startup")
            try:
                with socket.create_connection((host, port), timeout=0.25):
                    break
            except OSError:
                time.sleep(0.1)
        else:
            raise TimeoutError("Local OpenTodo did not start")
        if server.poll() is not None:
            raise RuntimeError("The disposable server exited before registration")

    server = launch()
    try:
        wait_for_server()
        fixture = folder / "fixture.json"
        password = secrets.token_urlsafe(32)
        owner, member = session(base), session(base)
        account = provision(owner, member, setup, password, restore)
        if restore:
            archive = backup(base, account["ownerToken"], folder)
            # This project and its invitation will disappear with the restore.
            project = owner("projects", {"name": "Shared after backup"})["id"]
            task = owner("tasks", {"title": "After backup", "project_id": project})["id"]
            invite = owner(f"projects/{project}/invites", {
                "role": "editor", "email": "dayline@example.test", "send": False,
            })
            code = urllib.parse.urlsplit(invite["link"]).path.rstrip("/").rsplit("/", 1)[-1]
            member(f"project-invites/{code}/accept", {}, expected=200)
            account.update(lostProject=project, lostTask=task)
        else:
            account.update(provision_move(owner, member, account["sharedProject"]))
        web = browser_task(node, folder, recurring=restore) if node else None
        with fixture.open("x", encoding="utf-8") as handle:
            os.fchmod(handle.fileno(), 0o600)
            json.dump(dict(port=port, web=web, webUI=bool(playwright), restore=restore, **account), handle)
        command = [
            "swift", "test", "--package-path", str(ROOT / "Packages/OpenTodoKit"),
            "--filter", "EncryptedLoopbackTests", "--disable-automatic-resolution",
            "--jobs", "4", "-Xswiftc", "-gnone",
        ]
        if skip_build:
            command.append("--skip-build")
        env = dict(os.environ, DAYLINE_E2EE_FIXTURE=str(fixture))
        if restore:
            request = folder / "fixture.json.restore"

            def restore_backup():
                nonlocal server
                if request.read_bytes() != b"ready":
                    raise RuntimeError("Invalid restore checkpoint")
                stop(server)
                subprocess.run(
                    [binary, "restore", "--data-dir", folder / "data", archive],
                    cwd=folder, env=environment, stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True, timeout=60,
                )
                server = launch()
                wait_for_server()
                (folder / "fixture.json.restored").write_bytes(b"ready")

            with_checkpoint(command, env, request, restore_backup)
        elif playwright:
            with_web_ui(command, env, node, playwright, folder, base, password)
        else:
            subprocess.run(command, cwd=ROOT, check=True, timeout=1200, env=env)
        result = folder / "fixture.json.result"
        if not result.is_file() or result.read_bytes() != b"passed":
            raise RuntimeError("The Swift test did not complete the two-client round trip")
        if restore:
            print("Local backup restore, separate shared edit reviews and encrypted personal replay passed.")
        else:
            if web:
                check_browser_reply(node, folder, web)
            print("Encrypted round trip, move between shared projects, lost-answer retry and offline conflict "
                  "passed on disposable OpenTodo.")
    finally:
        stop(server)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--skip-build", action="store_true", help="Use an already built test bundle")
    parser.add_argument("--node", type=Path, help="Node for the WebCrypto client (default: node on PATH)")
    parser.add_argument("--no-web", action="store_true", help="Skip WebCrypto interoperability")
    parser.add_argument("--playwright-core", type=Path, help="Trusted local playwright-core package for the web UI")
    parser.add_argument("--restore", action="store_true", help="Restore the disposable server from its own backup")
    args = parser.parse_args()
    if args.restore and args.no_web:
        parser.error("--restore needs Node for the recurring task")
    if args.restore and args.playwright_core:
        parser.error("--restore runs separately from the interactive web test")
    if args.no_web and args.playwright_core:
        parser.error("--playwright-core requires web interoperability")
    playwright = args.playwright_core and args.playwright_core.resolve(strict=True)
    node = None
    if not args.no_web:
        found = args.node or (shutil.which("node") and Path(shutil.which("node")))
        if not found:
            parser.error("Node is needed for WebCrypto interoperability; pass --node or --no-web")
        node = found.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="dayline-e2ee-") as directory:
        run(args.binary.resolve(strict=True), Path(directory).resolve(), args.skip_build, node, playwright, args.restore)


if __name__ == "__main__":
    main()
