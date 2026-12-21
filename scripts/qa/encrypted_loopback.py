"""Run Dayline's opt-in encrypted sync test with a disposable local OpenTodo.

Usage on macOS: python3 scripts/qa/encrypted_loopback.py /path/to/verified/opentodo
Pass a trusted executable, never a server URL. No existing server or user data is needed.
"""

import argparse
import http.cookiejar
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import tempfile
import time
import urllib.parse
import urllib.request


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


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def session(base):
    client = urllib.request.build_opener(
        urllib.request.ProxyHandler({}), NoRedirect,
        urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()),
    )

    def create(path, body, method="POST"):
        request = urllib.request.Request(
            base + "/api/v1/" + path, method=method, data=json.dumps(body).encode(),
            headers={"Origin": base, "Content-Type": "application/json"},
        )
        with client.open(request, timeout=10) as response:
            if response.status != 201:
                raise RuntimeError(f"Expected a new resource for {path}")
            return json.load(response)

    return create


def provision(base, setup):
    owner = session(base)
    owner("auth/register", {
        "email": "owner@example.test", "name": "Project Owner",
        "password": secrets.token_urlsafe(32), "setupToken": setup,
    })
    project = owner("projects", {"name": "Synthetic shared project"})["id"]
    task = owner("tasks", {"title": "Shared original", "project_id": project})["id"]
    tree = owner("tasks", {"title": "Shared parent", "project_id": project})["id"]
    child = owner("tasks", {"title": "Shared child", "project_id": project, "parent_id": tree})["id"]
    invite = owner(f"projects/{project}/invites", {
        "role": "editor", "email": "dayline@example.test", "send": False,
    })
    link = urllib.parse.urlsplit(invite["link"])
    code = link.path.rstrip("/").rsplit("/", 1)[-1]
    create = session(base)
    registration = create("auth/register", {
        "email": "dayline@example.test", "name": "Dayline Test",
        "password": secrets.token_urlsafe(32), "projectInvite": code,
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


def run(binary, folder, skip_build):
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
    server = subprocess.Popen(
        [str(binary)], cwd=folder, env=environment, stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    try:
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
        fixture = folder / "fixture.json"
        with fixture.open("x", encoding="utf-8") as handle:
            os.fchmod(handle.fileno(), 0o600)
            json.dump(dict(port=port, **provision(base, setup)), handle)
        command = [
            "swift", "test", "--package-path", str(ROOT / "Packages/OpenTodoKit"),
            "--filter", "EncryptedLoopbackTests", "--disable-automatic-resolution",
            "--jobs", "4", "-Xswiftc", "-gnone",
        ]
        if skip_build:
            command.append("--skip-build")
        subprocess.run(
            command, cwd=ROOT, check=True, timeout=1200,
            env=dict(os.environ, DAYLINE_E2EE_FIXTURE=str(fixture)),
        )
        result = folder / "fixture.json.result"
        if not result.is_file() or result.read_bytes() != b"passed":
            raise RuntimeError("The Swift test did not complete the two-client round trip")
        print("Encrypted round trip passed on disposable OpenTodo.")
    finally:
        if server.poll() is None:
            server.terminate()
            try:
                server.wait(timeout=10)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--skip-build", action="store_true", help="Use an already built test bundle")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="dayline-e2ee-") as directory:
        run(args.binary.resolve(strict=True), Path(directory), args.skip_build)


if __name__ == "__main__":
    main()
