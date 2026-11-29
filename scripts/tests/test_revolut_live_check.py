import base64
from datetime import datetime, timezone
from http.client import IncompleteRead
from io import StringIO
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import MagicMock, patch
from urllib.error import HTTPError

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding, rsa

from scripts import revolut_live_check as check


APP_ID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
SESSION_ID = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
ACCOUNT_ID = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
SECOND_ACCOUNT_ID = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
NOW = datetime(2026, 11, 29, 10, tzinfo=timezone.utc)
EXPIRY = "2026-11-29T10:59:55+00:00"
BANK = {"name": "Revolut", "country": "CY"}
SCOPE = {"balances": True, "transactions": False, "valid_until": EXPIRY}
ACCOUNT = {"uid": ACCOUNT_ID, "identification_hash": "sensitive-primary-hash",
           "identification_hashes": ["unrelated-alternative"], "currency": "XXX",
           "usage": "PRIV", "cash_account_type": "CACC"}


def amount(currency, value, basis="ITAV", **extra):
    return {"balance_type": basis, "balance_amount": {"currency": currency, "amount": value}, **extra}


class FakeAPI:
    def __init__(self):
        self.calls = []
        self.app = {"kid": APP_ID, "environment": "PRODUCTION", "active": True,
                    "countries": ["CY"], "services": ["AIS"], "redirect_urls": [check.REDIRECT_URL]}
        self.banks = {"aspsps": [{**BANK, "psu_types": ["personal"], "maximum_consent_validity": 3600}]}
        self.session = {"session_id": SESSION_ID, "accounts": [dict(ACCOUNT)], "aspsp": BANK,
                        "psu_type": "personal", "access": dict(SCOPE)}
        self.status = {"status": "AUTHORIZED", "accounts": [ACCOUNT_ID],
                       "accounts_data": [{"uid": ACCOUNT_ID, "identification_hash": ACCOUNT["identification_hash"]}],
                       "aspsp": BANK, "psu_type": "personal", "access": dict(SCOPE)}
        self.read = {"balances": [amount("EUR", "900"), amount("GBP", "652.37")]}
        self.cleanup = {"message": "OK"}

    def add_account(self, uid, **fields):
        account = dict(ACCOUNT, uid=uid, identification_hash=f"hash-{uid}", **fields)
        self.session["accounts"].append(account)
        self.status["accounts"].insert(0, uid)
        self.status["accounts_data"].insert(0, {"uid": uid, "identification_hash": account["identification_hash"]})

    def request(self, method, path, data=None):
        self.calls.append((method, path, data))
        if path == "/application":
            return self.app
        if path == "/aspsps?country=CY&psu_type=personal&service=AIS":
            return self.banks
        if path == "/auth":
            return {"url": "https://auth.enablebanking.com/ais/start?opaque=not-for-output"}
        if path == "/sessions":
            return self.session
        if method == "DELETE" and path == f"/sessions/{SESSION_ID}":
            if isinstance(self.cleanup, BaseException):
                raise self.cleanup
            return self.cleanup
        if path == f"/sessions/{SESSION_ID}":
            return self.status
        if path in [f"/accounts/{uid}/balances" for uid in self.status["accounts"]]:
            return self.read
        raise AssertionError(f"Unexpected endpoint: {method} {path}")


