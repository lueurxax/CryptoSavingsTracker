"""A local, deterministic AIS simulator. This module cannot issue network requests."""

import copy
import threading
import time
from contextlib import contextmanager
from uuid import uuid4

from .fixture_signing import FixtureSigningError


class ProviderError(Exception):
    def __init__(self, code, retry_at=None):
        super().__init__(code)
        self.code = code
        self.retry_at = retry_at


def default_account():
    return {"uid": "fixture-account", "primaryHash": "fixture-owner-account", "currency": "XXX",
            "label": "Sandbox •• 0420", "alternativeHashes": ["non-unique-alias"],
            "balances": [{"currency": c, "minor": n, "basis": "ITAV", "ownFunds": True}
                         for c, n in (("EUR", "65000"), ("GBP", "65237"))]}


class FakeProvider:
    """Service-side dependency. Scenario changes are available only to the local owner console."""

    def __init__(self, clock=time.time, store=None, signing=None):
        self.clock = clock
        self.store = store
        self.signing = signing
        self.local = {}
        self.lock = threading.RLock()
        self.next_read_hook = None

    @contextmanager
    def _bank(self):
        if self.store is not None:
            with self.store.transaction() as state:
                yield self._initialize(state)
        else:
            with self.lock:
                yield self._initialize(self.local)

    @staticmethod
    def _initialize(state):
        return state.setdefault("fakeBank", {
            "config": {"market": "CY", "institution": "Revolut Sandbox", "ais": True, "psuType": "personal",
                       "balances": True, "transactions": False, "consentSeconds": 30 * 86400,
                       "requiredHeaders": [], "deleteResult": "CLOSED_SESSION"},
            "accounts": [default_account()], "sessions": {}, "exchanges": {},
            "balanceCalls": 0, "closed": [], "lastInteractiveHeaders": []})

    def configure(self, **settings):
        with self._bank() as bank:
            bank["config"].update(settings)

    def set_accounts(self, accounts):
        with self._bank() as bank:
            bank["accounts"] = copy.deepcopy(accounts)

    def set_balances(self, currency, rows, uid=None):
        with self._bank() as bank:
            for account in bank["accounts"]:
                if uid is None or account["uid"] == uid:
                    account["balances"] = [r for r in account["balances"] if r.get("currency") != currency]
                    account["balances"].extend(copy.deepcopy(rows))
                    return
        raise ValueError("no such fixture account")

    @property
    def balance_calls(self):
        return self.snapshot()["balanceCalls"]

    @property
    def closed_sessions(self):
        with self._bank() as bank:
            return list(bank["closed"])

    def snapshot(self):
        with self._bank() as bank:
            return {"balanceCalls": bank["balanceCalls"], "closedCount": len(bank["closed"]),
                    "lastInteractiveHeaders": list(bank["lastInteractiveHeaders"])}

    def _authenticate(self, action):
        if self.signing is not None:
            try:
                self.signing.authenticate(action)
            except FixtureSigningError:
                raise ProviderError("provider_signing_failed") from None

    def discover(self, country):
        self._authenticate("discover")
        with self._bank() as bank:
            settings = bank["config"]
            if country != settings["market"] or not settings["ais"]:
                raise ProviderError("market_unavailable")
            return settings["institution"]

    def exchange(self, state_id, country, institution):
        """A simulated, idempotent one-time callback exchange for a previously recorded state."""
        self._authenticate("exchange")
        with self._bank() as bank:
            if state_id in bank["exchanges"]:
                handle = bank["exchanges"][state_id]
                if handle is None:
                    raise ProviderError("attempt_expired")
                return copy.deepcopy(bank["sessions"][handle])
            cfg = bank["config"]
            if cfg.get("exchangeError"):
                raise ProviderError(cfg["exchangeError"])
            if cfg.get("invalidatePrior"):
                for previous in bank["sessions"].values():
                    previous["status"] = "EXPIRED_SESSION"
            sid = str(uuid4())
            accounts = []
            for a in bank["accounts"]:
                descriptor = {k: copy.deepcopy(v) for k, v in a.items() if k != "balances"}
                descriptor["sourceUID"] = a["uid"]
                if cfg.get("rotateUID"):
                    descriptor["uid"] = str(uuid4())
                if "primaryHash" in cfg:
                    descriptor["primaryHash"] = cfg["primaryHash"]
                accounts.append(descriptor)
            now = self.clock()
            session = {"sessionID": sid, "country": cfg.get("returnedCountry", country),
                       "institution": cfg.get("returnedInstitution", institution),
                       "permissions": cfg.get("permissions", ["balances"]),
                       "psuType": cfg["psuType"], "balances": cfg["balances"], "transactions": cfg["transactions"],
                       "expiresAt": now + cfg["consentSeconds"], "accounts": accounts, "status": "ACTIVE"}
            bank["sessions"][sid] = session
            bank["exchanges"][state_id] = sid
            return copy.deepcopy(session)

    def retire_exchange(self, state_id):
        """Return the exact issued handle, or atomically bar an exchange that never issued one."""
        self._authenticate("retire_exchange")
        with self._bank() as bank:
            return bank["exchanges"].setdefault(state_id, None)

    def status(self, session_id):
        self._authenticate("status")
        with self._bank() as bank:
            session = bank["sessions"].get(session_id)
            if session is None:
                raise ProviderError("SESSION_DOES_NOT_EXIST")
            if session["status"] != "ACTIVE":
                raise ProviderError(session["status"])
            if self.clock() >= session["expiresAt"]:
                raise ProviderError("EXPIRED_SESSION")
            return copy.deepcopy(session)

    def read(self, session_id, uid, headers=None, *, scheduled=False):
        self._authenticate("balances")
        self.status(session_id)
        error, retry_at = None, None
        with self._bank() as bank:
            bank["balanceCalls"] += 1
            cfg = bank["config"]
            keys = sorted(str(k).lower() for k, v in (headers or {}).items() if isinstance(v, str) and v)
            bank["lastInteractiveHeaders"] = keys
            if scheduled and keys:
                error = "unexpected_psu_headers"
            elif not scheduled and any(h.lower() not in keys for h in cfg["requiredHeaders"]):
                error = "missing_psu_headers"
            elif cfg.get("cooldownUntil", 0) > self.clock():
                error = "provider_cooldown"
                retry_at = cfg["cooldownUntil"]
            elif cfg.get("readError"):
                error = cfg["readError"]
            accounts = bank["sessions"][session_id]["accounts"]
            record = next((a for a in accounts if a["uid"] == uid), None)
            original = next((a for a in bank["accounts"] if record and a["uid"] == record["sourceUID"]), None)
            if not original:
                error = "ASPSP_ACCOUNT_NOT_ACCESSIBLE"
            rows = copy.deepcopy(original["balances"]) if original else []
        with self.lock:
            hook, self.next_read_hook = self.next_read_hook, None
        if hook is not None:
            hook()
        if error:
            raise ProviderError(error, retry_at)
        return rows

    def delete(self, session_id):
        self._authenticate("delete")
        with self._bank() as bank:
            session = bank["sessions"].get(session_id)
            if session is None:
                return "SESSION_DOES_NOT_EXIST"
            result = bank["config"]["deleteResult"]
            if result in ("CLOSED_SESSION", "SESSION_DOES_NOT_EXIST", "BANK_REVOKED", "REVOKED_SESSION"):
                session["status"] = result
                if session_id not in bank["closed"]:
                    bank["closed"].append(session_id)
            return result
