"""Update Amp desktop and CLI pins only after building and verifying them."""

import argparse
import json
import plistlib
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path


DESKTOP_FEED_URL = "https://static.ampcode.com/mac/appcast.xml"
DESKTOP_ROOT = "https://static.ampcode.com/mac/"
CLI_VERSION_URL = "https://static.ampcode.com/cli/cli-version.txt"
CLI_ROOT = "https://static.ampcode.com/cli/"
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
DESKTOP_VERSION = re.compile(r"([0-9]+(?:\.[0-9]+)*)-([0-9]+)")
CLI_VERSION = re.compile(r"0\.0\.([0-9]+)-g([0-9a-f]+)")
TEAM_ID = "PZT9BJUAA5"
DESKTOP_REQUIREMENT = (
    'anchor apple generic and identifier "com.ampcode.amp.macos" '
    f'and certificate leaf[subject.OU] = "{TEAM_ID}"'
)
CLI_REQUIREMENT = (
    'anchor apple generic and identifier "com.ampcode.amp.cli" '
    f'and certificate leaf[subject.OU] = "{TEAM_ID}"'
)


def run(*args):
    return subprocess.run(
        args, check=True, text=True, stdout=subprocess.PIPE
    ).stdout.strip()


def fetch(url):
    return run(
        "curl", "--fail", "--silent", "--show-error", "--location",
        "--compressed", "--proto", "=https", "--proto-redir", "=https",
        "--connect-timeout", "15", "--max-time", "60", url,
    )


def latest_desktop_release(feed):
    """Select the official full DMG with the greatest numeric build."""
    releases = []
    for item in ET.fromstring(feed).findall("./channel/item"):
        build = item.findtext(SPARKLE + "version", "").strip()
        short = item.findtext(SPARKLE + "shortVersionString", "").strip()
        version = f"{short}-{build}"
        if not DESKTOP_VERSION.fullmatch(version):
            raise ValueError(f"Unrecognized Amp desktop version: {version!r}")
        url = DESKTOP_ROOT + f"Amp-{version}.dmg"
        if any(e.get("url") == url for e in item.findall("enclosure")):
            releases.append((int(build), version, url))
    if not releases:
        raise ValueError("Amp feed contains no full DMG from the official URL")
    _, version, url = max(releases)
    return version, url


def latest_cli_release(version_text):
    version = version_text.strip()
    if not CLI_VERSION.fullmatch(version):
        raise ValueError(f"Unrecognized Amp CLI version: {version!r}")
    return version, CLI_ROOT + f"{version}/amp-darwin-arm64.gz"


def find_flake(directory):
    directory = Path(directory).resolve()
    for root in (directory, *directory.parents):
        required = (
            root / "flake.nix",
            root / "pkgs/amp-desktop/source.json",
            root / "pkgs/amp-cli/source.json",
        )
        if all(path.is_file() for path in required):
            return root
    raise ValueError("Run from this flake's checkout or pass its directory")


def nix_string(value):
    return json.dumps(str(value), ensure_ascii=False).replace("${", r"\${")


def build_candidate(root, package_name, source, temporary):
    """Build a candidate using the checkout's locked nixpkgs without editing it."""
    candidate = temporary / package_name
    candidate.mkdir()
    package = root / "pkgs" / package_name
    (candidate / "default.nix").write_bytes((package / "default.nix").read_bytes())
    (candidate / "source.json").write_text(json.dumps(source) + "\n")
    expression = f"""
      let
        flake = builtins.getFlake {nix_string('path:' + str(root))};
        pkgs = import flake.inputs.nixpkgs {{
          system = builtins.currentSystem;
          config.allowUnfree = true;
        }};
      in pkgs.callPackage (builtins.toPath {nix_string(candidate)}) {{}}
    """
    output = run(
        "nix", "build", "--impure", "--no-write-lock-file", "--no-link",
        "--print-out-paths", "--expr", expression,
    )
    return Path(output)


def verify_signature(path, requirement):
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", str(path))
    run(
        "/usr/bin/codesign", "--verify", "--strict", "--test-requirement",
        "=" + requirement, str(path),
    )


