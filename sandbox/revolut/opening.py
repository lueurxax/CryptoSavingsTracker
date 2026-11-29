"""Authoritative pre-cutover owner inventory. Device observations never establish completeness."""
from uuid import uuid4

from .money import DomainError, identifier, iso, split, tagged


def _catalog(db):
    if "openingInventory" not in db:
        # The complete synthetic source is part of the owner fixture, including its empty claim ledger.
        entries = {}
        for offset, currency in ((0, "EUR"), (100, "GBP")):
            def fixture_id(n):
                return "2b4c5c9d-a70c-40db-befb-" + f"{n + offset:012d}"
            targets = {fixture_id(2): 30000, fixture_id(3): 20000} if currency == "EUR" else {}
            entries[fixture_id(1)] = {"currency": currency, "targets": targets, "claimIDs": [],
                                      "revision": 1, "available": True, "source": "sample"}
        db["openingInventory"] = entries
    return db["openingInventory"]


def reserve(db, message):
    # A device cannot give an incompletely imported asset a new birth certificate.
    if "assetID" in message:
        raise DomainError("invalid_selection")
    currency = iso(message.get("currency"))
    key = str(uuid4())
    _catalog(db)[key] = {"revision": 1, "available": True, "currency": currency,
                         "targets": {}, "claimIDs": [], "source": "new"}
    return {"status": "reserved", "assetID": key, "currency": currency, "operationID": message["operationID"]}


def install(db, document, expected_revision):
    """Owner-console only. An independently frozen full source explicitly supplies assignments and all claims."""
    if not isinstance(document, dict) or set(document) != {"assetID", "currency", "assignments", "cashFlowClaimIDs"}:
        raise DomainError("incomplete_import")
    key, currency = identifier(document["assetID"]), iso(document["currency"])
    previous = _catalog(db).get(key)
    if key in db["assets"] or (previous or {}).get("revision", 0) != expected_revision:
        raise DomainError("asset_conflict")
    if previous and previous["currency"] != currency:
        raise DomainError("currency_mismatch")
    targets = split(document["assignments"], currency)
    claim_ids = document["cashFlowClaimIDs"]
    if not isinstance(claim_ids, list) or len({identifier(k) for k in claim_ids}) != len(claim_ids):
        raise DomainError("incomplete_import")
    revision = expected_revision + 1
    _catalog(db)[key] = {"revision": revision, "available": True, "currency": currency, "source": "ownerImport",
                         "targets": {k: v for k, v in targets.items() if v}, "claimIDs": sorted(claim_ids)}
    return revision


def read(db, key):
    key = identifier(key)
    entry = _catalog(db).get(key)
    if not entry:
        return {"status": "pending", "assetID": key}
    return {"status": "inventory" if entry["available"] else "pending", "assetID": key,
            "openingRevision": entry["revision"], "currency": entry["currency"], "source": entry["source"],
            "assignments": tagged(entry["targets"], entry["currency"]), "hasCashFlowClaims": bool(entry["claimIDs"])}


def verify(db, key, currency, targets, revision):
    expected = read(db, key)
    if expected["status"] != "inventory" or type(revision) is not int or revision != expected["openingRevision"]:
        raise DomainError("incomplete_import")
    if expected["hasCashFlowClaims"]:
        raise DomainError("unresolved_claim")
    if expected["currency"] != currency or split(expected["assignments"], currency) != {k: v for k, v in targets.items() if v}:
        raise DomainError("incomplete_import")


def mutation(db, assets, goals, action, edit, terminal, financial):
    """Advance or invalidate the source in the same service transaction as ordinary mutation admission."""
    catalog = _catalog(db)
    if edit is not None and (len(assets) != 1 or action != "allocation" or not isinstance(edit, dict)
                             or set(edit) != {"currency", "before", "after"}):
        raise DomainError("invalid_selection")
    for key, entry in catalog.items():
        if key in db["assets"]:
            continue
        touches_asset = key in assets
        touches_goal = not goals.isdisjoint(entry["targets"])
        affects_goal = touches_goal and (action in terminal or action in financial or action in ("currencyChange", "edit"))
        if not touches_asset and not affects_goal:
            continue
        if action in financial:
            # Unknown/undoable claim: do not rebuild a clean manifest from ordinary edits.
            entry["available"] = False
        elif touches_asset and action == "allocation" and edit is not None:
            currency = iso(edit["currency"])
            before, after = split(edit["before"], currency), split(edit["after"], currency)
            if not (set(before) | set(after)).issubset(goals) or not all(before.values()) or not all(after.values()):
                raise DomainError("invalid_selection")
            if entry["available"] and currency == entry["currency"] and entry["targets"] == before:
                entry["targets"] = after
            else:
                entry["available"] = False
        elif action in terminal or action in ("allocation", "currencyChange", "edit"):
            entry["available"] = False
        entry["revision"] += 1
