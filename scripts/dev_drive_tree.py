#!/usr/bin/env python3
# /// script
# requires-python = ">=3.12"
# dependencies = ["google-auth[requests]>=2.30"]
# ///
"""Make the shared dev Drive tree: one folder for each cog under a shared drive.

    doppler run --project mini-app-polis-secrets --config dev -- \\
      uv run scripts/dev_drive_tree.py --whoami
    doppler run --project mini-app-polis-secrets --config dev -- \\
      uv run scripts/dev_drive_tree.py --drive-name "mini-app-polis dev" <cog> [<cog> ...]

The tree is the development environment's real Drive (README,
"Development environment for a cog"). It lives in a shared drive, because
files the dev service account uploads there are owned by the drive rather
than the account. A person creates the shared drive and adds the dev service
account (printed by --whoami) as a Content manager. This script then finds
or creates a folder named after each cog at the drive's root, and prints one
JSON object mapping each cog to its folder id. Each cog's own task puts its
id in the cog's Doppler dev config, and its samples in the folder.

Running it again creates nothing new: a folder that already exists by that
name is reused. The cogs are named on the command line, never listed here.
The credentials come from GOOGLE_CREDENTIALS_JSON (the vault's dev value)
and are never printed.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.parse
import urllib.request
from collections.abc import Callable

DRIVE = "https://www.googleapis.com/drive/v3/files"
FOLDER = "application/vnd.google-apps.folder"
SCOPES = ["https://www.googleapis.com/auth/drive"]

# (method, url, body or None) -> parsed JSON answer
Request = Callable[[str, str, dict | None], dict]


def credentials_info() -> dict:
    raw = os.environ.get("GOOGLE_CREDENTIALS_JSON", "")
    if not raw:
        raise SystemExit("GOOGLE_CREDENTIALS_JSON is not set: run under the vault's dev config.")
    return json.loads(raw)


def access_token(info: dict) -> str:
    # Imported here so the tests, which never authenticate, need only the
    # standard library.
    from google.auth.transport.requests import Request as AuthRequest
    from google.oauth2 import service_account

    creds = service_account.Credentials.from_service_account_info(info, scopes=SCOPES)
    creds.refresh(AuthRequest())
    return creds.token


def http(token: str) -> Request:
    def call(method: str, url: str, body: dict | None) -> dict:
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(url, data=data, method=method)
        req.add_header("Authorization", f"Bearer {token}")
        if data is not None:
            req.add_header("Content-Type", "application/json")
        with urllib.request.urlopen(req, timeout=30) as resp:
            return json.loads(resp.read() or b"{}")

    return call


def quote_name(name: str) -> str:
    return name.replace("\\", "\\\\").replace("'", "\\'")


def find_drive(request: Request, name: str) -> str:
    """The id of the one shared drive of this name the account is a member of."""
    params = urllib.parse.urlencode({"q": f"name = '{quote_name(name)}'", "fields": "drives(id,name)"})
    drives = request("GET", f"https://www.googleapis.com/drive/v3/drives?{params}", None).get("drives", [])
    if len(drives) != 1:
        raise SystemExit(
            f"Expected one shared drive named {name!r} with the dev service account as a member, found {len(drives)}."
        )
    return drives[0]["id"]


def find_folder(request: Request, drive: str, name: str) -> str | None:
    query = (
        f"name = '{quote_name(name)}' and mimeType = '{FOLDER}' "
        f"and '{drive}' in parents and trashed = false"
    )
    params = urllib.parse.urlencode(
        {
            "q": query,
            "corpora": "drive",
            "driveId": drive,
            "includeItemsFromAllDrives": "true",
            "supportsAllDrives": "true",
            "fields": "files(id,name)",
        }
    )
    files = request("GET", f"{DRIVE}?{params}", None).get("files", [])
    if len(files) > 1:
        raise SystemExit(f"More than one folder named {name!r} at the drive's root: remove the extra one first.")
    return files[0]["id"] if files else None


def ensure_folder(request: Request, drive: str, name: str) -> tuple[str, bool]:
    existing = find_folder(request, drive, name)
    if existing:
        return existing, False
    created = request(
        "POST",
        f"{DRIVE}?supportsAllDrives=true&fields=id",
        {"name": name, "mimeType": FOLDER, "parents": [drive]},
    )
    return created["id"], True


def build_tree(request: Request, drive: str, cogs: list[str]) -> dict[str, str]:
    tree: dict[str, str] = {}
    for cog in cogs:
        folder_id, created = ensure_folder(request, drive, cog)
        print(f"{cog}: {'created' if created else 'exists'}", file=sys.stderr)
        tree[cog] = folder_id
    return tree


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--whoami", action="store_true", help="Print the dev service account's email and stop.")
    parser.add_argument("--drive", help="The shared drive's id.")
    parser.add_argument("--drive-name", help="The shared drive's name, instead of its id.")
    parser.add_argument("cogs", nargs="*", help="The cogs to make a folder for, by repository name.")
    args = parser.parse_args(argv)

    info = credentials_info()
    if args.whoami:
        print(info.get("client_email", ""))
        return 0
    if not (args.drive or args.drive_name) or not args.cogs:
        parser.error("--drive or --drive-name, and at least one cog, are required (or --whoami).")

    request = http(access_token(info))
    drive = args.drive or find_drive(request, args.drive_name)
    tree = build_tree(request, drive, sorted(set(args.cogs)))
    print(json.dumps(tree, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
