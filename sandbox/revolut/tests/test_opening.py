"""First cutover requires a positively known full source despite partial normal SwiftData delivery."""
import unittest

from sandbox.revolut import opening
from sandbox.revolut.ledger import ledger
from sandbox.revolut.money import DomainError
from sandbox.revolut.tests import test_authority as fixtures


class OpeningInventoryTests(unittest.TestCase):
    def setUp(self):
        self.f = fixtures.Contract()
        self.f.setUp()
        self.asset, self.travel, self.emergency = fixtures.ASSET, fixtures.TRAVEL, fixtures.EMERGENCY
        self.full = self.f.amounts({self.travel: 30000, self.emergency: 20000})

    def install(self, targets, claims=None, expected=0):
        with self.f.store.transaction() as state:
            return opening.install(ledger(state), {"assetID": self.asset, "currency": "EUR", "assignments": targets,
                                   "cashFlowClaimIDs": claims or []}, expected)

    def activate(self, preview, amounts, **fields):
        choice = next(c for c in preview["choices"] if c["currency"] == "EUR")
        msg = self.f.req("activate", attemptID=preview["attemptID"], choiceID=choice["choiceID"],
            goals={goal: "EUR" for goal in amounts}, assignments=amounts, hasCashFlowClaims=False, **fields)
        return self.f.auth.command("phone", msg)

    def test_unattested_flag_and_partial_300_cannot_replace_full_500(self):
        preview = self.f.preview()
        self.f.err("incomplete_import", self.activate, preview, self.full, importComplete=True)
        self.assertEqual(self.f.run_as("phone", "openingInventory", epoch=1, assetID=self.asset)["status"], "pending")
        revision = self.install(self.full)
        partial = {self.travel: self.full[self.travel]}
        self.f.err("incomplete_import", self.activate, preview, partial, openingRevision=revision, importComplete=True)
        self.assertNotIn("asset", self.f.run_as("mac", "state", assetID=self.asset))
        result = self.activate(preview, self.full, openingRevision=revision)
        self.assertEqual(result["assignments"], self.full)
        for device in ["phone", "mac"]:
            state = self.f.run_as(device, "state", assetID=self.asset)["asset"]
            self.assertEqual(state["projection"]["free"], self.f.money(15000))

    def test_invalidated_source_and_previous_writer_cannot_certify_partial_after_handoff(self):
        self.install(self.full)
        preview = self.f.preview()
        msg = self.f.req("lifecycle", action="allocation", assetIDs=[self.asset],
                         goalIDs=[self.travel, self.emergency])
        self.f.auth.command("phone", msg)
        self.f.err("incomplete_import", self.activate, preview, self.full, openingRevision=1)
        self.assertEqual(self.f.run_as("phone", "openingInventory", epoch=1, assetID=self.asset)["status"], "pending")
        with self.f.store.transaction() as state:
            state.update(writer="mac", epoch=2, recoveryRequired="mac")
        self.f.err("writer_required", self.f.run_as, "phone", "openingInventory", assetID=self.asset, epoch=1)
        self.f.err("recovery_required", self.f.run_as, "mac", "openingInventory", assetID=self.asset, epoch=2)
        with self.f.store.transaction() as state:
            state.pop("recoveryRequired")
        self.assertEqual(self.f.run_as("mac", "openingInventory", epoch=2, assetID=self.asset)["status"], "pending")

    def test_known_new_uuid_begins_empty_and_only_matching_complete_edits_advance_it(self):
        reserve = dict(op="reserveOpening", currency="EUR", epoch=1, operationID=fixtures.new_id())
        self.f.err("invalid_selection", self.f.auth.command, "phone", dict(reserve, assetID=self.asset))
        reserve["operationID"] = fixtures.new_id()
        born = self.f.auth.command("phone", reserve)
        self.assertEqual(self.f.auth.command("phone", reserve), born)
        key = born["assetID"]
        msg = self.f.req("lifecycle", action="allocation", assetIDs=[key], goalIDs=list(self.full),
                         openingEdit={"currency": "EUR", "before": {}, "after": self.full})
        self.f.auth.command("phone", msg)
        source = self.f.run_as("phone", "openingInventory", epoch=1, assetID=key)
        self.assertEqual((source["source"], source["openingRevision"], source["assignments"]), ("new", 2, self.full))
        wrong = dict(msg, operationID=fixtures.new_id(), openingEdit={"currency": "EUR",
                     "before": {self.travel: self.full[self.travel]}, "after": {}})
        self.f.auth.command("phone", wrong)
        self.assertEqual(self.f.run_as("phone", "openingInventory", epoch=1, assetID=key)["status"], "pending")

    def test_explicit_claim_snapshot_or_later_claim_blocks_a_complete_cutover(self):
        self.install(self.full, [fixtures.new_id()])
        preview = self.f.preview()
        self.f.err("unresolved_claim", self.activate, preview, self.full, openingRevision=1)
        self.install(self.full, expected=1)
        self.f.auth.command("phone", self.f.req("lifecycle", action="claim", assetIDs=[], goalIDs=[self.travel]))
        self.f.err("unresolved_claim", self.activate, preview, self.full, openingRevision=2)
        with self.f.store.transaction() as state:
            with self.assertRaises(DomainError):
                opening.install(ledger(state), {"assetID": self.asset, "currency": "EUR", "assignments": self.full}, 3)
