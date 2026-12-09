# Contributing to open-SIGINT-station

Thanks for helping. This project is meant to be read and learned from, so
clear code and clear explanations matter as much as features.

## Ground rules

- **Receive only.** Do not add any transmit capability.
- **Respect the privacy blocklist.** Nothing may demodulate or record a band
  or mode on the blocklist, and no change may turn the blocklist off by
  default.
- **Externals first.** Measurements come before identification. A new
  measurement must report its uncertainty, derived from the receiver and
  antenna profiles, and a reason when it cannot be made.
- **Never commit proprietary code.** Vendor SDR libraries such as the SDRplay
  API, their headers and their binaries stay out of the repository.

## Privacy

This project is built in public, so nothing personal may be committed. A
privacy check (`Tools/privacy_check.py`) runs on every commit through git
hooks, and again in CI on every push and pull request, where it cannot be
skipped. It blocks:

- commit emails that are not GitHub noreply addresses, including in
  `Co-authored-by` trailers
- locations: latitude, longitude, altitude, grid locators and similar fields
  in data files, SigMF `core:geolocation`, coordinate pairs, and GPS tracks
- home-directory paths, Xcode development team IDs and email addresses
- MAC addresses, such as Wi-Fi BSSIDs, and Meshtastic node IDs in data and
  documentation files (synthetic test nodes use `!0000xxxx`; Meshtastic
  positions count as locations)
- real recordings and captures: only synthetic samples made by
  `Tools/make_test_signal.py` or `Tools/sigint-synth` may be committed
- any term in your private blocklist

Set up once after cloning:

```
git config user.email 12345678+your-username@users.noreply.github.com
Tools/install-git-hooks.sh
```

Then list your name, callsign, usernames, street, town and network names in
`.privacy-blocklist` at the repository root. That file is git-ignored. In CI
the same list comes from the `PRIVACY_BLOCKLIST` repository secret.

Your receiver and antenna profiles, workspaces, signal logs and recordings
are git-ignored, because they hold locations and serial numbers. Keep them
that way.

## Licensing your contribution

By submitting a contribution you agree that it is licensed under the GNU GPL
version 3 together with the additional permission in
[LICENSE-EXCEPTION.md](LICENSE-EXCEPTION.md), and that you have the right to
license it that way.

Sign off each commit to certify the
[Developer Certificate of Origin](https://developercertificate.org/):

```
git commit -s
```

### Third-party code

If you add code from another project:

1. Check that its licence is compatible with GPLv3.
2. Keep it in its own directory with its licence file.
3. Add a row to [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) in the same
   pull request.

### Driver isolation

The vendor library exception covers only code written for this project.
Third-party GPL code (for example rtl_433 or rxx_lora) does not carry it.
So code that loads a vendor SDR library lives in its own driver component,
which must not link against or include third-party GPL code. It passes IQ
samples to the rest of the app through the app's source interface.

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
