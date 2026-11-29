"""Exact EUR/GBP wire money and whole-asset funding projection."""

import re
from uuid import UUID

CURRENCIES = frozenset(("EUR", "GBP"))
MAX_MINOR = (1 << 63) - 1
MIN_MINOR = -(1 << 63)


class DomainError(Exception):
    def __init__(self, code):
        super().__init__(code)
        self.code = code


def identifier(value):
    if not isinstance(value, str) or len(value) != 36:
        raise DomainError("invalid_id")
    try:
        normalized = str(UUID(value))
    except ValueError:
        raise DomainError("invalid_id") from None
    if normalized != value.lower():
        raise DomainError("invalid_id")
    return normalized


def iso(value):
    if not isinstance(value, str) or value not in CURRENCIES:
        raise DomainError("currency_mismatch")
    return value


def money(currency, minor):
    if type(minor) is not int or not MIN_MINOR <= minor <= MAX_MINOR:
        raise DomainError("amount_overflow")
    return {"currency": iso(currency), "minor": str(minor)}


def units(amount, currency, *, signed=False):
    if not isinstance(amount, dict) or set(amount) != {"currency", "minor"}:
        raise DomainError("invalid_amount")
    if iso(amount["currency"]) != currency:
        raise DomainError("currency_mismatch")
    value = amount["minor"]
    if not isinstance(value, str) or len(value) > 20 or not re.fullmatch(r"0|-?[1-9][0-9]*", value):
        raise DomainError("invalid_amount")
    minor = int(value)
    if minor < MIN_MINOR or minor > MAX_MINOR:
        raise DomainError("amount_overflow")
    if minor < 0 and not signed:
        raise DomainError("invalid_amount")
    return minor


def split(amounts, currency):
    if not isinstance(amounts, dict):
        raise DomainError("invalid_split")
    result = {}
    for raw, amount in amounts.items():
        key = identifier(raw)
        if key in result:
            raise DomainError("invalid_split")
        result[key] = units(amount, currency)
    money(currency, sum(result.values()))
    return result


def tagged(values, currency):
    return {key: money(currency, n) for key, n in values.items()}


def project(balance, targets, holds, currency):
    """Widen before multiplication. All validation happens before any allocation."""
    money(currency, balance)
    total = sum(targets.values())
    money(currency, total)
    protected = 0
    for hold in holds.values():
        if not isinstance(hold, dict) or hold.get("status") != "protected":
            raise DomainError("unresolved_protection")
        identifier(hold.get("goalID"))
        protected += units(hold.get("amount"), currency)
    money(currency, protected)
    capacity = max(0, balance - protected)
    if total <= capacity:
        funded = targets.copy()
    else:
        parts = {goal: divmod(capacity * value, total) for goal, value in targets.items()}
        funded = {goal: q for goal, (q, _) in parts.items()}
        ordered = sorted(targets, key=lambda g: (-parts[g][1], UUID(g).bytes))
        for goal in ordered[:capacity - sum(funded.values())]:
            funded[goal] += 1
    return {"balance": money(currency, balance), "funded": tagged(funded, currency),
            "free": money(currency, max(0, capacity - total)),
            "shortfall": money(currency, max(0, total - capacity))}
