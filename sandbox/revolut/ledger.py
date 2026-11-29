"""Durable owner ledger. All mutations here run inside an exclusive store transaction."""

import hashlib
import hmac
import secrets
from uuid import uuid4

from .money import DomainError, identifier, money, project, tagged, units


def ledger(state):
    return state.setdefault("revolut", {"assets": {}, "goals": {}, "guards": {}, "ops": {}, "journal": [],
                                       "attempts": {}, "latestAttempts": {}, "cleanups": {}, "generation": 0,
                                       "months": {}, "tracked": {}, "matchKey": secrets.token_hex(32)})


def authenticate(state, device):
    if not device or device not in state.get("devices", {}):
        raise DomainError("unpaired")


def writer(state, device, msg, *, enabled=True, recovery=True):
    authenticate(state, device)
    if device != state.get("writer"):
        raise DomainError("writer_required")
    if type(msg.get("epoch")) is not int or msg["epoch"] != state.get("epoch"):
        raise DomainError("epoch_conflict")
    if enabled and not state.get("enabled"):
        raise DomainError("pilot_disabled")
    if recovery and state.get("recoveryRequired") == device:
        raise DomainError("recovery_required")


def current_asset(db, key):
    a = db["assets"].get(identifier(key))
    if not a:
        raise DomainError("asset_not_enrolled")
    return a


def make_asset(asset_id, currency):
    return {"assetID": asset_id, "currency": currency, "phase": "detached", "sessionGeneration": 0,
            "bindingGeneration": 0, "accessRevision": 0, "splitRevision": 0, "snapshotRevision": 0,
            "issued": 0, "accepted": 0, "targets": {}, "holds": {}, "evidence": [], "sessionOpen": False}


def hold_match(db, institution, primary, currency):
    if not isinstance(primary, str) or not primary:
        return None
    message = "\0".join((institution, primary, currency)).encode()
    return hmac.new(bytes.fromhex(db["matchKey"]), message, hashlib.sha256).hexdigest()


def key_versions(a):
    return {k: a[k] for k in ("sessionGeneration", "bindingGeneration", "accessRevision", "splitRevision")}


def current_projection(state, a, now):
    obs = a.get("observation")
    if (not state.get("enabled") or a["phase"] != "active" or not obs or now >= obs["expiresAt"]
            or obs["flagRevision"] != state.get("flagRevision", 0)):
        return None
    try:
        return project(units(obs["balance"], a["currency"], signed=True), a["targets"], a["holds"], a["currency"])
    except DomainError:
        return None


def funding_fact(state, a, now):
    # Dated per-goal valuations survive provider cleanup. Never archive a raw bank balance, free funds or account ID.
    projection = current_projection(state, a, now)
    fact = {"at": now, "flagRevision": state.get("flagRevision", 0)}
    if projection is not None:
        obs = a["observation"]
        fact.update(funded=projection["funded"], observedAt=obs["observedAt"], expiresAt=obs["expiresAt"])
    a["evidence"].append(fact)


def feature_changed(state, now):
    """Call inside the owner-console flag transaction (after advancing flagRevision)."""
    db = state.get("revolut", {})
    for a in db.get("assets", {}).values():
        erase_readings(a)
        redact_preparations(db, a["assetID"])
        funding_fact(state, a, now)


def erase_readings(a):
    for key in ("observation", "lastSuccess", "reference", "referenceAmount", "booked", "retryAt"):
        a.pop(key, None)
    a["snapshotRevision"] += 1


def queue_cleanup(db, generation, asset_id, handle, *, exchange_id=None):
    if handle or exchange_id:
        selector = {"handle": handle} if handle else {"exchangeID": exchange_id}
        db["cleanups"].setdefault(str(generation), {"assetID": asset_id, "status": "pending", **selector})


def redact_preparations(db, asset_id):
    for rec in db.get("ops", {}).values():
        reply = rec.get("result", {})
        if reply.get("status") == "prepared" and reply.get("assetID") == asset_id:
            rec["result"] = {"status": "invalidated", "saveOperationID": reply["saveOperationID"]}


def detach(state, db, a, phase, now):
    mapping = a.pop("mapping", {})
    queue_cleanup(db, a["sessionGeneration"], a["assetID"], mapping.get("sessionID"))
    cleanup = db["cleanups"].get(str(a["sessionGeneration"]))
    if cleanup and phase == "detached" and cleanup["status"] == "pending":
        cleanup["status"] = "awaitingDisconnect"
    elif cleanup and phase != "detached" and cleanup["status"] == "awaitingDisconnect":
        cleanup["status"] = "pending"
    if (a["holds"] or any(a["targets"].values())) and mapping.get("key"):
        a["protectedMatch"] = mapping["key"]
    a["phase"] = phase
    a["sessionOpen"] = phase == "detached" and a["sessionOpen"]
    a["accessRevision"] += 1
    erase_readings(a)
    redact_preparations(db, a["assetID"])
    funding_fact(state, a, now)


