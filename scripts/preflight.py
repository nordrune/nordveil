#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""Static guard for the fork's hard boundaries. Runs in under a second on Linux and macOS."""

from __future__ import annotations

import ast
import hashlib
import json
import re
import shutil
import subprocess
import sys
from collections.abc import Sequence
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LIVE_ADAPTER = "CoreBridge/Live/UpstreamCoreTransport.swift"
SKIP_DIRS = {".git", ".build", "build", "Vendor", "DerivedData"}
SPDX = "SPDX-License-Identifier: AGPL-3.0-only"

CRYPTO = re.compile(
    r"^\s*(?:@\w+\s+)*import\s+(?:CryptoKit|Crypto|CommonCrypto|CryptoSwift|Sodium|OpenSSL)\b"
    r"|\b(?:CCCrypt|CCHmac|CC_SHA\d+|SecKey[A-Z]\w*|Curve25519|ChaChaPoly|AES\.GCM|HKDF|HMAC"
    r"|SHA(?:256|384|512)|SymmetricKey|EVP_\w+)\b",
    re.M,
)
CORE_FFI = re.compile(r"\bimport\s+CUpstreamCore\b|\bchat_[a-z_]+\s*\(|\bhaskell_init")
# Linux builds and tests the packages, so these stay in the app target.
CALL_FRAMEWORKS = re.compile(r"\bimport\s+(?:WebRTC|CallKit|PushKit)\b")
VIEW_RULES = (
    (
        re.compile(r"\.padding\((?:[^()]*,\s*)?\d|cornerRadius:\s*\d|\bspacing:\s*[1-9]"),
        "use Space or Radius tokens",
    ),
    (
        re.compile(r"\bUIScreen\b|\b(?:horizontal|vertical)SizeClass\b|userInterfaceIdiom"),
        "drive layout from LayoutMetrics",
    ),
    (re.compile(r"\.toolbarBackground\b"), "keep bars clear and use shellSoftTopEdge"),
    (re.compile(r"\.glassEffect\(|\bglassEffect\("), "use shellGlassSurface"),
)
UPDATER = re.compile(r"itms-services|\bOTA_META_URL\b")
UPDATER_KEYS = ("OTA_META_URL", "OTA_COMMIT")
UPDATER_SETTINGS = ("OTA_CONDITIONS", *UPDATER_KEYS)
OVERLAYS = ("project.core.yml", "project.ota.yml")
CORE_SOURCE_SUFFIXES = {".hs", ".cabal", ".patch", ".diff", ".a", ".xcframework"}
APP_GROUP = "$(APP_GROUP_IDENTIFIER)"
PARITY_STATUSES = {"done", "omitted", "todo"}
BUNDLE_ID = "$(APP_BUNDLE_IDENTIFIER)"
# The App Group holds the database, and the extension has to reach the same one.
DERIVED_IDENTITY = {
    "PRODUCT_BUNDLE_IDENTIFIER": BUNDLE_ID,
    "APP_GROUP_IDENTIFIER": f"group.{BUNDLE_ID}",
}
EXTENSION_PRODUCTS = {("GlassShell", "GlassCore")}
PLACEHOLDERS = ("com.example.simplexglass", "Glass Placeholder")

OCTET = r"\.\d{1,3}"
PRIVATE_IP = re.compile(
    rf"(?<![\dv.])(?:10{OCTET}|192\.168|172\.(?:1[6-9]|2\d|3[01])){OCTET}{OCTET}(?!\.?\d)"
)
# Gitignored. One regex or substring per line for names that must never be committed.
DENY_FILE = "Config/Local.preflight-deny.txt"
LOCAL_FILES = {"Config/Local.xcconfig", "Config/Local.ota.sh", DENY_FILE}
MAX_EMBEDDED_IMAGE = 4096
EMBEDDED_IMAGE = re.compile(
    r"(?:data:image/[\w.+-]+;base64,|/9j/|iVBORw0KGgo|R0lGOD|UklGR)"
    rf"[A-Za-z0-9+/=\\]{{{MAX_EMBEDDED_IMAGE},}}"
)