class QualificationTests(unittest.TestCase):
    def setUp(self):
        self.api = FakeAPI()
        self.browser = []

    def run_check(self, currency="GBP", callback=None, reference_amount=None, **options):
        return check.qualify(
            self.api, app_id=APP_ID, currency=currency, now=lambda: NOW,
            open_browser=lambda url: self.browser.append(url) or True,
            read_callback=callback or (lambda: check.REDIRECT_URL + "?code=secret-code&state=nonce"),
            new_state=lambda: "nonce", reference_amount=reference_amount, **options,
        )

    def assert_not_read(self):
        self.assertFalse(any(path.endswith("/balances") for _, path, _ in self.api.calls))

    def test_owner_can_select_one_of_multiple_accounts_by_masked_identifier(self):
        self.api.session["accounts"][0]["account_id"] = {"iban": "CY00123400001111"}
        self.api.add_account(SECOND_ACCOUNT_ID, account_id={"other": {"identification": "LOCAL00002222"}})
        self.api.add_account("eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee", currency="GBP")
        menu = StringIO()
        with patch.object(check.sys, "stderr", menu), patch.object(check, "hidden_input", return_value="2"):
            summary = self.run_check(currency="EUR", choose_account=check.terminal_account)
        self.assertIn("1111", menu.getvalue())
        self.assertIn("2222", menu.getvalue())
        self.assertNotIn("CY00123400001111", menu.getvalue())
        self.assertNotIn("LOCAL00002222", menu.getvalue())
        self.assertEqual([path for _, path, _ in self.api.calls if path.endswith("/balances")],
                         [f"/accounts/{SECOND_ACCOUNT_ID}/balances"])
        self.assertEqual(summary["available_balance"], "observed")
        self.assertNotIn("2222", json.dumps(summary))
        self.assertEqual(self.api.calls[-1][0], "DELETE")

    def test_lists_personal_account_types_and_reads_only_selected_savings_account(self):
        self.api.add_account(SECOND_ACCOUNT_ID, cash_account_type="SVGS", currency="EUR")
        account_types = ("CARD", "CASH", "LOAN", "OTHR")
        for index, account_type in enumerate(account_types):
            self.api.add_account(f"00000000-0000-4000-8000-{index:012x}", cash_account_type=account_type)
        self.api.add_account("eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee", cash_account_type="SVGS", usage="ORGA")
        self.api.add_account("ffffffff-ffff-4fff-8fff-ffffffffffff", cash_account_type="SVGS", currency="GBP")
        self.api.session["accounts"].append(dict(ACCOUNT, uid=None, cash_account_type="SVGS",
                                                 identification_hash="closed-account-hash"))

        def choose(labels):
            self.assertEqual(labels, [
                "Current account / EUR (multi-currency)",
                "Savings account / EUR",
                "Card account / EUR (multi-currency)",
                "Cash account / EUR (multi-currency)",
                "Loan account / EUR (multi-currency)",
                "Other account / EUR (multi-currency)",
            ])
            return 1

        summary = self.run_check(currency="EUR", choose_account=choose)
        self.assertEqual([path for _, path, _ in self.api.calls if path.endswith("/balances")],
                         [f"/accounts/{SECOND_ACCOUNT_ID}/balances"])
        self.assertEqual(summary["available_balance"], "observed")
        self.assertEqual(summary["funding"], "unverified")

    def test_cancelling_account_choice_closes_without_reading(self):
        with self.assertRaisesRegex(check.ProbeError, "account_selection_cancelled") as failure:
            self.run_check(choose_account=lambda labels: None)
        self.assert_not_read()
        self.assertFalse(failure.exception.cleanup_unconfirmed)
        self.assertEqual(self.api.calls[-1][0], "DELETE")

    def test_multiple_valid_accounts_with_the_same_label_remain_unverified(self):
        self.api.add_account(SECOND_ACCOUNT_ID)
        with self.assertRaisesRegex(check.ProbeError, "account_choices_indistinguishable"):
            self.run_check(choose_account=lambda labels: 0)
        self.assert_not_read()
        self.assertEqual(self.api.calls[-1][0], "DELETE")

    def test_duplicate_primary_identity_in_current_session_blocks_the_read(self):
        self.api.status["accounts_data"].append(
            {"uid": SECOND_ACCOUNT_ID, "identification_hash": ACCOUNT["identification_hash"]}
        )
        self.api.status["accounts"].append(SECOND_ACCOUNT_ID)
        with self.assertRaisesRegex(check.ProbeError, "account_identity_unverified"):
            self.run_check(choose_account=lambda labels: 0)
        self.assert_not_read()
        self.assertEqual(self.api.calls[-1][0], "DELETE")

    def test_empty_exchange_account_list_is_reported_separately(self):
        self.api.session["accounts"] = []
        with self.assertRaisesRegex(check.ProbeError, "no_accounts_returned_for_consent"):
            self.run_check()
        self.assert_not_read()
        self.assertEqual(self.api.calls[-1][0], "DELETE")

    def test_observes_only_selected_holding_and_closes_the_probe_session(self):
        summary = self.run_check()
        self.assertEqual(summary["currency"], "GBP")
        self.assertEqual(summary["available_balance"], "observed")
        self.assertEqual(summary["credit_limit_metadata"], "absent")
        self.assertEqual(summary["funding"], "unverified")
        self.assertEqual(summary["provider_session"], "close_acknowledged")
        self.assertIn(("GET", f"/accounts/{ACCOUNT_ID}/balances", None), self.api.calls)
        self.assertEqual(self.api.calls[-1], ("DELETE", f"/sessions/{SESSION_ID}", None))
        request = next(data for _, path, data in self.api.calls if path == "/auth")
        self.assertEqual(request["psu_type"], "personal")
        self.assertEqual(request["aspsp"], BANK)
        self.assertEqual(request["redirect_url"], check.REDIRECT_URL)
        self.assertEqual(request["access"]["valid_until"], "2026-11-29T10:59:55+00:00")
        self.assertIs(request["access"]["balances"], True)
        self.assertIs(request["access"]["transactions"], False)
        result = json.dumps(summary)
        for secret in (APP_ID, ACCOUNT_ID, SESSION_ID, ACCOUNT["identification_hash"],
                       "652.37", "900", "not-for-output", "secret-code"):
            self.assertNotIn(secret, result)

    def test_optional_local_comparison_reports_only_whether_the_entered_amount_matches(self):
        for entered, expected in (("652.37", "matched"), ("652.38", "mismatch"),
                                  ("652,37", "matched"), ("", "not_compared"), ("GBP 652.37", "invalid_input")):
            with self.subTest(entered=entered):
                self.setUp()
                def read_reference():
                    self.assertEqual(self.api.calls[-1], ("DELETE", f"/sessions/{SESSION_ID}", None))
                    return entered

                summary = self.run_check(reference_amount=read_reference)
                self.assertEqual(summary["revolut_amount_comparison"], expected)
                self.assertNotIn("652", json.dumps(summary))
                self.assertEqual(sum(path.endswith("/balances") for _, path, _ in self.api.calls), 1)

    def test_refuses_sandbox_or_wrong_application_before_consent(self):
        for fields in ({"environment": "SANDBOX"}, {"kid": SESSION_ID}, {"active": False},
                       {"countries": ["GB"]}, {"services": ["PIS"]}, {"redirect_urls": ["https://elsewhere.invalid/"]}):
            with self.subTest(fields=fields):
                self.setUp()
                self.api.app.update(fields)
                with self.assertRaises(check.ProbeError):
                    self.run_check()
                self.assertEqual([call[1] for call in self.api.calls], ["/application"])

    def test_no_bank_call_if_callback_state_origin_or_code_is_ambiguous(self):
        callbacks = (
            check.REDIRECT_URL + "?code=a&state=other",
            check.REDIRECT_URL + "?code=a&code=b&state=nonce",
            check.REDIRECT_URL + "?code=a&state=nonce&state=nonce",
            check.REDIRECT_URL + "?code=a&state=nonce#error",
            check.REDIRECT_URL + "?error=access_denied&state=nonce",
            "https://elsewhere.invalid/?code=a&state=nonce",
        )
        for url in callbacks:
            with self.subTest(callback=url):
                self.setUp()
                with self.assertRaises(check.ProbeError):
                    self.run_check(callback=lambda: url)
                self.assertNotIn("/sessions", [call[1] for call in self.api.calls])
                self.assert_not_read()

    def test_fails_closed_and_deletes_when_returned_scope_is_wider_or_unproven(self):
        for returned in ({"valid_until": EXPIRY}, {**SCOPE, "transactions": True},
                         {**SCOPE, "balances": False}, {**SCOPE, "balances": "true"}):
            with self.subTest(returned=returned):
                self.setUp()
                self.api.session["access"] = returned
                self.api.status["access"] = returned
                with self.assertRaises(check.ProbeError):
                    self.run_check()
                self.assert_not_read()
                self.assertEqual(self.api.calls[-1][0], "DELETE")

    def test_fails_closed_on_changed_identity_or_ambiguous_account(self):
        updates = ({"accounts_data": [{"uid": ACCOUNT_ID, "identification_hash": "changed"}]},
                   {"accounts": []}, {"status": "REVOKED"}, {"psu_type": "business"})
        for update in updates:
            with self.subTest(update=update):
                self.setUp()
                self.api.status.update(update)
                with self.assertRaises(check.ProbeError):
                    self.run_check()
                self.assert_not_read()
                self.assertEqual(self.api.calls[-1][0], "DELETE")

    def test_fails_closed_for_expired_consent_or_multiple_accounts(self):
        for expired in (True, False):
            with self.subTest(expired=expired):
                self.setUp()
                if expired:
                    self.api.status["access"]["valid_until"] = NOW.isoformat()
                else:
                    self.api.session["accounts"].append(dict(ACCOUNT, uid=SESSION_ID))
                with self.assertRaises(check.ProbeError):
                    self.run_check()
                self.assert_not_read()

    def test_refuses_a_session_expiry_later_than_requested(self):
        self.api.session["access"]["valid_until"] = "2026-11-29T11:00:00+00:00"
        with self.assertRaisesRegex(check.ProbeError, "consent_expiry_exceeds_request"):
            self.run_check()
        self.assert_not_read()
        self.assertEqual(self.api.calls[-1][0], "DELETE")

    def test_missing_callback_after_browser_open_reports_unconfirmed_cleanup(self):
        def interrupted():
            raise KeyboardInterrupt

        with self.assertRaises(check.ProbeError) as failure:
            self.run_check(callback=interrupted)
        self.assertTrue(failure.exception.cleanup_unconfirmed)
        self.assertNotIn("/sessions", [call[1] for call in self.api.calls])

    def test_verified_bank_denial_does_not_claim_that_cleanup_is_pending(self):
        with self.assertRaisesRegex(check.ProbeError, "bank_consent_denied") as failure:
            self.run_check(callback=lambda: check.REDIRECT_URL + "?error=access_denied&state=nonce")
        self.assertFalse(failure.exception.cleanup_unconfirmed)

    def test_interrupted_close_reports_cleanup_unconfirmed(self):
        self.api.cleanup = KeyboardInterrupt()
        self.assertEqual(self.run_check()["provider_session"], "cleanup_unconfirmed")

    def test_distinguishes_missing_booked_negative_zero_and_invalid_values(self):
        cases = [
            ([amount("EUR", "9")], "missing"),
            ([amount("GBP", "12", "CLBD")], "missing"),
            ([amount("GBP", "-1.25")], "observed"),
            ([amount("GBP", "0.00")], "observed"),
            ([amount("GBP", "1.001")], "invalid"),
            ([amount("GBP", "92233720368547758.08")], "invalid"),
            ([amount("GBP", "1"), amount("GBP", "2")], "ambiguous"),
        ]
        for rows, expected in cases:
            with self.subTest(rows=rows):
                self.setUp()
                self.api.read = {"balances": rows}
                summary = self.run_check()
                self.assertEqual(summary["available_balance"], expected)
                self.assertEqual(summary["has_booked_balance"], rows[0]["balance_type"] == "CLBD")
                self.assertEqual(summary["funding"], "unverified")

    def test_external_last_change_date_is_not_invented(self):
        self.assertFalse(self.run_check()["has_bank_last_change_time"])
        self.setUp()
        self.api.read = {"balances": [amount("GBP", "1", last_change_date_time=NOW.isoformat())]}
        self.api.session["accounts"][0]["credit_limit"] = {"amount": "999", "currency": "GBP"}
        summary = self.run_check()
        self.assertTrue(summary["has_bank_last_change_time"])
        self.assertEqual(summary["credit_limit_metadata"], "present")
        self.assertNotIn("999", json.dumps(summary))
        self.assertEqual(summary["funding"], "unverified")

    def test_nonconfirmed_delete_never_claims_session_closed(self):
        self.api.cleanup = {"message": "unexpected"}
        summary = self.run_check()
        self.assertEqual(summary["provider_session"], "cleanup_unconfirmed")
        self.setUp()
        self.api.cleanup = check.ProbeError("provider_unavailable")
        self.assertEqual(self.run_check()["provider_session"], "cleanup_unconfirmed")
        self.setUp()
        self.api.session["access"]["transactions"] = True
        self.api.cleanup = check.ProbeError("provider_unavailable")
        with self.assertRaises(check.ProbeError) as failed:
            self.run_check()
        self.assertTrue(failed.exception.cleanup_unconfirmed)

    def test_delete_can_acknowledge_without_a_message(self):
        self.api.cleanup = {}
        self.assertEqual(self.run_check()["provider_session"], "close_acknowledged")

    def test_cli_returns_failure_when_requested_comparison_fails(self):
        argv = ["revolut_live_check", "check", "--key-file", f"{APP_ID}.pem", "--compare"]
        for comparison, exit_status in (("matched", 0), ("not_compared", 0), ("mismatch", 1), ("invalid_input", 1)):
            with self.subTest(comparison=comparison), patch.object(check.sys, "argv", argv), \
                    patch.object(check.sys.stdin, "isatty", return_value=True), patch.object(check, "load_key"), \
                    patch.object(check, "EnableBanking"), patch.object(check.sys, "stdout"), \
                    patch.object(check, "qualify", return_value={"available_balance": "observed",
                                 "revolut_amount_comparison": comparison, "provider_session": "close_acknowledged"}):
                self.assertEqual(check.main(), exit_status)


class TransportTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.key = rsa.generate_private_key(public_exponent=65537, key_size=2048)

    def test_jwt_is_rs256_for_enable_banking_with_short_expiry(self):
        client = check.EnableBanking(APP_ID, self.key)
        header, body, signature = client.bearer(issued=1000).split(".")
        def decode(value):
            return base64.urlsafe_b64decode(value + "=" * (-len(value) % 4))
        self.assertEqual(json.loads(decode(header)), {"typ": "JWT", "alg": "RS256", "kid": APP_ID})
        self.assertEqual(json.loads(decode(body)), {"iss": "enablebanking.com",
                         "aud": "api.enablebanking.com", "iat": 1000, "exp": 1060})
        self.key.public_key().verify(decode(signature), f"{header}.{body}".encode(), padding.PKCS1v15(), hashes.SHA256())

    def test_native_minor_units_preserve_sign_and_int64_boundaries(self):
        self.assertEqual(check.signed_minor("-1.25"), -125)
        self.assertEqual(check.signed_minor("0.000"), 0)
        self.assertEqual(check.signed_minor("652.3700"), 65_237)
        self.assertEqual(check.signed_minor("92233720368547758.07"), (1 << 63) - 1)
        self.assertEqual(check.signed_minor("-92233720368547758.08"), -(1 << 63))
        self.assertIsNone(check.signed_minor("0.001"))
        self.assertIsNone(check.signed_minor("-92233720368547758.09"))
        self.assertIsNone(check.signed_minor(1.25))

    def test_private_key_requires_owner_only_permissions(self):
        with tempfile.TemporaryDirectory() as temp:
            key_path = Path(temp) / f"{APP_ID}.pem"
            key_path.write_bytes(self.key.private_bytes(serialization.Encoding.PEM,
                                                        serialization.PrivateFormat.PKCS8,
                                                        serialization.NoEncryption()))
            key_path.chmod(0o644)
            with self.assertRaisesRegex(check.ProbeError, "private_key_permissions"):
                check.load_key(key_path)
            key_path.chmod(0o600)
            self.assertEqual(check.load_key(key_path).key_size, 2048)
            alias = Path(temp) / "alias.pem"
            alias.symlink_to(key_path)
            with self.assertRaisesRegex(check.ProbeError, "private_key_unreadable"):
                check.load_key(alias)

    def test_redirect_and_raw_provider_error_are_not_forwarded(self):
        client = check.EnableBanking(APP_ID, self.key)
        self.assertIsNone(check.NoRedirect().redirect_request(None, None, 302, "", {}, "https://example.invalid/"))
        error = HTTPError("https://api.enablebanking.com/application", 403, "sensitive diagnostic", {}, None)
        with patch.object(client.opener, "open", side_effect=error):
            with self.assertRaisesRegex(check.ProbeError, "^provider_http_403$"):
                client.request("GET", "/application")

    def test_incomplete_body_and_nonfinal_delete_cannot_acknowledge_cleanup(self):
        client = check.EnableBanking(APP_ID, self.key)
        response = MagicMock()
        response.__enter__.return_value = response
        response.status = 200
        response.read.side_effect = IncompleteRead(b"sensitive partial response")
        path = f"/sessions/{SESSION_ID}"
        with patch.object(client.opener, "open", return_value=response):
            with self.assertRaisesRegex(check.ProbeError, "^provider_unavailable$"):
                client.request("POST", "/sessions")
            self.assertFalse(check.close_session(client, path))
            response.status = 202
            response.read.side_effect = None
            response.read.return_value = b"{}"
            self.assertFalse(check.close_session(client, path))


if __name__ == "__main__":
    unittest.main()
