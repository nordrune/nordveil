# SPDX-License-Identifier: AGPL-3.0-only
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

COMMON = Path(__file__).resolve().parent / "mac-common.sh"
LIBRARY = "Vendor/UpstreamCore.xcframework/ios-arm64/libUpstreamCore.a"
SMALL = "\nlibUpstreamCore.a(MBlock.thr_o):\n0000000000000040 T _getMBlocks\n"
LARGE = "/* RTS */\n#define USE_LARGE_ADDRESS_SPACE 1\n"


class CoreGuards(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)

    def write(self, path, text=""):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)
        return file

    def tool(self, name, output, status=0):
        """Puts a fake tool on the PATH that prints `output`."""
        answer = self.write(f"answers/{name}", output)
        script = self.write(f"bin/{name}", f"#!/bin/sh\ncat '{answer}'\nexit {status}\n")
        script.chmod(0o755)

    def guard(self, call):
        return subprocess.run(
            ["bash", "-c", f'set -euo pipefail; source "$1"; {call}', "guard", COMMON],
            cwd=self.root,
            env=os.environ | {"PATH": f"{self.root}/bin:{os.environ['PATH']}"},
            capture_output=True,
            text=True,
        )

    def assertRefused(self, result, reason):
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(reason, result.stderr)

    def ghc(self, header):
        self.write("sdk/ffi/ffi.h")
        if header is not None:
            self.write("rts/include/ghcautoconf.h", header)
        self.tool("ghc-pkg", f"{self.root}/sdk/ffi {self.root}/rts/include\n")
        return self.guard("require_small_address_space_ghc")

    def core(self, symbols, status=0):
        self.write("Vendor/UpstreamCore.xcframework/Info.plist")
        self.write(LIBRARY)
        self.tool("nm", symbols, status)
        return self.guard("require_core")

    def test_ghc_with_a_large_address_space_is_refused(self):
        self.assertRefused(self.ghc(LARGE), "docs/ARCHITECTURE.md, Build the core")

    def test_ghc_with_a_small_address_space_passes(self):
        for header in ("/* #undef USE_LARGE_ADDRESS_SPACE */\n", "#define USE_LARGE_ADDRESS_SPACE 0\n"):
            with self.subTest(header):
                result = self.ghc(header)
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_ghc_without_the_header_is_refused(self):
        self.assertRefused(self.ghc(None), "no ghcautoconf.h")

    def test_core_with_either_symbol_is_refused(self):
        for symbol in ("S _mblock_address_space", "T _osReserveHeapMemory"):
            with self.subTest(symbol):
                result = self.core(f"{SMALL}0000000000000080 {symbol}\n")
                self.assertRefused(result, "run make core with a small-address-space GHC 9.6.3")
                self.assertIn(symbol.split()[1], result.stderr)

    def test_match_ahead_of_a_long_symbol_list_is_refused(self):
        symbols = "0000000000000080 T _osReserveHeapMemory\n" + SMALL * 20_000
        self.assertRefused(self.core(symbols), "_osReserveHeapMemory")

    def test_core_without_the_symbols_passes(self):
        result = self.core(SMALL + "0000000000000080 T _osReserveHeapMemoryLater\n")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_unreadable_core_is_refused(self):
        self.assertRefused(self.core(SMALL, status=1), "nm cannot read")

    def test_core_without_a_device_slice_is_refused(self):
        self.write("Vendor/UpstreamCore.xcframework/Info.plist")
        self.assertRefused(self.guard("require_core"), "no device slice")


if __name__ == "__main__":
    unittest.main()