SLEEP_OK = re.compile(r"(?://|#)\s*sleep-ok:\s*\S")
SWIFT_SLEEP = re.compile(
    r"\b(?:Task(?:\s*<[^>\n]*>)?|Thread|(?:Continuous|Suspending)Clock\s*\(\s*\))\s*\.\s*sleep\s*\("
    r"|(?<![.\w])(?<!func )(?:u|nano)?sleep\s*\("
)
SWIFT_TEXT_OR_COMMENT = re.compile(
    r'""".*?"""|"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*.*?\*/', re.S
)
# Shell scripts here also run Python from a heredoc.
SHELL_SLEEP = re.compile(r"(?<![\w./'\"$-])sleep[ \t]+[\d.\"$]|\btime\.sleep\s*\(")
SHELL_COMMENT = re.compile(r"(?:^|(?<=\s))#[^\n]*", re.M)

# Works on the Ruby 2.6 that macOS ships and on Ruby 3.
RUBY_YAML_TO_JSON = (
    "begin; puts JSON.generate(YAML.safe_load(File.read(ARGV[0])));"
    " rescue Psych::Exception => e; abort e.message; end"
)


def strip_comments(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"(?<!:)//[^\n]*", "", text)


def _only_personal_ota(code: str) -> bool:
    """True when one outer `#if PERSONAL_OTA` ... `#endif`, with no other branch, holds it all."""
    lines = [line.strip() for line in code.splitlines()]
    while lines and not lines[0]:
        lines.pop(0)
    while lines and not lines[-1]:
        lines.pop()
    if not lines or lines[0] != "#if PERSONAL_OTA":
        return False
    depth = 0
    for index, line in enumerate(lines):
        if re.match(r"#if(?:\s|\()", line):
            depth += 1
        elif line.startswith("#else") and depth == 1:
            return False
        elif line == "#endif":
            depth -= 1
            if depth == 0 and index != len(lines) - 1:
                return False
    return depth == 0


def check_swift(path: str, text: str) -> list[str]:
    problems = []
    if SPDX not in text:
        problems.append(f"{path}: missing '{SPDX}'")
    code = strip_comments(text)
    if match := CRYPTO.search(code):
        problems.append(f"{path}: custom crypto is banned: {match.group(0).strip()}")
    if UPDATER.search(code) and not _only_personal_ota(code):
        problems.append(f"{path}: the personal updater belongs in a file inside #if PERSONAL_OTA")
    if path != LIVE_ADAPTER and CORE_FFI.search(code):
        problems.append(f"{path}: only {LIVE_ADAPTER} may call the core")
    if not path.startswith("Sources/App/") and (match := CALL_FRAMEWORKS.search(code)):
        problems.append(f"{path}: {match.group(0)}: calls reach the packages through CallPorts")
    if "/GlassShell/Sources/GlassShell/" in f"/{path}" or path.startswith("Sources/"):
        for rule, fix in VIEW_RULES:
            if path.endswith("/Glass.swift") and "shellGlassSurface" in fix:
                continue
            if match := rule.search(code):
                problems.append(f"{path}: {match.group(0).strip()}: {fix}")
    return problems


def sleep_lines(path: str, text: str) -> set[int]:
    """Lines that wait for time to pass, in tests and scripts."""
    name = Path(path)
    if name.suffix == ".py":
        return {
            node.lineno
            for node in ast.walk(ast.parse(text))
            if isinstance(node, ast.Call)
            and "sleep" in (getattr(node.func, "attr", None), getattr(node.func, "id", None))
        }
    if name.suffix == ".swift" and "Tests" in name.parts:
        code = SWIFT_TEXT_OR_COMMENT.sub(lambda match: "\n" * match.group().count("\n"), text)
        rule = SWIFT_SLEEP
    elif name.suffix == ".sh" or name.name == "Makefile":
        code, rule = SHELL_COMMENT.sub("", text), SHELL_SLEEP
    else:
        return set()
    return {code.count("\n", 0, match.start()) + 1 for match in rule.finditer(code)}


