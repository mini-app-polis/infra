"""Reading the IAM users rotator-cog's inventory names."""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))

import check_rotator_iam_users as check


def _users(text: str) -> set[str]:
    with tempfile.TemporaryDirectory() as folder:
        inventory = Path(folder) / "inventory.yaml"
        inventory.write_text(text)
        return check.rotated_users(inventory)


class RotatedUsers(unittest.TestCase):
    def test_one_user_and_a_user_per_config_are_both_read(self) -> None:
        text = (
            "# `iam_user` the user, or {config: user}\n"
            "secrets:\n"
            "  A:\n    iam_user: db-poller\n"
            "  B:\n    iam_user: {prd: api-producer-prd, dev: 'api-producer-dev'}\n"
        )
        self.assertEqual(_users(text), {"db-poller", "api-producer-prd", "api-producer-dev"})

    def test_a_user_split_over_lines_is_refused(self) -> None:
        for text in (
            "  B:\n    iam_user:\n      prd: api-producer-prd\n",
            "  B:\n    iam_user: {prd: api-producer-prd,\n      dev: api-producer-dev}\n",
        ):
            with self.assertRaisesRegex(SystemExit, "cannot read"):
                _users(text)

    def test_an_inventory_naming_no_user_is_refused(self) -> None:
        with self.assertRaisesRegex(SystemExit, "no `iam_user"):
            _users("secrets: {}\n")

    def test_every_granted_user_is_read_from_cogs_tf(self) -> None:
        self.assertIn("db-poller", check.granted_users(check.COGS_TF))


if __name__ == "__main__":
    unittest.main()
