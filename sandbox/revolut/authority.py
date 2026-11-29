"""Single-owner authority for the isolated Revolut sandbox. All bank I/O happens outside store locks."""

import copy
import datetime as dt
import hashlib
import json
import math
import re
import time
from collections import Counter
from uuid import uuid4
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from .ledger import (add_event, authenticate, check_goals, current_asset, current_projection, describe, detach,
                     enroll, enrolled, erase_readings, first_enrollments, funding_fact, guard_record, hold_match, key_versions,
                     ledger, make_asset, ordering_floor, queue_cleanup, reference_tag, session_ended, writer, writer_recovered)
from .money import CURRENCIES, DomainError, identifier, iso, money, project, split, tagged, units
from .provider import ProviderError
from . import opening

SIX_HOURS = 6 * 60 * 60
ATTEMPT_SECONDS = 600
RECOVERY_PAGE_SIZE = 128
RECOVERY_PAGE_BYTES = 2 * 1024 * 1024
# Only the simulator uses this requested validity cap.
SANDBOX_CONSENT_CAP_SECONDS = 90 * 86400
MUTATIONS = {"reserveOpening", "preview", "renew", "activate", "save", "confirm", "disconnect", "unlink", "restore", "reselect",
             "abandon", "lifecycle", "trackMonth", "closeMonth"}
COMMON_FIELDS = {"op", "assetID", "currency", "epoch", "operationID", "psuHeaders"}
FIELDS = {
    "state": set(), "recover": {"afterCursor", "throughCursor", "pageSize", "receiptsOnly"},
    "acknowledgeRecovery": {"throughCursor", "recoveryToken"},
    "refresh": {"sessionGeneration"}, "cleanup": {"sessionGeneration"},
    "openingInventory": set(), "reserveOpening": set(),
    "preview": {"country"}, "renew": {"country", "sessionGeneration"},
    "activate": {"attemptID", "choiceID", "goals", "assignments", "openingRevision", "importComplete", "hasCashFlowClaims",
                 "sessionGeneration", "bindingGeneration"},
    "save": {"sessionGeneration", "bindingGeneration", "accessRevision", "splitRevision", "goals", "assignments",
             "allocateAllGoalID"}, "confirm": {"confirmationID", "saveOperationID"},
    "disconnect": {"sessionGeneration"}, "unlink": {"sessionGeneration"}, "abandon": {"attemptID"},
    "reselect": {"sessionGeneration", "accessRevision"}, "restore": {"sessionGeneration", "accessRevision"},
    "lifecycle": {"action", "assetIDs", "goalIDs", "openingEdit", "openingRevision"}, "report": {"baseCurrency"},
    "month": {"month"}, "monthProgress": {"month", "timeZone", "goalIDs"},
    "trackMonth": {"month", "timeZone", "goalIDs"}, "closeMonth": {"month", "timeZone", "goalIDs", "throughCursor"},
}
TERMINAL = {"finish", "autoComplete", "cancel", "delete", "retire", "archive", "settle", "legacyReview"}
FINANCIAL = {"cashFlow", "claim", "exchange", "undo"}
ORDINARY = {"allocation", "edit", "manualBalance", "currencyChange", "restoreOpening"}


def safe_consent(session, country, institution, now):
    return (session.get("status") == "ACTIVE" and session.get("country") == country
            and session.get("institution") == institution and session.get("psuType") == "personal"
            and session.get("balances") is True and session.get("transactions") is False
            and isinstance(session.get("expiresAt"), (int, float)) and now < session["expiresAt"] <= now + SANDBOX_CONSENT_CAP_SECONDS
            and session.get("permissions") == ["balances"])


def evidence(rows, currency, now):
    """Choose only an explicitly qualified native ITAV; retain a dated booked figure for display if appropriate."""
    matching = [r for r in rows if isinstance(r, dict) and r.get("currency") == currency]
    available = [r for r in matching if r.get("basis") == "ITAV"]
    display = available or [r for r in matching if r.get("basis") in ("CLBD", "ITBD", "BOOKED", "OPBD")]
    if not display:
        return {"eligible": False}
    qualified = bool(available)
    normalized = []
    for r in display:
        try:
            n = units({"currency": currency, "minor": r.get("minor")}, currency, signed=True)
        except DomainError:
            return {"eligible": False}
        when = r.get("observedAt", now)
        if type(when) not in (int, float) or not math.isfinite(when) or when > now:
            return {"eligible": False}
        if r.get("ownFunds") is not True or now >= when + SIX_HOURS:
            qualified = False
        ref = r.get("reference")
        normalized.append((n, when, ref if type(ref) is int else None))
    if len(set(normalized)) != 1:
        return {"eligible": False}
    value, when, ref = normalized[0]
    return {"eligible": qualified, "balance": money(currency, value), "basis": display[0]["basis"],
            "observedAt": when, "reference": ref}


def uuid_list(value):
    if not isinstance(value, list):
        raise DomainError("invalid_selection")
    return {identifier(i) for i in value}


def public_preview(attempt):
    fields = ("choiceID", "currency", "label", "balance", "eligible", "basis", "observedAt")
    return {"status": "preview", "attemptID": attempt["id"], "expiresAt": attempt["expiresAt"],
            "choices": [{k: row[k] for k in fields if k in row} for row in attempt.get("choices", [])]}