def asset_goals(asset):
    goals = set(asset.get("goalEnrollment", {})) | set(asset["targets"])
    for hold in asset["holds"].values():
        if isinstance(hold, dict) and hold.get("goalID"):
            try:
                goals.add(identifier(hold["goalID"]))
            except DomainError:
                pass  # An unidentifiable obligation freezes funding at project().
    return goals


def enrolled(db):
    goals = {g for g, meta in db["goals"].items() if meta.get("enrolled")}
    for asset in db["assets"].values():
        goals.update(asset_goals(asset))
    return {"enrolledAssetIDs": sorted(db["assets"]),
            "enrolledGoalIDs": sorted(goals)}


def describe(state, db, a, now):
    out = {k: a[k] for k in ("assetID", "currency", "phase", "sessionGeneration", "bindingGeneration",
                             "accessRevision", "splitRevision", "snapshotRevision")}
    out["assignments"] = tagged(a["targets"], a["currency"])
    out["reserves"] = {key: h["amount"] for key, h in a["holds"].items() if isinstance(h, dict) and "amount" in h}
    out["reserveDetails"] = {key: {k: h[k] for k in ("goalID", "status") if k in h}
                             for key, h in a["holds"].items() if isinstance(h, dict)}
    cleanup = db["cleanups"].get(str(a["sessionGeneration"]))
    if cleanup:
        out["cleanupStatus"] = cleanup["status"]
    p = current_projection(state, a, now)
    if not state.get("enabled"):
        out["phase"] = "disabled"
    elif p is not None:
        out.update(projection=p, observedAt=a["observation"]["observedAt"], expiresAt=a["observation"]["expiresAt"])
    elif a["phase"] in ("active", "stale"):
        out["phase"] = "stale" if a.get("lastSuccess") else "unknown"
        if a.get("lastSuccess") and a["lastSuccess"]["flagRevision"] == state.get("flagRevision", 0):
            out.update(staleBalance=a["lastSuccess"]["balance"], observedAt=a["lastSuccess"]["observedAt"],
                       expiresAt=a["lastSuccess"]["expiresAt"])
    return out


def add_event(db, a, kind, op_id, now, contributions=None):
    currency = a["currency"]
    event = {"cursor": len(db["journal"]) + 1, "at": now, "assetID": a["assetID"], "currency": currency,
             "kind": kind, "receiptID": str(uuid4()), "operationID": op_id,
             "splitRevision": a["splitRevision"], "assignments": tagged(a["targets"], currency)}
    if contributions:
        event["contributions"] = tagged({k: v for k, v in contributions.items() if v}, currency)
    db["journal"].append(event)
    return dict(status="committed", **{k: event[k] for k in
                ("cursor", "receiptID", "assetID", "currency", "splitRevision", "assignments")})


def guard_record(db, a):
    return db["guards"].get(a, {})


def check_goals(db, asset_id, values, metadata, currency):
    if not isinstance(metadata, dict):
        raise DomainError("invalid_goals")
    declarations = {}
    for raw, value in metadata.items():
        g = identifier(raw)
        if g in declarations or value != currency:
            raise DomainError("currency_mismatch")
        declarations[g] = value
    selected = set(values) | set(declarations)
    for other_id, other in db["assets"].items():
        if other_id != asset_id and not selected.isdisjoint(asset_goals(other)):
            raise DomainError("goal_enrolled_elsewhere")
    for g in selected:
        entry = db["goals"].get(g, {})
        if entry.get("terminal"):
            raise DomainError("ineligible_goal")
        if entry.get("currency", declarations.get(g)) != currency:
            raise DomainError("currency_mismatch")
        if g not in declarations and not entry.get("enrolled"):
            raise DomainError("ineligible_goal")
    return selected


def enroll(db, asset, goals, currency, now):
    for goal in goals:
        entry = db["goals"].setdefault(goal, {})
        entry.update(currency=currency, enrolled=True)
        entry.setdefault("enrolledAt", now)
        asset.setdefault("goalEnrollment", {}).setdefault(goal, now)


def session_ended(code):
    return code in ("EXPIRED_SESSION", "REVOKED_SESSION", "CLOSED_SESSION", "SESSION_DOES_NOT_EXIST", "BANK_REVOKED")
