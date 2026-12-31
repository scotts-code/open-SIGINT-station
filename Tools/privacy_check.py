#!/usr/bin/env python3
# open-SIGINT-station: personal-information leak check.
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Blocks personal information from entering the repository.

Runs as git pre-commit, commit-msg and pre-push hooks (see
Tools/install-git-hooks.sh) and in CI on every push and pull request, where it
cannot be skipped. Tools/test_privacy_check.py is its self-test and runs first
in CI.

In every text file, including source code, it fails on:
  * commit author, committer or co-author emails that are not GitHub noreply
    addresses (or another no-reply address on the allow list below)
  * personal home-directory paths, Xcode development team IDs and email
    addresses
  * MAC addresses (for example Wi-Fi BSSIDs) in four notations: aa:bb:..,
    aa-bb-.., aabb.ccdd.eeff and aabbccddeeff; the RFC 7042 documentation
    range 00:00:5e:00:53:xx is allowed
  * private network addresses (RFC 1918 10/172.16/192.168, CGNAT 100.64,
    link-local 169.254 and fe80::, IPv6 ULA fc00::/fd00::) and public IPv6
    addresses such as an ISP hands out; the documentation ranges 192.0.2.x,
    198.51.100.x, 203.0.113.x and 2001:db8:: are allowed
  * Bonjour hostnames ending in .local, Flipper serial ports that carry the
    device's own name (usbmodemflip_<name>), USB port location ids
    (usbmodem<digits>), and Wi-Fi network names (SSIDs) assigned as literals
  * any term from your private blocklist: your name, callsign, username,
    street, network names and so on; a MAC address in the list also matches
    its other notations; the project's own public GitHub account name, its
    noreply email and repository links are not matched against it

In data and documentation files only (numeric constants in code look like
them):
  * location: latitude, longitude, altitude, grid locator, geolocation and
    similar fields with a value (including SigMF core:geolocation), and
    coordinate pairs
  * Meshtastic node IDs (!xxxxxxxx); Meshtastic positions (latitude_i,
    longitude_i) count as locations

Files that are never allowed:
  * real IQ recordings and captures: only synthetic SigMF samples made by
    Tools/make_test_signal.py or Tools/sigint-synth may be committed
  * packet captures, HAR files, GPS tracks, crash and diagnostic logs, keys,
    certificates, provisioning profiles, databases, .env files, and images
    outside App/Assets.xcassets (a screenshot can show an SSID, an address or
    a location)

It skips its own two files, which hold the example patterns they enforce.

The private blocklist is never committed. Locally it is the file
.privacy-blocklist at the repository root (one term per line, # for
comments). In CI it comes from the PRIVACY_BLOCKLIST repository secret.

Usage:
  privacy_check.py --staged             check staged files and your git identity
  privacy_check.py --commit-msg FILE    check a commit message
  privacy_check.py --all [--history]    check every tracked file [and every commit]
