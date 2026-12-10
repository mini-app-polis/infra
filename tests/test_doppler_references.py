"""scripts/doppler_references.py's planning against a fake Doppler: single and composite references.

    python3 -m unittest discover tests
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))

import doppler_references as refs  # noqa: E402

SECRETS = "mini-app-polis-secrets"
SETTINGS = "mini-app-polis-settings"


class FakeDoppler(refs.Doppler):
    """Raw values by project and config, read and written without the network."""

    def __init__(self, raw: dict[str, dict[str, dict[str, str]]]) -> None:
        super().__init__("token")
        self.store = raw
        self.writes: list[tuple[str, str, dict]] = []

    def _request(self, method: str, path: str, query: dict | None = None, body: dict | None = None) -> dict:
        raise AssertionError(f"no request expected: {method} {path}")

    def names(self, project: str, config: str) -> set[str]:
        return set(self.store.get(project, {}).get(config, {}))

    def held(self, project: str, config: str) -> dict[str, tuple[str, str | None]]:
        return {name: (raw, "masked") for name, raw in self.store.get(project, {}).get(config, {}).items()}

    def write(self, project: str, config: str, secrets: dict) -> None:
        self.writes.append((project, config, dict(secrets)))


def vault() -> dict[str, dict[str, dict[str, str]]]:
    return {
        SECRETS: {
            "prd": {"TOKEN_A": "a", "TOKEN_B": "b"},
            # dev holds some values as references to prd: one hop.
            "dev": {"TOKEN_A": f"${{{SECRETS}.prd.TOKEN_A}}", "TOKEN_B": "b-dev"},
        },
        SETTINGS: {"prd": {"URL": "https://example.test"}},
        "infra": {"ci": {}},
    }


class ReferencesOf(unittest.TestCase):
    def test_single_reference(self) -> None:
        self.assertEqual(refs.references_of(f"${{{SECRETS}.prd.TOKEN_A}}"), [(SECRETS, "prd", "TOKEN_A")])

    def test_composite_lines(self) -> None:
        value = f"A=${{{SECRETS}.prd.TOKEN_A}}\nB=${{{SETTINGS}.prd.URL}}"
        self.assertEqual(
            refs.references_of(value),
            [(SECRETS, "prd", "TOKEN_A"), (SETTINGS, "prd", "URL")],
        )

    def test_refused(self) -> None:
        for value in (
            "",
            "plain value",
            "A=plain",
            "${TOKEN_A}",
            "${prd.TOKEN_A}",
            f"A=${{{SECRETS}.prd.TOKEN_A}}\nB=${{TOKEN_B}}",
            f"A=${{{SECRETS}.prd.TOKEN_A}}\nB=${{unclosed",
            "${a.b.c.d}",
        ):
            with self.subTest(value=value):
                self.assertEqual(refs.references_of(value), [])


class Plan(unittest.TestCase):
    def plan(self, wanted: dict, doppler: FakeDoppler | None = None, **kwargs):
        return refs.plan(doppler or FakeDoppler(vault()), "infra", "ci", wanted, prune=False, **kwargs)

    def test_single_reference_written(self) -> None:
        reference = f"${{{SECRETS}.prd.TOKEN_A}}"
        changes, visibilities, skipped, missing = self.plan({"A": {"ref": reference, "visibility": "masked"}})
        self.assertEqual(changes, {"A": reference})
        # A new name: its visibility is set with it.
        self.assertEqual(visibilities, {"A": (reference, "masked")})
        self.assertEqual((skipped, missing), ([], []))

    def test_composite_written_as_given(self) -> None:
        value = f"CLOUDFLARE_API_TOKEN=${{{SECRETS}.prd.TOKEN_A}}\nDOPPLER_TOKEN=${{{SECRETS}.prd.TOKEN_B}}"
        changes, _, skipped, missing = self.plan({"PLAN_ENV": {"ref": value, "visibility": "masked"}})
        self.assertEqual(changes, {"PLAN_ENV": value})
        self.assertEqual((skipped, missing), ([], []))

    def test_composite_held_unchanged(self) -> None:
        value = f"A=${{{SECRETS}.prd.TOKEN_A}}\nB=${{{SETTINGS}.prd.URL}}"
        store = vault()
        store["infra"]["ci"]["PLAN_ENV"] = value
        changes, _, _, _ = self.plan({"PLAN_ENV": value}, FakeDoppler(store))
        self.assertEqual(changes, {})

    def test_composite_hops_each_reference(self) -> None:
        value = f"A=${{{SECRETS}.dev.TOKEN_A}}\nB=${{{SECRETS}.dev.TOKEN_B}}"
        changes, _, _, _ = self.plan({"ENV": value})
        self.assertEqual(changes, {"ENV": f"A=${{{SECRETS}.prd.TOKEN_A}}\nB=${{{SECRETS}.dev.TOKEN_B}}"})

    def test_composite_with_missing_source_skipped_whole(self) -> None:
        value = f"A=${{{SECRETS}.prd.TOKEN_A}}\nC=${{{SECRETS}.prd.TOKEN_C}}"
        changes, _, skipped, missing = self.plan({"ENV": value})
        self.assertEqual(changes, {})
        self.assertEqual(skipped, [f"ENV -> ${{{SECRETS}.prd.TOKEN_C}}"])
        self.assertEqual(missing, [])

    def test_composite_with_missing_source_created(self) -> None:
        value = f"A=${{{SECRETS}.dev.TOKEN_A}}\nC=${{{SECRETS}.dev.TOKEN_C}}"
        changes, _, skipped, missing = self.plan({"ENV": value}, create_missing=True)
        self.assertEqual(skipped, [])
        self.assertEqual(missing, [(SECRETS, "dev", "TOKEN_C")])
        # The missing source is written as named; the present one still hops.
        self.assertEqual(changes, {"ENV": f"A=${{{SECRETS}.prd.TOKEN_A}}\nC=${{{SECRETS}.dev.TOKEN_C}}"})

    def test_refuses_what_is_not_references(self) -> None:
        for value in ("plain", "${TOKEN_A}", f"A=${{{SECRETS}.prd.TOKEN_A}}\nB=${{prd.TOKEN_B}}"):
            with self.subTest(value=value), self.assertRaises(SystemExit):
                self.plan({"X": value})

    def test_prune_deletes_stale_composite_not_own_value(self) -> None:
        store = vault()
        store["infra"]["ci"].update(
            {
                "OLD_ENV": f"A=${{{SECRETS}.prd.TOKEN_A}}\nB=${{{SECRETS}.prd.TOKEN_B}}",
                "OLD_REF": f"${{{SECRETS}.prd.TOKEN_A}}",
                "OWN": "a value of its own",
            }
        )
        changes, _, _, _ = refs.plan(FakeDoppler(store), "infra", "ci", {}, prune=True)
        self.assertEqual(changes, {"OLD_ENV": None, "OLD_REF": None})


if __name__ == "__main__":
    unittest.main()
