"""Check what OpenTodo 1.34.0 asks of a push client, against a real disposable instance.

Usage on macOS: python3 scripts/push/contract/check.py /path/to/opentodo-darwin-arm64

The instance, its people and their reminders are synthetic. The relay is a local HTTPS stub:
nothing reaches Apple or OpenTodo's relay. See README.md for what follows for Dayline.
"""

import concurrent.futures
import hashlib
import json
from pathlib import Path
import secrets
import sys
import tempfile
import time
import unittest
import urllib.parse
import uuid

sys.dont_write_bytecode = True
from stub_relay import PAYLOADS, StubRelay, signature, unpadded  # noqa: E402
from world import Authority, Client, Device, Server, code, random_token, verified  # noqa: E402


SETTING = "settings/push/apple-relay"
DAY = 24 * 60 * 60 * 1000
WORLD = None


def now():
    return int(time.time() * 1000)


def until(condition, seconds):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if condition():
            return True
        time.sleep(0.2)
    return False


class World:
    def __init__(self, binary, folder):
        self.binary, self.folder = binary, folder
        self.authority = Authority(folder, "trusted")
        self.identity = self.authority.issue("relay", "IP:127.0.0.1")
        self.relay = StubRelay(*self.identity)
        self.server = None
        try:
            self.server = Server(binary, folder / "main", self.authority.certificate)
            # For the checks that need no registrations of their own: the server allows ten
            # sign-ups a minute, and five registrations an hour for each person.
            self.member = self.server.person()
        except BaseException:
            self.close()
            raise
        self.owner = self.server.owner.web

    def route(self, url):
        return self.owner("PUT", SETTING + "/url", {"url": url})

    def switch(self, on):
        self.owner.must("PUT", SETTING, {"enabled": on})

    def close(self):
        if self.server:
            self.server.stop()
        self.relay.close()


class Phone:
    """The push side of one installation: APNs token, due token and registration."""

    def __init__(self, session, device_id=None, content=False):
        self.session, self.content = session, content
        self.device_id = device_id or "opentodo-apple:" + str(uuid.uuid4())
        self.apns = secrets.token_hex(32)
        self.due_token = random_token()
        self.registration = None
        WORLD.server.seen |= {self.device_id, self.due_token}

    def body(self, **changes):
        body = {"deviceId": self.device_id, "token": self.apns, "environment": "production",
                "dueToken": self.due_token, "includeContent": self.content, **changes}
        return {key: value for key, value in body.items() if value is not None}

    def ask(self, client=None, **changes):
        return (client or self.session)("POST", "push/apple", self.body(**changes))

    def register(self, **changes):
        status, value, _ = self.ask(**changes)
        if status != 201:
            raise RuntimeError(f"registration answered {status}: {code(value)}")
        self.registration = value["registration"]
        WORLD.server.seen.add(self.registration["id"])
        return self

    def report(self, cursor, reach, client=None):
        return (client or self.session)(
            "PUT", f"push/apple/{self.registration['id']}/schedule", {"cursor": cursor, "until": reach})

    def due(self, method="GET", token=None):
        return Client(WORLD.server.base, token or self.due_token)(method, "push/apple/due")

    def test(self):
        """OpenTodo's own test route: one due wake at once. Its outcome, or None without a registration."""
        status, value, _ = self.session("POST", "push/test", {"deviceId": self.device_id})
        assert status == 200, status
        return value["relay"] if value["outcome"] == "relay" else None

    def wakes(self, kind=None):
        return WORLD.relay.wakes(self.apns, kind)


