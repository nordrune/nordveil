# SPDX-License-Identifier: AGPL-3.0-only
import contextlib
import hashlib
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import preflight

HEADER = f"// {preflight.SPDX}\n"
VIEW = "Packages/GlassShell/Sources/GlassShell/View.swift"


@contextlib.contextmanager
def only_yaml_parser(name):
    """Hides PyYAML, and every YAML command but `name`."""
    which = shutil.which
    hidden = {"yq", "ruby"} - {name}
    with (
        mock.patch.dict(sys.modules, {"yaml": None}),
        mock.patch("preflight.shutil.which", lambda tool: None if tool in hidden else which(tool)),
    ):
        yield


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

    def test_updater_is_compiled_out_of_public_builds(self):
        code = 'let link = "itms-services://?action=download-manifest"\n'
        self.assertTrue(preflight.check_swift("A.swift", HEADER + code))
        self.assertTrue(
            preflight.check_swift("A.swift", HEADER + f"#if PERSONAL_OTA\n#endif\n{code}")
        )
        spoof = HEADER + f"#if PERSONAL_OTA\n#endif\n{code}#if DEBUG\n#endif\n"
        self.assertTrue(
            preflight.check_swift("A.swift", spoof),
            "a closing #endif must not satisfy the outer PERSONAL_OTA guard",
        )
        self.assertEqual(
            preflight.check_swift("A.swift", HEADER + f"#if PERSONAL_OTA\n{code}#endif\n"), []
        )
        nested = HEADER + f"#if PERSONAL_OTA\n#if DEBUG\n#endif\n{code}#endif\n"
        self.assertEqual(preflight.check_swift("A.swift", nested), [])

    def test_updater_guard_allows_other_branches_only_when_nested(self):
        code = 'let link = "itms-services://?action=download-manifest"\n'
        for branch in ("#else", "#elseif DEBUG", "#elseif(DEBUG)"):
            with self.subTest(branch):
                outer = HEADER + f"#if PERSONAL_OTA\n{branch}\n{code}#endif\n"
                self.assertTrue(preflight.check_swift("A.swift", outer))
                for start in ("#if DEBUG", "#if(DEBUG)"):
                    inner = f"{start}\n{branch}\n{code}#endif\n"
                    nested = HEADER + f"#if PERSONAL_OTA\n{inner}#endif\n"
                    self.assertEqual(preflight.check_swift("A.swift", nested), [])
                    after = HEADER + f"#if PERSONAL_OTA\n{inner}{branch}\n{code}#endif\n"
                    self.assertTrue(preflight.check_swift("A.swift", after))

    def test_real_personal_update_passes_the_guard(self):
        path = Path(__file__).resolve().parent.parent / "Sources/App/PersonalUpdate.swift"
        self.assertEqual(preflight.check_swift("Sources/App/PersonalUpdate.swift", path.read_text()), [])

    def test_testflight_guard_finds_the_updater_in_a_binary(self):
        root = Path(__file__).resolve().parent.parent
        source = (root / "Sources/App/PersonalUpdate.swift").read_text()
        guard = 'source "$1"; require_no_personal_updater "$2"'

        def passes(binary: Path) -> bool:
            command = ["bash", "-c", guard, "bash", str(root / "scripts/mac-common.sh"), str(binary)]
            return subprocess.run(command, capture_output=True).returncode == 0

        with tempfile.TemporaryDirectory() as folder:
            binary = Path(folder) / "App"
            self.assertFalse(passes(binary), "an unreadable binary must not pass")
            binary.write_bytes(b"\xcf\xfa\xed\xfe\0\xff\0Nordveil\0")
            self.assertTrue(passes(binary))
            for marker in ("PersonalUpdate", "personalUpdateDismissed", "itms-services"):
                with self.subTest(marker):
                    self.assertIn(marker, source, "a renamed marker blinds the guard")
                    binary.write_bytes(b"\xcf\xfa\xed\xfe\0\xff\0" + marker.encode() + b"\0\xfe")
                    self.assertFalse(passes(binary))

    def test_requires_license_header(self):
        self.assertTrue(preflight.check_swift("A.swift", "let a = 1"))