def check_sleeps(path: str, text: str) -> list[str]:
    """A wait needs `sleep-ok: <reason>` on its line or in the comment right above."""
    if "sleep" not in text:
        return []
    lines = text.split("\n")

    def is_excused(line: int) -> bool:
        if SLEEP_OK.search(lines[line - 1]):
            return True
        above = line - 2
        while above >= 0 and lines[above].lstrip().startswith(("//", "#")):
            if SLEEP_OK.search(lines[above]):
                return True
            above -= 1
        return False

    return [
        f"{path}:{line}: blind sleep: wait for a signal, or say why not with 'sleep-ok: <reason>'"
        for line in sorted(sleep_lines(path, text))
        if not is_excused(line)
    ]


def load_deny_list(root: Path) -> list[re.Pattern[str]]:
    path = root / DENY_FILE
    if not path.is_file():
        return []
    patterns = []
    for line in map(str.strip, path.read_text().splitlines()):
        if not line or line.startswith("#"):
            continue
        try:
            patterns.append(re.compile(line, re.I))
        except re.error:
            patterns.append(re.compile(re.escape(line), re.I))
    return patterns


def check_public(path: str, text: str, deny: Sequence[re.Pattern[str]] = ()) -> list[str]:
    problems = []
    for pattern in (PRIVATE_IP, *deny):
        if match := pattern.search(text):
            problems.append(f"{path}: private infrastructure: {match.group(0)}")
    if EMBEDDED_IMAGE.search(text):
        problems.append(f"{path}: embedded image over 4 KiB, use an empty placeholder")
    return problems


def parse_xcconfig(text: str) -> dict[str, str]:
    pairs = re.findall(r"^\s*(\w+)\s*=[ \t]*(.*?)[ \t]*$", strip_comments(text), re.M)
    return dict(pairs)


def check_identity(config: dict[str, str], release: bool) -> tuple[list[str], list[str]]:
    problems, warnings = [], []
    name = config.get("APP_DISPLAY_NAME", "")
    bundle = config.get("APP_BUNDLE_IDENTIFIER", "")
    if not name or not bundle:
        problems.append("Config/Base.xcconfig: APP_DISPLAY_NAME and bundle ID are required")
    for setting, value in DERIVED_IDENTITY.items():
        if config.get(setting) != value:
            problems.append(f"Config/Base.xcconfig: {setting} must be {value}")
    if "simplex" in name.lower():
        problems.append("Config/Base.xcconfig: APP_DISPLAY_NAME must not use the SimpleX mark")
    for setting in UPDATER_SETTINGS:
        if config.get(setting):
            problems.append(f"Config/Base.xcconfig: {setting} belongs in Config/Local.xcconfig")
    if "simplex" in bundle.lower() or bundle in PLACEHOLDERS or name in PLACEHOLDERS:
        sink = problems if release else warnings
        sink.append("Config/Base.xcconfig: rename the placeholder app name and bundle ID")
    return problems, warnings


def check_pin(pin: dict, license_bytes: bytes) -> list[str]:
    problems = []
    if not re.fullmatch(r"[0-9a-f]{40}", pin.get("commit", "")):
        problems.append("UPSTREAM.json: commit must be a full SHA")
    if not re.fullmatch(r"v\d+\.\d+\.\d+", pin.get("tag", "")):
        problems.append("UPSTREAM.json: tag must be a stable release")
    if hashlib.sha256(license_bytes).hexdigest() != pin.get("sha256", {}).get("LICENSE"):
        problems.append("LICENSE: differs from upstream's license at the pin")
    return problems


def _is_text(value: object) -> bool:
    return isinstance(value, str) and bool(value.strip())


