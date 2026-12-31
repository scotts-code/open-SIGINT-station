#!/usr/bin/env python3
# open-SIGINT-station: self-test for Tools/privacy_check.py. Run: python3 Tools/test_privacy_check.py
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# Test values are built from pieces, so this file would not trip the check it
# tests even if the check did not skip it.
import importlib.util
import json
import os
import re
import sys

here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("pc", os.path.join(here, "privacy_check.py"))
pc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pc)

HEX = "a1b2c3d4e5f6"
MAC_COLON = ":".join(HEX[i:i + 2] for i in range(0, 12, 2))
MAC_DASH = "-".join(HEX[i:i + 2] for i in range(0, 12, 2))
MAC_DOT = ".".join(HEX[i:i + 4] for i in range(0, 12, 4))
PRIV = ".".join(["192", "168", "1", "23"])
PRIV10 = ".".join(["10", "0", "0", "7"])
PRIV172 = ".".join(["172", "20", "4", "9"])
LINK_LOCAL6 = "fe" + "80::1c2a:3b4d"
ULA6 = "fd" + "12:3456:789a::1"
USER = "/Us" + "ers/" + "scott"
FLIP = "/dev/cu.usbmodem" + "flip_" + "Scottie" + "1"
PORT = "/dev/cu.usbmodem" + "14101"
V6 = ":".join(["2600", "4040", "2db0", "cc00"]) + "::1"
NODE = "!" + "a1b2" + "c3d4"
EMAIL = "me@" + "gmail.com"
FIRST = "sco" + "tts"  # a blocklisted word that is also part of the account name
ACCOUNT = FIRST + "-code"
ACCOUNT_EMAIL = "283060031+" + ACCOUNT + "@users.noreply.github.com"


CONTACT = pc.LICENSING_CONTACT
DOMAIN = CONTACT.split("@")[1]


def meta(recorder, extra=None):
    doc = {"global": {"core:datatype": "cf32_le", "core:sample_rate": 2048000, "core:recorder": recorder},
           "captures": [{"core:sample_start": 0, "core:frequency": 433920000}], "annotations": []}
    doc["global"].update(extra or {})
    return json.dumps(doc, indent=2)


def run(path, text, blocklist=(), others=None):
    """Checks one file. others maps extra paths to their text, for SigMF pairs."""
    files = {path: text, **(others or {})}
    report = pc.Report()
    read = lambda p: files[p].encode()  # noqa: E731
    pc.check_file(path, text.encode(), set(files), read, [re.compile(b, re.I) for b in blocklist], report)
    return report.problems


def blocklist_run(path, text, terms):
    """Checks with the real blocklist loader, so MAC notations are expanded."""
    os.environ["PRIVACY_BLOCKLIST"] = "\n".join(terms)
    try:
        patterns = pc.load_blocklist("/nonexistent")
    finally:
        del os.environ["PRIVACY_BLOCKLIST"]
    report = pc.Report()
    pc.check_file(path, text.encode(), {path}, lambda p: text.encode(), patterns, report)
    return report.problems


def identity(name, email, terms):
    os.environ["PRIVACY_BLOCKLIST"] = "\n".join(terms)
    try:
        patterns = pc.load_blocklist("/nonexistent")
    finally:
        del os.environ["PRIVACY_BLOCKLIST"]
    report = pc.Report()
    pc.check_identity("id", name, email, patterns, report)
    return report.problems


def message(text):
    report = pc.Report()
    pc.check_message("msg", text, [], report)
    return report.problems


def expect(label, problems, bad):
    ok = bool(problems) == bad
    print(("PASS " if ok else "FAIL ") + label + ("" if ok else f"  -> {problems}"))
    return ok


SYNTH = "open-SIGINT-station SIGINTSynthesis"

