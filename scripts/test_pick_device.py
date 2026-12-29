# SPDX-License-Identifier: AGPL-3.0-only
import unittest

from pick_device import pick


def device(udid, tunnel, reality="physical", pairing="paired"):
    return {
        "hardwareProperties": {"platform": "iOS", "reality": reality, "udid": udid},
        "connectionProperties": {"pairingState": pairing, "tunnelState": tunnel},
    }


class Pick(unittest.TestCase):
    def test_unreachable_phone_and_simulators_are_skipped(self):
        devices = [
            device("away", "unavailable"),
            device("duo", "disconnected"),
            device("sim", "connected", reality="simulated"),
        ]
        self.assertEqual(pick(devices), "duo")

    def test_connected_phone_wins(self):
        self.assertEqual(pick([device("a", "disconnected"), device("b", "connected")]), "b")

    def test_nothing_to_deploy_to(self):
        self.assertIsNone(pick([device("a", "disconnected", pairing="unpaired")]))


if __name__ == "__main__":
    unittest.main()
