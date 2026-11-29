"""Local owner-issued invitations and generation-fenced device roles."""
import hashlib
import hmac
import secrets
import time
from uuid import UUID

from .ledger import feature_changed, writer_recovered


class AccessError(Exception):
    def __init__(self, code, status=403):
        super().__init__(code)
        self.code = code
        self.status = status


def digest(secret):
    return hashlib.sha256(secret.encode()).hexdigest()


def identifier(value):
    try:
        return str(UUID(value))
    except (ValueError, AttributeError, TypeError):
        raise AccessError("invalid_id", 400) from None


def invite(store, role, now=None):
    if role not in ("writer", "viewer"):
        raise ValueError("Unknown device role")
    now = time.time() if now is None else now
    code = secrets.token_urlsafe(12)
    with store.transaction() as state:
        if (role == "writer" and state["writer"]) or len(state["devices"]) >= 2:
            raise AccessError("role_unavailable", 409)
        # Keep one usable invitation per role. Reissuance retires the previous code.
        state["pairing"] = {k: v for k, v in state["pairing"].items()
                            if v["expiresAt"] > now and v["role"] != role}
        state["pairing"][digest(code)] = {"role": role, "expiresAt": now + 300}
    return code


def pair(store, code, device_id, now=None):
    device_id = identifier(device_id)
    if not isinstance(code, str) or not 8 <= len(code) <= 64:
        raise AccessError("invalid_invitation", 401)
    now = time.time() if now is None else now
    with store.transaction() as state:
        fingerprint = digest(code)
        invitation = state["pairing"].get(fingerprint)
        if invitation is None or now >= invitation["expiresAt"]:
            raise AccessError("invalid_invitation", 401)
        role = invitation["role"]
        if device_id in state.get("retiredDevices", ()):
            raise AccessError("retired_device", 409)
        if device_id in state["devices"] or len(state["devices"]) >= 2 or (role == "writer" and state["writer"]):
            raise AccessError("role_unavailable", 409)
        token = secrets.token_urlsafe(32)
        state["devices"][device_id] = {"tokenHash": digest(token), "role": role, "pairedAt": now}
        del state["pairing"][fingerprint]
        if role == "writer":
            transfer(state, device_id)
        return {"token": token, "deviceID": device_id, "role": role, "epoch": state["epoch"]}


def principal(store, authorization):
    if not isinstance(authorization, str) or not authorization.startswith("Bearer ") or len(authorization) > 128:
        raise AccessError("unpaired", 401)
    incoming = digest(authorization[7:])
    with store.transaction() as state:
        for device_id, device in state["devices"].items():
            if hmac.compare_digest(incoming, device["tokenHash"]):
                return device_id
    raise AccessError("unpaired", 401)


def transfer(state, target):
    if target not in state["devices"]:
        raise AccessError("device_not_paired", 409)
    if state["writer"] != target:
        if state["writer"] in state["devices"]:
            state["devices"][state["writer"]]["role"] = "viewer"
        state["devices"][target]["role"] = "writer"
        state["writer"] = target
        state["epoch"] += 1
        state["recoveryRequired"] = target
        state.pop("writerRecoveryProgress", None)
    return state["epoch"]


def handoff(store, actor, body):
    target = identifier(body.get("targetDeviceID"))
    op = identifier(body.get("operationID"))
    with store.transaction() as state:
        if actor not in state["devices"]:
            raise AccessError("unpaired", 401)
        payload = [actor, target, body.get("epoch")]
        previous = state["adminReceipts"].get(op)
        if previous:
            if previous["payload"] != payload:
                raise AccessError("operation_conflict", 409)
            return previous["result"]
        if state["writer"] != actor or state["epoch"] != body.get("epoch"):
            raise AccessError("stale_writer", 409)
        if not writer_recovered(state):
            raise AccessError("recovery_required", 409)
        result = {"status": "committed", "epoch": transfer(state, target)}
        state["adminReceipts"][op] = {"payload": payload, "result": result}
        return result


def revoke_device(store, device_id):
    device_id = identifier(device_id)
    with store.transaction() as state:
        if state["devices"].pop(device_id, None) is not None:
            # An already-authenticated request can be waiting on the provider.
            # A new installation must use a new principal even after owner recovery.
            state.setdefault("retiredDevices", []).append(device_id)
        if state["writer"] == device_id:
            state["writer"] = None
            state["recoveryRequired"] = None
            state.pop("writerRecoveryProgress", None)
            state["epoch"] += 1
        state["pairing"].clear()


def enable(store, enabled):
    with store.transaction() as state:
        if state["enabled"] != enabled:
            state["enabled"] = enabled
            state["flagRevision"] += 1
            feature_changed(state, time.time())