results = [
    # MAC addresses: every notation, every text file including source.
    expect("mac colon in doc", run("a.md", f"ap {MAC_COLON}"), True),
    expect("mac dash in swift", run("Sources/X.swift", f'let b = "{MAC_DASH}"'), True),
    expect("mac dotted", run("a.txt", MAC_DOT), True),
    expect("mac bare", run("a.txt", HEX), True),
    expect("mac bare in swift", run("Sources/X.swift", f'let b = "{HEX.upper()}"'), True),
    expect("mac placeholders ok", run("a.md", "ff:ff:ff:ff:ff:ff and 00:00:5e:00:53:01"), False),
    expect("doc mac in other notations ok", run("a.md", "aabb.ccdd.eeff, 00005e005301, 0000.5e00.5302"), False),
    expect("synthetic fixture mac ok", run("Tests/T.swift", "02:00:00:00:00:0a and 02-00-00-00-00-0A"), False),
    expect("random local mac flagged", run("Tests/T.swift", "02:" + MAC_COLON[3:]), True),
    expect("hex payload vector ok", run("Tests/L.swift", 'Vector(hex: "00ff10203040", sf: 12)'), False),
    expect("uuid not flagged", run("a.md", "123e4567-e89b-12d3-a456-426614174000"), False),
    expect("git sha not flagged", run("a.md", "3a7bd3e2360a3d29eea436fcfb7e44c735d117c4"), False),
    expect("all-digit number not flagged", run("a.md", "433920000123"), False),
    expect("hex color not flagged", run("icon.svg", '<path fill="#a1b2c3" d="M10.5 3.25 L12 4"/>'), False),
    # Network addresses.
    expect("private ip 192.168", run("a.md", f"gateway {PRIV}"), True),
    expect("private ip 10", run("a.md", PRIV10), True),
    expect("private ip 172.16/12", run("Sources/X.swift", f'let h = "{PRIV172}"'), True),
    expect("version number not an ip", run("a.md", "macOS 10.15.7.1234"), False),
    expect("link-local ipv6", run("a.md", LINK_LOCAL6), True),
    expect("ula ipv6", run("a.md", ULA6), True),
    expect("public ipv6", run("a.md", f"dns {V6}"), True),
    expect("doc ipv6 ok", run("a.md", "dns 2001:db8::53"), False),
    expect("doc ip ok", run("a.md", "gateway 192.0.2.1"), False),
    expect("timestamp not ipv6", run("a.json", '{"core:datetime": "2026-12-14T04:50:56Z"}'), False),
    # Hosts, serial ports, SSIDs.
    expect("local host", run("a.md", "Scotts-Mac" + ".local"), True),
    expect("generic local host ok", run("a.md", "ssh your-mac.local"), False),
    expect("flipper name", run("a.md", FLIP), True),
    expect("flipper wildcard ok", run("Sources/F.swift", 'let p = "/dev/cu.usbmodemflip_"\n// /dev/cu.usbmodemflip_*'), False),
    expect("usb port id", run("a.md", PORT), True),
    expect("ssid literal", run("Tests/T.swift", 'beacon(ssid: "HomeWifi5G")'), True),
    expect("ssid example ok", run("Tests/T.swift", 'beacon(ssid: "ExampleNet")'), False),
    expect("ssid fixture name ok", run("Tests/T.swift", 'beacon(ssid: "Lab WPA2")'), False),
    expect("ssid variable ok", run("Sources/T.swift", "let ssid: String? = ap.ssid"), False),
    # Home paths, emails, team ids.
    expect("home path", run("a.md", USER + "/x"), True),
    expect("generic home ok", run("a.md", "/Users/you/x"), False),
    expect("email", run("a.md", EMAIL), True),
    expect("noreply ok", run("a.md", "1+x@users.noreply.github.com"), False),
    expect("retina image name ok", run("a.json", '{"filename": "icon_16x16@2x.png"}'), False),
    expect("development team", run("project.pbxproj", "DEVELOPMENT_TEAM = " + "AB12CD34EF;"), True),
    # Blocklist.
    expect("blocklist term", blocklist_run("a.md", "made by Jane Q", ["jane q"]), True),
    expect("blocklist mac other notation", blocklist_run("a.md", MAC_DOT, [MAC_COLON]), True),
    expect("blocklist mac bare", blocklist_run("Sources/X.swift", HEX.upper(), [MAC_DASH]), True),
    # The licensing contact passes as that exact address in a file only.
    expect("licensing contact ok", run("a.md", "Write to " + CONTACT + "."), False),
    expect("licensing contact with blocklisted domain ok", blocklist_run("a.md", "Write to " + CONTACT + ".", [DOMAIN.split(".")[0], DOMAIN]), False),
    expect("other address at that domain caught", run("a.md", "someone@" + DOMAIN), True),
    expect("longer address caught", run("a.md", "x." + CONTACT), True),
    expect("blocklisted domain alone caught", blocklist_run("a.md", "see " + DOMAIN, [DOMAIN.split(".")[0]]), True),
    expect("licensing contact as commit email caught", identity(ACCOUNT, CONTACT, []), True),
    # The public account name, its noreply email and repo links pass the
    # blocklist; the same word anywhere else is still caught.
    expect("public account email ok", identity(ACCOUNT, ACCOUNT_EMAIL, [FIRST]), False),
    expect("public repo link ok", blocklist_run("Sources/S.swift", f'URL(string: "https://github.com/{ACCOUNT}/open-SIGINT-station")', [FIRST]), False),
    expect("signed-off-by account ok", blocklist_run("a.md", f"Signed-off-by: {ACCOUNT} <{ACCOUNT_EMAIL}>", [FIRST]), False),
    expect("blocklisted word in home path", blocklist_run("a.md", f"/Users/{FIRST}/Desktop", [FIRST]), True),
    expect("blocklisted word in hostname", blocklist_run("a.md", f"{FIRST}-Mac", [FIRST]), True),
    expect("blocklisted word beside account", blocklist_run("a.md", f"{ACCOUNT} by {FIRST}", [FIRST]), True),
    expect("other account name caught", blocklist_run("a.md", f"github.com/{FIRST}-x", [FIRST]), True),
    expect("other name with account email caught", identity(FIRST + " Q", ACCOUNT_EMAIL, [FIRST]), True),
    # Locations, kept from the SIGINT rules: data files only.
    expect("latitude field", run("a.json", '{"latitude": 51.5}'), True),
    expect("sigmf geolocation", run("x.sigmf-meta", meta(SYNTH, {"core:geolocation": {"type": "Point", "coordinates": [1.5, 2.5]}})), True),
    expect("coordinate pair in doc", run("a.md", "at 51.50722, -0.12750"), True),
    expect("coordinates in swift not checked", run("Sources/X.swift", "let k = 51.50722, -0.12750"), False),
    expect("grid locator", run("a.yaml", "gridsquare: IO91wm"), True),
    expect("null location ok", run("a.json", '{"latitude": null}'), False),
    expect("sample rate not coordinates", run("a.json", '{"core:sample_rate": 2048000.0, "core:frequency": 433.920}'), False),
    # Meshtastic.
    expect("meshtastic node id", run("a.md", f"from {NODE}"), True),
    expect("synthetic node id ok", run("a.md", "from !0000abcd to !ffffffff"), False),
    expect("meshtastic position", run("a.json", '{"latitude_i": 515072200}'), True),
    # Recordings and forbidden files.
    expect("synthetic sigmf ok", run("Samples/s.sigmf-data", "x", others={"Samples/s.sigmf-meta": meta(SYNTH)}), False),
    expect("make_test_signal sigmf ok", run("Samples/s.sigmf-data", "x", others={"Samples/s.sigmf-meta": meta("open-SIGINT-station Tools/make_test_signal.py")}), False),
    expect("real sigmf", run("Samples/r.sigmf-data", "x", others={"Samples/r.sigmf-meta": meta("SDR++")}), True),
    expect("sigmf data without meta", run("Samples/r.sigmf-data", "x"), True),
    expect("raw iq file", run("cap.cu8", "x"), True),
    expect("gpx track", run("t.gpx", "x"), True),
    expect("pcap file", run("cap.pcap", "x"), True),
    expect("har file", run("net.har", "x"), True),
    expect("log file", run("run.log", "x"), True),
    expect("crash report", run("a.ips", "x"), True),
    expect("private key", run("id.key", "x"), True),
    expect("certificate", run("a.pem", "x"), True),
    expect("database", run("cache.sqlite", "x"), True),
    expect("env file", run(".env", "x"), True),
    expect("station location file", run("Station/station-location.json", "{}"), True),
    expect("station location file, any folder", run("station-location.json", '{"heightMeters": 0}'), True),
    expect("env variant", run("config/.env.local", "x"), True),
    expect("png outside assets", run("Docs/shot.png", "x"), True),
    expect("png in assets ok", run("App/Assets.xcassets/AppIcon.appiconset/icon_16x16.png", "x"), False),
    expect("large file", run("model.weights", "\0" * 5_300_000), True),
    expect("reviewed large file, changed", run("Packages/OpenSIGINTKit/Sources/SIGINTFreeDV/Resources/rade-v2.weights", "\0" * 5_300_000), True),
    expect("svg ok", run("Docs/icons/a.svg", "<svg/>"), False),
    # Commit messages.
    expect("message mac", message(f"Fix the scan of {MAC_COLON}"), True),
    expect("message private ip", message(f"Talk to {PRIV}"), True),
    expect("message co-author email", message("x\n\nCo-authored-by: A <" + EMAIL + ">"), True),
    expect("message noreply ok", message("x\n\nCo-Authored-By: Claude <noreply@anthropic.com>"), False),
    # The checker skips itself and this file.
    expect("skips privacy_check.py", run("Tools/privacy_check.py", f"{MAC_COLON} {PRIV}"), False),
    expect("skips test_privacy_check.py", run("Tools/test_privacy_check.py", f"{MAC_COLON} {PRIV}"), False),
]
print(f"\n{sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)
