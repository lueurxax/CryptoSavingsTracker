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
from unittest.mock import patch
from uuid import uuid4

from cryptography import x509
from cryptography.x509.oid import ExtendedKeyUsageOID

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

    def recover_empty_writer(self, device):
        token, epoch = device["token"], device["epoch"]
        status, page = self.post("/v1/command", {"op": "recover", "epoch": epoch, "afterCursor": 0,
                                 "throughCursor": 0, "receiptsOnly": True}, token)
        self.assertEqual(status, 200, page)
        self.assertTrue(self.post("/v1/command", {"op": "state"}, token)[1]["recoveryRequired"])
        ack = {"op": "acknowledgeRecovery", "epoch": epoch, "throughCursor": 0, "recoveryToken": page["recoveryToken"]}
        status, result = self.post("/v1/command", ack, token)
        self.assertEqual((status, result["status"]), (200, "recoveryAcknowledged"))
        return ack

    def test_tls_handshake_runs_with_a_deadline_in_the_request_worker(self):
        observations = []
        context = self.server.tls_context
        wrap = context.wrap_socket
        def record(connection, **options):
            observations.append((threading.current_thread(), connection.gettimeout()))
            return wrap(connection, **options)
        with patch.object(context, "wrap_socket", side_effect=record):
            self.paired("writer")
        self.assertEqual(len(observations), 1)
        worker, timeout = observations[0]
        self.assertIsNot(worker, self.thread)
        self.assertGreater(timeout, 0)
        self.assertLessEqual(timeout, 5)

    def test_two_authenticated_clients_handoff_replay_and_revocation(self):
        writer, viewer = self.paired("writer"), self.paired("viewer")
        msg = {"op": "handoff", "targetDeviceID": viewer["deviceID"], "operationID": new_id(), "epoch": writer["epoch"]}
        self.assertEqual(self.post("/v1/command", msg, viewer["token"])[0], 409)
        self.assertEqual(self.post("/v1/command", msg, writer["token"]), (409, {"error": "recovery_required"}))
        self.recover_empty_writer(writer)
        status, transfer = self.post("/v1/command", msg, writer["token"])
        self.assertEqual(status, 200)
        self.assertEqual(transfer["epoch"], writer["epoch"] + 1)
        self.assertEqual(self.post("/v1/command", msg, writer["token"]), (200, transfer))
        changed = dict(msg, targetDeviceID=writer["deviceID"])
        self.assertEqual(self.post("/v1/command", changed, writer["token"])[0], 409)
        self.assertEqual(self.post("/v1/command", {"op": "state"}, viewer["token"])[1]["role"], "writer")
        identity.revoke_device(self.store, writer["deviceID"])
        self.assertEqual(self.post("/v1/command", msg, writer["token"])[0], 401)

    def test_earlier_ack_does_not_release_same_installation_after_an_authenticated_round_trip(self):
        phone, mac = self.paired("writer"), self.paired("viewer")
        old_ack = self.recover_empty_writer(phone)
        def handoff(source, target):
            cmd = {"op": "handoff", "targetDeviceID": target["deviceID"], "epoch": source["epoch"],
                   "operationID": new_id()}
            status, reply = self.post("/v1/command", cmd, source["token"])
            self.assertEqual(status, 200, reply)
            target["epoch"] = reply["epoch"]
        handoff(phone, mac)
        self.recover_empty_writer(mac)
        handoff(mac, phone)
        token = phone["token"]
        self.assertEqual(self.post("/v1/command", old_ack, token), (409, {"error": "epoch_conflict"}))
        status, legacy = self.post("/v1/command", {"op": "recover", "afterCursor": 0}, token)
        self.assertEqual(status, 200)
        self.assertNotIn("recoveryToken", legacy)
        write = {"op": "reserveOpening", "currency": "GBP", "operationID": new_id(), "epoch": phone["epoch"]}
        self.assertEqual(self.post("/v1/command", write, token), (409, {"error": "recovery_required"}))
        self.recover_empty_writer(phone)
        self.assertEqual(self.post("/v1/command", write, token)[1]["status"], "reserved")

    def test_minimum_protocol_and_credentials_checked_before_dispatch(self):
        for token, version, expected in [(None, "0", 426), (None, "1", 401), ("unknown", "1", 401)]:
            with self.subTest(status=expected):
                self.assertEqual(self.post("/v1/command", {"op": "state"}, token, version)[0], expected)
        self.assertEqual(len(self.pin), 64)
        cert = x509.load_pem_x509_certificate((self.store.directory / "transport.pem").read_bytes())
        usage = cert.extensions.get_extension_for_class(x509.ExtendedKeyUsage).value
        self.assertIn(ExtendedKeyUsageOID.SERVER_AUTH, usage)
        self.assertTrue(cert.extensions.get_extension_for_class(x509.KeyUsage).value.digital_signature)

    def test_replacement_writer_must_recover_existing_ledger_before_modifying_it(self):
        original = self.paired("writer")
        self.recover_empty_writer(original)
        identity.revoke_device(self.store, original["deviceID"])
        new = self.paired("writer")
        command = {"op": "preview", "assetID": new_id(), "country": "CY", "currency": "EUR",
                   "epoch": new["epoch"], "operationID": new_id()}
        self.assertEqual(self.post("/v1/command", command, new["token"]), (409, {"error": "recovery_required"}))
        self.assertTrue(self.post("/v1/command", {"op": "state"}, new["token"])[1]["recoveryRequired"])
        self.assertEqual(self.post("/v1/command", {"op": "recover", "afterCursor": 0}, new["token"])[0], 200)
        self.assertEqual(self.post("/v1/command", command, new["token"]), (409, {"error": "recovery_required"}))
        self.recover_empty_writer(new)
        self.assertFalse(self.post("/v1/command", {"op": "state"}, new["token"])[1]["recoveryRequired"])

    def test_both_devices_read_gbp_drawdown_and_provider_key_failure_keeps_pairing(self):
        writer, viewer = self.paired("writer"), self.paired("viewer")
        self.recover_empty_writer(writer)
        status, reserved = self.post("/v1/command", {"op": "reserveOpening", "currency": "GBP",
            "epoch": writer["epoch"], "operationID": new_id()}, writer["token"])
        self.assertEqual(status, 200, reserved)
        asset, travel, emergency = reserved["assetID"], new_id(), new_id()
        base = {"assetID": asset, "currency": "GBP", "epoch": writer["epoch"]}
        def write(op, **kwargs):
            status, reply = self.post("/v1/command", dict(base, op=op, operationID=new_id(), **kwargs), writer["token"])
            self.assertEqual(status, 200, reply)
            return reply
        def state(device):
            status, reply = self.post("/v1/command", {"op": "state", "assetID": asset}, device["token"])
            self.assertEqual(status, 200, reply)
            return reply["asset"]
        consent = write("preview")
        choice = next(c for c in consent["choices"] if c["currency"] == "GBP")
        write("activate", attemptID=consent["attemptID"], choiceID=choice["choiceID"], goals={}, assignments={},
              openingRevision=1, hasCashFlowClaims=False)
        fresh = state(writer)
        versions = {k: fresh[k] for k in ("sessionGeneration", "bindingGeneration", "accessRevision", "splitRevision")}
        assignments = {g: {"currency": "GBP", "minor": n} for g, n in [(travel, "30000"), (emergency, "20000")]}
        write("save", assignments=assignments, goals={travel: "GBP", emergency: "GBP"}, **versions)
        self.assertEqual(state(viewer)["projection"]["free"]["minor"], "15237")
        provider = self.server.authority.provider
        provider.set_balances("GBP", [{"currency": "GBP", "minor": "45000", "basis": "ITAV", "ownFunds": True}])
        provider.set_balances("EUR", [{"currency": "EUR", "minor": "90000", "basis": "ITAV", "ownFunds": True}])
        refresh = {"op": "refresh", "assetID": asset, "sessionGeneration": versions["sessionGeneration"]}
        self.assertEqual(self.post("/v1/command", refresh, viewer["token"])[0], 200)
        for device in (writer, viewer):
            projection = state(device)["projection"]
            self.assertEqual({g: m["minor"] for g, m in projection["funded"].items()}, {travel: "27000", emergency: "18000"})
            self.assertEqual(projection["shortfall"]["minor"], "5000")
        key = self.store.directory / "fixture-provider.key"
        self.assertEqual(key.stat().st_mode & 0o777, 0o600)
        key.unlink()
        status, failed_read = self.post("/v1/command", refresh, writer["token"])
        self.assertEqual(status, 200)
        self.assertEqual(failed_read["readStatus"], "provider_signing_failed")
        self.assertIsNone(failed_read["asset"].get("projection"))
        self.assertEqual(self.post("/v1/command", {"op": "state"}, writer["token"])[1]["role"], "writer")


if __name__ == "__main__":
    unittest.main()
