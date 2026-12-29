#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""Checks that an OTA page serves the build described by a local meta.json."""

from __future__ import annotations

import json
import plistlib
import sys
import urllib.request


def fetch(url: str, method: str = "GET") -> tuple[bytes, str]:
    request = urllib.request.Request(url, method=method)
    with urllib.request.urlopen(request, timeout=10) as response:
        return response.read(), response.headers.get("Content-Length", "")


def differences(sent: dict, served: dict, manifest: dict, length: str) -> list[str]:
    item = manifest["items"][0]
    checks = {
        "meta.json": served == sent,
        "manifest version": item["metadata"]["bundle-version"]
        == f"{sent['version']}.{sent['build']}",
        "manifest URL": item["assets"][0]["url"] == sent["ipaUrl"],
        "IPA size": length == str(sent["sizeBytes"]),
    }
    return [name for name, matches in checks.items() if not matches]


def main() -> int:
    meta_path, page = sys.argv[1:]
    with open(meta_path, encoding="utf-8") as file:
        sent = json.load(file)
    try:
        served = json.loads(fetch(f"{page}/meta.json")[0])
        manifest = plistlib.loads(fetch(sent["manifestUrl"])[0])
        length = fetch(sent["ipaUrl"], "HEAD")[1]
    except OSError as error:
        print(f"cannot read the page: {error}", file=sys.stderr)
        return 1
    wrong = differences(sent, served, manifest, length)
    if wrong:
        print(f"the page serves something else: {', '.join(wrong)}", file=sys.stderr)
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.exit(main())