def check_parity(manifest: object, tag: object) -> list[str]:
    if not isinstance(manifest, dict):
        return ["PARITY.json: must be an object"]
    problems = []
    if not _is_text(tag) or manifest.get("tag") != tag:
        problems.append(
            f"PARITY.json: tag {manifest.get('tag')} is not {tag} from UPSTREAM.json, "
            "review every feature against the new pin"
        )
    features = manifest.get("features")
    if not isinstance(features, list) or not features:
        return [*problems, "PARITY.json: features must be a non-empty list"]
    seen = set()
    for index, feature in enumerate(features):
        if not isinstance(feature, dict):
            problems.append(f"PARITY.json: feature {index} must be an object")
            continue
        name = feature.get("id")
        if not _is_text(name):
            problems.append(f"PARITY.json: feature {index} needs an id")
            name = f"feature {index}"
        elif name in seen:
            problems.append(f"PARITY.json: duplicate id {name}")
        else:
            seen.add(name)
        for key, need in (("title", "a title"), ("area", "an area")):
            if not _is_text(feature.get(key)):
                problems.append(f"PARITY.json: {name} needs {need}")
        status = feature.get("status")
        if not _is_text(status) or status not in PARITY_STATUSES:
            problems.append(f"PARITY.json: {name} has unknown status {status!r}")
        if status == "omitted" and not _is_text(feature.get("reason")):
            problems.append(f"PARITY.json: {name} is omitted without a reason")
    return problems


def check_parity_file(root: Path, tag: object) -> list[str]:
    try:
        manifest = json.loads((root / "PARITY.json").read_text(encoding="utf-8"))
    except FileNotFoundError:
        return ["PARITY.json: missing"]
    except ValueError as error:
        return [f"PARITY.json: invalid JSON: {error}"]
    return check_parity(manifest, tag)


def check_holds(holds: object, pin: dict) -> list[str]:
    """A hold on something upstream was read at one release, so it is read again when that moves."""
    if not isinstance(holds, dict) or not isinstance(holds.get("workarounds"), list):
        return [".upgrade-holds.json: needs a list of workarounds"]
    problems = []
    for hold in holds["workarounds"]:
        name = hold.get("id") if isinstance(hold, dict) else None
        if not _is_text(name):
            problems.append(".upgrade-holds.json: a workaround needs an id")
            continue
        problems += [
            f".upgrade-holds.json: {name} needs {key}"
            for key in ("where", "reason", "review_after")
            if not _is_text(hold.get(key))
        ]
        upstream = hold.get("upstream")
        if upstream is None:
            continue
        for key in ("tag", "commit", "core_version"):
            if not isinstance(upstream, dict) or upstream.get(key) != pin.get(key):
                problems.append(
                    f".upgrade-holds.json: {name} was not checked against {key} {pin.get(key)}"
                )
    return problems


def check_holds_file(root: Path, pin: dict) -> list[str]:
    try:
        holds = json.loads((root / ".upgrade-holds.json").read_text(encoding="utf-8"))
    except FileNotFoundError:
        return [".upgrade-holds.json: missing"]
    except ValueError as error:
        return [f".upgrade-holds.json: invalid JSON: {error}"]
    return check_holds(holds, pin)


def load_yaml(path: Path) -> dict | None:
    try:
        import yaml
    except ImportError:
        pass
    else:
        try:
            return yaml.safe_load(path.read_text())
        except yaml.YAMLError as error:
            raise ValueError(str(error)) from error
    if shutil.which("yq"):
        for args in (["yq", "-o=json", ".", str(path)], ["yq", ".", str(path)]):
            result = subprocess.run(args, capture_output=True, text=True)
            if result.returncode == 0:
                try:
                    return json.loads(result.stdout)
                except json.JSONDecodeError:
                    continue
        raise ValueError(result.stderr.strip() or "yq could not read the file")
    if shutil.which("ruby"):
        result = subprocess.run(
            ["ruby", "-EUTF-8", "-ryaml", "-rjson", "-e", RUBY_YAML_TO_JSON, str(path)],
            capture_output=True,
            text=True,
        )
        if result.returncode == 0:
            return json.loads(result.stdout)
        raise ValueError(result.stderr.strip() or "ruby could not read the file")
    return None


