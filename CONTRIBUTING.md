# Contributing to open-SIGINT-station

Thanks for helping. This project is meant to be read and learned from, so
clear code and clear explanations matter as much as features.

## Ground rules

- **Receive only.** Do not add any transmit capability.
- **Respect the privacy blocklist.** Nothing may decode, record or play
  audio from a band or mode on the blocklist, and no change may turn the blocklist off by
  default.
- **Externals first.** Measurements come before identification. A new
  measurement must report its uncertainty, derived from the receiver and
  antenna profiles, and a reason when it cannot be made.
- **Never commit proprietary code.** Vendor SDR libraries such as the SDRplay
  API, their headers and their binaries stay out of the repository.

## Privacy

This project is built in public, so nothing personal may be committed. A
privacy check (`Tools/privacy_check.py`) runs on every commit and push through
git hooks, and again in CI on every push and pull request, where it cannot be
skipped. Its self-test, `Tools/test_privacy_check.py`, runs first in CI.

In every text file, source code included, it blocks:

- commit emails that are not GitHub noreply addresses, including in
  `Co-authored-by` trailers
- home-directory paths, Xcode development team IDs and email addresses
- MAC addresses, such as Wi-Fi BSSIDs, in any notation: `aa:bb:cc:dd:ee:ff`,
  `aa-bb-cc-dd-ee-ff`, `aabb.ccdd.eeff` and bare `aabbccddeeff`
- private network addresses (`10.x`, `172.16-31.x`, `192.168.x`,
  `169.254.x`, `100.64-127.x`, IPv6 `fe80::`, `fc00::`, `fd00::`) and
  public IPv6 addresses such as an ISP hands out
- Bonjour hostnames ending in `.local`, Flipper serial ports that carry the
  device's name (`usbmodemflip_<name>`), USB port location ids
  (`usbmodem<digits>`), and Wi-Fi network names written as literals
  (`ssid: "<name>"`)
- any term in your private blocklist; a MAC address in the list is matched in
  every notation. The project's own public GitHub account name, its noreply
  email and repository links are not matched, because they are public anyway;
  the same word anywhere else (a home folder, a hostname) still is

In data and documentation files (JSON, SigMF metadata, YAML, Markdown and so
on) it also blocks:

- locations: latitude, longitude, altitude, grid locators and similar fields,
  SigMF `core:geolocation`, and coordinate pairs
- Meshtastic node IDs (synthetic test nodes use `!0000xxxx`; Meshtastic
  positions count as locations)

These files are never allowed:

- real recordings and captures: only synthetic samples made by
  `Tools/make_test_signal.py` or `Tools/sigint-synth` may be committed
- packet captures, HAR files and GPS tracks
- logs, crash reports, keys, certificates, provisioning profiles, databases
  and `.env` files
- images outside `App/Assets.xcassets`, because a screenshot can show a
  network name, an address or a location. Review one by hand first, then
  allow its folder in `IMAGE_ALLOWED_PREFIXES` in the script.

### Test values

Use these in docs, tests and fixtures; the check allows them:

| Kind | Use |
|------|-----|
| MAC address | `00:00:5e:00:53:xx` (RFC 7042) or `02:00:00:00:00:xx` |
| IPv4 address | `192.0.2.x`, `198.51.100.x`, `203.0.113.x` |
| IPv6 address | `2001:db8::` |
| Wi-Fi network name | names starting with `Example` or `Test` |
| Meshtastic node | `!0000xxxx` |
| Flipper port | `usbmodemflip_*` |

A short list of made-up network names already in the Flipper tests (such as
`Lab WPA2` and `Cafe`) is allowed by name, because they stay in history. A
12-character hex string labelled `hex:`, `payload:` or `bytes:` is treated as
test data, not a MAC address.

When you change a rule, add a case to `Tools/test_privacy_check.py`, run it,
then run the full check:

```
python3 Tools/test_privacy_check.py
python3 Tools/privacy_check.py --all --history
```

