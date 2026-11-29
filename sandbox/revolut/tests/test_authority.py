"""Observable service contracts against two paired clients and the simulated bank."""

import copy
import datetime as dt
import threading
import unittest
from contextlib import contextmanager
from uuid import UUID, uuid4

try:
    from sandbox.revolut.authority import Authority, DomainError
    from sandbox.revolut.provider import FakeProvider
except ModuleNotFoundError:
    Authority = None

ASSET, OTHER, TRAVEL, EMERGENCY, THIRD = [str(UUID(int=i)) for i in range(1, 6)]


def new_id():
    return str(uuid4())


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

    def activation(self, preview, values=None, asset=ASSET):
        choice = next(i for i in preview["choices"] if i["currency"] == self.currency)
        msg = self.req("activate", attemptID=preview["attemptID"], choiceID=choice["choiceID"],
                       goals={g: self.currency for g in (values or {})},
                       assignments=self.amounts(values or {}), importComplete=True, hasCashFlowClaims=False)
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
                      importComplete=True,hasCashFlowClaims=False,goals={},assignments={})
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
