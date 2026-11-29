"""Observable service contracts against two paired clients and the simulated bank."""

import copy
import datetime as dt
import json
import tempfile
import threading
import unittest
from contextlib import contextmanager
from uuid import UUID, uuid4

try:
    from sandbox.revolut.authority import Authority, DomainError
    from sandbox.revolut.provider import FakeProvider, ProviderError
    from sandbox.revolut import opening
    from sandbox.revolut.ledger import ledger
except ModuleNotFoundError:
    Authority = None

ASSET, OTHER, TRAVEL, EMERGENCY, THIRD = [str(UUID(int=i)) for i in range(1, 6)]


def new_id():
    return str(uuid4())


def recover_empty_ledger(authority, device, epoch):
    page = authority.command(device, dict(op="recover", epoch=epoch, throughCursor=0, afterCursor=0,
                                          receiptsOnly=True))
    return authority.command(device, dict(op="acknowledgeRecovery", epoch=epoch, throughCursor=0,
                                          recoveryToken=page["recoveryToken"]))


class MemoryStore:
    def __init__(self):
        self.lock = threading.RLock()
        self.data = {"devices": {"phone": {}, "mac": {}}, "writer": "phone", "epoch": 1,
                     "flagRevision": 0, "enabled": True}

    @contextmanager
    def transaction(self):
        with self.lock:
            copy_state = copy.deepcopy(self.data)
            yield copy_state
            self.data = copy.deepcopy(copy_state)