Set up once after cloning:

```
git config user.email 12345678+your-username@users.noreply.github.com
Tools/install-git-hooks.sh
```

Then list your name, callsign, usernames, street, town, network names and the
MAC addresses of your devices in `.privacy-blocklist` at the repository root.
That file is git-ignored. In CI the same list comes from the
`PRIVACY_BLOCKLIST` repository secret.

Hooks are local. CI is the backstop, and on a public repository it runs after
the push, so install the hooks before your first commit.

CI runs the privacy check on every push to any branch, so a commit can pass it
before the same commit goes to `main`. The macOS build and the Linux tests run
for pull requests and for `main` only, to keep the slow macOS runners free.
Open a pull request (a draft is fine) when a change touches Swift code, so the
build runs on it before it reaches `main`.

Your receiver and antenna profiles, workspaces, signal logs and recordings
are git-ignored, because they hold locations and serial numbers. Keep them
that way.

## Copyright and outside contributions

The project owner holds the copyright in open-SIGINT-station and intends to
keep it whole. That keeps open the option of releasing the code, or parts
of it, under other terms later (for example a separately licensed edition).
A contribution from anyone else would add a second copyright holder whose
agreement those terms would need. So:

1. **Outside code and text are not accepted by default.** Bug reports,
   feature ideas and test results are welcome as issues. Describe the change
   in your own words rather than pasting code or documentation you want
   included, so it can be written fresh.
2. **If the owner invites a contribution,** you must first sign the
   [Contributor Assignment Agreement](CONTRIBUTOR-AGREEMENT.md), which
   transfers your copyright in the contribution to the owner and licenses it
   back to you. Your GitHub login is then added to
   [`.github/contributor-agreements.txt`](.github/contributor-agreements.txt).
3. **CI enforces this.** The "Contributor check" job fails a pull request
   when it was opened by, or has a commit or human `Co-authored-by` trailer
   from, anyone other than the owner or a listed signer. Commits and trailers
   from AI coding tools (for example `noreply@anthropic.com`) are allowed on
   the owner's pull requests: those tools are not copyright holders.

Everything merged is released under the
[PolyForm Noncommercial License 1.0.0](LICENSE), and may also be released
under [commercial licenses](COMMERCIAL-LICENSE.md). The teaching guide in
`Docs/teaching/` is released under [CC BY-NC 4.0](Docs/teaching/LICENSE.md), and
may also be released under commercial licenses.

This policy records a design decision; it is not legal advice.

### Third-party code

If you add code from another project:

1. Ask the owner first. Prefer writing the code from a published
   description or specification, as the LoRa and Meshtastic decoders were.
   Permissively licensed code (MIT, BSD, Apache 2.0) can be used.
2. Check that its license allows both noncommercial and paid versions. GPL and
   AGPL code, and code, data or models licensed for noncommercial use only,
   cannot be built in. A GPL program can still be run as a separate program
   that the user installs, as nrsc5 is.
3. Keep it in its own directory with its license file.
4. Add a row to [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) in the same
   pull request.

### Driver isolation

Code that loads a vendor SDR library lives in its own driver component. It
passes IQ samples to the rest of the app through the app's source interface,
so a build without the vendor's library still works. The library itself is
never included.

## Making a change

1. Open an issue first for anything larger than a small fix, so the approach
   can be agreed.
2. Branch from `main` and keep each pull request to one change.
3. Make sure the project builds and the tests pass on macOS.
4. Explain in the pull request what changed and how you tested it. For signal
   processing changes, say which recording or live signal you checked it
   against.

## Code style

- Swift: follow the Swift API Design Guidelines.
- C++: C++20, no exceptions across the Swift boundary.
- Comments explain the *why*, and the signal-processing maths where it is not
  obvious. Cite a source for any formula or constant.

## Sample recordings

Recordings go in SigMF format with complete metadata, including the receiver
and antenna profile. Do not submit recordings that contain the content of
private communications.