class SleepRules(unittest.TestCase):
    TEST = "Packages/GlassShell/Tests/GlassCoreTests/A.swift"

    def test_a_blind_sleep_needs_a_reason(self):
        for path, mark, call in (
            (self.TEST, "//", "try? await Task.sleep(for: .milliseconds(1))"),
            (self.TEST, "//", "try await Task<Never, Never>.sleep(nanoseconds: 1)"),
            (self.TEST, "//", "try await ContinuousClock().sleep(for: .seconds(1))"),
            (self.TEST, "//", "Thread.sleep(forTimeInterval: 1)"),
            (self.TEST, "//", "for _ in 0..<5 { usleep(1000) }"),
            ("scripts/a.py", "#", "time.sleep(1)"),
            ("scripts/a.py", "#", "sleep(1)"),
            ("scripts/a.sh", "#", "sleep 4"),
            ("scripts/a.sh", "#", 'until ready; do sleep "$delay"; done'),
            ("scripts/a.sh", "#", "time.sleep(1)"),
            ("Makefile", "#", "\t@sleep 2"),
        ):
            with self.subTest(call, path=path):
                for blind in (
                    call,
                    f"{call}  {mark} sleep-ok:",
                    f"{mark} sleep-ok: another line\n\n{call}",
                ):
                    problems = preflight.check_sleeps(path, blind)
                    self.assertEqual(len(problems), 1)
                    line = blind.count("\n") + 1
                    self.assertTrue(problems[0].startswith(f"{path}:{line}: blind sleep"))
                for excused in (
                    f"{call}  {mark} sleep-ok: bounded poll",
                    f"{mark} sleep-ok: bounded poll\n{mark} with a limit\n{call}",
                ):
                    self.assertEqual(preflight.check_sleeps(path, excused), [])

    def test_ignores_what_does_not_wait(self):
        for path, code in (
            (self.TEST, "func sleep(_ seconds: Double) async {}"),
            (self.TEST, "await alarm.sleep(1)"),
            (self.TEST, "/* Task.sleep(a)\n */ // Task.sleep(a)"),
            (self.TEST, 'let a = "Task.sleep(a)"'),
            (VIEW, "try await Task.sleep(for: .seconds(1))"),
            ("scripts/a.py", "a = 'time.sleep(1)'  # time.sleep(1)"),
            ("scripts/a.sh", "echo 'sleep 4'  # sleep 4"),
            ("README.md", "sleep 4"),
        ):
            with self.subTest(code, path=path):
                self.assertEqual(preflight.check_sleeps(path, code), [])

    def test_the_repo_scan_reaches_tests_and_scripts(self):
        root = Path(__file__).resolve().parent.parent
        check = preflight.check_sleeps
        with mock.patch(
            "preflight.check_sleeps", lambda path, text: check(path, text.replace("sleep-ok", ""))
        ):
            problems = "\n".join(preflight.run(root)[0])
        self.assertIn("scripts/mac-device.sh:", problems)
        self.assertIn("Tests/GlassCoreTests/FakeBackend.swift:", problems)


