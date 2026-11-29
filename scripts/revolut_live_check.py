#!/usr/bin/env python3
"""Read-only qualification of one personal Revolut Cyprus holding through Enable Banking."""

import argparse
import base64
from datetime import datetime, timedelta, timezone
import getpass
import hmac
from http.client import HTTPException
import json
import os
from pathlib import Path
import re
import secrets
import stat
import sys
import time
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener
from uuid import UUID
import warnings
import webbrowser

from cryptography.exceptions import UnsupportedAlgorithm
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding, rsa


API_ORIGIN = "https://api.enablebanking.com"
REDIRECT_URL = "https://localhost:8766/revolut/callback"
CONSENT_HOSTS = {"auth.enablebanking.com", "tilisy.enablebanking.com"}
BANK = {"name": "Revolut", "country": "CY"}
DIRECTORY = "/aspsps?country=CY&psu_type=personal&service=AIS"
MAX_RESPONSE_BYTES = 1_048_576


class ProbeError(Exception):
    def __init__(self, code, *, cleanup_unconfirmed=False):
        super().__init__(code)
        self.cleanup_unconfirmed = cleanup_unconfirmed


class NoRedirect(HTTPRedirectHandler):
    """Never forward a signed Authorization header to a redirect destination."""

    def redirect_request(self, *args, **kwargs):
        return None


def identifier(value, code):
    if not isinstance(value, str):
        raise ProbeError(code)
    try:
        normalized = str(UUID(value))
    except ValueError:
        raise ProbeError(code) from None
    if value.lower() != normalized:
        raise ProbeError(code)
    return normalized