class Authority:
    def __init__(self, store, provider, clock=time.time):
        self.store = store
        self.provider = provider
        self.clock = clock

    def command(self, device_id, message):
        if not isinstance(message, dict) or not isinstance(message.get("op"), str):
            raise DomainError("invalid_command")
        m = dict(message)
        op = m["op"]
        with self.store.transaction() as s:
            authenticate(s, device_id)
            if s.get("writer") and s.get("recoveryRequired") != s["writer"] and not writer_recovered(s):
                # Previously a read alone could have cleared this device's recovery gate.
                s["recoveryRequired"] = s["writer"]
                s.pop("writerRecoveryProgress", None)
            self._expire(s, ledger(s))
        if op not in FIELDS or set(m) - COMMON_FIELDS - FIELDS[op]:
            raise DomainError("unsupported_in_pilot")
        if op == "openingInventory":
            with self.store.transaction() as state:
                writer(state, device_id, m)
                return opening.read(ledger(state), m.get("assetID"))
        if op == "acknowledgeRecovery":
            with self.store.transaction() as s:
                writer(s, device_id, m, enabled=False, recovery=False)
                return self._acknowledge_recovery(s, ledger(s), m)
        if op in {"state", "recover", "month", "monthProgress", "report"}:
            if op == "recover" and not m.get("afterCursor"):
                self.retry_cleanup()
            return self._read_state(device_id, m)
        if op == "refresh":
            return self._refresh(device_id, m)
        if op == "cleanup":
            return self._cleanup_command(device_id, m)

        op_id = m["operationID"] = identifier(m.get("operationID"))
        digest = hashlib.sha256(json.dumps({k: v for k, v in m.items() if k != "psuHeaders"},
                                           sort_keys=True, separators=(",", ":"), allow_nan=False).encode()).hexdigest()
        run = str(uuid4())
        with self.store.transaction() as s:
            authenticate(s, device_id)
            db = ledger(s)
            record = db["ops"].get(op_id)
            if record is not None:
                if record["digest"] != digest:
                    raise DomainError("operation_conflict")
                if record["status"] == "rejected":
                    raise DomainError(record["code"])
                if record["status"] == "done":
                    # Pending close froze nothing. Tracking may arrive while the financial cursor stays still.
                    if op != "closeMonth" or record["result"]["status"] != "pending":
                        return self._replay(s, db, device_id, record, op_id)
                elif self.clock() < record["leaseExpires"]:
                    raise DomainError("operation_pending")
            maintenance = op in {"disconnect", "unlink", "abandon", "lifecycle", "closeMonth"}
            writer(s, device_id, m, enabled=not maintenance, recovery=op not in {"disconnect", "unlink", "abandon"})
            record = db["ops"].setdefault(op_id, {"digest": digest, "op": op, "device": device_id})
            record.update(status="pending", run=run, leaseExpires=self.clock() + 60)
        try:
            if op in ("preview", "renew"):
                return self._preview(device_id, m, run)
            if op == "activate":
                return self._activate_checked(device_id, m, run)
            if op == "save":
                return self._save(device_id, m, run)
            if op in ("restore", "reselect"):
                return self._restore(device_id, m, run)
            if op == "disconnect":
                return self._disconnect(device_id, m, run)
            with self.store.transaction() as s:
                db = ledger(s)
                writer(s, device_id, m, enabled=not maintenance, recovery=op not in {"unlink", "abandon"})
                handlers = {"reserveOpening": lambda state, db, device, msg: opening.reserve(db, msg),
                            "confirm": self._confirm, "unlink": self._unlink,
                            "abandon": self._abandon, "lifecycle": self._lifecycle, "trackMonth": self._track_month,
                            "closeMonth": self._close_month}
                reply = handlers[op](s, db, device_id, m)
                return self._finish(db, m, run, reply)
        except (DomainError, ProviderError) as error:
            with self.store.transaction() as s:
                rec = ledger(s)["ops"].get(op_id)
                if rec and rec.get("run") == run and rec["status"] == "pending":
                    rec.update(status="rejected", code=error.code)
            raise DomainError(error.code) from None

    def _finish(self, db, m, run, reply):
        rec = db["ops"][m["operationID"]]
        if rec.get("run") != run or rec["status"] != "pending":
            raise DomainError("operation_conflict")
        stored = reply if reply["status"] != "preview" else {"status": "preview", "attemptID": reply["attemptID"]}
        rec.update(status="done", result=copy.deepcopy(stored))
        return copy.deepcopy(reply)

    def _expire(self, state, db):
        now = self.clock()
        for a in db["assets"].values():
            if a.get("mapping") and a["mapping"]["expiresAt"] <= now:
                detach(state, db, a, "disconnected", now)
        for attempt in db["attempts"].values():
            if attempt["phase"] not in ("used", "abandoned") and (
                    now >= min(attempt["expiresAt"], attempt.get("consentExpiry", float("inf")))
                    or attempt["epoch"] != state.get("epoch") or attempt["device"] not in state["devices"]
                    or attempt["flagRevision"] != state.get("flagRevision", 0)):
                self._stop_attempt(db, attempt)

    def _prepared_valid(self, s, db, device, rec):
        guards = rec.get("prepared", {})
        a = db["assets"].get(guards.get("assetID"))
        return (a is not None and device == rec["device"] == s.get("writer") and s.get("enabled")
                and not s.get("recoveryRequired") and s["epoch"] == guards["epoch"]
                and s.get("flagRevision", 0) == guards["flagRevision"] and key_versions(a) == guards["versions"]
                and a["snapshotRevision"] == guards["snapshotRevision"]
                and all(db["goals"].get(g, {}).get("revision", 0) == rev for g, rev in guards["goalRevisions"].items())
                and self.clock() < rec["result"]["expiresAt"] and current_projection(s, a, self.clock()) is not None)

    def _replay(self, s, db, device, rec, op_id):
        reply = rec["result"]
        if rec["op"] == "trackMonth" and reply["status"] == "tracked":
            return dict(copy.deepcopy(reply), operationID=op_id)
        if reply["status"] == "prepared" and not self._prepared_valid(s, db, device, rec):
            return {"status": "invalidated", "saveOperationID": reply["saveOperationID"]}
        if reply["status"] == "preview":
            att = db["attempts"].get(reply["attemptID"])
            if not att or att["phase"] != "ready" or att["device"] != device or att["epoch"] != s.get("epoch"):
                return {"status": "expired", "attemptID": reply["attemptID"]}
            if not s.get("enabled") or s.get("flagRevision", 0) != att["flagRevision"] or self.clock() >= att["expiresAt"]:
                return {"status": "expired", "attemptID": reply["attemptID"]}
            return public_preview(att)
        return copy.deepcopy(reply)

    def _read_state(self, device, m):
        with self.store.transaction() as s:
            authenticate(s, device)
            db = ledger(s)
            now = self.clock()
            key = identifier(m["assetID"]) if m.get("assetID") else None
            if m.get("currency") and (key is None or db["assets"].get(key, {}).get("currency") != iso(m["currency"])):
                raise DomainError("currency_mismatch")
            if m["op"] == "report":
                return self._report(s, db, m.get("baseCurrency"))
            if m["op"] == "monthProgress":
                progress = dict(m, throughCursor=len(db["journal"]))
                summary = self._close_month(s, db, device, progress, freeze=False)
                summary.pop("goalValues", None)
                if summary["status"] == "closed":
                    summary["status"] = "progress"
                return summary
            if m["op"] == "month":
                if not key:
                    raise DomainError("invalid_id")
                self._period(m.get("month"), "UTC")
                return copy.deepcopy(db["months"].get(key + "/" + m["month"], {
                    "status": "pending", "assetID": key, "month": m["month"]}))
            if m["op"] == "recover":
                return self._recover_page(s, db, device, key, m, now)
            role = "writer" if s.get("writer") == device else "viewer"
            result = dict(status="state", role=role, epoch=s["epoch"], flagRevision=s.get("flagRevision", 0), enabled=bool(s.get("enabled")),
                          recoveryRequired=s.get("recoveryRequired") == device, cursor=len(db["journal"]), **enrolled(db))
            if result["recoveryRequired"]:
                progress = s.get("writerRecoveryProgress", {})
                matches = progress.get("epoch") == s["epoch"] and progress.get("device") == device
                result["recoveryAfterCursor"] = progress.get("cursor", 0) if matches else 0
            elif role == "writer" and writer_recovered(s):
                result["acknowledgedRecoveryCursor"] = s["writerRecoveryProgress"]["tokenHead"]
            result["latestAssetID"] = db.get("latestAsset")
            result["goalFirstEnrollmentAt"] = first_enrollments(db)
            result["pairedDevices"] = [{"deviceID": d, "role": "writer" if s.get("writer") == d else "viewer"}
                                       for d in sorted(s["devices"])]
            result["pendingCleanups"] = [{"assetID": e["assetID"], "sessionGeneration": int(g)}
                                         for g, e in db["cleanups"].items() if e["status"] == "pending"]
            a = db["assets"].get(key or db.get("latestAsset"))
            if a:
                result["asset"] = describe(s, db, a, now)
            result["pendingOperationIDs"] = [k for k, r in db["ops"].items() if r["status"] == "pending" and r["device"] == device]
            return result

    @staticmethod
    def _recover_page(s, db, device, key, m, now):
        head = len(db["journal"])
        after, through = m.get("afterCursor", 0), m.get("throughCursor", head)
        limit, compact = m.get("pageSize", RECOVERY_PAGE_SIZE), m.get("receiptsOnly", False)
        if (type(after) is not int or type(through) is not int or not 0 <= after <= through <= head
                or type(limit) is not int or not 1 <= limit <= RECOVERY_PAGE_SIZE or type(compact) is not bool):
            raise DomainError("invalid_cursor")
        if "epoch" in m and (type(m["epoch"]) is not int or m["epoch"] != s["epoch"]):
            raise DomainError("epoch_conflict")
        cursor, used = after, 0
        rows = []
        for index in range(after, min(through, after + limit)):
            event = db["journal"][index]
            if key is None or key == event["assetID"]:
                if compact:
                    row = {k: event[k] for k in ("cursor", "receiptID")}
                else:
                    row = dict(event)
                    asset = db["assets"].get(event["assetID"], {})
                    if not s.get("enabled") or asset.get("mapping", {}).get("expiresAt", 0) <= now:
                        row.pop("contributions", None)
                size = len(json.dumps(row, ensure_ascii=False, separators=(",", ":")).encode()) + 1
                if size + used > RECOVERY_PAGE_BYTES:
                    if cursor == after:
                        raise DomainError("journal_entry_too_large")
                    break
                rows.append(row)
                used += size
            cursor = index + 1

        reply = dict(status="recovered", epoch=s["epoch"], cursor=cursor, throughCursor=through,
                     hasMore=cursor < through, journal=rows)
        if (key is None and compact and m.get("epoch") == s["epoch"]
                and s.get("writer") == device and s.get("recoveryRequired") == device):
            progress = s.get("writerRecoveryProgress", {})
            if progress.get("epoch") != s["epoch"] or progress.get("device") != device:
                progress = {"epoch": s["epoch"], "device": device, "cursor": 0}
            if after <= progress["cursor"]:
                progress["cursor"] = max(progress["cursor"], cursor)
                if cursor == through == head and progress["cursor"] == head:
                    if progress.get("tokenHead") != head:
                        progress.update(tokenHead=head, token=str(uuid4()))
                    reply["recoveryToken"] = progress["token"]
                s["writerRecoveryProgress"] = progress
        return reply

    @staticmethod
    def _acknowledge_recovery(s, db, m):
        progress = s.get("writerRecoveryProgress", {})
        head, token = m.get("throughCursor"), m.get("recoveryToken")
        if (type(head) is not int or not isinstance(token, str) or progress.get("epoch") != s["epoch"]
                or progress.get("device") != s["writer"]
                or progress.get("tokenHead") != head or progress.get("cursor") != head or progress.get("token") != token):
            raise DomainError("recovery_unconfirmed")
        if not progress.get("acknowledged"):
            if s.get("recoveryRequired") != s["writer"] or len(db["journal"]) != head:
                raise DomainError("recovery_unconfirmed")
            s["recoveryRequired"] = None
            progress["acknowledged"] = True
        return dict(status="recoveryAcknowledged", epoch=s["epoch"], cursor=head)

    def _report(self, state, db, base):
        if not isinstance(base, str) or not re.fullmatch("[A-Z]{3}", base):
            raise DomainError("currency_mismatch")
        groups, unavailable = {}, []
        for key, a in db["assets"].items():
            currency = a["currency"]
            group = groups.setdefault(currency, {"assigned": 0, "balance": 0, "funded": 0, "free": 0,
                                                 "shortfall": 0, "fundedByGoal": {}, "known": True})
            group["assigned"] += sum(a["targets"].values())
            projection = current_projection(state, a, self.clock())
            if projection is None:
                unavailable.append(key)
                group["known"] = False
                continue
            for k in ("balance", "free", "shortfall"):
                group[k] += units(projection[k], currency, signed=k == "balance")
            for goal, amount in projection["funded"].items():
                n = units(amount, currency)
                group["funded"] += n
                group["fundedByGoal"][goal] = group["fundedByGoal"].get(goal, 0) + n
        totals = {}
        for currency, group in groups.items():
            totals[currency] = {"assigned": money(currency, group["assigned"])}
            if group["known"]:
                totals[currency].update({k: money(currency, group[k]) for k in ("balance", "funded", "free", "shortfall")})
                totals[currency]["fundedByGoal"] = tagged(group["fundedByGoal"], currency)
        return {"status": "report", "baseCurrency": base, "byCurrency": totals, "unavailableAssetIDs": sorted(unavailable),
                "complete": not unavailable and all(currency == base for currency in groups)}

    def _stop_attempt(self, db, att, code="attempt_expired"):
        if att["phase"] not in ("used", "abandoned"):
            # The provider can have exchanged this intent even if the process never received its handle.
            queue_cleanup(db, att["generation"], att["assetID"], att.pop("sessionID", None), exchange_id=att["id"])
            att.pop("choices", None)
            att["phase"] = "abandoned"
            record = db["ops"].get(att.get("operationID"))
            if record and record["status"] == "pending":
                record.update(status="rejected", code=code)

    def _preview(self, device, m, run):
        key, currency = identifier(m.get("assetID")), iso(m.get("currency"))
        country = m.get("country", "CY")
        if not isinstance(country, str) or not re.fullmatch("[A-Z]{2}", country):
            raise DomainError("invalid_market")
        with self.store.transaction() as s:
            writer(s, device, m)
            db = ledger(s)
            rec = db["ops"][m["operationID"]]
            if rec.get("run") != run or rec["status"] != "pending":
                raise DomainError("operation_conflict")
            if rec.get("attemptID"):
                att = db["attempts"][rec["attemptID"]]
                if att["phase"] != "exchanging" or self.clock() >= att["expiresAt"]:
                    raise DomainError("attempt_expired")
            else:
                a = db["assets"].get(key)
                if a and a["currency"] != currency:
                    raise DomainError("currency_mismatch")
                if m["op"] == "renew":
                    if a is None or a["sessionGeneration"] != m.get("sessionGeneration") or not a.get("mapping"):
                        raise DomainError("generation_conflict")
                    a["phase"] = "renewalPending"
                    erase_readings(db, a)
                    funding_fact(s, a, self.clock())
                elif a and a.get("mapping"):
                    raise DomainError("already_linked")
                elif any(other["assetID"] != key and other["sessionOpen"] for other in db["assets"].values()):
                    raise DomainError("holding_already_active")
                old = db["latestAttempts"].get(key)
                if old:
                    self._stop_attempt(db, db["attempts"][old])
                db["generation"] += 1
                aid = str(uuid4())
                att = {"id": aid, "operationID": m["operationID"], "device": device, "epoch": s["epoch"],
                       "assetID": key, "currency": currency,
                       "generation": db["generation"], "expectedSession": a["sessionGeneration"] if a else 0,
                       "expectedBinding": a["bindingGeneration"] if a else 0, "flagRevision": s.get("flagRevision", 0),
                       "guardRevision": guard_record(db, key).get("revision", 0), "phase": "exchanging",
                       "expiresAt": self.clock() + ATTEMPT_SECONDS, "country": country}
                db["latestAttempts"][key] = rec["attemptID"] = aid
                db["attempts"][aid] = att
            aid, generation = att["id"], att["generation"]
        # Record the exchange above before entering the idempotent fake provider.
        try:
            self._retire_interrupted_exchanges()
            institution = self.provider.discover(country)
            session = self.provider.exchange(aid, country, institution)
            with self.store.transaction() as s:
                db = ledger(s)
                att = db["attempts"][aid]
                if att["phase"] != "exchanging":
                    raise DomainError("attempt_expired")
                if db["ops"][m["operationID"]]["run"] != run:
                    raise DomainError("operation_conflict")
                att["sessionID"] = session["sessionID"]
            now = self.clock()
            if not safe_consent(session, country, institution, now):
                raise DomainError("invalid_consent")
            choices = []
            data = session["accounts"]
            primary_count = Counter(a["primaryHash"] for a in data if isinstance(a.get("primaryHash"), str))
            for account in data:
                rows = self.provider.read(session["sessionID"], account["uid"], m.get("psuHeaders"))
                codes = {r.get("currency") for r in rows if isinstance(r, dict)}
                if account.get("currency") in CURRENCIES:
                    codes.add(account["currency"])
                for code in sorted(c for c in codes if isinstance(c, str) and c in CURRENCIES):
                    item = evidence(rows, code, self.clock())
                    primary = account.get("primaryHash")
                    item["eligible"] = (item["eligible"] and isinstance(primary, str)
                                        and bool(primary.strip()) and primary_count[primary] == 1)
                    item.update(choiceID=str(uuid4()), uid=account["uid"], primary=primary, currency=code,
                                label=account["label"])
                    choices.append(item)
            with self.store.transaction() as s:
                db = ledger(s)
                writer(s, device, m)
                att = db["attempts"][aid]
                if (att["phase"] != "exchanging" or self.clock() >= att["expiresAt"] or
                        self.clock() >= session["expiresAt"] or att["flagRevision"] != s.get("flagRevision", 0)):
                    raise DomainError("attempt_expired")
                att.update(phase="ready", sessionID=session["sessionID"], consentExpiry=session["expiresAt"],
                           institution=institution, choices=choices)
                return self._finish(db, m, run, public_preview(att))
        except (DomainError, ProviderError) as error:
            with self.store.transaction() as s:
                db = ledger(s)
                # A retry may own this exact exchange after the old worker's lease elapsed.
                rec = db["ops"][m["operationID"]]
                if rec["run"] == run and rec["status"] == "pending":
                    self._stop_attempt(db, db["attempts"][aid], error.code)
            self._clean(generation, key)
            raise

    def _activate_checked(self, device, m, run):
        aid, asset_id = identifier(m.get("attemptID")), identifier(m.get("assetID"))
        self._retire_interrupted_exchanges()
        with self.store.transaction() as s:
            writer(s, device, m)
            db = ledger(s)
            att = db["attempts"].get(aid)
            if not att or att["phase"] != "ready" or att["assetID"] != asset_id or att["device"] != device:
                raise DomainError("attempt_expired")
            handle, epoch = att["sessionID"], db["generation"]
            country, institution = att["country"], att["institution"]
        try:
            status = self.provider.status(handle)
            if not safe_consent(status, country, institution, self.clock()):
                raise ProviderError("invalid_consent")
        except ProviderError as error:
            if session_ended(error.code) or error.code == "invalid_consent":
                with self.store.transaction() as s:
                    db = ledger(s)
                    self._stop_attempt(db, db["attempts"][aid])
                self._clean(att["generation"], asset_id)
            raise DomainError("consent_ended" if session_ended(error.code) else error.code) from None
        with self.store.transaction() as s:
            writer(s, device, m)
            db = ledger(s)
            # Another authorization may invalidate even an apparently independent old consent.
            if epoch != db["generation"] or any(item["phase"] == "exchanging" for item in db["attempts"].values()):
                raise DomainError("authorization_changed")
            att = db["attempts"][aid]
            choice = next((r for r in att.get("choices", []) if r["choiceID"] == identifier(m.get("choiceID"))), None)
            if choice:
                matches = [r for r in status["accounts"] if r.get("primaryHash") == choice["primary"]]
                if len(matches) != 1 or matches[0]["uid"] != choice["uid"]:
                    raise DomainError("identity_mismatch")
                att["consentExpiry"] = min(att["consentExpiry"], status["expiresAt"])
            result = self._activate(s, db, device, m)
            return self._finish(db, m, run, result)

    def _activate(self, s, db, device, m):
        key, currency = identifier(m.get("assetID")), iso(m.get("currency"))
        att = db["attempts"].get(identifier(m.get("attemptID")))
        if not att or att["phase"] != "ready" or db["latestAttempts"].get(key) != att["id"]:
            raise DomainError("attempt_expired")
        now = self.clock()
        if (att["device"] != device or att["epoch"] != s["epoch"] or att["flagRevision"] != s.get("flagRevision", 0)
                or att["assetID"] != key or now >= min(att["expiresAt"], att["consentExpiry"])):
            raise DomainError("attempt_expired")
        if any(k in m and (type(m[k]) is not int or m[k] != att[expected]) for k, expected in
               (("bindingGeneration", "expectedBinding"), ("sessionGeneration", "expectedSession"))):
            raise DomainError("generation_conflict")
        choice_id = identifier(m.get("choiceID"))
        row = next((c for c in att["choices"] if c["choiceID"] == choice_id), None)
        if row is None or att["currency"] != currency or row["currency"] != currency:
            raise DomainError("currency_mismatch")
        if not row["eligible"] or now >= row["observedAt"] + SIX_HOURS:
            raise DomainError("funding_unknown")
        identity = hold_match(db, att["institution"], row["primary"], currency)
        if not identity:
            raise DomainError("identity_mismatch")
        a = db["assets"].get(key)
        if a and a["currency"] != currency:
            raise DomainError("currency_mismatch")
        for other_key, other in db["assets"].items():
            if other_key != key:
                if other["holds"]:
                    raise DomainError("protected_holding")
                if other["sessionOpen"]:
                    raise DomainError("holding_already_active")
        targets = split(m.get("assignments", tagged(a["targets"], currency) if a else {}), currency)
        elected = check_goals(db, key, targets, m.get("goals", {}), currency)
        guard = guard_record(db, key)
        if (guard.get("terminal") or guard.get("claim") or m.get("hasCashFlowClaims") is True
                or (a is None and m.get("hasCashFlowClaims") is not False)):
            raise DomainError("unresolved_claim")
        if not a:
            if set(targets) != elected or any(v == 0 for v in targets.values()):
                raise DomainError("incomplete_import")
            if any(db["goals"].get(g, {}).get("claim") for g in elected):
                raise DomainError("unresolved_claim")
            opening.verify(db, key, currency, targets, m.get("openingRevision"))
        if guard.get("revision", 0) != att["guardRevision"]:
            raise DomainError("asset_conflict")
        if a:
            if a["sessionGeneration"] != att["expectedSession"] or a["bindingGeneration"] != att["expectedBinding"]:
                raise DomainError("generation_conflict")
            previous_key = a.get("mapping", {}).get("key") or a.get("protectedMatch")
            if previous_key != identity and (previous_key or a["holds"] or any(a["targets"].values())):
                raise DomainError("identity_mismatch")
            if previous_key == identity:
                rejected = self._ordering_error(db, a, identity, row)
                if rejected:
                    raise DomainError(rejected)
            # An explicit disconnect can legitimately erase all matching and ordering data.
            # Reconnecting an existing asset then needs bank evidence dated to this consent attempt.
            if not ordering_floor(db, a) and row["observedAt"] < att["expiresAt"] - ATTEMPT_SECONDS:
                raise DomainError("superseded_read")
            if targets != a["targets"]:
                raise DomainError("split_conflict")
            if a["holds"]:
                project(units(row["balance"], currency, signed=True), targets, a["holds"], currency)
            queue_cleanup(db, a["sessionGeneration"], key, a.get("mapping", {}).get("sessionID"))
        else:
            a = make_asset(key, currency)
            db["assets"][key] = a
            a["splitRevision"] = 1
        enroll(db, a, elected, currency, now)
        a["targets"] = targets
        erase_readings(db, a)
        a.update(sessionGeneration=att["generation"], bindingGeneration=a["bindingGeneration"] + 1,
                 accessRevision=a["accessRevision"] + 1, sessionOpen=True, phase="active",
                 mapping={"sessionID": att["sessionID"], "uid": row["uid"], "key": identity,
                          "country": att["country"], "institution": att["institution"], "expiresAt": att["consentExpiry"]})
        a.pop("protectedMatch", None)
        self._accept_evidence(s, a, row)
        db["latestAsset"] = key
        att["phase"] = "used"
        att.pop("choices", None)
        att.pop("sessionID", None)
        return add_event(db, a, "activated" if a["bindingGeneration"] == 1 else "rebound", m["operationID"], now)

    @staticmethod
    def _ordering_error(db, a, holding, row):
        floor = ordering_floor(db, a)
        if not row.get("eligible") or not floor or floor["holding"] != holding:
            return None
        if row["observedAt"] < floor["at"]:
            return "superseded_read"
        ref = row.get("reference")
        if ref is not None and floor.get("reference") is not None:
            if ref < floor["reference"]:
                return "superseded_read"
            if ref == floor["reference"] and reference_tag(db, holding, row["balance"]) != floor["tag"]:
                return "funding_unknown"
        return None

    def _accept_evidence(self, s, a, row):
        now = self.clock()
        a["snapshotRevision"] += 1
        if row.get("eligible") and now < min(row["observedAt"] + SIX_HOURS, a["mapping"]["expiresAt"]):
            obs = {"balance": row["balance"], "observedAt": row["observedAt"],
                   "expiresAt": min(row["observedAt"] + SIX_HOURS, a["mapping"]["expiresAt"]),
                   "flagRevision": s.get("flagRevision", 0)}
            db, holding = ledger(s), a["mapping"]["key"]
            floor = ordering_floor(db, a)
            if not floor or floor["holding"] != holding:
                floor = {"holding": holding}
            floor["at"] = row["observedAt"]
            if row.get("reference") is not None:
                floor.update(reference=row["reference"], tag=reference_tag(db, holding, row["balance"]))
            a.update(ordering=floor, observation=obs, lastSuccess=obs, phase="active")
        else:
            a.pop("observation", None)
            a["phase"] = "unknown"
        funding_fact(s, a, now)

    def _start_read(self, s, a, m, *, restoring=None):
        if not s.get("enabled"):
            raise DomainError("pilot_disabled")
        if type(m.get("sessionGeneration")) is not int or m["sessionGeneration"] != a["sessionGeneration"]:
            raise DomainError("generation_conflict")
        if (not a.get("mapping", {}).get("key")
                or (a["phase"] in ("renewalPending", "accountDenied") and a["phase"] != restoring)):
            raise DomainError("funding_unknown")
        if self.clock() < a.get("retryAt", 0):
            raise DomainError("provider_cooldown")
        a["issued"] += 1
        return {"assetID": a["assetID"], "generation": a["sessionGeneration"], "binding": a["bindingGeneration"],
                "access": a["accessRevision"], "flag": s.get("flagRevision", 0), "ticket": a["issued"],
                "session": a["mapping"]["sessionID"], "uid": a["mapping"]["uid"], "currency": a["currency"],
                "restoring": restoring}

    def _read_bank(self, ticket, headers, scheduled=False):
        try:
            rows = self.provider.read(ticket["session"], ticket["uid"], headers, scheduled=scheduled)
            return evidence(rows, ticket["currency"], self.clock()), None
        except ProviderError as exc:
            return {"retryAt": exc.retry_at}, exc.code

    def _record_read(self, s, db, ticket, row, error):
        a = db["assets"][ticket["assetID"]]
        if (ticket["generation"] != a["sessionGeneration"] or ticket["binding"] != a["bindingGeneration"] or
                ticket["access"] != a["accessRevision"] or ticket["flag"] != s.get("flagRevision", 0)
                or not s.get("enabled") or not a.get("mapping")
                or (a["phase"] in ("renewalPending", "accountDenied") and a["phase"] != ticket["restoring"])):
            return "superseded_read"
        # Authenticated denial of an exact session/account is authoritative across request ordering.
        if error and session_ended(error):
            detach(s, db, a, "disconnected", self.clock())
            if error in ("BANK_REVOKED", "REVOKED_SESSION"):
                entry = db["cleanups"].get(str(a["sessionGeneration"]))
                if entry:
                    entry.update(status="bankRevoked")
                    entry.pop("handle", None)
            return "consent_ended"
        if error == "ASPSP_ACCOUNT_NOT_ACCESSIBLE":
            a["accessRevision"] += 1
            a["phase"] = "accountDenied"
            erase_readings(db, a)
            funding_fact(s, a, self.clock())
            return "account_denied"
        if ticket["ticket"] != a["issued"] or ticket["ticket"] <= a["accepted"]:
            return "superseded_read"
        a["accepted"] = ticket["ticket"]
        if error:
            if error == "provider_cooldown" and row and type(row.get("retryAt")) in (float, int):
                a["retryAt"] = row["retryAt"]
            a["snapshotRevision"] += 1
            a.pop("observation", None)
            a["phase"] = "stale"
            funding_fact(s, a, self.clock())
            return error
        rejected = self._ordering_error(db, a, a["mapping"]["key"], row)
        if rejected == "superseded_read":
            return "superseded_read"
        if rejected:
            row = {"eligible": False}
        self._accept_evidence(s, a, row)
        return None if current_projection(s, a, self.clock()) is not None else "funding_unknown"

    def _refresh(self, device, m):
        with self.store.transaction() as s:
            authenticate(s, device)
            a = current_asset(ledger(s), m.get("assetID"))
            ticket = self._start_read(s, a, m)
        row, error = self._read_bank(ticket, m.get("psuHeaders"))
        with self.store.transaction() as s:
            authenticate(s, device)
            db = ledger(s)
            outcome = self._record_read(s, db, ticket, row, error)
            result = {"status": "refreshed", "asset": describe(s, db, db["assets"][ticket["assetID"]], self.clock())}
            if outcome:
                result["readStatus"] = outcome
        return result

    def scheduled_refresh(self, asset_id):
        """Owner-service job only. A remote client cannot select this mode or attach PSU headers."""
        with self.store.transaction() as s:
            db = ledger(s)
            self._expire(s, db)
            a = current_asset(db, asset_id)
            ticket = self._start_read(s, a, {"sessionGeneration": a["sessionGeneration"]})
        row, error = self._read_bank(ticket, None, scheduled=True)
        with self.store.transaction() as s:
            db = ledger(s)
            outcome = self._record_read(s, db, ticket, row, error)
        return outcome or "refreshed"

    def _save_checks(self, s, db, device, m):
        writer(s, device, m)
        a = current_asset(db, m.get("assetID"))
        if iso(m.get("currency")) != a["currency"]:
            raise DomainError("currency_mismatch")
        for key, value in key_versions(a).items():
            if type(m.get(key)) is not int or m[key] != value:
                raise DomainError("split_conflict" if key == "splitRevision" else "generation_conflict")
        targets = split(m.get("assignments"), a["currency"])
        elected = check_goals(db, a["assetID"], targets, m.get("goals", {}), a["currency"])
        goal = identifier(m["allocateAllGoalID"]) if "allocateAllGoalID" in m else None
        if goal:
            if goal not in targets or any(targets.get(g, 0) != a["targets"].get(g, 0)
                                          for g in set(targets) | set(a["targets"]) if g != goal):
                raise DomainError("invalid_split")
        return a, targets, elected, goal

    def _save(self, device, m, run):
        with self.store.transaction() as s:
            db = ledger(s)
            a, _, _, _ = self._save_checks(s, db, device, m)
            ticket = self._start_read(s, a, m)
        row, error = self._read_bank(ticket, m.get("psuHeaders"))
        if error and (session_ended(error) or error == "ASPSP_ACCOUNT_NOT_ACCESSIBLE"):
            # The originating writer may have lost its role. Authenticated bank closure still applies to
            # its exact session/access revision, independently of the rejected assignment command.
            with self.store.transaction() as s:
                outcome = self._record_read(s, ledger(s), ticket, row, error)
            raise DomainError(outcome)
        with self.store.transaction() as s:
            db = ledger(s)
            rec = db["ops"][m["operationID"]]
            if rec.get("run") != run or rec["status"] != "pending":
                raise DomainError("operation_conflict")
            a, targets, elected, goal = self._save_checks(s, db, device, m)
            outcome = self._record_read(s, db, ticket, row, error)
            if outcome is None:
                # Committing the observation is independent of accepting the user's proposed split.
                try:
                    projection = current_projection(s, a, self.clock())
                    if goal:
                        free = units(projection["free"], a["currency"])
                        desired = dict(a["targets"])
                        desired[goal] = a["targets"].get(goal, 0) + free
                        if desired[goal] != targets[goal]:
                            return self._prepare(s, db, a, m, run, desired, elected, projection["free"])
                        targets = desired
                    reply = self._commit_split(s, db, a, m["operationID"], targets, elected)
                    return self._finish(db, m, run, reply)
                except DomainError as exc:
                    outcome = exc.code
        raise DomainError(outcome)

    def _prepare(self, s, db, a, m, run, targets, elected, free):
        rec = db["ops"][m["operationID"]]
        reply = {"status": "prepared", "assetID": a["assetID"], "currency": a["currency"],
                 "confirmationID": str(uuid4()), "saveOperationID": m["operationID"], "free": free,
                 "assignments": tagged(targets, a["currency"]), "snapshotRevision": a["snapshotRevision"],
                 "flagRevision": s.get("flagRevision", 0), "expiresAt": min(self.clock() + 60, a["observation"]["expiresAt"])}
        rec["prepared"] = {"assetID": a["assetID"], "epoch": s["epoch"], "flagRevision": s.get("flagRevision", 0),
                           "versions": key_versions(a), "snapshotRevision": a["snapshotRevision"],
                           "goalRevisions": {g: db["goals"].get(g, {}).get("revision", 0) for g in elected},
                           "confirmationID": reply["confirmationID"]}
        return self._finish(db, m, run, reply)

    def _commit_split(self, s, db, a, op_id, targets, elected):
        now, currency = self.clock(), a["currency"]
        before = current_projection(s, a, now)
        if before is None:
            raise DomainError("funding_unknown")
        after = project(units(before["balance"], currency, signed=True), targets, a["holds"], currency)
        if (any(n > a["targets"].get(g, 0) for g, n in targets.items())
                and units(after["shortfall"], currency) != 0):
            raise DomainError("insufficient_funds")
        differences = {g: int(after["funded"].get(g, {"minor": "0"})["minor"])
                       - int(before["funded"].get(g, {"minor": "0"})["minor"])
                       for g in set(targets) | set(a["targets"])}
        enroll(db, a, elected, currency, now)
        a["targets"] = targets
        a["splitRevision"] += 1
        funding_fact(s, a, now)
        return add_event(db, a, "split", op_id, now, differences)

    def _confirm(self, s, db, device, m):
        save_id = identifier(m.get("saveOperationID"))
        token = identifier(m.get("confirmationID"))
        rec = db["ops"].get(save_id, {})
        guard = rec.get("prepared", {})
        if not guard or guard.get("confirmationID") != token or guard["assetID"] != identifier(m.get("assetID")):
            raise DomainError("confirmation_invalid")
        a = current_asset(db, guard["assetID"])
        if iso(m.get("currency")) != a["currency"]:
            raise DomainError("currency_mismatch")
        reply = rec["result"]
        if reply["status"] == "committed":
            return copy.deepcopy(reply)
        if reply["status"] != "prepared" or not self._prepared_valid(s, db, device, rec):
            raise DomainError("confirmation_invalid")
        targets = split(reply["assignments"], a["currency"])
        committed = self._commit_split(s, db, a, save_id, targets, set(guard["goalRevisions"]))
        rec["result"] = copy.deepcopy(committed)
        return committed

    def _unlink(self, s, db, device, m):
        a = current_asset(db, m.get("assetID"))
        if type(m.get("sessionGeneration")) is not int or m["sessionGeneration"] != a["sessionGeneration"]:
            return {"status": "superseded", "assetID": a["assetID"]}
        if a.get("mapping"):
            detach(s, db, a, "detached", self.clock())
        active = db["latestAttempts"].get(a["assetID"])
        if active:
            self._stop_attempt(db, db["attempts"][active])
        return {"status": "detached", "assetID": a["assetID"], "sessionGeneration": a["sessionGeneration"]}

    def _disconnect(self, device, m, run):
        key, generation = identifier(m.get("assetID")), m.get("sessionGeneration")
        if type(generation) is not int:
            raise DomainError("generation_conflict")
        with self.store.transaction() as s:
            writer(s, device, m, enabled=False, recovery=False)
            db = ledger(s)
            a = current_asset(db, key)
            addressed = generation == a["sessionGeneration"]
            if addressed and a["phase"] != "disconnected":
                detach(s, db, a, "disconnected", self.clock())
                active = db["latestAttempts"].get(key)
                if active:
                    self._stop_attempt(db, db["attempts"][active])
            reply = {"status": "disconnected" if addressed else "superseded", "assetID": key,
                     "sessionGeneration": generation}
            cleanup = db["cleanups"].get(str(generation))
            if cleanup and cleanup["assetID"] == key:
                if cleanup["status"] == "awaitingDisconnect":
                    cleanup["status"] = "pending"
                reply["cleanupStatus"] = cleanup["status"]
            # Disconnect has occurred even when deletion fails or its acknowledgement is lost.
            self._finish(db, m, run, reply)
        self._clean(generation, key)
        return reply

    def _clean(self, generation, asset_id):
        with self.store.transaction() as s:
            entry = ledger(s)["cleanups"].get(str(generation))
            if not entry or entry["assetID"] != asset_id:
                return "noCleanup"
            status = entry["status"]
            if status != "pending":
                return status
            stored_handle, exchange_id = entry.get("handle"), entry.get("exchangeID")
        handle = stored_handle
        try:
            if not handle:
                handle = self.provider.retire_exchange(exchange_id)
            result = self.provider.delete(handle) if handle else "SESSION_DOES_NOT_EXIST"
        except ProviderError:
            result = None
        status = {"CLOSED_SESSION": "sessionClosed", "SESSION_DOES_NOT_EXIST": "sessionClosed",
                  "BANK_REVOKED": "bankRevoked", "REVOKED_SESSION": "bankRevoked"}.get(result, "pending")
        with self.store.transaction() as s:
            entry = ledger(s)["cleanups"].get(str(generation))
            if (entry and entry["assetID"] == asset_id and entry["status"] == "pending"
                    and entry.get("handle") == stored_handle and entry.get("exchangeID") == exchange_id):
                entry["status"] = status
                if status != "pending":
                    entry.pop("handle", None)
                    entry.pop("exchangeID", None)
                elif handle:
                    entry["handle"] = handle
                    entry.pop("exchangeID", None)
            return entry["status"] if entry else "noCleanup"

    def _retire_interrupted_exchanges(self):
        # A delayed first exchange may expire an already-approved newer session at the simulator.
        # Fence unknown exchange outcomes before creating or activating another consent.
        with self.store.transaction() as s:
            pending = [(int(g), e["assetID"]) for g, e in ledger(s)["cleanups"].items()
                       if e["status"] == "pending" and e.get("exchangeID")]
        for generation, asset_id in pending:
            if self._clean(generation, asset_id) == "pending":
                with self.store.transaction() as s:
                    if ledger(s)["cleanups"][str(generation)].get("exchangeID"):
                        raise DomainError("provider_cleanup_pending")

    def _cleanup_command(self, device, m):
        key, generation = identifier(m.get("assetID")), m.get("sessionGeneration")
        if type(generation) is not int:
            raise DomainError("generation_conflict")
        with self.store.transaction() as s:
            authenticate(s, device)
        status = self._clean(generation, key)
        return {"status": "cleanup", "assetID": key, "sessionGeneration": generation, "cleanupStatus": status}

    def retry_cleanup(self):
        """Resume exact persisted provider deletions. Terminal evidence removes each protected handle."""
        with self.store.transaction() as s:
            db = ledger(s)
            self._expire(s, db)
            # Earlier ledgers could abandon an interrupted exchange without retaining its cleanup or outcome.
            for record in db["ops"].values():
                attempt = db["attempts"].get(record.get("attemptID"))
                if attempt and attempt["phase"] == "abandoned":
                    queue_cleanup(db, attempt["generation"], attempt["assetID"], None, exchange_id=attempt["id"])
                    if record["status"] == "pending":
                        record.update(status="rejected", code="attempt_expired")
            pending = [(int(g), e["assetID"]) for g, e in db["cleanups"].items() if e["status"] == "pending"]
        for generation, asset_id in pending:
            self._clean(generation, asset_id)

    def _abandon(self, s, db, device, m):
        attempt = db["attempts"].get(identifier(m.get("attemptID")))
        if not attempt or attempt["assetID"] != identifier(m.get("assetID")):
            raise DomainError("attempt_expired")
        self._stop_attempt(db, attempt)
        return {"status": "abandoned", "attemptID": attempt["id"]}

    def _restore(self, device, m, run):
        # A prior redirect may have invalidated the old session. Never restore funding from a cached success.
        key = identifier(m.get("assetID"))
        with self.store.transaction() as s:
            db = ledger(s)
            writer(s, device, m)
            a = current_asset(db, key)
            phase = "renewalPending" if m["op"] == "restore" else "accountDenied"
            if (a["phase"] != phase or not a.get("mapping") or m.get("sessionGeneration") != a["sessionGeneration"]
                    or (m["op"] == "reselect" and m.get("accessRevision") != a["accessRevision"])):
                raise DomainError("generation_conflict")
            mapping = a["mapping"].copy()
            if m["op"] == "restore" and db["latestAttempts"].get(key):
                self._stop_attempt(db, db["attempts"][db["latestAttempts"][key]])
            # Keep funding unknown during the status check and read; a newer mutation can supersede this ticket.
            a["accessRevision"] += 1
            ticket = self._start_read(s, a, m, restoring=phase)
        try:
            session = self.provider.status(mapping["sessionID"])
            if not safe_consent(session, mapping["country"], mapping["institution"], self.clock()):
                raise ProviderError("REVOKED_SESSION" if session.get("status") == "REVOKED_SESSION" else "invalid_consent")
            with self.store.transaction() as s:
                db = ledger(s)
                matches = [r for r in session["accounts"] if
                           hold_match(db, mapping["institution"], r.get("primaryHash"), ticket["currency"]) == mapping["key"]]
            if len(matches) != 1 or matches[0]["uid"] != ticket["uid"]:
                raise ProviderError("ASPSP_ACCOUNT_NOT_ACCESSIBLE")
            row, error = self._read_bank(ticket, m.get("psuHeaders"))
        except ProviderError as exc:
            row, error = None, exc.code
        with self.store.transaction() as s:
            db = ledger(s)
            writer(s, device, m)
            outcome = self._record_read(s, db, ticket, row, error)
            if not outcome:
                return self._finish(db, m, run, {"status": "restored", "assetID": key})
            if outcome not in ("consent_ended", "account_denied", "superseded_read"):
                # Another ordinary refresh cannot bypass the explicit consent/identity recheck.
                a = db["assets"][key]
                a["phase"] = phase
                erase_readings(db, a)
                funding_fact(s, a, self.clock())
        raise DomainError(outcome)

    def _lifecycle(self, s, db, device, m):
        action = m.get("action")
        if not isinstance(action, str) or action not in TERMINAL | FINANCIAL | ORDINARY:
            raise DomainError("unsupported_in_pilot")
        assets, goals = uuid_list(m.get("assetIDs", [])), uuid_list(m.get("goalIDs", []))
        if not assets and not goals:
            raise DomainError("invalid_selection")
        if any(a in db["assets"] for a in assets) or goals.intersection(enrolled(db)["enrolledGoalIDs"]):
            raise DomainError("unsupported_in_pilot")
        if action == "restoreOpening":
            if len(assets) != 1 or m.get("openingEdit") is not None:
                raise DomainError("invalid_selection")
            key = next(iter(assets))
            source = opening.read(db, key)
            guard = guard_record(db, key)
            if (source["status"] != "inventory" or source["source"] != "sample" or guard.get("claim")
                    or guard.get("terminal") or source["hasCashFlowClaims"]
                    or source["openingRevision"] != m.get("openingRevision")):
                raise DomainError("incomplete_import")
        else:
            opening.mutation(db, assets, goals, action, m.get("openingEdit"), TERMINAL, FINANCIAL)
        for key in assets:
            guard = db["guards"].setdefault(key, {})
            guard["revision"] = guard.get("revision", 0) + 1
            if action in ("delete", "retire", "archive"):
                guard["terminal"] = True
            if action in FINANCIAL:
                guard["claim"] = True
        for key in goals:
            g = db["goals"].setdefault(key, {})
            g["revision"] = g.get("revision", 0) + 1
            if action in TERMINAL:
                g["terminal"] = True
            if action in FINANCIAL:
                g["claim"] = True
        return {"status": "admitted", "operationID": m["operationID"], "receiptID": str(uuid4())}

    @staticmethod
    def _period(month, zone):
        if not isinstance(month, str) or re.fullmatch("[0-9]{4}-(0[1-9]|1[0-2])", month) is None:
            raise DomainError("invalid_month")
        if not isinstance(zone, str) or len(zone) > 80:
            raise DomainError("invalid_timezone")
        try:
            tz = ZoneInfo(zone)
            year, mon = map(int, month.split("-"))
            start = dt.datetime(year, mon, 1, tzinfo=tz).timestamp()
            end = dt.datetime(year + (mon == 12), mon % 12 + 1, 1, tzinfo=tz).timestamp()
        except (ValueError, OverflowError, OSError, ZoneInfoNotFoundError):
            raise DomainError("invalid_month") from None
        return start, end

    def _track_month(self, s, db, device, m):
        a = current_asset(db, m.get("assetID"))
        key = a["assetID"] + "/" + str(m.get("month"))
        _, end = self._period(m.get("month"), m.get("timeZone"))
        if self.clock() >= end or key in db["months"]:
            raise DomainError("month_closed")
        goals = uuid_list(m.get("goalIDs"))
        if not goals.issubset(a.get("goalEnrollment", {})):
            raise DomainError("ineligible_goal")
        history = db["tracked"].setdefault(key, [])
        if history and history[0]["timeZone"] != m["timeZone"]:
            raise DomainError("time_zone_conflict")
        history.append({"at": self.clock(), "timeZone": m["timeZone"], "goalIDs": sorted(goals)})
        return {"status": "tracked", "operationID": m["operationID"], "assetID": a["assetID"],
                "month": m["month"], "goalIDs": sorted(goals)}

    def _close_month(self, s, db, device, m, *, freeze=True):
        a = current_asset(db, m.get("assetID"))
        key = a["assetID"] + "/" + str(m.get("month"))
        if key in db["months"]:
            return db["months"][key].copy()
        history = db["tracked"].get(key, [])
        if history and history[0]["timeZone"] != m.get("timeZone"):
            raise DomainError("time_zone_conflict")
        start, end = self._period(m.get("month"), m.get("timeZone"))
        now = self.clock()
        if now < start:
            raise DomainError("period_not_started")
        late = now >= end
        cutoff = min(now, end)
        def before(at):
            return at < cutoff if late else at <= cutoff
        events = [e for e in db["journal"] if e["assetID"] == a["assetID"] and before(e["at"])]
        covered = m.get("throughCursor")
        if type(covered) is not int or not 0 <= covered <= len(db["journal"]):
            raise DomainError("invalid_cursor")
        base = {"month": m["month"], "assetID": a["assetID"], "currency": a["currency"]}
        if events and events[-1]["cursor"] > covered:
            return dict(status="pending", **base)
        tracked = [h for h in history if before(h["at"])]
        if not tracked:
            return dict(status="pending", **base)
        goals = set(tracked[-1]["goalIDs"])
        enrolled_at = a.get("goalEnrollment", {})
        if any(type(enrolled_at.get(goal)) not in (int, float) for goal in goals):
            return dict(status="pending", **base)
        goals = {g for g in goals if before(enrolled_at[g])}
        totals = {g: 0 for g in goals}
        for event in events:
            if start <= event["at"]:
                for g, delta in event.get("contributions", {}).items():
                    if g in goals:
                        totals[g] += units(delta, a["currency"], signed=True)
        fact = next((f for f in reversed(a["evidence"]) if before(f["at"])), {})
        reply = dict(status="closed", timeZone=m["timeZone"], cutoff=cutoff, cursor=events[-1]["cursor"] if events else 0,
                     contributions=tagged(totals, a["currency"]), **base)
        if ("funded" in fact and start <= fact["observedAt"] and before(fact["observedAt"])
                and cutoff < fact["expiresAt"]):
            reply["goalValues"] = {g: fact["funded"].get(g, money(a["currency"], 0)) for g in goals}
        if freeze:
            db["months"][key] = reply
        return reply
