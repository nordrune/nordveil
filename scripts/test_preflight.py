# SPDX-License-Identifier: AGPL-3.0-only
import hashlib
import unittest
from pathlib import Path

import preflight

HEADER = f"// {preflight.SPDX}\n"
VIEW = "Packages/GlassShell/Sources/GlassShell/View.swift"


class SwiftRules(unittest.TestCase):
    def test_flags_custom_crypto(self):
        for code in ("import CryptoKit", "let d = SHA256.hash(data: x)", "SecKeyCreateSignature()"):
            with self.subTest(code):
                self.assertTrue(preflight.check_swift("CoreBridge/A.swift", HEADER + code))

    def test_ignores_crypto_words_in_comments(self):
        self.assertEqual(preflight.check_swift("A.swift", HEADER + "// SHA256 of the file"), [])

    def test_only_the_live_adapter_calls_the_core(self):
        code = HEADER + "chat_send_cmd_retry(a, b, 0)"
        self.assertTrue(preflight.check_swift(VIEW, code))
        self.assertEqual(preflight.check_swift(preflight.LIVE_ADAPTER, code), [])

    def test_flags_raw_layout_values(self):
        for code in (
            ".padding(12)",
            ".padding(.vertical, 8)",
            ".rect(cornerRadius: 16)",
            "VStack(alignment: .leading, spacing: 4)",
            "UIScreen.main.bounds",
            ".glassEffect(.regular)",
        ):
            with self.subTest(code):
                self.assertTrue(preflight.check_swift(VIEW, HEADER + code))
        self.assertEqual(preflight.check_swift(VIEW, HEADER + ".padding(.top, Space.md)"), [])

    def test_requires_license_header(self):
        self.assertTrue(preflight.check_swift("A.swift", "let a = 1"))


class RepoRules(unittest.TestCase):
    def test_placeholder_warns_until_release(self):
        config = {
            "APP_DISPLAY_NAME": "Glass Placeholder",
            "PRODUCT_BUNDLE_IDENTIFIER": "com.example.placeholder",
        }
        self.assertEqual([len(x) for x in preflight.check_identity(config, False)], [0, 1])
        self.assertEqual([len(x) for x in preflight.check_identity(config, True)], [1, 0])

    def test_display_name_never_uses_the_mark(self):
        config = {"APP_DISPLAY_NAME": "SimpleX Glass", "PRODUCT_BUNDLE_IDENTIFIER": "a.b"}
        self.assertTrue(preflight.check_identity(config, False)[0])

    def test_pin_rejects_beta_short_sha_and_changed_license(self):
        good = {
            "tag": "v7.1.10",
            "commit": "a" * 40,
            "sha256": {"LICENSE": hashlib.sha256(b"x").hexdigest()},
        }
        self.assertEqual(preflight.check_pin(good, b"x"), [])
        self.assertTrue(preflight.check_pin(good | {"tag": "v7.2.0-beta.0"}, b"x"))
        self.assertTrue(preflight.check_pin(good | {"commit": "abc"}, b"x"))
        self.assertTrue(preflight.check_pin(good, b"y"))

    def test_project_flags_missing_paths_and_inline_identity(self):
        spec = {
            "packages": {"A": {"path": "missing"}},
            "targets": {"App": {"settings": {"base": {"DEVELOPMENT_TEAM": "X"}}}},
        }
        self.assertGreaterEqual(len(preflight.check_project(spec, Path("/nonexistent"))), 3)

    def test_project_needs_the_app_group_in_both_places(self):
        group = preflight.APP_GROUP
        target = {
            "info": {"properties": {"AppGroupIdentifier": group}},
            "entitlements": {
                "properties": {"com.apple.security.application-groups": [group]}
            },
        }

        def group_problems(app):
            spec = {"targets": {"App": app}}
            problems = preflight.check_project(spec, Path("/"))
            return [p for p in problems if "AppGroup" in p or "App Group" in p]

        self.assertEqual(group_problems(target), [])
        self.assertEqual(len(group_problems(target | {"entitlements": {}})), 1)
        self.assertEqual(len(group_problems(target | {"info": {}})), 1)


if __name__ == "__main__":
    unittest.main()
