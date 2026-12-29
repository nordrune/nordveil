#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""Prints the UDID of the paired iPhone to deploy to, from `devicectl list devices` JSON."""

from __future__ import annotations

import json
import sys


def pick(devices: list[dict]) -> str | None:
    def field(device: dict, group: str, name: str) -> str:
        return str((device.get(group) or {}).get(name) or "").lower()

    phones = [
        device
        for device in devices
        if field(device, "hardwareProperties", "platform") == "ios"
        and field(device, "hardwareProperties", "reality") == "physical"
        and field(device, "connectionProperties", "pairingState") == "paired"
        and field(device, "connectionProperties", "tunnelState") != "unavailable"
    ]
    if not phones:
        return None
    best = max(
        phones, key=lambda d: field(d, "connectionProperties", "tunnelState") == "connected"
    )
    return best["hardwareProperties"].get("udid") or best.get("identifier")


if __name__ == "__main__":
    with open(sys.argv[1], encoding="utf-8") as file:
        udid = pick(json.load(file)["result"]["devices"])
    if not udid:
        sys.exit("no reachable paired iPhone")
    print(udid)