class Contract(unittest.TestCase):
    currency = "EUR"

    def setUp(self):
        self.assertIsNotNone(Authority, "Sandbox allocation authority is required")
        self.store = MemoryStore()
        self.now = dt.datetime(2026, 12, 15, 12, tzinfo=dt.timezone.utc).timestamp()
        self.bank = FakeProvider(clock=lambda: self.now, store=self.store)
        self.auth = Authority(self.store, self.bank, clock=lambda: self.now)
        recover_empty_ledger(self.auth, "phone", 1)

    def restart(self):
        self.bank = FakeProvider(clock=lambda: self.now, store=self.store)
        self.auth = Authority(self.store, self.bank, clock=lambda: self.now)

    def money(self, value, currency=None):
        return {"currency": currency or self.currency, "minor": str(value)}

    def amounts(self, values):
        return {key: self.money(value) for key, value in values.items()}

    def reading(self, value, *, basis="ITAV", own=True, ref=None):
        row = dict(self.money(value), basis=basis, ownFunds=own)
        if ref is not None:
            row["reference"] = ref
        self.bank.set_balances(self.currency, [row])

    def run_as(self, dev, op, **fields):
        return self.auth.command(dev, dict(op=op, **fields))

    def req(self, op, **fields):
        return dict(op=op, operationID=new_id(), epoch=self.store.data["epoch"], assetID=ASSET,
                    currency=self.currency, **fields)

    def preview(self, **fields):
        return self.auth.command("phone", self.req("preview", **fields))

    def opening_source(self, asset, currency, targets):
        with self.store.transaction() as state:
            db = ledger(state)
            entry = opening.read(db, asset)
            if entry.get("openingRevision") is None:
                opening.install(db, {"assetID": asset, "currency": currency, "assignments": targets,
                                     "cashFlowClaimIDs": []}, 0)
            return opening.read(db, asset)["openingRevision"]

    def activation(self, preview, values=None, asset=ASSET):
        revision = self.opening_source(asset, self.currency, self.amounts(values or {}))
        choice = next(i for i in preview["choices"] if i["currency"] == self.currency)
        msg = self.req("activate", attemptID=preview["attemptID"], choiceID=choice["choiceID"],
                       goals={g: self.currency for g in (values or {})},
                       assignments=self.amounts(values or {}), openingRevision=revision, hasCashFlowClaims=False)
        msg["assetID"] = asset
        return msg

    def bind(self, values=None, value=65000):
        self.reading(value)
        msg = self.activation(self.preview(), values)
        return self.auth.command("phone", msg)

    def state(self, dev="phone"):
        return self.run_as(dev, "state", assetID=ASSET)["asset"]

    def save(self, values, all_goal=None):
        asset = self.state()
        msg = self.req("save", **{k: asset[k] for k in (
            "sessionGeneration", "bindingGeneration", "accessRevision", "splitRevision")},
                       assignments=self.amounts(values), goals={g: self.currency for g in values})
        if all_goal:
            msg["allocateAllGoalID"] = all_goal
        return msg

    def refresh(self, dev="phone"):
        return self.run_as(dev, "refresh", assetID=ASSET, sessionGeneration=self.state(dev)["sessionGeneration"])

    def err(self, code, func, *args, **kwargs):
        with self.assertRaises(DomainError) as e:
            func(*args, **kwargs)
        self.assertEqual(e.exception.code, code)

    def prep(self):
        self.bind({TRAVEL: 30000, EMERGENCY: 20000})
        save = self.save({TRAVEL: 45000, EMERGENCY: 20000}, all_goal=TRAVEL)
        self.reading(80000)
        ready = self.auth.command("phone", save)
        self.assertEqual(ready["status"], "prepared")
        return save, ready, self.req("confirm", saveOperationID=save["operationID"], confirmationID=ready["confirmationID"])

    def journal(self):
        return self.run_as("phone", "recover")["journal"]

    def test_recovery_pages_have_a_fixed_head_and_writer_must_cover_it_in_order(self):
        self.bind()
        for amount in [100, 200, 300, 400]:
            self.auth.command("phone", self.save({TRAVEL: amount}))
        with self.store.transaction() as s:
            s.update(writer="mac", epoch=2, recoveryRequired="mac")
        def page(after, **fields):
            return self.run_as("mac", "recover", epoch=2, afterCursor=after, pageSize=2, receiptsOnly=True, **fields)
        page(3)
        self.assertTrue(self.run_as("mac", "state")["recoveryRequired"])
        first = page(0)
        self.assertEqual((first["cursor"], first["throughCursor"], first["hasMore"]), (2, 5, True))
        self.assertEqual([set(row) for row in first["journal"]], [{"cursor", "receiptID"}] * 2)
        self.assertEqual(page(0, throughCursor=5), first)
        self.restart()
        self.assertTrue(page(2, throughCursor=5)["hasMore"])
        self.assertTrue(self.run_as("mac", "state")["recoveryRequired"])
        self.assertEqual(self.run_as("mac", "state")["recoveryAfterCursor"], 4)
        last = page(4, throughCursor=5)
        self.assertEqual((last["cursor"], last["hasMore"]), (5, False))
        self.assertTrue(self.run_as("mac", "state")["recoveryRequired"])
        self.restart()
        self.assertEqual(page(4, throughCursor=5), last)
        self.assertEqual(page(5, throughCursor=5)["journal"], [])
        self.assertTrue(self.run_as("mac", "state")["recoveryRequired"])
        ack = dict(op="acknowledgeRecovery", epoch=2, throughCursor=5, recoveryToken=last["recoveryToken"])
        self.assertEqual(self.auth.command("mac", ack)["status"], "recoveryAcknowledged")
        self.assertFalse(self.run_as("mac", "state")["recoveryRequired"])
        self.auth.command("mac", self.save({TRAVEL: 500}))
        self.assertEqual(self.auth.command("mac", ack)["cursor"], 5)
        self.assertEqual(page(4, throughCursor=5)["journal"], last["journal"])
        self.assertEqual(page(5)["cursor"], 6)
        for invalid in [0, -1, 129, True]:
            self.err("invalid_cursor", self.run_as, "mac", "recover", pageSize=invalid)

    def test_only_an_explicit_ack_of_the_current_writer_epoch_and_head_releases_writes(self):
        from sandbox.revolut.identity import transfer
        for head in (0, 1):
            with self.subTest(head=head):
                self.setUp()
                if head:
                    self.bind()
                with self.store.transaction() as state:
                    old_epoch = transfer(state, "mac")
                def gate():
                    return self.run_as("mac", "state")["recoveryRequired"]
                def read(epoch):
                    return self.run_as("mac", "recover", epoch=epoch, receiptsOnly=True, pageSize=2,
                                       afterCursor=0, throughCursor=head)
                for legacy in ({}, {"afterCursor": head}, {"afterCursor": 0, "throughCursor": head}):
                    self.assertNotIn("recoveryToken", self.run_as("mac", "recover", **legacy))
                    self.assertTrue(gate())
                old = read(old_epoch)
                self.assertTrue(gate())
                self.assertEqual(read(old_epoch), old)
                self.err("recovery_required", self.auth.command, "mac", self.req("reserveOpening"))
                old_ack = dict(op="acknowledgeRecovery", epoch=old_epoch, throughCursor=head,
                               recoveryToken=old["recoveryToken"])
                with self.store.transaction() as state:
                    transfer(state, "phone")
                    new_epoch = transfer(state, "mac")
                self.restart()
                self.err("epoch_conflict", read, old_epoch)
                self.err("epoch_conflict", self.auth.command, "mac", old_ack)
                self.assertTrue(gate())
                self.assertEqual(self.run_as("mac", "state")["recoveryAfterCursor"], 0)
                self.err("recovery_unconfirmed", self.auth.command, "mac", dict(old_ack, epoch=new_epoch))
                new = read(new_epoch)
                self.assertNotEqual(new["recoveryToken"], old["recoveryToken"])
                self.assertTrue(gate())
                ack = dict(old_ack, epoch=new_epoch, recoveryToken=new["recoveryToken"])
                self.err("recovery_unconfirmed", self.auth.command, "mac", dict(ack, throughCursor=head+1))
                self.err("writer_required", self.auth.command, "phone", ack)
                accepted = self.auth.command("mac", ack)
                self.restart()
                self.assertEqual(self.auth.command("mac", ack), accepted)
                self.assertFalse(gate())
                self.assertEqual(self.run_as("mac", "state")["acknowledgedRecoveryCursor"], head)
                self.assertEqual(self.run_as("mac", "reserveOpening", epoch=new_epoch, currency=self.currency,
                                             operationID=new_id())["status"], "reserved")

    def test_pre_acknowledgment_store_requires_a_new_handshake_without_losing_the_existing_split(self):
        self.bind({TRAVEL: 3500})
        with self.store.transaction() as state:
            state.pop("writerRecoveryProgress")
            state["recoveryRequired"] = None
        self.restart()
        self.run_as("phone", "recover")
        self.assertTrue(self.run_as("phone", "state")["recoveryRequired"])
        self.err("recovery_required", self.auth.command, "phone", self.save({TRAVEL: 5000}))
        proof = self.run_as("phone", "recover", epoch=1, receiptsOnly=True, throughCursor=1)
        self.run_as("phone", "acknowledgeRecovery", epoch=1, throughCursor=1, recoveryToken=proof["recoveryToken"])
        self.assertEqual(self.state()["assignments"], self.amounts({TRAVEL:3500}))

    def test_detailed_and_receipt_recovery_stay_below_the_native_response_limit(self):
        self.bind()
        targets = self.amounts({new_id(): 12345 for _ in range(1300)})
        with self.store.transaction() as s:
            events = s["revolut"]["journal"]
            for cursor in range(2, 80):
                events.append(dict(events[0], cursor=cursor, receiptID=new_id(), assignments=targets))
        full = self.run_as("mac", "recover", pageSize=128)
        compact = self.run_as("mac", "recover", pageSize=128, receiptsOnly=True)
        self.assertTrue(full["hasMore"])
        self.assertFalse(compact["hasMore"])
        self.assertEqual(compact["cursor"], 79)
        self.assertLess(len(json.dumps(full).encode()), 4 * 1024 * 1024)

    def test_start_undo_restart_at_the_same_financial_cursor_are_three_distinct_transitions(self):
        self.bind({TRAVEL: 300})
        def command(goals):
            return self.req("trackMonth", month="2026-12", timeZone="UTC", goalIDs=goals)
        first, undo, again = command([TRAVEL]), command([]), command([TRAVEL])
        for request in [first, undo, again]:
            accepted = self.auth.command("phone", request)
            self.restart()
            self.assertEqual(self.auth.command("phone", request), accepted)
        db = self.store.data["revolut"]
        self.assertEqual(len(db["journal"]), 1)
        self.assertEqual([r["goalIDs"] for r in db["tracked"][ASSET+"/2026-12"]], [[TRAVEL], [], [TRAVEL]])

    def test_link_manual_rebase_and_typed_projection_on_two_clients(self):
        self.reading(65000)
        msg = self.activation(self.preview(), {TRAVEL: 30000, EMERGENCY: 20000})
        result = self.auth.command("phone", msg)
        self.restart()
        self.assertEqual(self.auth.command("phone", msg), result)
        self.assertEqual(self.state("mac")["projection"], self.state()["projection"])
        self.assertEqual(self.state()["projection"]["free"], self.money(15000))
        self.assertEqual([e["kind"] for e in self.journal()], ["activated"])
        self.assertFalse(any(e.get("contributions") for e in self.journal()))

    def test_consent_and_credit_semantics_precede_bank_capacity(self):
        self.bank.configure(transactions=True)
        before = self.bank.balance_calls
        self.err("invalid_consent", self.preview)
        self.assertEqual(self.bank.balance_calls, before)
        self.assertEqual(len(self.bank.closed_sessions), 1)
        self.bank.configure(transactions=False)
        self.reading(65000, basis="CLBD")
        booked = self.preview()
        choice = next(i for i in booked["choices"] if i["currency"] == self.currency)
        self.assertFalse(choice["eligible"])
        self.assertEqual(choice["balance"], self.money(65000))
        self.err("funding_unknown", self.auth.command, "phone", self.activation(booked))
        self.reading(65000, own=None)
        self.assertFalse(next(i for i in self.preview()["choices"] if i["currency"] == self.currency)["eligible"])

    def test_native_rounding_balance_sign_fail_closed_and_obligations(self):
        self.bind({THIRD: 10000, EMERGENCY: 10000, TRAVEL: 10000}, value=10000)
        self.assertEqual(self.state()["projection"]["funded"], self.amounts({TRAVEL:3334, EMERGENCY:3333, THIRD:3333}))
        for value in (0, -1234):
            self.reading(value)
            self.refresh()
            projection = self.state()["projection"]
            self.assertEqual(projection["balance"], self.money(value))
            self.assertEqual(projection["free"], self.money(0))
            self.assertEqual(projection["shortfall"], self.money(30000))
        self.bank.set_balances(self.currency, [])
        self.refresh()
        self.assertIsNone(self.state().get("projection"))
        self.assertEqual(self.state()["assignments"][TRAVEL], self.money(10000))

    def test_allocate_all_prepared_replay_after_restart_then_exactly_one_confirm(self):
        old = self.bank.balance_calls
        save, ready, confirm = self.prep()
        after = self.bank.balance_calls
        self.assertGreater(after, old)
        self.assertEqual(ready["snapshotRevision"], self.state()["snapshotRevision"])
        self.assertEqual(ready["flagRevision"], self.run_as("mac", "state")["flagRevision"])
        self.assertEqual(ready["free"], self.money(30000))
        self.assertEqual(ready["assignments"], self.amounts({TRAVEL:60000, EMERGENCY:20000}))
        self.now += 30
        self.restart()
        self.assertEqual(self.auth.command("phone", save), ready)
        self.assertEqual(self.bank.balance_calls, after)
        self.assertEqual(self.state()["assignments"][TRAVEL], self.money(30000))
        self.now += 29
        done = self.auth.command("phone", confirm)
        self.now += 100
        self.restart()
        self.assertEqual(self.auth.command("phone", confirm), done)
        another = dict(confirm, operationID=new_id())
        self.assertEqual(self.auth.command("phone", another)["receiptID"], done["receiptID"])
        self.assertEqual(self.bank.balance_calls, after)
        self.assertEqual(self.state("mac")["projection"]["free"], self.money(0))
        self.assertEqual(len([j for j in self.journal() if j["kind"] == "split"]), 1)
        self.err("operation_conflict", self.auth.command, "phone", dict(confirm, currency="GBP" if self.currency == "EUR" else "EUR"))

    def test_booked_balance_of_same_currency_invalidates_with_no_confirm_read(self):
        _, ready, confirm = self.prep()
        self.reading(80000, basis="CLBD")
        self.refresh("mac")
        self.now += 10
        calls = self.bank.balance_calls
        self.err("confirmation_invalid", self.auth.command, "phone", confirm)
        self.assertEqual(self.bank.balance_calls, calls)
        self.assertEqual(self.state("mac")["assignments"], self.amounts({TRAVEL:30000, EMERGENCY:20000}))
        self.assertIsNone(self.state("mac").get("projection"))

    def test_supersession_flag_cycle_and_expiry_each_invalidate_permanently(self):
        for condition in ("same_amount", "role", "flag_cycle", "expiry"):
            with self.subTest(condition=condition):
                self.setUp()
                save, ready, confirm = self.prep()
                if condition == "same_amount":
                    self.refresh("mac")
                elif condition == "role":
                    with self.store.transaction() as s:
                        s.update(writer="mac", epoch=2)
                elif condition == "flag_cycle":
                    with self.store.transaction() as s:
                        s.update(enabled=True, flagRevision=2)
                else:
                    self.now = ready["expiresAt"]
                calls = self.bank.balance_calls
                with self.assertRaises(DomainError):
                    self.auth.command("phone", confirm)
                self.assertEqual(self.bank.balance_calls, calls)
                self.assertEqual(len(self.journal()), 1)
                self.assertNotEqual(self.auth.command("phone", save)["status"], "prepared")

    def test_service_serializes_writer_epoch_and_whole_split(self):
        self.bind()
        save = self.save({TRAVEL:40000})
        competitor = self.save({EMERGENCY:40000})
        self.err("writer_required", self.auth.command, "mac", competitor)
        self.auth.command("phone", save)
        self.err("split_conflict", self.auth.command, "phone", competitor)
        self.assertEqual(self.state("mac")["projection"]["free"], self.money(25000))
        self.assertEqual(len(self.journal()), 2)

    def delayed(self, call):
        entered, resume = threading.Event(), threading.Event()
        def pause():
            entered.set()
            if not resume.wait(5):
                raise TimeoutError("delayed provider response was not released")
        self.bank.next_read_hook = pause
        result = {}
        def worker():
            try:
                result["value"] = call()
            except Exception as exc:
                result["error"] = exc
        thread = threading.Thread(target=worker)
        thread.start()
        self.assertTrue(entered.wait(3))
        return thread, resume, result

    def test_inflight_writer_loses_epoch_before_save_commit(self):
        self.bind()
        msg = self.save({TRAVEL:40000})
        original = self.state()
        th, release, result = self.delayed(lambda:self.auth.command("phone", msg))
        with self.store.transaction() as s:
            s.update(epoch=2, writer="mac")
        release.set()
        th.join(4)
        self.assertIsInstance(result.get("error"), DomainError)
        self.assertEqual(self.state("mac")["splitRevision"], original["splitRevision"])
        self.assertEqual(self.state()["projection"]["free"], self.money(65000))
        self.assertEqual(len(self.journal()), 1)

    def test_late_viewer_does_not_supersede_newer_read_without_bank_reference(self):
        self.bind()
        th, release, result = self.delayed(lambda:self.refresh("mac"))
        self.reading(40000)
        save = self.save({TRAVEL:65000}, all_goal=TRAVEL)
        ready = self.auth.command("phone", save)
        snap = self.state()["snapshotRevision"]
        release.set()
        th.join(4)
        self.assertEqual(self.state()["snapshotRevision"], snap)
        self.assertEqual(self.state("mac")["projection"]["free"], self.money(40000))
        c = self.req("confirm", saveOperationID=save["operationID"], confirmationID=ready["confirmationID"])
        calls = self.bank.balance_calls
        self.auth.command("phone", c)
        self.assertEqual(self.bank.balance_calls, calls)

    def test_cash_flow_race_and_permanent_lifecycle_guard_after_zero_and_unlink(self):
        first = self.activation(self.preview(), {TRAVEL:30000})
        def lifecycle(action, assets, goals):
            return self.run_as("phone","lifecycle", epoch=1, operationID=new_id(), action=action,
                               assetIDs=assets, goalIDs=goals)
        lifecycle("claim",[ASSET],[])
        with self.assertRaises(DomainError):
            self.auth.command("phone", first)
        self.setUp()
        candidate = self.activation(self.preview(), {TRAVEL:30000})
        lifecycle("cancel",[],[TRAVEL])
        self.err("ineligible_goal", self.auth.command, "phone", candidate)
        self.setUp()
        self.bind({TRAVEL:30000, EMERGENCY:20000})
        for action in ["claim","finish","cancel","delete","archive","settle","legacyReview","autoComplete","undo","exchange"]:
            self.err("unsupported_in_pilot", lifecycle, action, [ASSET,OTHER],[THIRD,TRAVEL])
        self.assertEqual(self.state()["projection"]["free"], self.money(15000))
        self.auth.command("phone", self.save({TRAVEL:0, EMERGENCY:20000}))
        self.assertEqual(self.state()["projection"]["free"], self.money(45000))
        self.auth.command("phone", self.req("unlink", sessionGeneration=self.state()["sessionGeneration"]))
        self.err("unsupported_in_pilot", lifecycle,"delete",[],[TRAVEL])
        self.assertIsNone(self.state().get("projection"))

    def test_persisted_hold_blocks_bypass_until_exact_binding_restored(self):
        self.bind({EMERGENCY:20000})
        hold = new_id()
        with self.store.transaction() as s:
            a = s["revolut"]["assets"][ASSET]
            a["holds"][hold] = {"goalID":TRAVEL, "amount":self.money(30000), "status":"protected"}
        self.refresh()
        self.assertEqual(self.state()["projection"]["free"], self.money(15000))
        self.refresh()
        self.err("unsupported_in_pilot", self.auth.command, "phone", dict(self.save({EMERGENCY:20000}), reserves={}))
        self.err("unsupported_in_pilot", self.auth.command, "phone", self.req("markPosted"))
        gen = self.state()["sessionGeneration"]
        self.auth.command("phone", self.req("unlink", sessionGeneration=gen))
        self.auth.command("phone", self.req("disconnect", sessionGeneration=gen))
        self.restart()
        msg = self.req("preview")
        msg["assetID"] = OTHER
        p = self.auth.command("phone",msg)
        self.err("protected_holding", self.auth.command, "phone", self.activation(p,asset=OTHER))
        p = self.preview()
        self.auth.command("phone",self.activation(p,{EMERGENCY:20000}))
        self.assertEqual(self.state("mac")["projection"]["free"], self.money(15000))
        self.assertEqual(len(self.state()["reserves"]), 1)
        self.assertEqual(self.journal(), self.journal())

    def test_month_close_uses_native_funded_delta_and_immutable_period_end(self):
        self.now = dt.datetime(2026,12,31,23,58,tzinfo=dt.timezone.utc).timestamp()
        self.bind({TRAVEL:30000, EMERGENCY:20000}, value=40000)
        self.auth.command("phone", self.req("trackMonth", month="2026-12", timeZone="UTC", goalIDs=[TRAVEL]))
        self.auth.command("phone", self.save({TRAVEL:25000, EMERGENCY:15000}))
        self.now += 180
        self.reading(80000)
        self.refresh()
        self.auth.command("phone", self.save({TRAVEL:1000, EMERGENCY:1000}))
        msg = self.req("closeMonth",month="2026-12",timeZone="UTC",throughCursor=0,goalIDs=[TRAVEL])
        self.assertEqual(self.auth.command("phone",msg)["status"],"pending")
        msg.update(operationID=new_id(),throughCursor=self.run_as("mac","state")["cursor"])
        closed = self.auth.command("phone",msg)
        self.assertEqual(closed["goalValues"],self.amounts({TRAVEL:25000}))
        self.assertEqual(closed["contributions"],self.amounts({TRAVEL:1000}))
        self.restart()
        self.assertEqual(self.auth.command("phone",msg),closed)

    def test_january_read_cannot_value_december_or_turn_unknown_into_zero(self):
        self.now = dt.datetime(2026,12,28,12,tzinfo=dt.timezone.utc).timestamp()
        self.bind({TRAVEL:30000})
        self.auth.command("phone", self.req("trackMonth", month="2026-12", timeZone="UTC", goalIDs=[TRAVEL]))
        self.now = dt.datetime(2027,1,1,0,1,tzinfo=dt.timezone.utc).timestamp()
        self.reading(80000)
        self.refresh()
        msg = self.req("closeMonth",month="2026-12",timeZone="UTC",throughCursor=1,goalIDs=[TRAVEL])
        closed = self.auth.command("phone",msg)
        self.assertIsNone(closed.get("goalValues"))
        self.assertEqual(closed["status"],"closed")
        self.assertEqual(self.auth.command("mac",msg), closed)

    def test_renew_identity_new_uid_and_old_generation_cannot_change_it(self):
        self.bind({TRAVEL:30000, EMERGENCY:20000})
        g1 = self.state()["sessionGeneration"]
        self.bank.configure(rotateUID=True, invalidatePrior=True)
        renew = self.req("renew",sessionGeneration=g1)
        p = self.auth.command("phone",renew)
        self.assertIsNone(self.state("mac").get("projection"))
        self.auth.command("phone", self.activation(p,{TRAVEL:30000,EMERGENCY:20000}))
        g2 = self.state()["sessionGeneration"]
        self.assertGreater(g2,g1)
        self.auth.command("phone", self.req("disconnect",sessionGeneration=g1))
        self.assertEqual(self.state()["sessionGeneration"],g2)
        self.assertEqual(self.state()["projection"]["free"],self.money(15000))
        self.bank.configure(primaryHash="another")
        incompatible = self.auth.command("phone", self.req("renew",sessionGeneration=g2))
        self.err("identity_mismatch",self.auth.command,"phone",self.activation(incompatible,{TRAVEL:30000,EMERGENCY:20000}))
        self.assertIsNone(self.state("mac").get("projection"))

    def test_replay_requires_auth_and_ended_funding_cannot_be_recovered(self):
        save, ready, confirm = self.prep()
        self.auth.command("phone",confirm)
        with self.store.transaction() as s:
            del s["devices"]["mac"]
        self.err("unpaired",self.auth.command,"mac",confirm)
        self.auth.command("phone",self.req("disconnect",sessionGeneration=self.state()["sessionGeneration"]))
        self.assertNotIn("free",self.auth.command("phone",save))
        self.assertNotIn("projection",self.auth.command("phone",confirm))
        self.assertIsNone(self.state().get("staleBalance"))


    def test_aged_or_revoked_permission_purges_provider_material_but_preserves_held_goal(self):
        self.bank.configure(consentSeconds=120)
        self.bind({TRAVEL:30000})
        hold = new_id()
        with self.store.transaction() as s:
            a = s["revolut"]["assets"][ASSET]
            a["holds"][hold] = {"goalID":THIRD, "amount":self.money(500), "status":"protected"}
        self.now += 120
        state = self.run_as("mac","state",assetID=ASSET)
        self.assertIn(THIRD, state["enrolledGoalIDs"])
        self.assertIsNone(state["asset"].get("projection"))
        self.assertIsNone(state["asset"].get("staleBalance"))
        self.assertEqual(state["asset"]["phase"],"disconnected")
        self.assertNotIn("mapping",self.store.data["revolut"]["assets"][ASSET])
        self.err("unsupported_in_pilot", self.auth.command, "phone",
                 self.req("lifecycle",action="cancel",assetIDs=[],goalIDs=[THIRD]))

    def test_unlink_and_cleanup_are_generation_scoped_and_cleanup_survives_restart(self):
        self.bind()
        gen = self.state()["sessionGeneration"]
        self.bank.configure(deleteResult="HTTP_404")
        self.auth.command("phone", self.req("unlink", sessionGeneration=gen))
        before = self.run_as("mac","cleanup",assetID=ASSET,sessionGeneration=gen)
        self.assertEqual(before["cleanupStatus"],"awaitingDisconnect")
        self.auth.command("phone", self.req("disconnect",sessionGeneration=gen))
        self.assertEqual(self.state()["cleanupStatus"],"pending")
        self.restart()
        self.bank.configure(deleteResult="CLOSED_SESSION")
        self.auth.retry_cleanup()
        self.assertEqual(self.state()["cleanupStatus"],"sessionClosed")
        self.assertEqual(len(self.bank.closed_sessions),1)
        self.auth.retry_cleanup()
        self.assertEqual(len(self.bank.closed_sessions),1)

    def test_reselection_requires_proof_and_wrong_generation_denial_cannot_purge_new(self):
        self.bind({TRAVEL:30000,EMERGENCY:20000})
        old = self.state()
        self.bank.configure(readError="ASPSP_ACCOUNT_NOT_ACCESSIBLE")
        th, release, result = self.delayed(lambda: self.refresh("mac"))
        self.bank.configure(readError=None,rotateUID=True)
        p = self.auth.command("phone",self.req("renew",sessionGeneration=old["sessionGeneration"]))
        self.auth.command("phone",self.activation(p,{TRAVEL:30000,EMERGENCY:20000}))
        release.set()
        th.join(4)
        self.assertEqual(self.state()["projection"]["free"],self.money(15000))
        self.bank.configure(readError="ASPSP_ACCOUNT_NOT_ACCESSIBLE")
        self.refresh()
        denied = self.state()
        self.assertEqual(denied["phase"],"accountDenied")
        self.assertGreater(denied["accessRevision"],old["accessRevision"])
        self.assertIsNone(denied.get("staleBalance"))
        self.bank.configure(readError=None)
        msg = self.req("reselect",sessionGeneration=denied["sessionGeneration"],accessRevision=denied["accessRevision"])
        th, release, result = self.delayed(lambda:self.auth.command("phone",msg))
        try:
            with self.assertRaises(DomainError):
                self.refresh("mac")
            self.assertIsNone(self.state().get("projection"))
        finally:
            release.set()
            th.join(4)
        self.assertEqual(result["value"]["status"],"restored")
        self.assertEqual(self.state()["projection"]["free"],self.money(15000))

    def test_abandoned_renewal_needs_fresh_consent_and_non_unique_primary_cannot_match(self):
        self.bind()
        g1 = self.state()["sessionGeneration"]
        self.bank.configure(invalidatePrior=True)
        p = self.auth.command("phone",self.req("renew",sessionGeneration=g1))
        self.auth.command("phone",self.req("abandon",attemptID=p["attemptID"]))
        self.err("consent_ended",self.auth.command,"phone",self.req("restore",sessionGeneration=g1))
        self.assertIsNone(self.state().get("projection"))
        self.setUp()
        from sandbox.revolut.provider import default_account
        first = default_account()
        second = dict(first,uid="second",label="Sandbox •• 0002",primaryHash=first["primaryHash"])
        self.bank.set_accounts([first,second])
        p = self.preview()
        self.assertFalse(any(c["eligible"] for c in p["choices"]))

    def test_history_and_report_never_use_booking_or_rounded_display_as_funding(self):
        self.bind({TRAVEL:50000,EMERGENCY:30000},value=80000)
        self.reading(65237)
        self.refresh()
        base = "GBP" if self.currency == "EUR" else "EUR"
        report = self.run_as("mac","report",baseCurrency=base)
        self.assertFalse(report["complete"])
        totals = report["byCurrency"][self.currency]
        self.assertEqual(totals["balance"],self.money(65237))
        self.assertEqual(totals["funded"],self.money(65237))
        self.assertEqual(totals["fundedByGoal"],self.amounts({TRAVEL:40773, EMERGENCY:24464}))
        self.reading(65237,basis="CLBD")
        self.refresh()
        report = self.run_as("mac","report",baseCurrency=self.currency)
        self.assertFalse(report["complete"])
        self.assertNotIn("balance",report["byCurrency"][self.currency])
        self.err("currency_mismatch",self.run_as,"mac","recover",assetID=ASSET,currency=base)

    def test_amount_precision_overflow_and_unknown_protection_never_create_a_split(self):
        self.bind()
        revision = self.state()["splitRevision"]
        for bad in ("1.2","-1","+1","9223372036854775808","3e4","-0"):
            msg = self.save({TRAVEL:0})
            msg["assignments"][TRAVEL] = self.money(bad)
            with self.assertRaises(DomainError):
                self.auth.command("phone",msg)
        with self.assertRaises(DomainError):
            self.auth.command("phone",self.save({TRAVEL:(1<<63)-1,EMERGENCY:1}))
        with self.store.transaction() as s:
            s["revolut"]["assets"][ASSET]["holds"][new_id()] = {"amount":self.money(100),"status":"protected"}
        self.refresh()
        self.assertIsNone(self.state().get("projection"))
        self.assertEqual(self.state()["splitRevision"],revision)

    def test_fresh_save_validates_increase_reduction_headers_and_cooldown(self):
        self.bind({TRAVEL:30000})
        self.reading(40000)
        self.err("insufficient_funds",self.auth.command,"phone",self.save({TRAVEL:50000}))
        self.setUp()
        self.bind({TRAVEL:60000})
        self.reading(40000)
        self.auth.command("phone",self.save({TRAVEL:50000}))
        self.assertEqual(self.state()["projection"]["shortfall"],self.money(10000))
        self.bank.configure(requiredHeaders=["PSU-IP-Address","PSU-User-Agent"])
        self.auth.scheduled_refresh(ASSET)
        self.assertEqual(self.bank.snapshot()["lastInteractiveHeaders"],[])
        m = self.save({TRAVEL:45000})
        m["psuHeaders"] = {"PSU-IP-Address":"127.0.0.1","PSU-User-Agent":"Sandbox"}
        self.auth.command("phone",m)
        after = self.state()
        self.bank.configure(readError="provider_timeout")
        m = self.save({TRAVEL:40000})
        m["psuHeaders"] = {"PSU-IP-Address":"127.0.0.1","PSU-User-Agent":"Sandbox"}
        self.err("provider_timeout",self.auth.command,"phone",m)
        self.assertEqual(self.state()["phase"],"stale")
        self.assertEqual(self.state()["staleBalance"],self.money(40000))
        self.assertEqual(self.state()["splitRevision"],after["splitRevision"])
        self.bank.configure(readError=None,cooldownUntil=self.now+40)
        self.auth.scheduled_refresh(ASSET)
        calls = self.bank.balance_calls
        self.err("provider_cooldown",self.auth.scheduled_refresh,ASSET)
        self.assertEqual(self.bank.balance_calls,calls)
        self.now+=40
        self.auth.scheduled_refresh(ASSET)
        self.assertIsNotNone(self.state().get("projection"))

    def test_conflicting_and_regressing_provider_reference_and_expired_evidence(self):
        self.bind()
        self.reading(20000,ref=3)
        self.refresh()
        self.reading(40000,ref=2)
        self.refresh()
        self.assertEqual(self.state()["projection"]["free"],self.money(20000))
        self.reading(10000,ref=3)
        self.refresh()
        self.assertIsNone(self.state().get("projection"))
        self.reading(35000,ref=4)
        self.refresh()
        self.now+=6*60*60
        self.assertIsNone(self.state().get("projection"))
        self.assertEqual(self.state()["phase"],"stale")

    def test_two_first_link_commits_and_mismatched_renewal_select_only_one_holding(self):
        a = self.preview()
        m = self.req("preview")
        m.update(assetID=OTHER,currency="EUR" if self.currency == "GBP" else "GBP")
        b = self.auth.command("phone",m)
        link_a = self.activation(a)
        chosen = next(c for c in b["choices"] if c["currency"]==m["currency"])
        link_b = dict(m,op="activate",operationID=new_id(),attemptID=b["attemptID"],choiceID=chosen["choiceID"],
                      openingRevision=self.opening_source(OTHER, m["currency"], {}),
                      hasCashFlowClaims=False,goals={},assignments={})
        self.auth.command("phone",link_a)
        self.err("holding_already_active",self.auth.command,"phone",link_b)
        self.bank.set_balances(self.currency,[])
        self.refresh()
        self.assertIsNone(self.state().get("projection"))
        p = self.auth.command("phone",self.req("renew",sessionGeneration=self.state()["sessionGeneration"]))
        self.assertFalse(any(c["currency"]==self.currency for c in p["choices"]))
        self.err("currency_mismatch",self.auth.command,"phone",dict(link_a,operationID=new_id(),
                 attemptID=p["attemptID"],choiceID=p["choices"][0]["choiceID"]))
        g = self.state()["sessionGeneration"]
        self.auth.command("phone",self.req("disconnect",sessionGeneration=g))
        m["operationID"]=new_id()
        fresh = self.auth.command("phone",m)
        chosen = next(c for c in fresh["choices"] if c["currency"]==m["currency"])
        later = self.auth.command("phone",dict(link_b,operationID=new_id(),attemptID=fresh["attemptID"],choiceID=chosen["choiceID"]))
        self.assertEqual(later["assignments"],{})

    def test_allocation_goal_changes_outside_a_prepared_split_invalidate_confirmation(self):
        self.bind({EMERGENCY:20000},value=65000)
        save = self.save({EMERGENCY:20000,TRAVEL:45000},all_goal=TRAVEL)
        self.reading(80000)
        ready = self.auth.command("phone",save)
        self.run_as("phone","lifecycle",epoch=1,operationID=new_id(),action="cancel",assetIDs=[],goalIDs=[TRAVEL])
        self.err("confirmation_invalid",self.auth.command,"phone",self.req("confirm",saveOperationID=save["operationID"],
                                                                           confirmationID=ready["confirmationID"]))
        self.assertEqual(self.state()["assignments"],self.amounts({EMERGENCY:20000}))

    def test_same_unchanged_allocate_all_preview_commits_once_and_cannot_replace_reserves(self):
        self.bind({EMERGENCY:20000,TRAVEL:30000})
        m = self.save({TRAVEL:45000, EMERGENCY:20000},all_goal=TRAVEL)
        calls = self.bank.balance_calls
        receipt = self.auth.command("phone",m)
        self.assertEqual(receipt["status"],"committed")
        self.assertEqual(self.auth.command("phone",m),receipt)
        self.assertEqual(self.bank.balance_calls,calls+1)
        self.assertEqual(self.state()["projection"]["free"],self.money(0))
        self.err("unsupported_in_pilot",self.auth.command,"phone",dict(m,operationID=new_id(),releaseHold=True))


    def test_session_ending_after_preview_cannot_activate_or_expose_funding(self):
        p = self.preview()
        with self.store.transaction() as s:
            session = next(iter(s["fakeBank"]["sessions"].values()))
            session["status"] = "REVOKED_SESSION"
        self.err("consent_ended",self.auth.command,"phone",self.activation(p))
        self.assertNotIn("asset",self.run_as("mac","state"))
        self.bind()
        before = self.bank.balance_calls
        msg = self.req("preview")
        msg["assetID"] = OTHER
        self.err("holding_already_active",self.auth.command,"phone",msg)
        self.assertEqual(self.bank.balance_calls,before)

    def test_late_bank_revocation_from_an_old_writer_still_purges_the_addressed_session(self):
        self.bind({TRAVEL:30000})
        m = self.save({TRAVEL:25000})
        self.bank.configure(readError="REVOKED_SESSION")
        th,release,result=self.delayed(lambda:self.auth.command("phone",m))
        with self.store.transaction() as s:
            s.update(epoch=2,writer="mac")
        release.set()
        th.join(4)
        self.assertIsInstance(result.get("error"),DomainError)
        self.assertEqual(self.state("mac")["phase"],"disconnected")
        self.assertEqual(self.state("mac")["cleanupStatus"],"bankRevoked")
        self.assertEqual(self.state("mac")["assignments"][TRAVEL],self.money(30000))
        self.assertEqual(len(self.journal()),1)

    def test_track_month_progress_and_reopen_remain_private_and_dated(self):
        self.bind({TRAVEL:30000,EMERGENCY:20000},value=40000)
        tracking = self.req("trackMonth",month="2026-12",timeZone="UTC",goalIDs=[TRAVEL])
        self.auth.command("phone",tracking)
        self.auth.command("phone",self.save({TRAVEL:25000,EMERGENCY:15000}))
        args={"assetID":ASSET,"month":"2026-12","timeZone":"UTC","goalIDs":[TRAVEL,EMERGENCY]}
        report=self.run_as("mac","monthProgress",**args)
        self.assertEqual(report["status"],"progress")
        self.assertEqual(report["contributions"],self.amounts({TRAVEL:1000}))
        self.assertEqual(self.run_as("mac","month",assetID=ASSET,month="2026-12")["status"],"pending")
        m=dict(args,op="closeMonth",epoch=1,operationID=new_id(),throughCursor=2)
        self.auth.command("phone",m)
        self.auth.command("phone",self.req("disconnect",sessionGeneration=self.state()["sessionGeneration"]))
        reopened=self.run_as("mac","month",assetID=ASSET,month="2026-12")
        self.assertEqual(reopened["goalValues"],self.amounts({TRAVEL:25000}))
        self.assertEqual(reopened["contributions"],self.amounts({TRAVEL:1000}))

    def test_regressing_bank_time_cannot_fund_a_save_or_replace_the_last_read(self):
        self.bind(value=40000)
        current = self.state()
        self.now += 60
        self.bank.set_balances(self.currency, [dict(self.money(65000), basis="ITAV", ownFunds=True,
                                                   observedAt=current["observedAt"] - 3600)])
        request = self.save({TRAVEL: 60000})
        self.err("superseded_read", self.auth.command, "phone", request)
        calls = self.bank.balance_calls
        self.err("superseded_read", self.auth.command, "phone", request)
        self.assertEqual(self.bank.balance_calls, calls)
        result = self.state("mac")
        self.assertEqual(result["snapshotRevision"], current["snapshotRevision"])
        self.assertEqual(result["projection"]["free"], self.money(40000))
        self.assertEqual([e["kind"] for e in self.journal()], ["activated"])

    def test_reconnect_without_retained_identity_requires_evidence_from_the_new_attempt(self):
        self.bind(value=40000)
        self.reading(40000, ref=12)
        self.refresh()
        as_of = self.now
        self.auth.command("phone", self.req("disconnect", sessionGeneration=self.state()["sessionGeneration"]))
        self.restart()
        detached = self.store.data["revolut"]["assets"][ASSET]
        self.assertNotIn("protectedMatch", detached)
        self.assertNotIn("ordering", detached)
        before = self.journal()
        self.now += 60
        self.bank.configure(rotateUID=True)
        self.bank.set_balances(self.currency, [
            dict(self.money(65000), basis="ITAV", ownFunds=True, observedAt=as_of - 3600, reference=11)
        ])
        self.err("superseded_read", self.auth.command, "phone", self.activation(self.preview()))
        self.assertNotIn("projection", self.state("mac"))
        with self.assertRaises(DomainError):
            self.auth.command("phone", self.save({TRAVEL: 60000}))
        self.assertEqual(self.journal(), before)
        self.reading(41000, ref=13)
        self.auth.command("phone", self.activation(self.preview()))
        self.assertEqual(self.state("mac")["projection"]["free"], self.money(41000))

    def test_renewal_keeps_the_order_of_evidence_privately_bound_to_the_same_holding(self):
        for age, ref, expected in [(3600, 11, "superseded_read"), (3600, 13, "superseded_read"),
                                    (0, 11, "superseded_read"), (0, 12, "funding_unknown")]:
            with self.subTest(age=age, ref=ref):
                self.setUp()
                self.bind(value=40000)
                self.reading(40000, ref=12)
                self.refresh()
                original = self.state()
                self.bank.configure(rotateUID=True)
                self.bank.set_balances(self.currency, [dict(self.money(65000), basis="ITAV", ownFunds=True,
                                                           observedAt=self.now-age, reference=ref)])
                renew = self.req("renew", sessionGeneration=original["sessionGeneration"])
                proposed = self.auth.command("phone", renew)
                self.restart()
                self.err(expected, self.auth.command, "phone", self.activation(proposed))
                self.assertNotIn("projection", self.state("mac"))
                with self.assertRaises(DomainError):
                    self.auth.command("phone", self.save({TRAVEL:60000}))
                self.assertEqual(self.state()["assignments"], {})
                self.now += 1
                self.reading(41000, ref=13)
                fresh = self.auth.command("phone", dict(renew, operationID=new_id()))
                self.auth.command("phone", self.activation(fresh))
                self.assertEqual(self.state("mac")["projection"]["free"], self.money(41000))

    def test_first_enrollment_time_is_service_history_and_an_undated_hold_has_no_invented_time(self):
        self.bind({TRAVEL: 20000})
        first = self.now
        self.now += 10
        self.auth.command("phone", self.save({TRAVEL: 10000, EMERGENCY: 10000}))
        with self.store.transaction() as s:
            asset = s["revolut"]["assets"][ASSET]
            asset["holds"][new_id()] = {"status": "protected", "goalID": THIRD, "amount": self.money(100)}
        state = self.run_as("mac", "state")
        self.assertIn(THIRD, state["enrolledGoalIDs"])
        self.assertEqual(state.get("goalFirstEnrollmentAt"), {TRAVEL: first, EMERGENCY: self.now})
        with self.store.transaction() as s:
            db = s["revolut"]
            db["goals"][TRAVEL].pop("enrolledAt")
            db["assets"][ASSET]["goalEnrollment"].pop(TRAVEL)
        self.now += 1
        self.auth.command("phone", self.save({TRAVEL: 9000, EMERGENCY: 10000}))
        self.assertNotIn(TRAVEL, self.run_as("mac", "state")["goalFirstEnrollmentAt"])

    def test_ordering_footprint_is_private_and_discarded_with_the_last_obligation(self):
        for protected in [False, True]:
            with self.subTest(protected=protected):
                self.setUp()
                targets = {TRAVEL: 1000} if protected else {}
                self.bind(targets, value=40000)
                self.reading(40000, ref=12)
                self.refresh()
                self.auth.command("phone", self.req("disconnect", sessionGeneration=self.state()["sessionGeneration"]))
                asset = self.store.data["revolut"]["assets"][ASSET]
                self.assertFalse(set(asset).intersection({"referenceAmount", "observation", "lastSuccess", "mapping"}))
                self.assertNotIn("ordering", self.state("mac"))
                if protected:
                    self.assertEqual(set(asset["ordering"]), {"holding", "at", "reference", "tag"})
                    self.assertEqual(asset["protectedMatch"], asset["ordering"]["holding"])
                    self.assertEqual(len(asset["ordering"]["tag"]), 64)
                else:
                    self.assertNotIn("ordering", asset)
                    self.assertNotIn("protectedMatch", asset)

    def test_late_close_cannot_select_december_goals_from_a_january_request(self):
        for tracked in [None, [], [TRAVEL]]:
            with self.subTest(tracked=tracked):
                self.setUp()
                self.now = dt.datetime(2026,12,31,23,55,tzinfo=dt.timezone.utc).timestamp()
                self.bind({TRAVEL:30000, EMERGENCY:20000})
                if tracked is not None:
                    self.auth.command("phone", self.req("trackMonth", month="2026-12", timeZone="UTC", goalIDs=tracked))
                self.now += 360
                close = self.req("closeMonth", month="2026-12", timeZone="UTC", goalIDs=[EMERGENCY], throughCursor=1)
                reply = self.auth.command("phone", close)
                reopened = self.run_as("mac", "month", assetID=ASSET, month="2026-12")
                if tracked is None:
                    self.assertEqual(reply["status"], "pending")
                    self.assertEqual(reopened["status"], "pending")
                else:
                    self.assertEqual(reply["goalValues"], self.amounts({TRAVEL:30000}) if tracked else {})
                    self.assertEqual(reopened, reply)

    def test_pending_early_close_retries_the_same_id_after_authoritative_tracking_arrives(self):
        self.bind({TRAVEL: 1000})
        close = self.req("closeMonth", month="2026-12", timeZone="UTC", goalIDs=[TRAVEL], throughCursor=1)
        self.assertEqual(self.auth.command("phone", close)["status"], "pending")
        self.auth.command("phone", self.req("trackMonth", month="2026-12", timeZone="UTC", goalIDs=[TRAVEL]))
        self.restart()
        frozen = self.auth.command("phone", close)
        self.assertEqual(frozen["status"], "closed")
        self.assertEqual(frozen["goalValues"], self.amounts({TRAVEL:1000}))
        self.assertEqual(self.auth.command("phone", close), frozen)

    def test_disconnect_after_rebinding_closes_only_the_previously_unlinked_session(self):
        self.bind()
        old = self.state()["sessionGeneration"]
        self.auth.command("phone", self.req("unlink", sessionGeneration=old))
        self.auth.command("phone", self.activation(self.preview()))
        new = self.state()["sessionGeneration"]
        self.bank.configure(deleteResult="HTTP_404")
        disconnect = self.req("disconnect", sessionGeneration=old)
        self.auth.command("phone", disconnect)
        self.assertEqual(self.run_as("mac", "cleanup", assetID=ASSET, sessionGeneration=old)["cleanupStatus"],
                         "pending")
        self.restart()
        self.bank.configure(deleteResult="CLOSED_SESSION")
        self.auth.retry_cleanup()
        self.auth.command("phone", disconnect)
        self.assertEqual(self.run_as("mac", "cleanup", assetID=ASSET, sessionGeneration=old)["cleanupStatus"],
                         "sessionClosed")
        self.assertEqual(len(self.bank.closed_sessions), 1)
        self.assertEqual(self.state("mac")["sessionGeneration"], new)
        self.assertEqual(self.refresh("mac")["asset"]["projection"]["free"], self.money(65000))

    def test_disconnect_or_expiry_preserves_only_the_identity_needed_for_outstanding_assignments(self):
        assignments = {TRAVEL: 30000, EMERGENCY: 20000}
        for cause in ("disconnect", "expiry"):
            with self.subTest(cause=cause):
                self.setUp()
                self.bank.configure(consentSeconds=120)
                self.bind(assignments)
                if cause == "expiry":
                    self.now += 120
                else:
                    self.auth.command("phone", self.req("disconnect", sessionGeneration=self.state()["sessionGeneration"]))
                self.assertNotIn("projection", self.state())
                self.restart()
                self.bank.configure(rotateUID=True, primaryHash="different-account")
                different = self.activation(self.preview(), assignments)
                self.err("identity_mismatch", self.auth.command, "phone", different)
                self.bank.configure(primaryHash="fixture-owner-account")
                same = self.activation(self.preview(), assignments)
                rebound = self.auth.command("phone", same)
                self.assertEqual(self.auth.command("phone", same), rebound)
                self.assertEqual(self.state("mac")["projection"]["free"], self.money(15000))
                self.assertEqual(self.state()["assignments"], self.amounts(assignments))

    def test_an_enrolled_goal_cannot_be_assigned_to_a_second_asset_after_disconnect(self):
        self.bind({TRAVEL: 30000})
        self.auth.command("phone", self.save({TRAVEL: 0}))
        self.auth.command("phone", self.req("disconnect", sessionGeneration=self.state()["sessionGeneration"]))
        self.bank.configure(primaryHash="second-fixture-account")
        preview = self.req("preview")
        preview["assetID"] = OTHER
        selection = self.auth.command("phone", preview)
        self.opening_source(OTHER, self.currency, {})
        invalid_opening = self.activation(selection, {TRAVEL: 20000}, asset=OTHER)
        self.err("goal_enrolled_elsewhere", self.auth.command, "phone", invalid_opening)
        self.auth.command("phone", self.activation(selection, asset=OTHER))
        state = self.run_as("mac", "state", assetID=OTHER)["asset"]
        versions = {k: state[k] for k in ("sessionGeneration", "bindingGeneration", "accessRevision", "splitRevision")}
        save = self.req("save", **versions, assignments=self.amounts({TRAVEL: 20000}), goals={TRAVEL: self.currency})
        save["assetID"] = OTHER
        self.restart()
        self.err("goal_enrolled_elsewhere", self.auth.command, "phone", save)
        self.assertEqual(self.run_as("mac", "state", assetID=OTHER)["asset"]["assignments"], {})
        self.assertEqual(self.state()["assignments"], self.amounts({TRAVEL: 0}))
        self.assertEqual([event["kind"] for event in self.journal()], ["activated", "split", "activated"])

    def test_interrupted_exchange_closes_issued_session_without_creating_one_on_cleanup(self):
        for issued in (False, True):
            with self.subTest(issued=issued):
                self.setUp()
                original_exchange = self.bank.exchange
                def stop_at_exchange(*args):
                    if issued:
                        original_exchange(*args)
                    raise InterruptedError
                self.bank.exchange = stop_at_exchange
                request = self.req("preview")
                with self.assertRaises(InterruptedError):
                    self.auth.command("phone", request)
                self.restart()
                self.now += 601
                self.auth.retry_cleanup()
                self.auth.retry_cleanup()
                self.assertNotIn(request["operationID"], self.run_as("phone", "state")["pendingOperationIDs"])
                self.err("attempt_expired", self.auth.command, "phone", request)
                self.assertEqual(len(self.bank.closed_sessions), 1 if issued else 0)
                self.assertEqual(self.bank.balance_calls, 0)
                self.assertEqual(self.journal(), [])

    def test_superseding_a_delayed_exchange_cannot_open_a_session_after_cleanup(self):
        # A paused worker can still reach the provider after the owner abandons its intent.
        entered, resume = threading.Event(), threading.Event()
        original_exchange = self.bank.exchange
        def delayed_exchange(*args):
            entered.set()
            if not resume.wait(3):
                raise TimeoutError
            return original_exchange(*args)
        self.bank.exchange = delayed_exchange
        old = self.req("preview")
        result = {}
        def issue_old():
            try:
                self.auth.command("phone", old)
            except DomainError as exc:
                result["code"] = exc.code
        worker = threading.Thread(target=issue_old)
        worker.start()
        try:
            self.assertTrue(entered.wait(3))
            self.bank.exchange = original_exchange
            self.bank.configure(invalidatePrior=True)
            new = self.preview()
        finally:
            resume.set()
            worker.join(4)
        self.assertFalse(worker.is_alive())
        self.assertEqual(result.get("code"), "attempt_expired")
        self.auth.command("phone", self.activation(new))
        self.assertEqual(self.state()["projection"]["free"], self.money(65000 if self.currency == "EUR" else 65237))

    def test_retry_taking_over_an_expired_lease_keeps_its_preview_usable(self):
        request = self.req("preview")
        worker, resume, original = self.delayed(lambda: self.auth.command("phone", request))
        try:
            self.now += 61
            ready = self.auth.command("phone", request)
        finally:
            resume.set()
            worker.join(4)
        self.assertIsInstance(original.get("error"), DomainError)
        calls = self.bank.balance_calls
        self.restart()
        self.assertEqual(self.auth.command("phone", request), ready)
        self.assertEqual(self.bank.balance_calls, calls)
        self.auth.command("phone", self.activation(ready))
        self.assertEqual(len(self.bank.closed_sessions), 0)

    def test_failed_exchange_lookup_cannot_erase_a_handle_recovered_by_another_cleanup(self):
        exchange = self.bank.exchange
        def stop_after_issue(*args):
            exchange(*args)
            raise InterruptedError
        self.bank.exchange = stop_after_issue
        with self.assertRaises(InterruptedError):
            self.preview()
        self.restart()
        self.now += 601
        self.bank.configure(deleteResult="HTTP_404")
        retire = self.bank.retire_exchange
        def delayed_failure(state_id):
            self.bank.retire_exchange = retire
            self.auth.retry_cleanup()
            raise ProviderError("provider_timeout")
        self.bank.retire_exchange = delayed_failure
        self.auth.retry_cleanup()
        self.restart()
        self.bank.configure(deleteResult="CLOSED_SESSION")
        self.auth.retry_cleanup()
        self.assertEqual(len(self.bank.closed_sessions), 1)
        self.assertEqual(self.run_as("phone", "state")["pendingCleanups"], [])

    def test_restart_replays_an_issued_exchange_from_the_encrypted_ledger(self):
        from sandbox.revolut import identity
        from sandbox.revolut.storage import Store

        with tempfile.TemporaryDirectory() as directory:
            store = Store(directory)
            device = new_id()
            credential = identity.pair(store, identity.invite(store, "writer"), device)
            bank = FakeProvider(clock=lambda: self.now, store=store)
            authority = Authority(store, bank, clock=lambda: self.now)
            recover_empty_ledger(authority, device, credential["epoch"])
            request = dict(op="preview", operationID=new_id(), epoch=credential["epoch"], assetID=ASSET,
                           currency=self.currency)
            exchange = bank.exchange

            def stop_after_exchange(*args):
                exchange(*args)
                raise InterruptedError

            bank.exchange = stop_after_exchange
            with self.assertRaises(InterruptedError):
                authority.command(device, request)
            self.now += 61
            reopened = Store(directory)
            bank = FakeProvider(clock=lambda: self.now, store=reopened)
            authority = Authority(reopened, bank, clock=lambda: self.now)
            authority.retry_cleanup()
            recovered = authority.command(device, request)
            self.assertEqual(authority.command(device, request), recovered)
            self.assertEqual(bank.balance_calls, 1)
            with reopened.transaction() as state:
                self.assertEqual(len(state["fakeBank"]["sessions"]), 1)
            authority.command(device, dict(op="abandon", operationID=new_id(), epoch=credential["epoch"],
                                            assetID=ASSET, attemptID=recovered["attemptID"]))
            authority.retry_cleanup()
            self.assertEqual(len(bank.closed_sessions), 1)

class Sterling(Contract):
    currency = "GBP"

    def test_only_selected_xxx_gbp_funds_drop_even_when_eur_rises(self):
        self.bind({TRAVEL:30000,EMERGENCY:20000},value=65237)
        self.assertEqual(self.state()["projection"]["free"],self.money(15237))
        self.bank.set_balances("EUR",[{"currency":"EUR","minor":"90000","basis":"ITAV","ownFunds":True}])
        self.reading(45000)
        self.refresh()
        projected = self.state("mac")["projection"]
        self.assertEqual(projected["funded"],self.amounts({TRAVEL:27000,EMERGENCY:18000}))
        self.assertEqual(projected["shortfall"],self.money(5000))
        self.assertEqual([e["kind"] for e in self.journal()],["activated"])
        invalid = self.save({TRAVEL:30000})
        invalid["goals"][TRAVEL] = "EUR"
        with self.assertRaises(DomainError):
            self.auth.command("phone",invalid)
        self.assertEqual(self.state()["assignments"][EMERGENCY],self.money(20000))


if __name__ == "__main__":
    unittest.main()