def load_key(path):
    try:
        flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
        with os.fdopen(os.open(path, flags), "rb") as handle:
            info = os.fstat(handle.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
                raise ProbeError("private_key_unreadable")
            if info.st_mode & 0o077:
                raise ProbeError("private_key_permissions")
            pem = handle.read(32_769)
    except OSError:
        raise ProbeError("private_key_unreadable") from None
    if len(pem) > 32_768:
        raise ProbeError("invalid_rsa_key")
    try:
        key = serialization.load_pem_private_key(pem, password=None)
    except (TypeError, ValueError, UnsupportedAlgorithm):
        raise ProbeError("invalid_rsa_key") from None
    if not isinstance(key, rsa.RSAPrivateKey) or key.key_size < 2048:
        raise ProbeError("invalid_rsa_key")
    return key


def base64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=")


class EnableBanking:
    def __init__(self, app_id, private_key):
        self.app_id = identifier(app_id, "invalid_application_id")
        self.key = private_key
        self.opener = build_opener(NoRedirect())

    def bearer(self, issued=None):
        issued = int(time.time()) if issued is None else issued
        header = {"typ": "JWT", "alg": "RS256", "kid": self.app_id}
        claims = {"iss": "enablebanking.com", "aud": "api.enablebanking.com", "iat": issued, "exp": issued + 60}
        signing_input = b".".join(base64url(json.dumps(value, separators=(",", ":")).encode())
                                  for value in (header, claims))
        signature = self.key.sign(signing_input, padding.PKCS1v15(), hashes.SHA256())
        return (signing_input + b"." + base64url(signature)).decode("ascii")

    def request(self, method, path, data=None):
        payload = json.dumps(data).encode("utf-8") if data is not None else None
        headers = {"Accept": "application/json", "Authorization": "Bearer " + self.bearer()}
        if payload is not None:
            headers["Content-Type"] = "application/json"
        request = Request(API_ORIGIN + path, data=payload, headers=headers, method=method)
        try:
            with self.opener.open(request, timeout=15) as response:
                if method == "DELETE" and response.status != 200:
                    raise ProbeError("provider_delete_unconfirmed")
                raw = response.read(MAX_RESPONSE_BYTES + 1)
        except HTTPError as error:
            error.close()
            raise ProbeError(f"provider_http_{error.code}") from None
        except (URLError, OSError, HTTPException):
            raise ProbeError("provider_unavailable") from None
        if len(raw) > MAX_RESPONSE_BYTES:
            raise ProbeError("invalid_provider_response")
        try:
            result = json.loads(raw)
        except (ValueError, UnicodeError):
            raise ProbeError("invalid_provider_response") from None
        if not isinstance(result, dict):
            raise ProbeError("invalid_provider_response")
        return result


def discover(client, app_id):
    application = client.request("GET", "/application")
    if (application.get("kid") != app_id or application.get("environment") != "PRODUCTION"
            or application.get("active") is not True):
        raise ProbeError("production_application_inactive_or_mismatched")
    fields = (("countries", "CY"), ("services", "AIS"), ("redirect_urls", REDIRECT_URL))
    for key, value in fields:
        items = application.get(key)
        if not isinstance(items, list) or value not in items:
            raise ProbeError(f"application_{key}_not_configured")

    rows = client.request("GET", DIRECTORY).get("aspsps")
    if not isinstance(rows, list):
        raise ProbeError("invalid_provider_response")
    matches = [row for row in rows if isinstance(row, dict)
               and row.get("name") == BANK["name"] and row.get("country") == BANK["country"]
               and isinstance(row.get("psu_types"), list) and "personal" in row["psu_types"]]
    if len(matches) != 1:
        raise ProbeError("revolut_cy_personal_not_uniquely_available")
    bank = matches[0]
    seconds = bank.get("maximum_consent_validity")
    if type(seconds) is not int or seconds <= 5:
        raise ProbeError("invalid_provider_consent_limit")
    return bank


def authorization_url(value):
    if not isinstance(value, str) or re.search(r"[\s\\]", value):
        raise ProbeError("invalid_provider_authorization_url")
    try:
        url = urlsplit(value)
        if (url.scheme == "https" and url.hostname in CONSENT_HOSTS and url.port in (None, 443)
                and url.username is None and url.password is None and not url.fragment):
            return value
    except ValueError:
        pass
    raise ProbeError("invalid_provider_authorization_url")


def callback_code(value, expected_state):
    if not value or len(value) > 8_192 or re.search(r"[\s\\]", value):
        raise ProbeError("callback_invalid")
    try:
        url = urlsplit(value)
        query = parse_qs(url.query, keep_blank_values=True, max_num_fields=12, strict_parsing=True)
    except ValueError:
        raise ProbeError("callback_invalid") from None
    if url._replace(query="", fragment="").geturl() != REDIRECT_URL or url.fragment:
        raise ProbeError("callback_wrong_destination")
    states = query.get("state", [])
    if len(states) != 1 or not hmac.compare_digest(states[0].encode(), expected_state.encode()):
        raise ProbeError("callback_wrong_state")
    if query.get("error") == ["access_denied"] and "code" not in query:
        raise ProbeError("bank_consent_denied")
    if "error" in query:
        raise ProbeError("callback_invalid")
    codes = query.get("code", [])
    if len(codes) != 1 or not codes[0] or re.search(r"[\s\x00-\x1f]", codes[0]):
        raise ProbeError("callback_invalid")
    return codes[0]


def bank_time(value):
    if not isinstance(value, str) or "T" not in value:
        return None
    try:
        result = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None
    return result if result.tzinfo is not None else None


def verify_consent(issued, current, now, requested_expiry):
    scopes = []
    for receipt in (issued, current):
        bank = receipt.get("aspsp")
        if (not isinstance(bank, dict) or bank.get("name") != BANK["name"]
                or bank.get("country") != BANK["country"] or receipt.get("psu_type") != "personal"):
            raise ProbeError("consent_wrong_institution_or_customer_type")
        access = receipt.get("access")
        if not isinstance(access, dict):
            raise ProbeError("consent_scope_unverified")
        if any(key in access and access[key] is not expected
               for key, expected in (("balances", True), ("transactions", False))):
            raise ProbeError("consent_scope_mismatch")
        expiry = bank_time(access.get("valid_until"))
        if expiry is None or expiry <= now:
            raise ProbeError("consent_expired_or_unverified")
        if expiry > requested_expiry:
            raise ProbeError("consent_expiry_exceeds_request")
        scopes.append(access)
    if current.get("status") != "AUTHORIZED":
        raise ProbeError("session_not_authorized")
    if not any(scope.get("balances") is True and scope.get("transactions") is False for scope in scopes):
        raise ProbeError("consent_scope_unverified")


def account_label(account, currency):
    account_id = account.get("account_id")
    account_types = {
        "CACC": "Current account",
        "SVGS": "Savings account",
        "CARD": "Card account",
        "CASH": "Cash account",
        "LOAN": "Loan account",
    }
    details = [account_types.get(account["cash_account_type"].strip(), "Other account")]
    if isinstance(account_id, dict):
        other = account_id.get("other")
        number = account_id.get("iban") or (other.get("identification") if isinstance(other, dict) else None)
        if isinstance(number, str):
            suffix = "".join(number.split())[-4:]
            if re.fullmatch(r"[A-Za-z0-9]{4}", suffix):
                details.append(f"•••• {suffix}")
    product = account.get("product")
    if isinstance(product, str):
        product = "".join(char for char in product if char.isprintable()).strip()[:40]
        if product:
            details.append(product)
    details.append(f"{currency} (multi-currency)" if account["currency"] == "XXX" else currency)
    return " / ".join(details)


def selected_account(issued, current, currency, choose_account):
    accounts = issued.get("accounts")
    if not isinstance(accounts, list) or any(not isinstance(account, dict) for account in accounts):
        raise ProbeError("invalid_consent_account_list")
    if not accounts:
        raise ProbeError("no_accounts_returned_for_consent")
    authorized_uids = current.get("accounts")
    aliases = current.get("accounts_data")
    if (not isinstance(authorized_uids, list) or not isinstance(aliases, list)
            or any(not isinstance(alias, dict) for alias in aliases)):
        raise ProbeError("account_identity_unverified")

    candidates = []
    for account in accounts:
        account_type = account.get("cash_account_type")
        if (account.get("currency") not in (currency, "XXX") or account.get("usage") != "PRIV"
                or not isinstance(account_type, str) or not account_type.strip() or account.get("uid") is None):
            continue
        uid = identifier(account["uid"], "account_identifier_unverified")
        primary_hash = account.get("identification_hash")
        current_hashes = [alias.get("identification_hash") for alias in aliases if alias.get("uid") == uid]
        if (not isinstance(primary_hash, str) or not primary_hash or authorized_uids.count(uid) != 1
                or current_hashes != [primary_hash]
                or sum(alias.get("identification_hash") == primary_hash for alias in aliases) != 1
                or sum(row.get("uid") == uid for row in accounts) != 1
                or sum(row.get("identification_hash") == primary_hash for row in accounts) != 1):
            raise ProbeError("account_identity_unverified")
        candidates.append((uid, account))

    if not candidates:
        raise ProbeError("no_eligible_account_for_currency")
    if choose_account is None:
        if len(candidates) != 1:
            raise ProbeError("account_selection_required")
        return candidates[0]

    labels = [account_label(account, currency) for _, account in candidates]
    if len(set(labels)) != len(labels):
        raise ProbeError("account_choices_indistinguishable")
    selected = choose_account(labels)
    if selected is None:
        raise ProbeError("account_selection_cancelled")
    if type(selected) is not int or not 0 <= selected < len(candidates):
        raise ProbeError("account_selection_invalid")
    return candidates[selected]


def signed_minor(value):
    if not isinstance(value, str) or not re.fullmatch(r"-?[0-9]{1,17}(?:\.[0-9]{1,10})?", value):
        return None
    whole, separator, fraction = value.lstrip("-").partition(".")
    if separator and any(digit != "0" for digit in fraction[2:]):
        return None
    minor = int(whole) * 100 + int(fraction[:2].ljust(2, "0"))
    if value.startswith("-"):
        minor = -minor
    return minor if -(1 << 63) <= minor <= (1 << 63) - 1 else None


def inspect_balance(data, currency):
    balances = data.get("balances")
    if not isinstance(balances, list) or any(not isinstance(row, dict) for row in balances):
        raise ProbeError("invalid_provider_balance_response")
    rows = [row for row in balances if isinstance(row.get("balance_amount"), dict)
            and row["balance_amount"].get("currency") == currency]
    available = [row for row in rows if row.get("balance_type") == "ITAV"]
    has_bank_time = False
    minor = None
    if len(available) == 1:
        row = available[0]
        minor = signed_minor(row["balance_amount"].get("amount"))
        observation = "observed" if minor is not None else "invalid"
        has_bank_time = bank_time(row.get("last_change_date_time")) is not None
    else:
        observation = "ambiguous" if available else "missing"
    return {
        "available_balance": observation,
        "has_booked_balance": any(row.get("balance_type") in ("CLBD", "ITBD") for row in rows),
        "has_bank_last_change_time": has_bank_time,
    }, minor


def close_session(client, path):
    try:
        response = client.request("DELETE", path)
        return response == {} or response.get("message") == "OK"
    except (ProbeError, KeyboardInterrupt):
        return False


def qualify(client, *, app_id, currency, open_browser, read_callback, now, new_state, reference_amount=None,
            choose_account=None):
    bank = discover(client, app_id)
    state = new_state()
    duration = min(86_400, bank["maximum_consent_validity"]) - 5
    expiry = (now() + timedelta(seconds=duration)).replace(microsecond=0)
    requested = {"balances": True, "transactions": False, "valid_until": expiry.isoformat()}
    authorization = client.request("POST", "/auth", {
        "aspsp": BANK, "psu_type": "personal", "access": requested, "state": state, "redirect_url": REDIRECT_URL,
    })
    if not open_browser(authorization_url(authorization.get("url"))):
        raise ProbeError("could_not_open_default_browser")
    try:
        code = callback_code(read_callback().strip(), state)
    except ProbeError as failure:
        failure.cleanup_unconfirmed = str(failure) != "bank_consent_denied"
        raise
    except KeyboardInterrupt:
        raise ProbeError("cancelled", cleanup_unconfirmed=True) from None
    try:
        issued = client.request("POST", "/sessions", {"code": code})
        session_id = identifier(issued.get("session_id"), "invalid_session_identifier")
    except (ProbeError, KeyboardInterrupt):
        raise ProbeError("exchange_unconfirmed", cleanup_unconfirmed=True) from None
    path = f"/sessions/{session_id}"
    try:
        current = client.request("GET", path)
        verify_consent(issued, current, now(), expiry)
        uid, account = selected_account(issued, current, currency, choose_account)
        if choose_account is not None:
            verify_consent(issued, current, now(), expiry)
        # This one-off fetch uses the provider's background route. We do not
        # invent browser fingerprint, IP, or other PSU headers in the CLI.
        observation, minor = inspect_balance(client.request("GET", f"/accounts/{uid}/balances"), currency)
    except (ProbeError, KeyboardInterrupt) as failure:
        cleanup_confirmed = close_session(client, path)
        if isinstance(failure, KeyboardInterrupt):
            raise ProbeError("cancelled", cleanup_unconfirmed=not cleanup_confirmed) from None
        failure.cleanup_unconfirmed = not cleanup_confirmed
        raise
    except BaseException:
        close_session(client, path)
        raise
    cleanup_confirmed = close_session(client, path)
    comparison = "not_compared"
    if cleanup_confirmed and minor is not None and reference_amount is not None:
        entered = reference_amount().strip()
        if entered:
            expected = signed_minor(entered.replace(",", "."))
            if expected is None:
                comparison = "invalid_input"
            else:
                comparison = "matched" if expected == minor else "mismatch"
    return {
        "market": "CY", "institution": "Revolut", "currency": currency, "balances_only_consent": "verified",
        **observation, "credit_limit_metadata": "present" if account.get("credit_limit") is not None else "absent",
        "balance_request": "without_psu_headers", "revolut_amount_comparison": comparison, "funding": "unverified",
        "provider_session": "close_acknowledged" if cleanup_confirmed else "cleanup_unconfirmed",
    }


def terminal_callback():
    print("Approve balance access in Revolut. On the Mac, copy the full localhost return URL "
          "from the browser even if no page loads.", file=sys.stderr)
    return hidden_input("Return URL (input hidden): ")


def terminal_account(labels):
    print("Choose your Revolut account in this Terminal:", file=sys.stderr)
    choices = {}
    for index, label in enumerate(labels, start=1):
        print(f"  {index}. {label}", file=sys.stderr)
        choices[str(index)] = index - 1
    selected = hidden_input("Account number from the list (blank to cancel): ").strip()
    if not selected:
        return None
    if selected not in choices:
        raise ProbeError("account_selection_invalid")
    return choices[selected]


def hidden_input(prompt):
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("error", getpass.GetPassWarning)
            return getpass.getpass(prompt)
    except (EOFError, getpass.GetPassWarning):
        raise ProbeError("local_terminal_required") from None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("discover", "check"),
                        help="discover reads app/provider metadata. check starts one balance-only consent.")
    parser.add_argument("--key-file", type=Path, required=True, help="Owner-only PEM file on this Mac")
    parser.add_argument("--app-id", help="Enable Banking application UUID if different from the PEM filename")
    parser.add_argument("--currency", choices=("EUR", "GBP"), default="EUR")
    parser.add_argument("--compare", action="store_true", help="Compare privately with the amount shown in Revolut")
    args = parser.parse_args()
    if args.action == "discover" and args.compare:
        parser.error("--compare is available only with check")
    try:
        if args.action == "check" and not sys.stdin.isatty():
            raise ProbeError("local_terminal_required")
        app_id = identifier(args.app_id or args.key_file.stem, "invalid_application_id")
        client = EnableBanking(app_id, load_key(args.key_file))
        if args.action == "discover":
            discover(client, app_id)
            print(json.dumps({"environment": "PRODUCTION", "market": "CY", "institution": "Revolut",
                              "personal_account_information": "available"}, sort_keys=True))
            return 0
        reference = f"Available amount in Revolut ({args.currency}, blank to skip, hidden): "
        summary = qualify(
            client, app_id=app_id, currency=args.currency, open_browser=webbrowser.open,
            read_callback=terminal_callback, now=lambda: datetime.now(timezone.utc),
            new_state=lambda: secrets.token_urlsafe(32),
            choose_account=terminal_account,
            reference_amount=(lambda: hidden_input(reference)) if args.compare else None,
        )
        print(json.dumps(summary, sort_keys=True))
        if summary["provider_session"] == "cleanup_unconfirmed":
            print("Check and revoke this verification consent in Revolut.", file=sys.stderr)
            return 1
        if summary["available_balance"] != "observed" or summary["revolut_amount_comparison"] in (
            "mismatch", "invalid_input"
        ):
            return 1
        return 0
    except ProbeError as failure:
        print(f"Revolut check stopped ({failure}).", file=sys.stderr)
        if failure.cleanup_unconfirmed:
            print("Cleanup was not confirmed. Check and revoke this verification consent in Revolut.", file=sys.stderr)
        return 1
    except (KeyboardInterrupt, webbrowser.Error):
        print("Revolut check cancelled.", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