class Contract(unittest.TestCase):
    def refused(self, answer, status, reason):
        self.assertEqual((answer[0], code(answer[1])), (status, reason))

    def test_00_the_stub_is_as_strict_as_the_protocol(self):
        relay, key, stamp = WORLD.relay, secrets.token_bytes(32), int(time.time())

        def answer(path, raw):
            return relay.answer("POST", path, (raw if isinstance(raw, str) else json.dumps(raw)).encode())[0]

        body = {"token": secrets.token_hex(32), "environment": "production", "wakeKey": unpadded(key)}
        handle = relay.answer("POST", "/v1/register", json.dumps(body).encode())[1]["handle"]
        for wrong in ({**body, "title": "x"}, {**body, "wakeKey": unpadded(key[1:])}, {**body, "token": "ab"},
                      {**body, "environment": "test"}, json.dumps(body)[:-1] + ', "token": "ab"}', "[]"):
            self.assertEqual(answer("/v1/register", wrong), 400)

        def wake(kind="due", ts=stamp, using=key, **changes):
            return {"handle": handle, "kind": kind, "ts": ts, "sig": signature(using, kind, ts, handle), **changes}

        self.assertEqual(answer("/v1/wake", {**wake(), "title": "x"}), 400)
        for wrong in (wake(using=bytes(32)), wake(kind="refresh", sig=wake()["sig"]), wake(ts=stamp - 400),
                      wake(handle=handle + "A")):
            self.assertEqual(answer("/v1/wake", wrong), 401)
        self.assertEqual(relay.delivered, [])
        self.assertEqual(answer("/v1/wake", wake()), 202)
        relay.delivered.clear()

    def test_01_off_by_default_and_only_the_owner_turns_it_on(self):
        member, relay = WORLD.member, WORLD.relay
        self.refused(Client(WORLD.server.base)("GET", SETTING), 401, "unauthorized")
        status, value, _ = member.web("GET", SETTING)
        self.assertEqual((status, value), (200, {
            "enabled": False, "url": "https://push.open-todo.app", "urlFixedBy": None}))
        self.refused(member.web("PUT", SETTING, {"enabled": True}), 403, "forbidden")
        self.refused(member.web("PUT", SETTING + "/url", {"url": relay.url}), 403, "forbidden")
        phone = Phone(member.web)
        self.refused(phone.ask(), 403, "relay-off")
        self.refused(phone.due(), 403, "relay-off")

        # The owner's side: HTTPS only, and a private address needs a second decision.
        self.refused(WORLD.route(relay.url.replace("https:", "http:")), 400, "invalid_input")
        self.refused(WORLD.route(relay.url), 400, "private_target")
        WORLD.owner.must("PUT", "settings/webhooks", {"allowPrivate": True})
        self.assertEqual(WORLD.route(relay.url)[0], 200)
        WORLD.switch(True)
        self.assertEqual(relay.count(), 0)

    def test_02_preflight_as_a_normal_member(self):
        member = WORLD.member
        expected = {"enabled": True, "url": WORLD.relay.url, "urlFixedBy": None}
        for client in (member.web, member.api(), member.api("read")):
            self.assertEqual(client.must("GET", "me")["user"]["id"], member.id)
            self.assertEqual(client.must("GET", SETTING), expected)
        status = member.web.must("GET", "push/apple/status?device=unknown")
        self.assertEqual(status, {"relay": {"reached": True, "protocol": 1, "error": None}, "registration": None})

    def test_03_no_token_replaces_the_web_session(self):
        member = WORLD.member
        phone = Phone(member.web).register()
        before = WORLD.relay.count()
        # The native sign-in of 1.34.0 ends in a token of the scope `app`.
        verifier = random_token() + random_token()
        query = urllib.parse.urlencode({
            "code_challenge": unpadded(hashlib.sha256(verifier.encode()).digest()),
            "code_challenge_method": "S256", "state": "synthetic", "device": "Synthetic phone"})
        back = member.web.must("POST", "me/app-sign-in", {"query": query, "allow": True})["redirect"]
        grant = urllib.parse.parse_qs(urllib.parse.urlsplit(back).query)
        app = Client(WORLD.server.base).must("POST", "app/token", {
            "grant_type": "authorization_code", "code": grant["code"][0], "code_verifier": verifier,
            "state": "synthetic"})["access_token"]
        owner = WORLD.server.owner
        # A read token already fails for being one. All others fail for want of a session.
        for client, reason in ((member.api(), "session_required"), (member.api("read"), "insufficient_scope"),
                               (owner.api("admin"), "session_required"),
                               (Client(WORLD.server.base, app), "session_required")):
            self.assertEqual(client("GET", "me")[0], 200)
            self.refused(phone.ask(client), 403, reason)
            self.refused(phone.report(0, 0, client), 403, reason)
            self.refused(client("DELETE", "push/apple/" + phone.registration["id"]), 403, reason)
            self.refused(client("GET", "push/apple/status"), 403, "session_required")
        self.assertEqual(phone.due()[0], 200)
        self.assertEqual(WORLD.relay.count(), before)

    def test_04_cookie_writes_and_other_people(self):
        member, other = WORLD.member, WORLD.server.owner
        phone = Phone(member.web).register()
        path = "push/apple/" + phone.registration["id"]
        elsewhere = "https://elsewhere.example"
        self.refused(member.web("POST", "push/apple", phone.body(), origin=elsewhere), 403, "bad_origin")
        self.refused(member.web("DELETE", path, origin=None), 403, "bad_origin")
        self.refused(Client(WORLD.server.base)("POST", "push/apple", phone.body()), 401, "unauthorized")
        self.refused(phone.report(0, 0, other.web), 404, "not_found")
        self.refused(other.web("DELETE", path), 404, "not_found")
        self.assertEqual(phone.due()[0], 200)

    def test_05_registration(self):
        member = WORLD.server.person()
        phone = Phone(member.web)
        phone.apns = phone.apns.upper()
        phone.register()
        registration = phone.registration
        self.assertEqual(set(registration), {"id", "deviceId", "includeContent", "expiresAt", "createdAt"})
        self.assertEqual((registration["deviceId"], registration["includeContent"]), (phone.device_id, False))
        self.assertAlmostEqual(registration["expiresAt"], now() + 30 * DAY, delta=60_000)
        sent = json.loads(WORLD.relay.requests[-1]["raw"])
        self.assertEqual((sent["token"], sent["environment"]), (phone.apns.lower(), "production"))

        # The due token opens this one route and nothing else, and nothing else opens the route.
        status, value, headers = phone.due()
        self.assertEqual((status, value, headers["Cache-Control"]), (200, {"reminders": []}, "no-store"))
        due = Client(WORLD.server.base, phone.due_token)
        for method, path in (("GET", "me"), ("GET", SETTING), ("GET", "push/apple/status")):
            self.refused(due(method, path), 401, "unauthorized")
        self.refused(member.web("GET", "push/apple/due"), 401, "unauthorized")
        self.refused(phone.due(token=member.api().bearer), 401, "unauthorized")
        self.refused(phone.due(token=random_token()), 401, "unauthorized")

        # A refused registration uses up the five an hour as well.
        before = WORLD.relay.count()
        self.refused(phone.ask(token="ab" * 31), 400, "invalid_input")
        self.refused(phone.ask(environment="sandbox"), 400, "invalid_input")
        self.refused(phone.ask(dueToken=phone.due_token + "="), 400, "invalid_input")
        self.refused(phone.ask(deviceId="x" * 201), 400, "invalid_input")
        answer = phone.ask()
        self.refused(answer, 429, "rate_limited")
        self.assertGreater(int(answer[2]["Retry-After"]), 0)
        self.assertEqual(WORLD.relay.count(), before)

    def test_06_only_the_sync_device_id_spares_the_phone_its_own_changes(self):
        member = WORLD.server.person()
        device = Device(member)
        phone = Phone(member.web, device.name).register()
        tablet = Phone(member.web).register()
        # What the experiment in Spikes/DaylinePush sends: the bare UUID in upper case.
        bare = Phone(member.web, device.name.partition(":")[2].upper()).register()
        title = "Synthetic title " + secrets.token_hex(8)
        task, reminder, _ = device.remind(title, now() + DAY)
        WORLD.server.seen |= {title, task, reminder, device.name}
        self.assertTrue(until(lambda: tablet.wakes() and bare.wakes(), 30), "no refresh came")
        self.assertEqual([wake["kind"] for wake in tablet.wakes() + bare.wakes()], ["refresh", "refresh"])
        self.assertEqual(tablet.wakes()[0]["payload"], {"aps": {"content-available": 1}, "v": 1})
        time.sleep(1.5)
        self.assertEqual(phone.wakes(), [])

    def test_07_cursor_and_horizon_decide_about_due(self):
        member = WORLD.server.person()
        elsewhere = Device(member, "browser-" + secrets.token_hex(8))
        covered, short, stale = Phone(member.web), Phone(member.web), Phone(member.web, content=True)
        for phone in (covered, short, stale):
            phone.register()
        old, fire = elsewhere.sync(), now() + 6_000
        title = "Synthetic title " + secrets.token_hex(8)
        task, reminder, cursor = elsewhere.remind(title, fire)
        WORLD.server.seen |= {title, task, reminder, elsewhere.name}
        self.assertGreater(cursor, old)
        # Also takes the queued refresh back: the phone is up to date.
        self.assertEqual(covered.report(cursor, now() + 7 * DAY)[:2], (200, {"renew": False}))
        self.assertEqual(short.report(cursor, fire - 1)[:2], (200, {"renew": False}))
        self.assertEqual(stale.report(old, now() + 7 * DAY)[:2], (200, {"renew": False}))
        self.refused(short.session("PUT", f"push/apple/{short.registration['id']}/schedule", {"cursor": cursor}),
                     400, "invalid_input")
        self.assertTrue(until(lambda: short.wakes("due") and stale.wakes("due"), 45), "no due wake came")
        self.assertGreaterEqual(short.wakes("due")[0]["at"] * 1000, fire)
        # The refreshes of one change go out together, so by then the others would have theirs.
        self.assertTrue(until(lambda: stale.wakes("refresh"), 30), "no refresh came")
        time.sleep(1.5)
        self.assertEqual([len(phone.wakes("due")) for phone in (covered, short, stale)], [0, 1, 1])
        self.assertEqual([len(phone.wakes("refresh")) for phone in (covered, short, stale)], [0, 0, 1])
        self.assertEqual(short.wakes("due")[0]["payload"], PAYLOADS["due"])

        # The wake names nothing. The phone asks its own server.
        item = {"id": reminder, "taskId": task, "fireAt": fire}
        self.assertEqual(short.due()[1], {"reminders": [item]})
        self.assertEqual(stale.due()[1], {"reminders": [{**item, "title": title}]})
        elsewhere.write("task", task, completed_at=now())
        self.assertEqual(short.due()[1], {"reminders": []})

    def test_08_renewal(self):
        member = WORLD.server.person()
        phone = Phone(member.web).register()
        first, handle = phone.registration, list(WORLD.relay.devices)[-1]
        self.assertEqual(phone.test(), "sent")
        phone.register(dueToken=None)
        self.assertEqual(phone.registration["id"], first["id"])
        self.assertEqual((phone.due()[0], phone.test()), (200, "sent"))
        self.assertEqual(phone.wakes()[0]["handle"], handle)
        self.assertNotEqual(phone.wakes()[1]["handle"], handle)

        # Another session cannot renew. It registers with a new due token, and the old one ends.
        old = phone.due_token
        phone.session = member.sign_in()
        self.refused(phone.ask(dueToken=None), 404, "not_found")
        phone.due_token = random_token()
        WORLD.server.seen.add(phone.due_token)
        phone.register()
        self.assertEqual(phone.registration["id"], first["id"])
        self.assertEqual(phone.due()[0], 200)
        self.refused(phone.due(token=old), 401, "unauthorized")

        self.assertEqual(phone.report(0, 0)[1], {"renew": False})
        WORLD.relay.handle_days = 7
        try:
            phone.register(dueToken=None)
        finally:
            WORLD.relay.handle_days = 30
        self.assertEqual(phone.report(0, 0)[1], {"renew": True})

    def test_09_what_the_relay_answers(self):
        member = WORLD.server.person()
        lost, gone, busy, moved = (Phone(member.web).register() for _ in range(4))
        answers = WORLD.relay.answers
        try:
            answers["/v1/wake"] = (401, {"error": "signature"}, {})
            self.assertEqual(lost.test(), "renew")
            answers["/v1/wake"] = (410, {"error": "gone"}, {})
            self.assertEqual(gone.test(), "gone")
            answers["/v1/wake"] = (429, {"error": "limit"}, {"Retry-After": "600"})
            self.assertEqual(busy.test(), "limited")
        finally:
            answers.clear()
        self.assertEqual(lost.report(0, 0)[1], {"renew": True})
        self.refused(gone.report(0, 0), 404, "not_found")
        self.refused(gone.due(), 401, "unauthorized")
        self.assertEqual(busy.report(0, 0)[1], {"renew": False})

        # Another relay never sees a handle of the first one. The phone has to register again.
        second = StubRelay(*WORLD.identity)
        try:
            self.assertEqual(WORLD.route(second.url)[0], 200)
            self.assertEqual(moved.report(0, 0)[1], {"renew": True})
            self.assertEqual(moved.test(), "renew")
            self.assertEqual(second.count(), 0)
            moved.register(dueToken=None)
            self.assertEqual(moved.report(0, 0)[1], {"renew": False})
            self.assertEqual(second.count(), 1)
        finally:
            self.assertEqual(WORLD.route(WORLD.relay.url)[0], 200)
            second.close()

    def test_10_opting_out(self):
        member = WORLD.server.person()
        phone = Phone(member.web).register()
        self.assertEqual(phone.due("DELETE")[0], 204)
        self.refused(phone.due(), 401, "unauthorized")
        self.refused(phone.due("DELETE"), 401, "unauthorized")
        self.refused(phone.report(0, 0), 404, "not_found")
        self.assertIsNone(phone.test())

        # Both ways work while the owner's switch is off, and neither asks the relay.
        first, second = Phone(member.web).register(), Phone(member.web).register()
        before = WORLD.relay.count()
        WORLD.switch(False)
        try:
            self.refused(first.due(), 403, "relay-off")
            self.assertEqual(first.due("DELETE")[0], 204)
            self.assertEqual(member.web("DELETE", "push/apple/" + second.registration["id"])[0], 204)
        finally:
            WORLD.switch(True)
        self.assertEqual(WORLD.relay.count(), before)
        self.refused(second.due("DELETE"), 401, "unauthorized")
        self.assertEqual(phone.wakes() + first.wakes() + second.wakes(), [])

    def test_11_push_ends_with_its_web_session(self):
        member, server = WORLD.server.person(), WORLD.server
        session = member.sign_in()
        phone = Phone(session).register()

        def expiry():
            return server.database("SELECT s.expires_at FROM sessions s JOIN apple_devices a "
                                   "ON a.session_hash = s.token_hash WHERE a.id = ?", phone.registration["id"])[0][0]

        end = expiry()
        self.assertAlmostEqual(end, now() + 90 * DAY, delta=60_000)
        self.assertAlmostEqual(session.cookie().expires * 1000, end, delta=2_000)
        time.sleep(1.1)
        self.assertEqual((phone.report(0, 0)[0], phone.due()[0], phone.test()), (200, 200, "sent"))
        self.assertEqual(expiry(), end, "using the session prolonged it")

        # 90 days later. The registration is still stored, but nothing works with it.
        server.database("UPDATE sessions SET expires_at = ? WHERE token_hash = "
                        "(SELECT session_hash FROM apple_devices WHERE id = ?)", now() - 1, phone.registration["id"])
        self.refused(phone.report(0, 0), 401, "unauthorized")
        self.refused(phone.due(), 401, "unauthorized")
        # A lost due token cannot opt out either. A new session can.
        self.refused(phone.due("DELETE"), 401, "unauthorized")
        phone.session = member.sign_in()
        self.assertIsNone(phone.test())
        self.assertEqual(phone.session("DELETE", "push/apple/" + phone.registration["id"])[0], 204)

        signed_out = Phone(member.sign_in()).register()
        signed_out.session.must("POST", "auth/logout", {})
        self.refused(signed_out.due(), 401, "unauthorized")
        changed = Phone(member.sign_in()).register()
        member.web.must("POST", "me/password", {"currentPassword": member.password, "newPassword": random_token()})
        self.refused(changed.due(), 401, "unauthorized")

    def test_12_the_server_insists_on_the_relays_certificate(self):
        member, folder = WORLD.server.person(), WORLD.folder
        stranger = StubRelay(*Authority(folder, "stranger").issue("relay", "IP:127.0.0.1"))
        misnamed = StubRelay(*WORLD.authority.issue("misnamed", "DNS:relay.invalid"))
        try:
            for relay in (stranger, misnamed):
                self.assertEqual(WORLD.route(relay.url)[0], 200)
                phone = Phone(member.web)
                self.refused(phone.ask(), 502, "relay-unreachable")
                self.refused(phone.due(), 401, "unauthorized")
                self.assertFalse(member.web.must("GET", "push/apple/status")["relay"]["reached"])
                self.assertEqual(relay.count(), 0)
            # A redirect is no way around it.
            self.assertEqual(WORLD.route(WORLD.relay.url)[0], 200)
            WORLD.relay.answers["/v1/register"] = (307, None, {"Location": stranger.url + "/v1/register"})
            self.refused(Phone(member.web).ask(), 502, "relay-unreachable")
            self.assertEqual(stranger.count(), 0)
        finally:
            WORLD.relay.answers.clear()
            WORLD.route(WORLD.relay.url)
            stranger.close()
            misnamed.close()

    def test_13_the_relay_learns_nothing_about_people_or_tasks(self):
        fields = {"/v1/register": {"token", "environment", "wakeKey"}, "/v1/wake": {"handle", "kind", "ts", "sig"}}
        requests = WORLD.relay.requests
        self.assertGreater(sum(request["path"] == "/v1/wake" for request in requests), 5)
        for request in requests:
            if request["path"] in fields:
                self.assertEqual(set(json.loads(request["raw"])), fields[request["path"]])
            self.assertLessEqual(set(request["headers"]),
                                 {"Host", "User-Agent", "Content-Length", "Content-Type", "Accept-Encoding"})
            self.assertEqual(request["headers"]["User-Agent"], "OpenTodo")
            everything = json.dumps(request)
            for private in WORLD.server.seen | {WORLD.server.base, "opentodo_session"}:
                self.assertNotIn(private, everything)
        self.assertGreater(len(WORLD.server.seen), 30)
        self.assertEqual({json.dumps(wake["payload"], sort_keys=True) for wake in WORLD.relay.delivered},
                         {json.dumps(payload, sort_keys=True) for payload in PAYLOADS.values()})

    def test_14_an_address_fixed_by_the_operator(self):
        server = Server(WORLD.binary, WORLD.folder / "fixed", WORLD.authority.certificate,
                        OPENTODO_APPLE_RELAY=WORLD.relay.url)
        try:
            owner = server.owner.web
            self.assertEqual(owner.must("PUT", SETTING, {"enabled": True}), {
                "enabled": True, "url": WORLD.relay.url, "urlFixedBy": "OPENTODO_APPLE_RELAY"})
            self.refused(owner("PUT", SETTING + "/url", {"url": ""}), 409, "set_by_environment")
            # The address is taken, but a private one is still not contacted without the owner's leave.
            phone = Phone(owner)
            self.refused(phone.ask(), 502, "relay-unreachable")
            self.assertFalse(any(phone.apns in request["raw"] for request in WORLD.relay.requests))
        finally:
            server.stop()

    def test_15_without_push_the_routes_do_not_exist(self):
        server = Server(WORLD.binary, WORLD.folder / "silent", WORLD.authority.certificate, OPENTODO_PUSH="off")
        try:
            owner = server.owner.web
            self.assertEqual(owner("GET", SETTING)[0], 404)
            self.assertEqual(owner("POST", "push/apple", Phone(owner).body())[0], 404)
        finally:
            server.stop()