def check_remote_package(name: str, package: dict, pinned: dict) -> list[str]:
    """WebRTC is the only one, at the revision that upstream's app uses at the pin."""
    if package.get("url") != pinned.get("repo"):
        return [f"project.yml: package {name} is not the WebRTC build in UPSTREAM.json"]
    if package.get("revision") != pinned.get("revision") or set(package) != {"url", "revision"}:
        return [f"project.yml: package {name} must use the revision in UPSTREAM.json"]
    return []


def check_background_modes(info: dict) -> list[str]:
    if "voip" in info.get("UIBackgroundModes", []):
        return ["project.yml: the voip background mode needs PushKit, and Apple rejects it alone"]
    return []


def check_url_schemes(info: dict) -> list[str]:
    schemes = [
        scheme
        for kind in info.get("CFBundleURLTypes", [])
        for scheme in kind.get("CFBundleURLSchemes", [])
    ]
    return [
        f"project.yml: URL scheme {scheme} uses the SimpleX mark"
        for scheme in schemes
        if "simplex" in scheme.lower()
    ]


def check_extension(name: str, target: dict) -> list[str]:
    """No second core: an extension gets the pure rules of GlassCore and nothing else."""
    problems = []
    for dependency in target.get("dependencies", []):
        if (dependency.get("package"), dependency.get("product")) not in EXTENSION_PRODUCTS:
            problems.append(f"project.yml: extension {name} may only link GlassCore")
    if any(source["path"].startswith("CoreBridge") for source in target.get("sources", [])):
        problems.append(f"project.yml: extension {name} must not run the core")
    # PyYAML reads YES as a boolean, and yq as a text.
    api_only = target.get("settings", {}).get("base", {}).get("APPLICATION_EXTENSION_API_ONLY")
    if api_only not in (True, "YES"):
        problems.append(f"project.yml: extension {name} needs APPLICATION_EXTENSION_API_ONLY")
    info = target.get("info", {}).get("properties", {})
    for key, setting in (
        ("CFBundleShortVersionString", "$(MARKETING_VERSION)"),
        ("CFBundleVersion", "$(CURRENT_PROJECT_VERSION)"),
    ):
        if info.get(key) != setting:
            problems.append(f"project.yml: extension {name} needs {key} {setting}, like the app")
    return problems


def check_project(spec: dict, root: Path) -> list[str]:
    problems = []
    base = spec.get("settings", {}).get("base", {})
    if base.get("SWIFT_VERSION") != "6.0" or base.get("SWIFT_STRICT_CONCURRENCY") != "complete":
        problems.append("project.yml: Swift 6 with complete concurrency checking is required")
    pin = root / "UPSTREAM.json"
    pinned = json.loads(pin.read_text()).get("webrtc", {}) if pin.is_file() else {}
    for name, package in spec.get("packages", {}).items():
        if "path" not in package:
            problems += check_remote_package(name, package, pinned)
        elif not (root / package["path"] / "Package.swift").is_file():
            problems.append(f"project.yml: no package at {package['path']}")
    for name, target in spec.get("targets", {}).items():
        if "simplex" in name.lower():
            problems.append(f"project.yml: target {name} uses the SimpleX mark")
        for source in target.get("sources", []):
            if not (root / source["path"]).exists():
                problems.append(f"project.yml: no sources at {source['path']}")
        for config in target.get("configFiles", {}).values():
            if not (root / config).is_file():
                problems.append(f"project.yml: no config at {config}")
        for dependency in target.get("dependencies", []):
            if "package" in dependency and dependency["package"] not in spec.get("packages", {}):
                problems.append(f"project.yml: unknown package {dependency['package']}")
        info = target.get("info", {}).get("properties", {})
        if info.get("UIRequiresFullScreen"):
            problems.append("project.yml: UIRequiresFullScreen breaks Duo postures")
        problems += check_background_modes(info)
        problems += check_url_schemes(info)
        if target.get("type") == "app-extension":
            problems += check_extension(name, target)
        elif len(info.get("UISupportedInterfaceOrientations", [])) < 3:
            problems.append(f"project.yml: {name} must support portrait and both landscapes")
        entitlements = target.get("entitlements", {}).get("properties", {})
        if APP_GROUP not in entitlements.get("com.apple.security.application-groups", []):
            problems.append(f"project.yml: {name} needs the App Group {APP_GROUP}")
        if info.get("AppGroupIdentifier") != APP_GROUP:
            problems.append(f"project.yml: {name} needs AppGroupIdentifier in its Info.plist")
        text = json.dumps(target)
        if "PRODUCT_BUNDLE_IDENTIFIER" in text or "DEVELOPMENT_TEAM" in text:
            problems.append("project.yml: identity belongs in Config/Base.xcconfig")
    return problems


