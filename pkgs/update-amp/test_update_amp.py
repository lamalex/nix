import importlib.util
import json
import plistlib
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch


SPEC = importlib.util.spec_from_file_location("update_amp", Path(__file__).with_name("update_amp.py"))
updater = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(updater)


def desktop_release(build, short="1.0"):
    version = f"{short}-{build}"
    return build, short, updater.DESKTOP_ROOT + f"Amp-{version}.dmg"


def desktop_feed(*releases):
    items = "".join(
        f"""<item><sparkle:version>{build}</sparkle:version>
        <sparkle:shortVersionString>{short}</sparkle:shortVersionString>
        <enclosure url="{url}"/></item>"""
        for build, short, url in releases
    )
    return f'<rss xmlns:sparkle="{updater.SPARKLE[1:-1]}"><channel>{items}</channel></rss>'


class UpdateTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.desktop_pin = self.root / "pkgs/amp-desktop/source.json"
        self.cli_pin = self.root / "pkgs/amp-cli/source.json"
        self.desktop_pin.parent.mkdir(parents=True)
        self.cli_pin.parent.mkdir(parents=True)
        self.desktop_original = '{"version": "1.0-100", "hash": "old-desktop"}\n'
        self.cli_original = '{"version": "0.0.1000-gabc", "hash": "old-cli"}\n'
        self.desktop_pin.write_text(self.desktop_original)
        self.cli_pin.write_text(self.cli_original)
        self.feed = desktop_feed(desktop_release(101))
        self.cli_version = "0.0.1001-gdef"

    def mock_run(self, *args):
        if args[0] == "curl":
            if args[-1] == updater.DESKTOP_FEED_URL:
                return self.feed
            if args[-1] == updater.CLI_VERSION_URL:
                return self.cli_version
        if args[:3] == ("nix", "store", "prefetch-file"):
            kind = "desktop" if "/mac/" in args[-1] else "cli"
            return json.dumps({"hash": f"new-{kind}"})
        self.fail(f"Unexpected command: {args}")

    def test_latest_desktop_build_is_numeric_not_feed_order(self):
        result = updater.latest_desktop_release(desktop_feed(
            desktop_release(9), desktop_release(100), desktop_release(10)
        ))
        self.assertEqual(result, ("1.0-100", desktop_release(100)[2]))

    def test_rejects_foreign_desktop_downloads_and_delta_only_feed(self):
        for url in (
            "https://example.com/Amp-1.0-101.dmg",
            updater.DESKTOP_ROOT + "Amp101-100.delta",
        ):
            release = (101, "1.0", url)
            with self.subTest(url=url), self.assertRaises(ValueError):
                updater.latest_desktop_release(desktop_feed(release))

    def test_rejects_malformed_feeds_and_cli_versions(self):
        for document in ("<rss><channel/></rss>", "not XML"):
            with self.subTest(document=document), self.assertRaises((ValueError, updater.ET.ParseError)):
                updater.latest_desktop_release(document)
        for version in ("latest", "0.0.1001", "0.0.1001-gXYZ"):
            with self.subTest(version=version), self.assertRaises(ValueError):
                updater.latest_cli_release(version)

    def test_check_fetches_both_feeds_without_changing_pins(self):
        with patch.object(updater, "run", side_effect=self.mock_run) as run:
            updater.update(self.root, check=True)
        self.assertEqual(run.call_count, 2)
        self.assertEqual(self.desktop_pin.read_text(), self.desktop_original)
        self.assertEqual(self.cli_pin.read_text(), self.cli_original)

    def test_never_downgrades_newer_pins(self):
        self.feed = desktop_feed(desktop_release(99))
        self.cli_version = "0.0.999-gdef"
        with patch.object(updater, "run", side_effect=self.mock_run) as run:
            updater.update(self.root)
        self.assertEqual(run.call_count, 2)
        self.assertEqual(self.desktop_pin.read_text(), self.desktop_original)
        self.assertEqual(self.cli_pin.read_text(), self.cli_original)

    def test_download_or_validation_failure_leaves_both_pins_unchanged(self):
        with patch.object(updater, "run", side_effect=self.mock_run):
            with patch.object(updater, "build_candidate", return_value=Path("/candidate")):
                with patch.object(updater, "verify_desktop", side_effect=ValueError("failed")):
                    with self.assertRaises(ValueError):
                        updater.update(self.root)
        self.assertEqual(self.desktop_pin.read_text(), self.desktop_original)
        self.assertEqual(self.cli_pin.read_text(), self.cli_original)

    def test_success_updates_both_pins_only_after_validation(self):
        def verify(*args):
            self.assertEqual(self.desktop_pin.read_text(), self.desktop_original)
            self.assertEqual(self.cli_pin.read_text(), self.cli_original)

        with patch.object(updater, "run", side_effect=self.mock_run):
            with patch.object(updater, "build_candidate", return_value=Path("/candidate")):
                with patch.object(updater, "verify_desktop", side_effect=verify):
                    with patch.object(updater, "verify_cli", side_effect=verify):
                        updater.update(self.root)
        self.assertEqual(
            json.loads(self.desktop_pin.read_text()),
            {"version": "1.0-101", "hash": "new-desktop"},
        )
        self.assertEqual(
            json.loads(self.cli_pin.read_text()),
            {"version": "0.0.1001-gdef", "hash": "new-cli"},
        )

    def test_concurrent_pin_edit_is_preserved(self):
        def verify_cli(*args):
            self.desktop_pin.write_text("another update\n")

        with patch.object(updater, "run", side_effect=self.mock_run):
            with patch.object(updater, "build_candidate", return_value=Path("/candidate")):
                with patch.object(updater, "verify_desktop"):
                    with patch.object(updater, "verify_cli", side_effect=verify_cli):
                        with self.assertRaisesRegex(ValueError, "changed during validation"):
                            updater.update(self.root)
        self.assertEqual(self.desktop_pin.read_text(), "another update\n")
        self.assertEqual(self.cli_pin.read_text(), self.cli_original)

    def test_wrong_desktop_bundle_version_is_rejected(self):
        app = self.root / "Applications/Amp.app/Contents"
        app.mkdir(parents=True)
        with (app / "Info.plist").open("wb") as handle:
            plistlib.dump({"CFBundleShortVersionString": "1.0", "CFBundleVersion": "99"}, handle)
        with patch.object(updater, "run") as run:
            with self.assertRaisesRegex(ValueError, "expected 1.0-101"):
                updater.verify_desktop(self.root, "1.0-101")
        self.assertEqual(run.call_count, 2)

    def test_wrong_cli_version_is_rejected(self):
        with patch.object(updater, "run", side_effect=["", "", "0.0.999-gabc"]):
            with self.assertRaisesRegex(ValueError, "expected 0.0.1001-gdef"):
                updater.verify_cli(self.root, "0.0.1001-gdef")


if __name__ == "__main__":
    unittest.main()
