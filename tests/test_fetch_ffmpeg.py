"""scripts/fetch_ffmpeg.py without the network: the checksum gate and the extraction.

    python3 -m unittest discover tests
"""

from __future__ import annotations

import gzip
import hashlib
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))

import fetch_ffmpeg  # noqa: E402

BINARY = b"\x7fELF fake ffmpeg"


class ExtractTest(unittest.TestCase):
    def test_returns_the_binary_when_the_hash_matches(self) -> None:
        archive = gzip.compress(BINARY)
        sha = hashlib.sha256(archive).hexdigest()

        self.assertEqual(fetch_ffmpeg.extract(archive, sha), BINARY)

    def test_refuses_an_archive_whose_hash_differs(self) -> None:
        archive = gzip.compress(BINARY)

        with self.assertRaises(SystemExit) as caught:
            fetch_ffmpeg.extract(archive, "0" * 64)
        self.assertIn("Refusing", str(caught.exception))


class WriteTest(unittest.TestCase):
    def test_writes_an_executable_where_the_layer_zips_it(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp) / "ffmpeg-layer" / "bin" / "ffmpeg"

            fetch_ffmpeg.write(BINARY, target)

            self.assertEqual(target.read_bytes(), BINARY)
            self.assertTrue(target.stat().st_mode & 0o111)


class PinTest(unittest.TestCase):
    def test_the_pin_names_a_linux_x64_release(self) -> None:
        self.assertIn(f"/{fetch_ffmpeg.RELEASE}/", fetch_ffmpeg.URL)
        self.assertTrue(fetch_ffmpeg.URL.endswith("/ffmpeg-linux-x64.gz"))
        self.assertEqual(len(fetch_ffmpeg.SHA256), 64)


if __name__ == "__main__":
    unittest.main()
