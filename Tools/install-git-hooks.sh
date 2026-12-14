#!/bin/sh
# open-SIGINT-station: turn on the privacy hooks in this clone. Run once after cloning.
set -e
cd "$(git rev-parse --show-toplevel)"
chmod +x .githooks/*
git config core.hooksPath .githooks
[ -f .privacy-blocklist ] || cat > .privacy-blocklist <<'LIST'
# Private terms that must never appear in the repository: one per line.
# This file is git-ignored and never committed. Examples of what to list:
# your full name, callsign, usernames, street, town, Wi-Fi network names,
# your personal email addresses, and the MAC addresses of your devices (any
# notation; the check matches all of them).
LIST
echo "Privacy hooks are on. Add your private terms to .privacy-blocklist."
