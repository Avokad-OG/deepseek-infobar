#!/usr/bin/python3
"""Offline tests for deepseek_balance.py; no network or real credentials used."""

from __future__ import annotations

import importlib.util
import os
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True
HELPER = Path(__file__).resolve().parent.parent / "deepseek_balance.py"
spec = importlib.util.spec_from_file_location("deepseek_balance", HELPER)
helper = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(helper)

VALID = {
    "is_available": True,
    "balance_infos": [
        {"currency": "USD", "total_balance": "19.60", "granted_balance": "0.00", "topped_up_balance": "19.60"},
        {"currency": "CNY", "total_balance": "128.50", "granted_balance": "10.00", "topped_up_balance": "118.50"},
    ],
}


class KeyTests(unittest.TestCase):
    def test_normalize_key(self) -> None:
        self.assertEqual(helper.normalize_key("  sk-abc12345\n"), "sk-abc12345")
        for bad in ("", "short", "sk-abc def", "sk-abc\ndef", "<img src=x>", "sk-abc\x00def", "sk-" + "a" * 600):
            self.assertEqual(helper.normalize_key(bad), "", repr(bad))

    def test_save_read_forget_private_file(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            private = Path(directory) / "omarchy" / "deepseek-api-key"
            with mock.patch.object(helper, "key_file", return_value=private):
                self.assertFalse(helper.save_key("<img src=x>"))
                self.assertFalse(private.exists())
                self.assertTrue(helper.save_key("sk-test-1234567890\n"))
                self.assertTrue(private.is_file())
                self.assertEqual(stat.S_IMODE(private.stat().st_mode), 0o600)
                self.assertEqual(helper.read_saved_key(), "sk-test-1234567890")
                self.assertTrue(helper.forget_key())
                self.assertFalse(private.exists())
                self.assertEqual(helper.read_saved_key(), "")
                self.assertFalse(helper.forget_key())

    def test_saved_key_symlink_is_not_followed_or_overwritten_through(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "elsewhere"
            target.write_text("sk-elsewhere-12345\n")
            private = Path(directory) / "omarchy" / "deepseek-api-key"
            private.parent.mkdir()
            private.symlink_to(target)
            with mock.patch.object(helper, "key_file", return_value=private):
                self.assertEqual(helper.read_saved_key(), "")
                # Saving replaces the symlink itself with a regular private file.
                self.assertTrue(helper.save_key("sk-new-key-123456"))
                self.assertFalse(private.is_symlink())
                self.assertEqual(stat.S_IMODE(private.stat().st_mode), 0o600)
                self.assertEqual(target.read_text(), "sk-elsewhere-12345\n")

    def test_lookup_order_saved_env_and_stored(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            private = Path(directory) / "deepseek-api-key"
            with mock.patch.object(helper, "key_file", return_value=private):
                with mock.patch.object(helper, "read_saved_key", return_value="sk-saved-12345678"):
                    with mock.patch.dict(os.environ, {"DEEPSEEK_API_KEY": "sk-env-12345678"}):
                        self.assertEqual(helper.find_key(True), ("sk-saved-12345678", "saved"))
                        self.assertEqual(helper.find_key(False), ("sk-saved-12345678", "saved"))
                with mock.patch.object(helper, "read_saved_key", return_value=""):
                    with mock.patch.dict(os.environ, {"DEEPSEEK_API_KEY": "sk-env-12345678"}):
                        self.assertEqual(helper.find_key(True), ("sk-env-12345678", "env"))
                        self.assertEqual(helper.find_key(False), ("sk-env-12345678", "env"))
                    with mock.patch.dict(os.environ, {"DEEPSEEK_API_KEY": ""}):
                        with mock.patch.object(helper, "read_json_key", side_effect=["sk-pi-12345678", "", "", "", "", ""]):
                            self.assertEqual(helper.find_key(True), ("sk-pi-12345678", "pi"))
                        self.assertEqual(helper.find_key(False), ("", "none"))


class BalanceValidationTests(unittest.TestCase):
    def test_valid_payload_normalizes_amounts_and_currency(self) -> None:
        payload = {
            "is_available": True,
            "balance_infos": [
                {"currency": "usd", "total_balance": "19.60", "granted_balance": "0.00", "topped_up_balance": "19.60", "ignored": "<b>x</b>"},
                {"currency": "CNY", "total_balance": "128.50", "granted_balance": "10.00", "topped_up_balance": "118.50"},
                {"currency": "USD", "total_balance": "99.00", "granted_balance": "0", "topped_up_balance": "99.00"},
            ],
        }
        result = helper.validate_balance_payload(payload)
        self.assertEqual(result, {
            "available": True,
            "balances": [
                {"currency": "USD", "total": "19.60", "granted": "0.00", "toppedUp": "19.60"},
                {"currency": "CNY", "total": "128.50", "granted": "10.00", "toppedUp": "118.50"},
            ],
        })

    def test_missing_granted_and_topped_up_default_to_zero(self) -> None:
        result = helper.validate_balance_payload({
            "is_available": False,
            "balance_infos": [{"currency": "CNY", "total_balance": "0.00"}],
        })
        self.assertEqual(result["available"], False)
        self.assertEqual(result["balances"], [{"currency": "CNY", "total": "0.00", "granted": "0.00", "toppedUp": "0.00"}])

    def test_markup_and_bad_payloads_are_rejected(self) -> None:
        bad_payloads = [
            None,
            [],
            {},
            {"is_available": "true", "balance_infos": [{"currency": "USD", "total_balance": "1.00"}]},
            {"is_available": True, "balance_infos": []},
            {"is_available": True, "balance_infos": [{"currency": "EUR", "total_balance": "1.00"}]},
            {"is_available": True, "balance_infos": [{"currency": "<img src=x onerror=alert(1)>", "total_balance": "1.00"}]},
            {"is_available": True, "balance_infos": [{"currency": "USD", "total_balance": "<img src=x>"}]},
            {"is_available": True, "balance_infos": [{"currency": "USD", "total_balance": "-1.00"}]},
            {"is_available": True, "balance_infos": [{"currency": "USD", "total_balance": "1e3"}]},
            {"is_available": True, "balance_infos": [{"currency": "USD", "total_balance": "1.234567890"}]},
            {"is_available": True, "balance_infos": [{"currency": "USD", "total_balance": "1000000000001"}]},
            {"is_available": True, "balance_infos": [{"currency": "USD", "total_balance": 1.5}]},
        ]
        for payload in bad_payloads:
            with self.subTest(payload=payload):
                with self.assertRaises(ValueError):
                    helper.validate_balance_payload(payload)

    def test_malformed_entry_is_skipped_when_another_is_good(self) -> None:
        result = helper.validate_balance_payload({
            "is_available": True,
            "balance_infos": [
                {"currency": "USD", "total_balance": "<img src=x>"},
                {"currency": "CNY", "total_balance": "2.50", "granted_balance": "0", "topped_up_balance": "2.50"},
            ],
        })
        self.assertEqual(len(result["balances"]), 1)
        self.assertEqual(result["balances"][0]["currency"], "CNY")


class NetworkErrorTests(unittest.TestCase):
    def test_http_errors_map_to_safe_codes_without_key_text(self) -> None:
        import urllib.error

        for status, code in ((401, "auth"), (403, "auth"), (429, "rate_limit"), (500, "http"), (302, "invalid_response")):
            with self.subTest(status=status):
                error = urllib.error.HTTPError(helper.API_URL, status, "reason", {}, None)
                with mock.patch.object(helper.urllib.request, "build_opener") as build:
                    build.return_value.open.side_effect = error
                    with self.assertRaises(helper.BalanceError) as caught:
                        helper.fetch_balance("sk-secret-should-not-leak")
                    self.assertEqual(caught.exception.code, code)
                    self.assertNotIn("sk-secret", str(caught.exception))

    def test_transport_failure_maps_to_network(self) -> None:
        import urllib.error

        with mock.patch.object(helper.urllib.request, "build_opener") as build:
            build.return_value.open.side_effect = urllib.error.URLError("offline")
            with self.assertRaises(helper.BalanceError) as caught:
                helper.fetch_balance("sk-secret-should-not-leak")
            self.assertEqual(caught.exception.code, "network")


if __name__ == "__main__":
    unittest.main(verbosity=2)