def check_updater_keys(text: str) -> list[str]:
    return [
        f"project.yml: {key} belongs in project.ota.yml" for key in UPDATER_KEYS if key in text
    ]


def check_overlay(path: str, overlay: dict, spec: dict) -> list[str]:
    unknown = set(overlay.get("targets", {})) - set(spec.get("targets", {}))
    return [f"{path}: unknown targets {sorted(unknown)}"] if unknown else []


def git_files(root: Path) -> list[Path] | None:
    if not shutil.which("git"):
        return None
    try:
        listed = subprocess.run(
            ["git", "-C", str(root), "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
            capture_output=True,
            text=True,
        )
    except FileNotFoundError:
        return None
    if listed.returncode != 0:
        return None
    paths = sorted({root / name for name in listed.stdout.split("\0") if name})
    return [path for path in paths if path.is_file()]


def repo_files(root: Path) -> list[Path]:
    """What git tracks or would add. Without git, everything but build output and local settings."""
    if (tracked := git_files(root)) is not None:
        return tracked
    return [
        path
        for path in sorted(root.rglob("*"))
        if path.is_file()
        and path.relative_to(root).as_posix() not in LOCAL_FILES
        and not any(
            part in SKIP_DIRS or part.endswith(".xcodeproj")
            for part in path.relative_to(root).parts
        )
    ]


def run(root: Path, release: bool = False) -> tuple[list[str], list[str]]:
    problems, warnings = [], []
    deny = load_deny_list(root)
    for path in repo_files(root):
        relative = path.relative_to(root).as_posix()
        data = path.read_bytes()
        if b"\0" not in data:
            text = data.decode(errors="replace")
            problems += check_public(relative, text, deny)
            problems += check_sleeps(relative, text)
        if path.suffix in CORE_SOURCE_SUFFIXES:
            problems.append(f"{relative}: core source, patches, and binaries stay out of this repo")
        elif path.suffix == ".swift":
            problems += check_swift(relative, path.read_text())
        elif path.suffix in {".py", ".sh"} and SPDX not in path.read_text():
            problems.append(f"{relative}: missing '{SPDX}'")
    pin = json.loads((root / "UPSTREAM.json").read_text())
    problems += check_pin(pin, (root / "LICENSE").read_bytes())
    problems += check_parity_file(root, pin.get("tag"))
    problems += check_holds_file(root, pin)
    identity, identity_warnings = check_identity(
        parse_xcconfig((root / "Config/Base.xcconfig").read_text()), release
    )
    problems += identity
    warnings += identity_warnings
    problems += check_updater_keys((root / "project.yml").read_text())
    try:
        spec = load_yaml(root / "project.yml")
        overlays = {name: load_yaml(root / name) for name in OVERLAYS}
    except ValueError as error:
        problems.append(f"project.yml: {error}")
    else:
        if spec is None or None in overlays.values():
            problems.append("project.yml: not parsed, so not checked: install PyYAML or yq")
        else:
            problems += check_project(spec, root)
            for name, overlay in overlays.items():
                problems += check_overlay(name, overlay, spec)
    return problems, warnings


def main() -> int:
    problems, warnings = run(ROOT, release="--release" in sys.argv[1:])
    for warning in warnings:
        print(f"warn  {warning}")
    for problem in problems:
        print(f"FAIL  {problem}")
    print(f"preflight: {len(problems)} problems, {len(warnings)} warnings")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
