#!/usr/bin/env python3
"""Fetch a static FFmpeg build for the ffmpeg Lambda layer.

The layer (layers.tf) zips build/ffmpeg-layer/, so this runs before
`terraform plan` and `terraform apply`, in CI and on a workstation alike:

    python3 scripts/fetch_ffmpeg.py

It downloads the pinned release, refuses it unless its SHA-256 is the one
pinned here, and leaves the binary at build/ffmpeg-layer/bin/ffmpeg. A Lambda
layer is unpacked under /opt, and /opt/bin is on the function's PATH, so
deejaytools-worker-cog's function finds `ffmpeg` there.

The build is eugeneware/ffmpeg-static's, a gzipped static linux binary with
no shared libraries to carry. Changing the release means changing RELEASE
and SHA256 together (the release page lists each asset's digest); the layer
is keyed to the binary's own hash, so a new binary publishes a new layer
version and an unchanged one does not.
"""

from __future__ import annotations

import gzip
import hashlib
import shutil
import sys
import urllib.request
from pathlib import Path

RELEASE = "b6.1.1"
ARCH = "x64"
URL = (
    "https://github.com/eugeneware/ffmpeg-static/releases/download/"
    f"{RELEASE}/ffmpeg-linux-{ARCH}.gz"
)
#: SHA-256 of the gzipped binary at URL.
SHA256 = "bfe8a8fc511530457b528c48d77b5737527b504a3797a9bc4866aeca69c2dffa"

ROOT = Path(__file__).resolve().parent.parent
TARGET = ROOT / "build" / "ffmpeg-layer" / "bin" / "ffmpeg"


def fetch(url: str = URL) -> bytes:
    with urllib.request.urlopen(url, timeout=120) as response:
        return response.read()


def extract(archive: bytes, expected_sha256: str = SHA256) -> bytes:
    """The ffmpeg binary from the gzipped release asset, once its hash is checked."""
    actual = hashlib.sha256(archive).hexdigest()
    if actual != expected_sha256:
        raise SystemExit(
            f"ffmpeg archive SHA-256 is {actual}, expected {expected_sha256}. "
            "Refusing to build the layer from it."
        )
    return gzip.decompress(archive)


def write(binary: bytes, target: Path = TARGET) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    tmp = target.with_suffix(".tmp")
    tmp.write_bytes(binary)
    tmp.chmod(0o755)
    shutil.move(tmp, target)


def main() -> int:
    write(extract(fetch()))
    print(f"ffmpeg {RELEASE} (linux {ARCH}) at {TARGET.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
