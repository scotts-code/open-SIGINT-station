#!/usr/bin/env python3
# open-SIGINT-station: self-test for Tools/contributor_check.py.
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Runs the contributor check against made-up pull requests.

  python3 Tools/test_contributor_check.py
"""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from contributor_check import check, login_from_email, read_signers  # noqa: E402

OWNER = "example-owner"
OWNER_EMAIL = "12345678+example-owner@users.noreply.github.com"


def commit(login=OWNER, email=OWNER_EMAIL, message="Change something", sha="abcdef1234"):
    return {
        "sha": sha,
        "author": {"login": login} if login else None,
        "commit": {"author": {"email": email}, "message": message},
    }


class ContributorCheckTests(unittest.TestCase):
    def test_owner_only_passes(self):
        self.assertEqual(check(OWNER, OWNER, [commit()], set()), [])

    def test_owner_login_case_does_not_matter(self):
        self.assertEqual(check("Example-Owner", OWNER, [commit()], set()), [])

    def test_ai_coauthor_passes(self):
        message = "Change\n\nCo-Authored-By: Claude <noreply@anthropic.com>\n"
        self.assertEqual(check(OWNER, OWNER, [commit(message=message)], set()), [])

    def test_ai_author_passes(self):
        commits = [commit(login="claude", email="noreply@anthropic.com")]
        self.assertEqual(check(OWNER, OWNER, commits, set()), [])

    def test_ai_author_on_outside_pr_still_fails(self):
        commits = [commit(login="claude", email="noreply@anthropic.com")]
        self.assertEqual(len(check(OWNER, "stranger", commits, set())), 1)

    def test_human_coauthor_fails(self):
        message = "Change\n\nCo-authored-by: Someone <someone@example.com>\n"
        problems = check(OWNER, OWNER, [commit(message=message)], set())
        self.assertEqual(len(problems), 1)
        self.assertIn("Co-authored-by", problems[0])

    def test_signed_coauthor_passes(self):
        message = "Change\n\nCo-authored-by: Signer <99+signer@users.noreply.github.com>\n"
        self.assertEqual(check(OWNER, OWNER, [commit(message=message)], {"signer"}), [])

    def test_outside_author_fails(self):
        problems = check(OWNER, OWNER, [commit(login="stranger",
                                               email="1+stranger@users.noreply.github.com")], set())
        self.assertEqual(len(problems), 1)
        self.assertIn("@stranger", problems[0])

    def test_outside_pr_author_fails(self):
        problems = check(OWNER, "stranger", [commit()], set())
        self.assertEqual(len(problems), 1)
        self.assertIn("pull request opened by @stranger", problems[0])

    def test_signer_passes(self):
        commits = [commit(login="signer", email="2+signer@users.noreply.github.com")]
        self.assertEqual(check(OWNER, "signer", commits, {"signer"}), [])

    def test_unlinked_email_fails(self):
        problems = check(OWNER, OWNER, [commit(login=None, email="someone@example.com")], set())
        self.assertEqual(len(problems), 1)
        self.assertIn("no linked GitHub account", problems[0])

    def test_unlinked_owner_noreply_passes(self):
        self.assertEqual(check(OWNER, OWNER, [commit(login=None)], set()), [])

    def test_login_from_email(self):
        self.assertEqual(login_from_email(OWNER_EMAIL), OWNER)
        self.assertEqual(login_from_email("example-owner@users.noreply.github.com"), OWNER)
        self.assertIsNone(login_from_email("someone@example.com"))

    def test_signer_file_skips_comments(self):
        path = Path(__file__).resolve().parent.parent / ".github" / "contributor-agreements.txt"
        self.assertTrue(all(not s.startswith("#") for s in read_signers(path)))


if __name__ == "__main__":
    unittest.main()
