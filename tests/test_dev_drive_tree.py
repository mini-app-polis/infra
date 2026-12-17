"""scripts/dev_drive_tree.py without the network.

    python3 -m unittest discover tests
"""

from __future__ import annotations

import io
import json
import os
import sys
import unittest
import urllib.parse
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))

import dev_drive_tree as ddt  # noqa: E402

DRIVE = "0AdevDrive"


class FakeDrive:
    """A shared drive's root, answering the two calls the script makes."""

    def __init__(self, folders: dict[str, list[str]] | None = None) -> None:
        self.folders = {name: list(ids) for name, ids in (folders or {}).items()}
        self.created: list[dict] = []
        self.next = 0

    def __call__(self, method: str, url: str, body: dict | None) -> dict:
        parsed = urllib.parse.urlparse(url)
        params = urllib.parse.parse_qs(parsed.query)
        if parsed.path.endswith("/drives"):
            name = params["q"][0].split("name = '", 1)[1].rstrip("'").replace("\\'", "'")
            return {"drives": [{"id": DRIVE, "name": name}] if name == "mini-app-polis dev" else []}
        assert params["supportsAllDrives"] == ["true"], url
        if method == "GET":
            assert params["driveId"] == [DRIVE]
            query = params["q"][0]
            assert f"'{DRIVE}' in parents" in query and "trashed = false" in query
            name = query.split("name = '", 1)[1].split("' and mimeType", 1)[0].replace("\\'", "'")
            return {"files": [{"id": i, "name": name} for i in self.folders.get(name, [])]}
        if method == "POST":
            assert body["mimeType"] == ddt.FOLDER and body["parents"] == [DRIVE]
            self.next += 1
            new_id = f"new{self.next}"
            self.folders.setdefault(body["name"], []).append(new_id)
            self.created.append(body)
            return {"id": new_id}
        raise AssertionError(method)


class BuildTreeTest(unittest.TestCase):
    def run_tree(self, drive: FakeDrive, cogs: list[str]) -> dict[str, str]:
        with redirect_stderr(io.StringIO()):
            return ddt.build_tree(drive, DRIVE, cogs)

    def test_creates_a_folder_for_each_cog(self) -> None:
        drive = FakeDrive()
        tree = self.run_tree(drive, ["music-catalog-cog", "transcription-cog"])
        self.assertEqual(tree, {"music-catalog-cog": "new1", "transcription-cog": "new2"})
        self.assertEqual([c["name"] for c in drive.created], ["music-catalog-cog", "transcription-cog"])

    def test_reuses_a_folder_that_exists(self) -> None:
        drive = FakeDrive({"transcription-cog": ["kept"]})
        tree = self.run_tree(drive, ["transcription-cog"])
        self.assertEqual(tree, {"transcription-cog": "kept"})
        self.assertEqual(drive.created, [])

    def test_running_twice_creates_nothing_new(self) -> None:
        drive = FakeDrive()
        first = self.run_tree(drive, ["wiki-curator-cog"])
        second = self.run_tree(drive, ["wiki-curator-cog"])
        self.assertEqual(first, second)
        self.assertEqual(len(drive.created), 1)

    def test_refuses_a_duplicate_name(self) -> None:
        drive = FakeDrive({"music-history-cog": ["a", "b"]})
        with self.assertRaises(SystemExit):
            self.run_tree(drive, ["music-history-cog"])

    def test_quotes_a_name_with_an_apostrophe(self) -> None:
        drive = FakeDrive({"o'cog": ["q"]})
        self.assertEqual(self.run_tree(drive, ["o'cog"]), {"o'cog": "q"})


class MainTest(unittest.TestCase):
    INFO = {"client_email": "dev-sa@example.iam.gserviceaccount.com", "private_key": "secret"}

    def test_whoami_prints_the_email_and_never_the_key(self) -> None:
        out = io.StringIO()
        with mock.patch.dict(os.environ, {"GOOGLE_CREDENTIALS_JSON": json.dumps(self.INFO)}), redirect_stdout(out):
            self.assertEqual(ddt.main(["--whoami"]), 0)
        self.assertEqual(out.getvalue().strip(), self.INFO["client_email"])
        self.assertNotIn("secret", out.getvalue())

    def test_prints_the_tree_as_json(self) -> None:
        drive = FakeDrive({"evaluator-cog": ["e1"]})
        out = io.StringIO()
        with (
            mock.patch.dict(os.environ, {"GOOGLE_CREDENTIALS_JSON": json.dumps(self.INFO)}),
            mock.patch.object(ddt, "access_token", return_value="t"),
            mock.patch.object(ddt, "http", return_value=drive),
            redirect_stdout(out),
            redirect_stderr(io.StringIO()),
        ):
            self.assertEqual(ddt.main(["--drive", DRIVE, "evaluator-cog", "evaluator-cog"]), 0)
        self.assertEqual(json.loads(out.getvalue()), {"evaluator-cog": "e1"})

    def test_finds_the_drive_by_name(self) -> None:
        drive = FakeDrive()
        out = io.StringIO()
        with (
            mock.patch.dict(os.environ, {"GOOGLE_CREDENTIALS_JSON": json.dumps(self.INFO)}),
            mock.patch.object(ddt, "access_token", return_value="t"),
            mock.patch.object(ddt, "http", return_value=drive),
            redirect_stdout(out),
            redirect_stderr(io.StringIO()),
        ):
            self.assertEqual(ddt.main(["--drive-name", "mini-app-polis dev", "watcher-cog"]), 0)
        self.assertEqual(json.loads(out.getvalue()), {"watcher-cog": "new1"})

    def test_refuses_a_drive_name_it_cannot_see(self) -> None:
        with (
            mock.patch.dict(os.environ, {"GOOGLE_CREDENTIALS_JSON": json.dumps(self.INFO)}),
            mock.patch.object(ddt, "access_token", return_value="t"),
            mock.patch.object(ddt, "http", return_value=FakeDrive()),
            redirect_stderr(io.StringIO()),
            self.assertRaises(SystemExit),
        ):
            ddt.main(["--drive-name", "somebody else's", "watcher-cog"])

    def test_needs_the_credentials(self) -> None:
        with mock.patch.dict(os.environ, {}, clear=True), self.assertRaises(SystemExit):
            ddt.main(["--whoami"])

    def test_needs_a_drive_and_a_cog(self) -> None:
        with (
            mock.patch.dict(os.environ, {"GOOGLE_CREDENTIALS_JSON": json.dumps(self.INFO)}),
            redirect_stderr(io.StringIO()),
            self.assertRaises(SystemExit),
        ):
            ddt.main(["--drive", DRIVE])


if __name__ == "__main__":
    unittest.main()
