"""Exercise the owner console, authenticated HTTPS and durable state across two clients."""
import concurrent.futures
from contextlib import closing
import http.client
import json
from pathlib import Path
import ssl
import tempfile
import threading
import unittest
from uuid import uuid4

from sandbox.revolut import identity
from sandbox.revolut.server import make_server
from sandbox.revolut.storage import Store


def new_id():
    return str(uuid4())


class OwnerStoreTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.directory = Path(self.temporary.name)
        self.store = Store(self.directory)

    def test_store_is_encrypted_atomic_and_reopens(self):
        with self.store.transaction() as state:
            state["privateMarker"] = "synthetic-holding-539134"
        with self.assertRaises(RuntimeError):
            with self.store.transaction() as state:
                state["privateMarker"] = "invalid"
                raise RuntimeError("abort fixture transaction")
        with Store(self.directory).transaction() as reopened:
            self.assertEqual(reopened["privateMarker"], "synthetic-holding-539134")
        self.assertNotIn(b"synthetic-holding-539134", self.store.path.read_bytes())
        self.assertEqual((self.directory / "ledger.key").stat().st_mode & 0o777, 0o600)
        (self.directory / "ledger.key").unlink()
        with self.assertRaisesRegex(ValueError, "original encryption key"):
            Store(self.directory)

    def test_invitation_expiry_and_single_use(self):
        code = identity.invite(self.store, "writer", now=0)
        with self.assertRaises(identity.AccessError):
            identity.pair(self.store, code, new_id(), now=300)
        code = identity.invite(self.store, "writer", now=301)
        ids = [new_id(), new_id()]
        def accept(device):
            try:
                identity.pair(self.store, code, device, now=302)
                return True
            except identity.AccessError:
                return False
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as executor:
            self.assertEqual(sum(executor.map(accept, ids)), 1)

    def test_revoked_installation_cannot_reappear_under_a_fresh_token(self):
        device = new_id()
        original = identity.pair(self.store, identity.invite(self.store, "writer"), device)
        identity.revoke_device(self.store, device)
        replacement = identity.invite(self.store, "writer")
        with self.assertRaisesRegex(identity.AccessError, "retired_device"):
            identity.pair(self.store, replacement, device)
        self.assertGreater(identity.pair(self.store, replacement, new_id())["epoch"], original["epoch"])
        with self.assertRaisesRegex(identity.AccessError, "unpaired"):
            identity.principal(self.store, "Bearer " + original["token"])


class HTTPTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.store = Store(self.temporary.name)
        self.server, self.pin = make_server(self.store, "127.0.0.1", 0)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self.stop)
        self.tls = ssl.create_default_context(cafile=str(self.store.directory / "transport.pem"))

    def stop(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=5)

    def post(self, path, data, token=None, protocol="1"):
        headers = {"Content-Type": "application/json", "X-Pilot-Protocol": protocol, "User-Agent": "CST-Sandbox-Test"}
        if token:
            headers["Authorization"] = "Bearer " + token
        with closing(http.client.HTTPSConnection("127.0.0.1", self.server.server_port, context=self.tls, timeout=5)) as conn:
            conn.request("POST", path, json.dumps(data), headers)
            response = conn.getresponse()
            self.assertEqual(response.getheader("Cache-Control"), "no-store")
            return response.status, json.loads(response.read())

    def paired(self, role):
        device = new_id()
        code = identity.invite(self.store, role)
        status, result = self.post("/v1/pair", {"deviceID": device, "code": code})
        self.assertEqual(status, 200, result)
        return result

    def test_two_authenticated_clients_handoff_replay_and_revocation(self):
        writer, viewer = self.paired("writer"), self.paired("viewer")
        msg = {"op": "handoff", "targetDeviceID": viewer["deviceID"], "operationID": new_id(), "epoch": writer["epoch"]}
        self.assertEqual(self.post("/v1/command", msg, viewer["token"])[0], 409)
        status, transfer = self.post("/v1/command", msg, writer["token"])
        self.assertEqual(status, 200)
        self.assertEqual(transfer["epoch"], writer["epoch"] + 1)
        self.assertEqual(self.post("/v1/command", msg, writer["token"]), (200, transfer))
        changed = dict(msg, targetDeviceID=writer["deviceID"])
        self.assertEqual(self.post("/v1/command", changed, writer["token"])[0], 409)
        self.assertEqual(self.post("/v1/command", {"op": "state"}, viewer["token"])[1]["role"], "writer")
        identity.revoke_device(self.store, writer["deviceID"])
        self.assertEqual(self.post("/v1/command", msg, writer["token"])[0], 401)

    def test_minimum_protocol_and_credentials_checked_before_dispatch(self):
        for token, version, expected in [(None, "0", 426), (None, "1", 401), ("unknown", "1", 401)]:
            with self.subTest(status=expected):
                self.assertEqual(self.post("/v1/command", {"op": "state"}, token, version)[0], expected)
        self.assertEqual(len(self.pin), 64)


if __name__ == "__main__":
    unittest.main()
