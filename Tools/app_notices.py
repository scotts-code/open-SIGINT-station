#!/usr/bin/env python3
# open-SIGINT-station
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Writes the notices the app shows in Help > Third-Party Notices.

    Tools/app_notices.py

Joins the license files kept next to the code from other projects with the
copyright lines in that code. Run it after adding or updating a component;
ThirdPartyNoticesTests fails when a license is missing from the result.
"""
import pathlib
import re

SOURCES = pathlib.Path(__file__).resolve().parent.parent / "Packages/OpenSIGINTKit/Sources"
THIRD = SOURCES / "CFreeDV/ThirdParty"
OUT = SOURCES / "SIGINTUI/Resources/third-party-notices.txt"

PARTS = [
    ("RADE (rade_c), the FreeDV voice receiver and its trained models", "https://github.com/freedv/rade_c",
     THIRD / "rade_c/LICENSE", THIRD / "rade_c"),
    ("Opus 1.6.1, the neural network code, the FARGAN voice and its trained model", "https://opus-codec.org",
     THIRD / "opus/COPYING", THIRD / "opus"),
    ("freedv-backend, the FreeDV call sign code", "https://github.com/freedv/freedv-backend",
     THIRD / "freedv-backend/LICENSE", THIRD / "freedv-backend"),
    ("ft8_lib, the FT8 and FT4 error correction tables", "https://github.com/kgoba/ft8_lib",
     SOURCES / "SIGINTDecode/FT8/ThirdParty/ft8_lib-LICENSE.txt", None),
]

SGP4 = """SGP4 satellite orbits
https://celestrak.org/publications/AIAA/2006-6753/

A Swift version of the code from D. A. Vallado, P. Crawford, R. Hujsak and
T. S. Kelso, "Revisiting Spacetrack Report #3", AIAA 2006-6753, whose authors
allow its use for any purpose."""


def holders(folder: pathlib.Path) -> list[str]:
    found = set()
    for path in sorted(folder.rglob("*")):
        if path.suffix not in (".c", ".h", ".cpp"):
            continue
        for line in path.read_text(errors="replace").splitlines():
            m = re.search(r"Copyright\s*(?:\(c\)|©).*", line, re.IGNORECASE)
            if m:
                found.add(re.sub(r"\s+", " ", m.group(0).split("*/")[0].split(". Generated")[0]).strip(" .,"))
    return sorted(found, key=str.lower)


def main() -> None:
    parts = ["Parts of this app come from the projects below, under their own licenses."]
    for name, url, license_file, folder in PARTS:
        text = f"{name}\n{url}\n\n{license_file.read_text().strip()}"
        if folder and (lines := holders(folder)):
            text += "\n\nCopyright lines in the files used:\n" + "\n".join(lines)
        parts.append(text)
    parts.append(SGP4)
    OUT.parent.mkdir(exist_ok=True)
    OUT.write_text(("\n\n" + "-" * 60 + "\n\n").join(parts) + "\n")


if __name__ == "__main__":
    main()
