#!/usr/bin/env python3
# open-SIGINT-station: contributor check for pull requests.
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Fails a pull request whose commits come from anyone who has not signed
the Contributor Assignment Agreement.

The project owner keeps the whole copyright (see CONTRIBUTING.md,
"Copyright and outside contributions"). A pull request passes only when:

  * the pull request was opened by the owner or a listed signer,
  * every commit's author is the owner, a listed signer, or an AI coding
    tool on the allow list (its commits are made for whoever directs it), and
  * every Co-authored-by trailer names the owner, a listed signer, or an
    AI coding tool on the allow list (tools are not copyright holders).

Signers are the GitHub logins in .github/contributor-agreements.txt.

In CI it reads the pull request through the GitHub API with gh:

  python3 Tools/contributor_check.py --repo OWNER/NAME --pr NUMBER

For tests, pass the data directly:

  python3 Tools/contributor_check.py --owner LOGIN --pr-author LOGIN \\
      --commits-json FILE
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SIGNERS_FILE = ROOT / ".github" / "contributor-agreements.txt"

# Addresses of AI coding tools, as commit author or co-author. A tool is not
# an author in the copyright sense, so it does not add a copyright holder.
# The pull request itself must still be opened by the owner or a signer.
AI_COAUTHOR_EMAILS = {
    "noreply@anthropic.com",
}

TRAILER = re.compile(r"^co-authored-by:\s*(?P<name>.*?)\s*<(?P<email>[^>]+)>\s*$",
                     re.IGNORECASE | re.MULTILINE)
NOREPLY = re.compile(r"^(?:\d+\+)?(?P<login>[A-Za-z0-9-]+)@users\.noreply\.github\.com$",
                     re.IGNORECASE)


def read_signers(path: Path = SIGNERS_FILE) -> set[str]:
    if not path.exists():
        return set()
    logins = set()
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            logins.add(line.lower())
    return logins


def login_from_email(email: str) -> str | None:
    match = NOREPLY.match(email.strip())
    return match.group("login").lower() if match else None


def check(owner: str, pr_author: str, commits: list[dict],
          signers: set[str]) -> list[str]:
    """Returns one problem per line; an empty list means the check passes."""
    allowed = {owner.lower()} | signers
    problems = []

    if pr_author.lower() not in allowed:
        problems.append(f"pull request opened by @{pr_author}, who has not "
                        "signed CONTRIBUTOR-AGREEMENT.md")

    for item in commits:
        sha = (item.get("sha") or "")[:7]
        commit = item.get("commit") or {}
        author_email = ((commit.get("author") or {}).get("email") or "").strip()
        account = (item.get("author") or {}).get("login")
        login = (account or login_from_email(author_email) or "").lower()
        if author_email.lower() in AI_COAUTHOR_EMAILS:
            continue  # an AI coding tool working for the owner, not an author
        if login not in allowed:
            who = f"@{account}" if account else "an author with no linked GitHub account"
            problems.append(f"commit {sha}: written by {who}, who has not signed "
                            "CONTRIBUTOR-AGREEMENT.md")

        for trailer in TRAILER.finditer(commit.get("message") or ""):
            email = trailer.group("email").strip().lower()
            if email in AI_COAUTHOR_EMAILS:
                continue
            co_login = login_from_email(email)
            if co_login and co_login in allowed:
                continue
            problems.append(f"commit {sha}: Co-authored-by {trailer.group('name')!r} "
                            "is not the owner or a listed signer")
    return problems


def gh_json(path: str):
    result = subprocess.run(["gh", "api", path], check=True,
                            capture_output=True, text=True)
    return json.loads(result.stdout)


def fetch(repo: str, number: int) -> tuple[str, str, list[dict]]:
    pull = gh_json(f"repos/{repo}/pulls/{number}")
    commits, page = [], 1
    while True:
        batch = gh_json(f"repos/{repo}/pulls/{number}/commits?per_page=100&page={page}")
        commits.extend(batch)
        if len(batch) < 100:
            break
        page += 1
    owner = pull["base"]["repo"]["owner"]["login"]
    return owner, pull["user"]["login"], commits


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--repo", help="OWNER/NAME, to read the pull request with gh")
    parser.add_argument("--pr", type=int, help="pull request number")
    parser.add_argument("--owner", help="repository owner login (tests)")
    parser.add_argument("--pr-author", help="pull request author login (tests)")
    parser.add_argument("--commits-json", type=Path,
                        help="the pull request's commits as the GitHub API returns them (tests)")
    parser.add_argument("--signers", type=Path, default=SIGNERS_FILE,
                        help="signer list (default: .github/contributor-agreements.txt)")
    args = parser.parse_args(argv)

    if args.repo and args.pr:
        owner, pr_author, commits = fetch(args.repo, args.pr)
    elif args.owner and args.pr_author and args.commits_json:
        owner, pr_author = args.owner, args.pr_author
        commits = json.loads(args.commits_json.read_text(encoding="utf-8"))
    else:
        parser.error("give --repo and --pr, or --owner, --pr-author and --commits-json")

    problems = check(owner, pr_author, commits, read_signers(args.signers))
    if problems:
        print("Contributor check failed. See CONTRIBUTING.md, "
              "\"Copyright and outside contributions\":")
        for problem in problems:
            print(f"  - {problem}")
        return 1
    print(f"Contributor check passed ({len(commits)} commits).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