class RepoRules(unittest.TestCase):
    def test_placeholder_warns_until_release(self):
        config = preflight.DERIVED_IDENTITY | {
            "APP_DISPLAY_NAME": "Glass Placeholder",
            "APP_BUNDLE_IDENTIFIER": "com.example.simplexglass",
        }
        self.assertEqual([len(x) for x in preflight.check_identity(config, False)], [0, 1])
        self.assertEqual([len(x) for x in preflight.check_identity(config, True)], [1, 0])

    def test_updater_settings_stay_local(self):
        config = preflight.DERIVED_IDENTITY | {
            "APP_DISPLAY_NAME": "A",
            "APP_BUNDLE_IDENTIFIER": "org.a",
        }
        empty = dict.fromkeys(preflight.UPDATER_SETTINGS, "")
        self.assertEqual(preflight.check_identity(config | empty, True), ([], []))
        for setting in preflight.UPDATER_SETTINGS:
            with self.subTest(setting):
                self.assertTrue(preflight.check_identity(config | {setting: "x"}, True)[0])

    def test_app_group_never_follows_the_bundle_id_of_a_target(self):
        config = preflight.DERIVED_IDENTITY | {
            "APP_DISPLAY_NAME": "A",
            "APP_BUNDLE_IDENTIFIER": "org.a",
        }
        self.assertEqual(preflight.check_identity(config, True), ([], []))
        changed = config | {"APP_GROUP_IDENTIFIER": "group.$(PRODUCT_BUNDLE_IDENTIFIER)"}
        self.assertEqual(len(preflight.check_identity(changed, True)[0]), 1)

    def test_rejects_private_addresses(self):
        for octets in ((10, 0, 0, 1), (172, 16, 0, 1), (172, 31, 9, 9), (192, 168, 1, 20)):
            address = ".".join(map(str, octets))
            for text in (address, f"user@{address}:22", f"Use {address}."):
                with self.subTest(text):
                    self.assertTrue(preflight.check_public("Makefile", text))
        for text in (
            "https://ota.example.com",
            "v7.1.10",
            "v10.1.2.3",
            "10.1.2",
            "10.1.2.3.4",
            "110.101.2.3",
            "172.32.0.1",
            "192.0.2.1",
        ):
            with self.subTest(text):
                self.assertEqual(preflight.check_public("Makefile", text), [])

    def test_local_deny_list_is_optional_and_takes_regexes_or_substrings(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.assertEqual(preflight.load_deny_list(root), [])
            path = root / preflight.DENY_FILE
            path.parent.mkdir()
            path.write_text("# synthetic\n\nhost-\\d+\\.example\\.org\nid_example_key\nodd[name\n")
            deny = preflight.load_deny_list(root)
        self.assertEqual(len(deny), 3)
        for text in ("https://HOST-7.example.org", "~/.ssh/id_example_key", "an odd[name here"):
            with self.subTest(text):
                self.assertTrue(preflight.check_public("Makefile", text, deny))
                self.assertEqual(preflight.check_public("Makefile", text), [])
        self.assertEqual(preflight.check_public("Makefile", "# synthetic", deny), [])

    def test_rejects_large_embedded_images(self):
        limit = preflight.MAX_EMBEDDED_IMAGE
        for start in ("data:image/jpg;base64,", "/9j/", "iVBORw0KGgo"):
            with self.subTest(start):
                self.assertTrue(preflight.check_public("a.jsonl", start + "A" * (limit + 1)))
        self.assertEqual(preflight.check_public("a.jsonl", "data:image/jpg;base64,/9j/2Q=="), [])
        self.assertEqual(preflight.check_public("a.jsonl", "A" * (limit + 1)), [])

    def test_ignored_files_are_not_checked(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(["git", "init", "-q", directory], check=True)
            (root / ".gitignore").write_text("Local.ota.sh\n")
            (root / "Local.ota.sh").write_text("")
            (root / "new.sh").write_text("")
            names = [path.name for path in preflight.repo_files(root)]
            self.assertEqual(names, [".gitignore", "new.sh"])

    def test_lists_files_without_git(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ("a.sh", "build/b.sh", *preflight.LOCAL_FILES):
                (root / name).parent.mkdir(exist_ok=True)
                (root / name).write_text("")
            missing = mock.patch("preflight.shutil.which", return_value=None)
            vanished = mock.patch("preflight.subprocess.run", side_effect=FileNotFoundError)
            for case in (missing, vanished):
                with case:
                    self.assertEqual(preflight.repo_files(root), [root / "a.sh"])

    def test_missing_yaml_parsers_fail_instead_of_skipping_the_project_rules(self):
        with only_yaml_parser(None):
            problems, warnings = preflight.run(preflight.ROOT)
        self.assertEqual(len([p for p in problems if p.startswith("project.yml: not parsed")]), 1)
        self.assertEqual([w for w in warnings if "project.yml" in w], [])

    def test_every_installed_yaml_command_reads_and_rejects_alike(self):
        installed = [name for name in ("yq", "ruby") if shutil.which(name)]
        if not installed:
            self.skipTest("neither yq nor ruby is installed")
        with tempfile.TemporaryDirectory() as directory:
            good, bad = Path(directory, "good.yml"), Path(directory, "bad.yml")
            good.write_text('a: ["é", 1]\nb: {c: true}\n', encoding="utf-8")
            bad.write_text("a: [b\n")
            for name in installed:
                with self.subTest(name), only_yaml_parser(name):
                    self.assertEqual(preflight.load_yaml(good), {"a": ["é", 1], "b": {"c": True}})
                    with self.assertRaises(ValueError):
                        preflight.load_yaml(bad)

    def test_display_name_never_uses_the_mark(self):
        config = preflight.DERIVED_IDENTITY | {
            "APP_DISPLAY_NAME": "SimpleX Glass",
            "APP_BUNDLE_IDENTIFIER": "a.b",
        }
        self.assertEqual(len(preflight.check_identity(config, False)[0]), 1)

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

    def test_webrtc_is_the_only_remote_package_and_follows_the_pin(self):
        pinned = {"repo": "https://example.org/w.git", "revision": "a" * 40}
        good = {"url": pinned["repo"], "revision": pinned["revision"]}
        self.assertEqual(preflight.check_remote_package("WebRTC", good, pinned), [])
        for bad in (
            good | {"url": "https://example.org/other.git"},
            good | {"revision": "b" * 40},
            {"url": pinned["repo"], "branch": "main"},
            good | {"branch": "main"},
        ):
            with self.subTest(bad):
                self.assertEqual(len(preflight.check_remote_package("WebRTC", bad, pinned)), 1)

    def test_voip_needs_pushkit(self):
        self.assertEqual(preflight.check_background_modes({"UIBackgroundModes": ["audio"]}), [])
        self.assertTrue(preflight.check_background_modes({"UIBackgroundModes": ["voip"]}))

    def test_url_schemes_never_use_the_mark(self):
        def problems(scheme):
            return preflight.check_url_schemes(
                {"CFBundleURLTypes": [{"CFBundleURLSchemes": [scheme]}]}
            )

        self.assertEqual(preflight.check_url_schemes({}), [])
        self.assertEqual(problems("nordveil"), [])
        self.assertEqual(len(problems("SimpleX-share")), 1)

    def test_extension_never_gets_the_core(self):
        good = {
            "sources": [{"path": "Sources/Share"}],
            "dependencies": [{"package": "GlassShell", "product": "GlassCore"}],
            "settings": {"base": {"APPLICATION_EXTENSION_API_ONLY": True}},
            "info": {
                "properties": {
                    "CFBundleShortVersionString": "$(MARKETING_VERSION)",
                    "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                }
            },
        }
        self.assertEqual(preflight.check_extension("S", good), [])
        for bad in (
            {"dependencies": [{"package": "CoreBridge"}]},
            {"dependencies": [{"package": "GlassShell"}]},
            {"dependencies": [{"framework": "Vendor/UpstreamCore.xcframework"}]},
            {"sources": [{"path": "CoreBridge/Live"}]},
            {"settings": {}},
        ):
            with self.subTest(bad):
                self.assertEqual(len(preflight.check_extension("S", good | bad)), 1)
        self.assertEqual(len(preflight.check_extension("S", good | {"info": {}})), 2)

    def test_call_frameworks_stay_in_the_app(self):
        for framework in ("WebRTC", "CallKit"):
            code = HEADER + f"@preconcurrency import {framework}\n"
            with self.subTest(framework):
                self.assertTrue(preflight.check_swift(VIEW, code))
                self.assertEqual(preflight.check_swift("Sources/App/Calls/A.swift", code), [])

    def test_updater_keys_stay_in_the_overlay(self):
        self.assertEqual(preflight.check_updater_keys("path: project.ota.yml"), [])
        for key in preflight.UPDATER_KEYS:
            with self.subTest(key):
                self.assertEqual(len(preflight.check_updater_keys(f'{key}: "$({key})"')), 1)

    def test_overlays_only_extend_known_targets(self):
        spec = {"targets": {"App": {}}}
        for path in preflight.OVERLAYS:
            with self.subTest(path):
                self.assertEqual(preflight.check_overlay(path, {"targets": {"App": {}}}, spec), [])
                problems = preflight.check_overlay(path, {"targets": {"Old": {}}}, spec)
                self.assertEqual(problems, [f"{path}: unknown targets ['Old']"])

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


class HoldRules(unittest.TestCase):
    PIN = {"tag": "v7.1.10", "commit": "a" * 40, "core_version": "7.1.7.0"}

    def problems(self, **changes):
        hold = {"id": "a", "where": "b", "reason": "c", "review_after": "2027-03-01"} | changes
        return preflight.check_holds({"workarounds": [hold]}, self.PIN)

    def test_moving_the_pin_forces_another_look(self):
        self.assertEqual(self.problems(), [])
        self.assertEqual(self.problems(upstream=self.PIN), [])
        self.assertEqual(len(self.problems(upstream=self.PIN | {"tag": "v7.1.9"})), 1)
        self.assertEqual(len(self.problems(upstream={})), 3)

    def test_rejects_other_shapes(self):
        self.assertEqual(len(self.problems(reason=" ")), 1)
        self.assertEqual(len(self.problems(id="")), 1)
        for holds in ([], {}, {"workarounds": {}}):
            with self.subTest(holds):
                self.assertEqual(len(preflight.check_holds(holds, self.PIN)), 1)


class ParityRules(unittest.TestCase):
    TAG = "v7.1.10"

    def feature(self, **changes):
        return {"id": "a", "area": "calls", "title": "A", "status": "done"} | changes

    def problems(self, *features, tag=TAG):
        return preflight.check_parity({"tag": tag, "features": list(features)}, self.TAG)

    def test_accepts_every_status(self):
        features = (
            self.feature(),
            self.feature(id="b", status="todo", note="later"),
            self.feature(id="c", status="omitted", reason="needs a server"),
        )
        self.assertEqual(self.problems(*features), [])

    def test_moving_the_pin_forces_a_review(self):
        problems = self.problems(self.feature(), tag="v7.1.9")
        self.assertEqual(len(problems), 1)
        self.assertIn("UPSTREAM.json", problems[0])
        self.assertTrue(preflight.check_parity({"features": [self.feature()]}, None))

    def test_rejects_bad_fields(self):
        for changes, expected in (
            ({"status": "planned"}, "unknown status"),
            ({"status": None}, "unknown status"),
            ({"status": ["done"]}, "unknown status"),
            ({"status": "omitted"}, "without a reason"),
            ({"status": "omitted", "reason": " "}, "without a reason"),
            ({"status": "omitted", "note": "x"}, "without a reason"),
            ({"title": ""}, "needs a title"),
            ({"area": " "}, "needs an area"),
            ({"id": ""}, "needs an id"),
            ({"id": ["a"]}, "needs an id"),
        ):
            with self.subTest(changes):
                problems = self.problems(self.feature(**changes))
                self.assertEqual(len(problems), 1)
                self.assertIn(expected, problems[0])

    def test_rejects_duplicate_ids(self):
        problems = self.problems(self.feature(), self.feature(title="B"))
        self.assertEqual(problems, ["PARITY.json: duplicate id a"])

    def test_rejects_other_shapes(self):
        for manifest in (
            [],
            {"tag": self.TAG},
            {"tag": self.TAG, "features": []},
            {"tag": self.TAG, "features": {"a": "done"}},
            {"tag": self.TAG, "features": ["a"]},
        ):
            with self.subTest(manifest):
                self.assertEqual(len(preflight.check_parity(manifest, self.TAG)), 1)

    def test_reads_the_file(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            path = root / "PARITY.json"
            self.assertEqual(
                preflight.check_parity_file(root, self.TAG), ["PARITY.json: missing"]
            )
            path.write_text("{")
            self.assertIn("invalid JSON", preflight.check_parity_file(root, self.TAG)[0])
            path.write_text(json.dumps({"tag": self.TAG, "features": [self.feature()]}))
            self.assertEqual(preflight.check_parity_file(root, self.TAG), [])


if __name__ == "__main__":
    unittest.main()
