import ast
import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location(
    "update_chapel_release", ROOT / ".github/scripts/update_chapel_release.py"
)
assert spec is not None and spec.loader is not None
updater = importlib.util.module_from_spec(spec)
spec.loader.exec_module(updater)

MOCK_CI = """\
name: Mock CI
jobs:
  matrix:
    runs-on: ubuntu-latest
    steps:
      - shell: python
        run: |
          versions = ["2.1.0", "2.5.0", "2.6.0", "2.7.0", "2.8.0", "2.9.0", "2.10.0"]
          container_versions = {
              "debian:12": ("2.1.0", None),
              "debian:13": ("2.6.0", None),
              "fedora:42": ("2.5.0", "2.8.0"),
              "fedora:43": ("2.7.0", None),
              "fedora:44": ("2.9.0", None),
          }
"""


def packages(version, suffix, arches=("x86_64", "aarch64")):
    if suffix.startswith("debian"):
        arches = [{"x86_64": "amd64", "aarch64": "arm64"}[a] for a in arches]
        return [f"chapel-{version}-1.{suffix}.{a}.deb" for a in arches]
    return [f"chapel-{version}-1.{suffix}.{a}.rpm" for a in arches]


def table(content):
    return ast.literal_eval(updater.CONTAINER_VERSIONS.search(content).group(2))


def versions(content):
    return ast.literal_eval(updater.VERSIONS.search(content).group(1))


class UpdateChapelReleaseTest(unittest.TestCase):
    def setUp(self):
        self.content = MOCK_CI
        self.before = table(self.content)
        self.previous = "2.10.0"
        self.version = "99.0.0"

    def test_retires_dropped_containers_and_adds_new_ones(self):
        assets = (
            packages(self.version, "debian13")
            + packages(self.version, "debian14")
            + packages(self.version, "fc44")
            + packages(self.version, "fc45")
            # Enterprise Linux packages are not tested in portability CI.
            + packages(self.version, "el10")
            # Single-architecture packages cannot run on both portability runners.
            + packages(self.version, "fc46", ["aarch64"])
        )
        updated = updater.update_ci(self.content, self.version, assets)
        after = table(updated)
        self.assertEqual(versions(updated)[-1], self.version)
        self.assertEqual(after["debian:12"], (self.before["debian:12"][0], self.previous))
        self.assertEqual(after["fedora:43"], (self.before["fedora:43"][0], self.previous))
        self.assertEqual(after["fedora:42"], self.before["fedora:42"])
        self.assertEqual(after["debian:13"], self.before["debian:13"])
        self.assertEqual(after["debian:14"], (self.version, None))
        self.assertEqual(after["fedora:45"], (self.version, None))
        self.assertFalse(any(c.startswith(("almalinux:", "rockylinux/")) for c in after))
        self.assertNotIn("fedora:46", after)
        self.assertEqual(updater.update_ci(updated, self.version, assets), updated)

    def test_older_patch_release_only_updates_versions(self):
        updated = updater.update_ci(self.content, "2.0.1", [])
        self.assertIn("2.0.1", versions(updated))
        self.assertEqual(table(updated), self.before)

    def test_missing_packages_fail_instead_of_retiring_every_container(self):
        with self.assertRaisesRegex(ValueError, "No supported portability packages"):
            updater.update_ci(self.content, self.version, ["chapel-99.0.0.tar.gz"])


if __name__ == "__main__":
    unittest.main()
