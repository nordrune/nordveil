# SPDX-License-Identifier: AGPL-3.0-only
import unittest

import verify_ota

SENT = {"version": "0.1", "build": "7", "ipaUrl": "https://x/a.ipa", "sizeBytes": 10}


def manifest(version="0.1.7", url="https://x/a.ipa"):
    return {"items": [{"metadata": {"bundle-version": version}, "assets": [{"url": url}]}]}


class Differences(unittest.TestCase):
    def test_matching_page_passes(self):
        self.assertEqual(verify_ota.differences(SENT, dict(SENT), manifest(), "10"), [])

    def test_each_stale_part_is_named(self):
        old = SENT | {"build": "6"}
        wrong = verify_ota.differences(SENT, old, manifest("0.1.6", "https://x/b.ipa"), "9")
        self.assertEqual(wrong, ["meta.json", "manifest version", "manifest URL", "IPA size"])


if __name__ == "__main__":
    unittest.main()