# These wait for the server's timers or start a server of their own, and change nothing that others share.
WAITING = ("test_06", "test_07", "test_14", "test_15")


def run():
    """Every test in its order, except that the waiting ones run at the same time."""
    def report(result, name):
        for problem in result.failures + result.errors:
            print(problem[1], flush=True)
        good = result.wasSuccessful() and result.testsRun == 1
        print("ok    " if good else "FAILED", name, flush=True)
        return good

    def one(name):
        result = unittest.TestResult()
        Contract(name).run(result)
        return result

    names = unittest.defaultTestLoader.getTestCaseNames(Contract)
    slow = [name for name in names if name.startswith(WAITING)]
    good = []
    with concurrent.futures.ThreadPoolExecutor(len(slow)) as pool:
        for name in names:
            if name == slow[0]:
                good += [report(result, each) for each, result in zip(slow, pool.map(one, slow))]
            elif name not in slow:
                good.append(report(one(name), name))
    print(f"{sum(good)} of {len(names)} checks passed")
    return len(good) == len(names) and all(good)


def main():
    global WORLD
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    binary = verified(sys.argv[1])
    with tempfile.TemporaryDirectory(prefix="dayline-push-") as folder:
        WORLD = World(binary, Path(folder).resolve())
        try:
            passed = run()
        finally:
            WORLD.close()
    raise SystemExit(0 if passed else 1)


if __name__ == "__main__":
    main()