"""

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys

# MARK: - Rules

# Emails that are allowed anywhere: GitHub's noreply addresses, other no-reply
# service addresses, and reserved example domains (RFC 2606, RFC 6761).
ALLOWED_EMAIL = re.compile(
    r"""^(
        ([0-9]+\+)?[A-Za-z0-9-]+(\[bot\])?@users\.noreply\.github\.com
      | noreply@github\.com
      | noreply@anthropic\.com
      | [^@\s]+@(example\.(com|org|net)|[^@\s]+\.(invalid|test|example))
      | [^@\s]+@[^@\s]+\.(png|jpe?g|gif|pdf|svg|webp|heic|tiff?)   # image asset names with a scale suffix, such as Retina "2x" files
    )$""",
    re.X | re.I,
)
EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}")

# Home directories. Generic names used in documentation and CI are allowed.
GENERIC_USERS = {"runner", "user", "username", "you", "your-name", "yourname", "me", "example", "shared", "ubuntu", "builder", "vscode", "claude"}
HOME_PATH = re.compile(r"(?:/Users/|/home/|[A-Za-z]:\\\\?Users\\\\?)([A-Za-z0-9._-]+)")

# Location field names, compared after removing any namespace ("core:") and
# separators, in lower case.
LOCATION_KEYS = {
    "geolocation", "location", "latitude", "longitude", "lat", "lon", "lng", "long",
    "altitude", "alt", "elevation", "coordinates", "coords", "position", "gps",
    "grid", "gridsquare", "locator", "maidenhead", "qth", "address", "street", "postcode", "zipcode",
    "latitudei", "longitudei",  # Meshtastic Position (degrees x 1e7)
}
LOCATION_ASSIGNMENT = re.compile(
    r"""(?ix)(?:^|[\s"'{,])
    (?:[a-z0-9_]+:)?(geolocation|latitude_i|longitude_i|latitudei|longitudei|latitude|longitude|lat|lon|lng|altitude|elevation|coordinates|gps|gridsquare|maidenhead|locator|qth)
    ["']?\s*[:=]\s*(?!null\b|none\b|""|''|\[\s*\]|\{\s*\}|$)\S"""
)
COORDINATE_PAIR = re.compile(r"(?<![\d.])(-?\d{1,2}\.\d{4,})\s*[,;/ ]\s*(-?\d{1,3}\.\d{4,})(?!\d|\.\d)")
# MAC addresses in four common notations. The bare form needs both a digit
# and a letter, and stands alone (not part of a longer hex run such as a git
# hash, a UUID or an identifier).
MAC_SEP = re.compile(r"(?<![0-9A-Fa-f:-])([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}(?![0-9A-Fa-f:-])")
MAC_DOT = re.compile(r"(?<![0-9A-Fa-f.])[0-9A-Fa-f]{4}\.[0-9A-Fa-f]{4}\.[0-9A-Fa-f]{4}(?![0-9A-Fa-f.])")
MAC_BARE = re.compile(r"(?<![0-9A-Za-z_-])(?=[0-9A-Fa-f]{12}(?![0-9A-Za-z_-]))(?=[0-9]*[A-Fa-f])(?=[A-Fa-f]*[0-9])[0-9A-Fa-f]{12}")
ALLOWED_MACS = {"00:00:00:00:00:00", "ff:ff:ff:ff:ff:ff", "00:11:22:33:44:55", "aa:bb:cc:dd:ee:ff"}
# RFC 7042 documentation range, and the synthetic locally administered
# addresses this project's fixtures use (02:00:00:00:00:xx; real randomised
# addresses do not have three zero bytes in a row).
DOC_MAC_PREFIXES = ("00:00:5e:00:53:", "00:00:5e:00:52:", "02:00:00:00:")
# A bare 12-hex run labelled as payload bytes is test data, not a MAC address,
# for example hex: "00ff10203040" in the LoRa coding vectors.
HEX_PAYLOAD_LABEL = re.compile(r"""(?i)\b(hex|payload|bytes)["']?\s*[:=]\s*["']$""")

# Private and link-local addresses. Documentation ranges (192.0.2.x,
# 198.51.100.x, 203.0.113.x, 2001:db8::) are fine.
PRIVATE_IPV4 = re.compile(
    r"(?<![0-9.])(10\.\d{1,3}\.\d{1,3}\.\d{1,3}|192\.168\.\d{1,3}\.\d{1,3}"
    r"|172\.(?:1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3}|169\.254\.\d{1,3}\.\d{1,3}|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d{1,3}\.\d{1,3})(?![0-9]|\.\d)"
)
PRIVATE_IPV6 = re.compile(r"(?<![0-9A-Fa-f:])(?:fe80|f[cd][0-9a-f]{2}):[0-9A-Fa-f:]*[0-9A-Fa-f]{1,4}(?![0-9A-Fa-f:])", re.I)
# Public (global unicast) IPv6 addresses, such as the DNS or router addresses an
# ISP hands out. The documentation range 2001:db8:: is fine.
GLOBAL_IPV6 = re.compile(r"(?<![0-9A-Fa-f:])[23][0-9a-f]{3}(?::[0-9a-f]{0,4}){3,7}(?![0-9A-Fa-f:])", re.I)
LOCAL_HOSTNAME = re.compile(r"\b([A-Za-z0-9][A-Za-z0-9-]*)\.local\b")
ALLOWED_LOCAL_HOSTS = {"example", "host", "hostname", "mac", "macbook", "router", "printer", "your-mac"}

# Serial port names: usbmodemflip_<NAME> carries the Flipper's own name;
# usbmodem<digits> is a hardware location id. Wildcards and placeholders pass.
FLIPPER_PORT = re.compile(r"usbmodemflip_([A-Za-z0-9._-]+)")
ALLOWED_FLIPPER_NAMES = {"name", "example", "xxxx", "yourname", "flipper"}
USB_PORT_ID = re.compile(r"usbmodem(?!flip)([0-9A-Za-z]{4,})")
ALLOWED_PORT_IDS = {"0000", "xxxx", "XXXX"}

# Wi-Fi network name assigned as a literal.
SSID_LITERAL = re.compile(r"""(?ix)\bssid["']?\s*[:=]\s*["']([^"'\n]+)["']""")
ALLOWED_SSID = re.compile(r"^(example|test|fake|sample|synthetic|my[- ]?network|your|network|ssid|<)", re.I)
# Made-up network names already used in the Flipper and Wi-Fi test fixtures,
# which stay in history. New fixtures should use names starting with Example.
ALLOWED_SSID_FIXTURES = {
    "A", "B", "P", "BE", "Lab", "Lab Network", "Lab WPA2", "Lab WPA3", "Old WPA",
    "Ancient", "Cafe", "Home", "Answer", "Radio", "Anywhere", "Elsewhere",
}

# Meshtastic node IDs as the apps show them. Real ones derive from a radio's
# MAC address or public key. Synthetic test nodes use !0000xxxx, and
# !ffffffff is broadcast.
NODE_ID = re.compile(r"(?<![0-9A-Za-z])!([0-9a-fA-F]{8})(?![0-9A-Za-z])")
ALLOWED_NODE_ID = re.compile(r"^(0000[0-9a-f]{4}|ffffffff)$")
DEVELOPMENT_TEAM = re.compile(r'DEVELOPMENT_TEAM(\[[^\]]*\])?"?\s*[:=]\s*"?([A-Z0-9]{10})"?')

# Files that are data or prose, where coordinates and node IDs are checked. Source code is excluded because numeric constants look like them.
DATA_EXTENSIONS = {".json", ".sigmf-meta", ".yaml", ".yml", ".plist", ".md", ".txt", ".csv", ".xml", ".toml", ".ini", ".cfg", ".conf"}
# Files that are never allowed.
FORBIDDEN_EXTENSIONS = {
    ".iq", ".cf32", ".cs16", ".cs8", ".cu8", ".raw", ".bin", ".dat", ".wav", ".sigmf",
    ".pcap", ".pcapng", ".cap", ".har", ".gpx", ".kml", ".kmz", ".nmea",
    ".crash", ".ips", ".diag", ".log", ".mobileconfig",
    ".p12", ".pfx", ".pem", ".key", ".cer", ".crt", ".provisionprofile", ".keychain", ".keychain-db",
    ".sqlite", ".sqlite3", ".db", ".env", ".xcuserstate",
}
# Files that are never allowed by name, whatever their content: the station
# location that satellite Doppler uses (SIGINTOrbit StationLocationStore).
FORBIDDEN_NAMES = {"station-location.json"}
# Images can show SSIDs, addresses or locations. Only the app's asset catalog
# may hold them; anything else is reviewed by hand and the path allowed here.
IMAGE_EXTENSIONS = {".png", ".jpg", ".jpeg", ".heic", ".gif", ".tiff", ".tif", ".bmp", ".webp"}
IMAGE_ALLOWED_PREFIXES = ("App/Assets.xcassets/",)
# core:recorder values of the synthetic generators: Tools/make_test_signal.py
# and Tools/sigint-synth (the SIGINTSynthesis module).
SYNTHETIC_RECORDERS = {
    "open-SIGINT-station Tools/make_test_signal.py",
    "open-SIGINT-station SIGINTSynthesis",
}
MAX_FILE_BYTES = 5 * 1024 * 1024
# Larger files reviewed by hand, each with the SHA-256 of what was reviewed.
# FreeDV's trained model: numbers only, made by Tools/vendor_freedv.py.
LARGE_FILES = {
    "Packages/OpenSIGINTKit/Sources/SIGINTFreeDV/Resources/rade-v2.weights":
        "4989e756c516230bf5341a68557dee0e746db39635dede0d06996e3fd200c9b2",
}
SKIP_CONTENT = {"LICENSE", "GPL-3.0-or-later.txt"}  # license texts, unchanged from their publishers
SELF_TEST_FILES = {"privacy_check.py", "test_privacy_check.py"}  # hold the example patterns they enforce


class Report:
    def __init__(self):
        self.problems = []

    def add(self, where, message):
        self.problems.append(f"{where}: {message}")


# MARK: - Git helpers

def git(*args, input_bytes=None):
    result = subprocess.run(["git", *args], input=input_bytes, capture_output=True, check=True)
    return result.stdout


def repo_root():
    return git("rev-parse", "--show-toplevel").decode().strip()


# The public business address for commercial licenses (COMMERCIAL-LICENSE.md).
# This exact address may appear in files; it is still refused as a commit
# email, and its domain or any other address there is still caught.
LICENSING_CONTACT = "licensing@kepler-ridge.com"

# The project's own public GitHub identity: the account name, its noreply
# email and links to its repositories. They are public by definition (they are
# in every link to the repository), so they are hidden from the blocklist
# match. A blocklisted term anywhere else, such as a home folder or a
# hostname, is still caught.
PUBLIC_IDENTITY = re.compile(
    r"283060031\+scotts-code@users\.noreply\.github\.com"
    r"|(?<![A-Za-z0-9_-])scotts-code(?![A-Za-z0-9_-])"
    r"|(?<![A-Za-z0-9._%+-])" + re.escape(LICENSING_CONTACT) + r"(?![A-Za-z0-9-]|\.[A-Za-z0-9])",
    re.I,
)


def blocklisted(blocklist, *texts):
    """True when any blocklisted term appears outside the public identity."""
    for text in texts:
        masked = PUBLIC_IDENTITY.sub(" ", text)
        if any(pattern.search(masked) for pattern in blocklist):
            return True
    return False


def load_blocklist(root):
    terms = []
    path = os.path.join(root, ".privacy-blocklist")
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            terms += f.read().splitlines()
    terms += os.environ.get("PRIVACY_BLOCKLIST", "").splitlines()
    terms = [t.strip() for t in terms if t.strip() and not t.strip().startswith("#")]
    patterns = []
    for t in terms:
        patterns.append(re.compile(r"(?<![A-Za-z0-9])" + re.escape(t) + r"(?![A-Za-z0-9])", re.I))
        # A MAC address in the blocklist also matches its other notations.
        if re.fullmatch(r"([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}|[0-9A-Fa-f]{12}|[0-9A-Fa-f]{4}(\.[0-9A-Fa-f]{4}){2}", t):
            low = re.sub(r"[^0-9A-Fa-f]", "", t).lower()
            for sep in (":", "-"):
                patterns.append(re.compile(re.escape(sep.join(low[i:i + 2] for i in range(0, 12, 2))), re.I))
            patterns.append(re.compile(re.escape(low), re.I))
            patterns.append(re.compile(re.escape(".".join(low[i:i + 4] for i in range(0, 12, 4))), re.I))
    return patterns


# MARK: - Checks

def check_email(where, email, report, role="email"):
    if role == "email" and email.lower() == LICENSING_CONTACT:
        return
    if not ALLOWED_EMAIL.match(email):
        report.add(where, f"{role} {email!r} is not a GitHub noreply address")


def check_identity(where, name, email, blocklist, report):
    check_email(where, email, report, "commit email")
    if blocklisted(blocklist, name, email):
        report.add(where, "commit name or email contains a blocklisted term")


def mac_allowed(text):
    """True for placeholder and documentation addresses, in any notation."""
    digits = re.sub(r"[^0-9a-f]", "", text.lower())
    norm = ":".join(digits[i:i + 2] for i in range(0, 12, 2))
    return norm in ALLOWED_MACS or norm.startswith(DOC_MAC_PREFIXES)


def check_network_identifiers(where, text, report):
    """MAC addresses, LAN and ISP addresses, hostnames, serial ports, SSIDs."""
    for rx in (MAC_SEP, MAC_DOT):
        for match in rx.finditer(text):
            if not mac_allowed(match.group(0)):
                report.add(where, f"MAC address {match.group(0)!r} (use 00:00:5e:00:53:xx in docs and tests)")
    for match in MAC_BARE.finditer(text):
        if mac_allowed(match.group(0)) or HEX_PAYLOAD_LABEL.search(text[max(0, match.start() - 24):match.start()]):
            continue
        report.add(where, f"possible MAC address without separators {match.group(0)!r}")
    for match in PRIVATE_IPV4.finditer(text):
        report.add(where, f"private network address {match.group(0)!r} (use 192.0.2.x in docs and tests)")
    for match in PRIVATE_IPV6.finditer(text):
        report.add(where, f"private IPv6 address {match.group(0)!r}")
    for match in GLOBAL_IPV6.finditer(text):
        if not match.group(0).lower().startswith("2001:db8"):
            report.add(where, f"public IPv6 address {match.group(0)!r} (use 2001:db8:: in docs and tests)")
    for match in LOCAL_HOSTNAME.finditer(text):
        if match.group(1).lower() not in ALLOWED_LOCAL_HOSTS:
            report.add(where, f"local hostname {match.group(0)!r}")
    for match in FLIPPER_PORT.finditer(text):
        if match.group(1).lower() not in ALLOWED_FLIPPER_NAMES:
            report.add(where, f"serial port {match.group(0)!r} carries a real device name")
    for match in USB_PORT_ID.finditer(text):
        if match.group(1) not in ALLOWED_PORT_IDS:
            report.add(where, f"serial port id {match.group(0)!r} is a hardware location id")
    for match in SSID_LITERAL.finditer(text):
        if match.group(1) not in ALLOWED_SSID_FIXTURES and not ALLOWED_SSID.match(match.group(1)) and "\\(" not in match.group(1) and "%" not in match.group(1):
            report.add(where, f"Wi-Fi network name literal {match.group(1)!r} (use ExampleNet)")


def check_text(where, text, blocklist, report, data_file):
    for match in EMAIL.finditer(text):
        check_email(where, match.group(0), report)
    for match in HOME_PATH.finditer(text):
        if match.group(1).lower() not in GENERIC_USERS:
            report.add(where, f"personal path {match.group(0)!r}")
    for match in DEVELOPMENT_TEAM.finditer(text):
        report.add(where, "Xcode DEVELOPMENT_TEAM is set; leave it empty in committed files")
    if blocklisted(blocklist, text):
        report.add(where, "contains a blocklisted term")
    check_network_identifiers(where, text, report)
    if data_file:
        for match in LOCATION_ASSIGNMENT.finditer(text):
            report.add(where, f"location field {match.group(1)!r} has a value")
        for match in COORDINATE_PAIR.finditer(text):
            lat, lon = float(match.group(1)), float(match.group(2))
            if abs(lat) <= 90 and abs(lon) <= 180 and (abs(lat) >= 1 or abs(lon) >= 1):
                report.add(where, f"looks like coordinates: {match.group(0)!r}")
        for match in NODE_ID.finditer(text):
            if not ALLOWED_NODE_ID.match(match.group(1).lower()):
                report.add(where, f"Meshtastic node ID {match.group(0)!r} (synthetic nodes use !0000xxxx)")


def walk_json(value, path, where, report):
    if isinstance(value, dict):
        for key, child in value.items():
            name = re.sub(r"[^a-z]", "", key.split(":")[-1].lower())
            if name in LOCATION_KEYS and child not in (None, "", [], {}):
                report.add(where, f"location field {key!r} at {path or '/'} has a value")
            walk_json(child, f"{path}/{key}", where, report)
    elif isinstance(value, list):
        for i, child in enumerate(value):
            walk_json(child, f"{path}[{i}]", where, report)


def extension(path):
    name = os.path.basename(path).lower()
    for ext in (".sigmf-meta", ".sigmf-data"):
        if name.endswith(ext):
            return ext
    return os.path.splitext(name)[1]


def check_file(path, data, all_paths, read, blocklist, report):
    ext = extension(path)
    name = os.path.basename(path).lower()
    if ext in FORBIDDEN_EXTENSIONS or name == ".env" or name.startswith(".env."):
        report.add(path, f"{ext or name} files may contain real signals, locations, secrets or identifiers and are never committed")
        return
    if name in FORBIDDEN_NAMES:
        report.add(path, f"{name} holds the station location and is never committed")
        return
    if ext in IMAGE_EXTENSIONS and not path.startswith(IMAGE_ALLOWED_PREFIXES):
        report.add(path, "images can show SSIDs, addresses or locations; review by hand, then allow the path in IMAGE_ALLOWED_PREFIXES in Tools/privacy_check.py")
        return
    if len(data) > MAX_FILE_BYTES and ext != ".sigmf-data" and LARGE_FILES.get(path) != hashlib.sha256(data).hexdigest():
        report.add(path, f"file is larger than {MAX_FILE_BYTES // (1024 * 1024)} MB")
    if ext == ".sigmf-data":
        meta = path[: -len(".sigmf-data")] + ".sigmf-meta"
        if meta not in all_paths:
            report.add(path, "SigMF data without its .sigmf-meta file")
            return
        try:
            recorder = json.loads(read(meta)).get("global", {}).get("core:recorder", "")
        except (ValueError, AttributeError):
            recorder = ""
        if recorder not in SYNTHETIC_RECORDERS:
            report.add(path, f"only synthetic recordings (core:recorder one of {sorted(SYNTHETIC_RECORDERS)}) may be committed")
        return
    if os.path.basename(path) in SKIP_CONTENT | SELF_TEST_FILES:
        return
    if b"\0" in data[:8192]:
        return  # other binary files, such as images
    text = data.decode("utf-8", errors="replace")
    check_text(path, text, blocklist, report, ext in DATA_EXTENSIONS)
    if ext in (".json", ".sigmf-meta"):
        try:
            walk_json(json.loads(text), "", path, report)
        except ValueError:
            if ext == ".sigmf-meta":
                report.add(path, "not valid JSON")


def check_files(paths, read, blocklist, report):
    all_paths = set(paths)
    for path in paths:
        check_file(path, read(path), all_paths, read, blocklist, report)


def check_message(where, message, blocklist, report):
    for match in re.finditer(r"(?im)^[A-Za-z-]+-by:\s*(.*?)\s*<([^>]+)>", message):
        check_identity(where, match.group(1), match.group(2), blocklist, report)
    for match in EMAIL.finditer(message):
        check_email(where, match.group(0), report)
    if blocklisted(blocklist, message):
        report.add(where, "commit message contains a blocklisted term")
    check_network_identifiers(where, message, report)


def forbidden_name(name):
    ext = extension(name)
    base = os.path.basename(name).lower()
    return (ext in FORBIDDEN_EXTENSIONS or base == ".env" or base.startswith(".env.") or base in FORBIDDEN_NAMES
            or (ext in IMAGE_EXTENSIONS and not name.startswith(IMAGE_ALLOWED_PREFIXES)))


def check_history(blocklist, report):
    """Checks every commit: identities, messages, and every added line, so a
    file that was added and later deleted is still caught."""
    log = git("log", "--all", "--format=%H%x00%an%x00%ae%x00%cn%x00%ce%x00%B%x01").decode("utf-8", "replace")
    for record in log.split("\x01"):
        record = record.strip("\n")
        if not record:
            continue
        sha, author, author_email, committer, committer_email, message = record.split("\x00", 5)
        where = f"commit {sha[:10]}"
        check_identity(where, author, author_email, blocklist, report)
        check_identity(where, committer, committer_email, blocklist, report)
        check_message(where, message, blocklist, report)
        diff = git("show", "--format=", "--unified=0", "--no-color", "--no-ext-diff", sha).decode("utf-8", "replace")
        current = None
        for line in diff.splitlines():
            if line.startswith("+++ "):
                current = line[6:] if line.startswith("+++ b/") else None
            elif line.startswith("+") and current and os.path.basename(current) not in SKIP_CONTENT | SELF_TEST_FILES:
                if forbidden_name(current) or extension(current) in IMAGE_EXTENSIONS:
                    continue  # reported by name below
                check_text(f"{where} {current}", line[1:], blocklist, report, extension(current) in DATA_EXTENSIONS)
        for name in git("show", "--format=", "--name-only", "--diff-filter=A", sha).decode().splitlines():
            if forbidden_name(name):
                report.add(f"{where} {name}", "forbidden file type was committed (it stays in history)")


# MARK: - Entry point

def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--staged", action="store_true")
    mode.add_argument("--commit-msg", metavar="FILE")
    mode.add_argument("--all", action="store_true")
    parser.add_argument("--history", action="store_true", help="with --all, also check every commit")
    args = parser.parse_args()

    root = repo_root()
    os.chdir(root)
    blocklist = load_blocklist(root)
    report = Report()

    if args.staged:
        for var in ("GIT_AUTHOR_IDENT", "GIT_COMMITTER_IDENT"):
            ident = git("var", var).decode().strip()
            match = re.match(r"(.*) <([^>]*)>", ident)
            if match:
                check_identity("your git identity", match.group(1), match.group(2), blocklist, report)
        paths = git("diff", "--cached", "--name-only", "--diff-filter=ACMR", "-z").decode().split("\0")
        paths = [p for p in paths if p]
        everything = set(git("ls-files", "-z").decode().split("\0"))
        read = lambda p: git("show", f":{p}")  # noqa: E731  staged content
        all_paths = everything | set(paths)
        for path in paths:
            check_file(path, read(path), all_paths, read, blocklist, report)
    elif args.commit_msg:
        with open(args.commit_msg, encoding="utf-8", errors="replace") as f:
            message = "\n".join(l for l in f.read().splitlines() if not l.startswith("#"))
        check_message("commit message", message, blocklist, report)
    else:
        paths = [p for p in git("ls-files", "-z").decode().split("\0") if p and os.path.isfile(p)]

        def read(p):
            with open(p, "rb") as f:
                return f.read()

        check_files(paths, read, blocklist, report)
        if args.history:
            if os.path.exists(os.path.join(root, ".git", "shallow")):
                print("Note: shallow clone; the history check covers only the commits present.", file=sys.stderr)
            if subprocess.run(["git", "rev-parse", "--verify", "-q", "HEAD"], capture_output=True).returncode == 0:
                check_history(blocklist, report)

    if report.problems:
        print("Privacy check FAILED. Personal information must not be committed:\n", file=sys.stderr)
        for problem in sorted(set(report.problems)):
            print(f"  - {problem}", file=sys.stderr)
        print(
            "\nFix the files above (see CONTRIBUTING.md, 'Privacy'). To set a noreply email:\n"
            "  git config user.email 12345678+your-username@users.noreply.github.com",
            file=sys.stderr,
        )
        return 1
    if not blocklist:
        print("Privacy check passed (no private blocklist found; names and device addresses are not checked).")
    else:
        print(f"Privacy check passed ({len(blocklist)} private patterns checked).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