def verify_desktop(package, version):
    app = package / "Applications/Amp.app"
    verify_signature(app, DESKTOP_REQUIREMENT)
    with (app / "Contents/Info.plist").open("rb") as handle:
        info = plistlib.load(handle)
    actual = f"{info['CFBundleShortVersionString']}-{info['CFBundleVersion']}"
    if actual != version:
        raise ValueError(f"Downloaded Amp app is {actual}, expected {version}")


def verify_cli(package, version):
    executable = package / "libexec/amp"
    verify_signature(executable, CLI_REQUIREMENT)
    output = run(str(package / "bin/amp"), "--version")
    if not output.startswith(version + " ") and output != version:
        raise ValueError(f"Downloaded Amp CLI reported {output!r}, expected {version}")
    print(output)


def write_pins(updates):
    """Check for concurrent edits, then atomically replace each changed pin."""
    for pin, original, _ in updates:
        if pin.read_text() != original:
            raise ValueError(f"{pin} changed during validation; rerun update-amp")
    temporary_files = []
    try:
        for pin, _, source in updates:
            with tempfile.NamedTemporaryFile(mode="w", dir=pin.parent, delete=False) as handle:
                temporary = Path(handle.name)
                handle.write(json.dumps(source, indent=2) + "\n")
            temporary.chmod(pin.stat().st_mode & 0o777)
            temporary_files.append((temporary, pin))
        for temporary, pin in temporary_files:
            temporary.replace(pin)
    finally:
        for temporary, _ in temporary_files:
            temporary.unlink(missing_ok=True)


def update(root, check=False):
    desktop_pin = root / "pkgs/amp-desktop/source.json"
    cli_pin = root / "pkgs/amp-cli/source.json"
    originals = {desktop_pin: desktop_pin.read_text(), cli_pin: cli_pin.read_text()}
    current_desktop = json.loads(originals[desktop_pin])
    current_cli = json.loads(originals[cli_pin])
    desktop_match = DESKTOP_VERSION.fullmatch(current_desktop["version"])
    cli_match = CLI_VERSION.fullmatch(current_cli["version"])
    if desktop_match is None:
        raise ValueError(f"Unrecognized pinned Amp desktop version: {current_desktop['version']!r}")
    if cli_match is None:
        raise ValueError(f"Unrecognized pinned Amp CLI version: {current_cli['version']!r}")

    desktop_version, desktop_url = latest_desktop_release(fetch(DESKTOP_FEED_URL))
    cli_version, cli_url = latest_cli_release(fetch(CLI_VERSION_URL))
    candidates = []
    if int(DESKTOP_VERSION.fullmatch(desktop_version)[2]) > int(desktop_match[2]):
        candidates.append(("desktop", desktop_pin, current_desktop, desktop_version, desktop_url))
    if int(CLI_VERSION.fullmatch(cli_version)[1]) > int(cli_match[1]):
        candidates.append(("cli", cli_pin, current_cli, cli_version, cli_url))

    if not candidates:
        print("Amp desktop and CLI are already at or ahead of their latest releases.")
        return
    for kind, _, current, version, _ in candidates:
        print(f"Amp {kind}: {current['version']} -> {version}", flush=True)
    if check:
        return

    updates = []
    with tempfile.TemporaryDirectory(prefix="update-amp-") as directory:
        temporary = Path(directory)
        for kind, pin, current, version, url in candidates:
            prefetched = json.loads(run("nix", "store", "prefetch-file", "--json", url))
            source = {**current, "version": version, "hash": prefetched["hash"]}
            package_name = "amp-desktop" if kind == "desktop" else "amp-cli"
            package = build_candidate(root, package_name, source, temporary)
            if kind == "desktop":
                verify_desktop(package, version)
            else:
                verify_cli(package, version)
            updates.append((pin, originals[pin], source))

    write_pins(updates)
    print("Updated Amp pins; build, signature, identity, and version checks passed.")
    print("Review the pins, then run darwin-rebuild switch to apply them.")
    print("The running app, CLI, and system generation have not changed.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", nargs="?", default=".", help="flake checkout (default: current directory)")
    parser.add_argument("--check", action="store_true", help="report available updates without changing files or building")
    args = parser.parse_args()
    try:
        if sys.platform != "darwin":
            raise ValueError("update-amp requires macOS for signature verification")
        update(find_flake(args.directory), check=args.check)
    except (OSError, ValueError, KeyError, ET.ParseError, subprocess.CalledProcessError) as error:
        print(f"update-amp: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
