#!/usr/bin/env python3
# open-SIGINT-station: Hatanaka compression test vectors.
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Writes CRINEXFixtures.swift for SIGINTIonosphereTests.

Makes two small synthetic RINEX files (versions 2.11 and 3.04) and compresses
them with RNXCMP, the reference tool by Y. Hatanaka, through the `hatanaka`
Python package. The Swift reader must get the same values from both forms.
Only the output is kept here; no RNXCMP code is.

The files hold made-up satellites and no position. They cover: satellites
that come and go, missing values, loss-of-lock flags that appear and clear,
an event record, more than 12 satellites (RINEX 2 continuation lines) and
negative values.

    pip install hatanaka
    python3 Tools/crinex_oracle.py
"""

import math
import pathlib
import random

import hatanaka

OUT = pathlib.Path(__file__).resolve().parent.parent / "Packages/OpenSIGINTKit/Tests/SIGINTIonosphereTests/CRINEXFixtures.swift"
EPOCHS = 9


def header(lines):
    return [f"{body:<60}{label}" for body, label in lines]


def field(value, lost=0, strength=0):
    if value is None:
        return " " * 16
    return f"{value:14.3f}{lost or ' '}{strength or ' '}"


def values(rng, number, epoch, count):
    """Smooth, satellite-specific values; some missing, one negative."""
    row = []
    for i in range(count):
        base = 1.1e8 + 1e6 * number + 3e5 * i
        value = base + 9e4 * epoch + 700 * epoch * epoch + 40 * math.sin(epoch + number) + rng.random()
        if i == 0 and number == 5:
            value = 500.25 - 400 * epoch  # crosses zero
        if i == 2 and (number + epoch) % 4 == 0:
            value = None
        if i == count - 1:
            value = 45.25 + (number + epoch) % 5  # signal strength
        lost = 1 if (i == 0 and epoch == 4 and number % 3 == 0) else 0
        strength = 7 if i < 2 else 0
        row.append((value, lost, strength))
    return row


def visible(epoch, count):
    return [n for n in range(1, count + 1) if not (n == 2 and 2 <= epoch <= 4) and not (n == 7 and epoch < 3)]


def version2():
    rng = random.Random(2)
    out = header([
        ("     2.11           OBSERVATION DATA    G (GPS)", "RINEX VERSION / TYPE"),
        ("     6    L1    L2    C1    P2    C2    S1", "# / TYPES OF OBSERV"),
        ("  2024     5    10     0     0    0.0000000     GPS", "TIME OF FIRST OBS"),
        ("", "END OF HEADER"),
    ])
    for epoch in range(EPOCHS):
        if epoch == 6:
            out.append(" " * 28 + "4" + "  1")
            out += header([("made-up event", "COMMENT")])
        sats = visible(epoch, 14)
        minute, second = divmod(30 * epoch, 60)
        names = "".join(f"G{n:02d}" for n in sats)
        out.append(f" 24  5 10  0 {minute:2d}{second:11.7f}  0{len(sats):3d}{names[:36]}")
        for k in range(36, len(names), 36):
            out.append(" " * 32 + names[k:k + 36])
        for n in sats:
            fields = [field(*v) for v in values(rng, n, epoch, 6)]
            out += ["".join(fields[:5]).rstrip(), "".join(fields[5:]).rstrip()]
    return "\n".join(out) + "\n"


def version3():
    rng = random.Random(3)
    out = header([
        ("     3.04           OBSERVATION DATA    M", "RINEX VERSION / TYPE"),
        ("G    5 C1C L1C C2W L2W S1C", "SYS / # / OBS TYPES"),
        ("R    4 L1C L2P C1C S1C", "SYS / # / OBS TYPES"),
        ("  2024     5    10     0     0    0.0000000     GPS", "TIME OF FIRST OBS"),
        ("  4 R01  1 R02 -4 R03  5 R04  6", "GLONASS SLOT / FRQ #"),
        ("", "END OF HEADER"),
    ])
    for epoch in range(EPOCHS):
        if epoch == 6:
            out.append(">" + " " * 30 + "4" + "  1")
            out += header([("made-up event", "COMMENT")])
        rows = [("G", n, 5) for n in visible(epoch, 7)] + [("R", n, 4) for n in visible(epoch, 4)]
        minute, second = divmod(30 * epoch, 60)
        out.append(f"> 2024 05 10 00 {minute:02d}{second:11.7f}  0{len(rows):3d}")
        for system, n, count in rows:
            fields = "".join(field(*v) for v in values(rng, n + (20 if system == "R" else 0), epoch, count))
            out.append(f"{system}{n:02d}{fields}".rstrip())
    return "\n".join(out) + "\n"


def main():
    parts = [
        "// open-SIGINT-station",
        "// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0",
        "",
        "// Made by Tools/crinex_oracle.py with RNXCMP: do not edit by hand.",
        "// Synthetic values, no real station.",
        "",
        "enum CRINEXFixtures {",
    ]
    for name, text in (("version2", version2()), ("version3", version3())):
        packed = hatanaka.rnx2crx(text.encode()).decode()
        lines = packed.splitlines()
        # The second line names the tool and the date it ran.
        lines[1] = f"{'synthetic':<60}CRINEX PROG / DATE"
        assert hatanaka.crx2rnx(("\n".join(lines) + "\n").encode()).decode().split() == text.split()
        for suffix, content in (("Plain", text.splitlines()), ("Packed", lines)):
            parts.append(f"    static let {name}{suffix} = [")
            parts += ["        \"" + line.replace("\\", "\\\\").replace("\"", "\\\"") + "\"," for line in content]
            parts += ["    ].joined(separator: \"\\n\") + \"\\n\"", ""]
    parts[-1] = "}"
    OUT.write_text("\n".join(parts) + "\n")
    print(f"wrote {OUT}")


if __name__ == "__main__":
    main()
