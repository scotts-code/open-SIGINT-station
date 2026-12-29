#!/usr/bin/env python3
# open-SIGINT-station: reference results for the network math tests.
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Writes Packages/OpenSIGINTKit/Tests/SIGINTProfilesTests/NetworkOracleFixtures.swift.

The app's two-port math (SIGINTProfiles/SParameters.swift and
TouchstoneReader.swift) is written for this project from Pozar's
"Microwave Engineering". This script checks it the independent way: it
makes a few Touchstone files, reads them with scikit-rf
(https://scikit-rf.org, BSD-3-Clause), cascades, inverts, de-embeds and
renormalizes them there, and writes the files and scikit-rf's answers into
a Swift test fixture. scikit-rf is only run here, in a development
environment; none of its code is copied into the app, and the app does not
need Python.

    python3 -m venv /tmp/skrf && /tmp/skrf/bin/pip install scikit-rf
    /tmp/skrf/bin/python -I Tools/network_oracle.py

The inputs come from a fixed seed, so running it again gives the same file
unless scikit-rf's answers change.
"""

import io
import os
import sys

import numpy as np
import skrf as rf

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "Packages", "OpenSIGINTKit", "Tests", "SIGINTProfilesTests",
                   "NetworkOracleFixtures.swift")

FREQ_HZ = np.array([10e6, 20e6, 30e6, 40e6, 50e6])
rng = np.random.default_rng(20261216)


def rand_complex(shape, scale):
    return scale * (rng.uniform(-1, 1, shape) + 1j * rng.uniform(-1, 1, shape))


def fmt(x):
    return repr(float(x))


def ma(c):
    return abs(c), np.degrees(np.angle(c))


# --- Parts -------------------------------------------------------------------

# A mismatched attenuator-like part (passive, reciprocal): about 6 dB loss.
att_s = np.zeros((5, 2, 2), dtype=complex)
att_s[:, 0, 0] = rand_complex(5, 0.25)
att_s[:, 1, 1] = rand_complex(5, 0.25)
att_s[:, 1, 0] = att_s[:, 0, 1] = 0.5 * np.exp(-1j * np.linspace(0.1, 0.9, 5))

# An amplifier: 20 dB gain, poor match, some reverse leakage.
lna_s = np.zeros((5, 2, 2), dtype=complex)
lna_s[:, 0, 0] = rand_complex(5, 0.4)
lna_s[:, 1, 1] = rand_complex(5, 0.3)
lna_s[:, 1, 0] = 10 * np.exp(1j * np.linspace(2.0, 1.0, 5))
lna_s[:, 0, 1] = 0.02 * np.exp(1j * np.linspace(-1.0, 0.5, 5))

# A cable: matched, 0.4-1 dB loss, phase turning with frequency.
cable_s = np.zeros((5, 2, 2), dtype=complex)
loss = 10 ** (-np.linspace(0.4, 1.0, 5) / 20)
phase = -2 * np.pi * FREQ_HZ * 12 / (0.66 * 299_792_458)
cable_s[:, 0, 0] = rand_complex(5, 0.02)
cable_s[:, 1, 1] = rand_complex(5, 0.02)
cable_s[:, 1, 0] = cable_s[:, 0, 1] = loss * np.exp(1j * phase)

# An antenna (one-port) and a receiver input (one-port).
ant_g = rand_complex(5, 0.6)
rx_g = rand_complex(5, 0.3)

# --- Touchstone text, written here so the Swift test reads the same bytes ---


def two_port_text(s, fmt_name, unit, scale, noise=None, comment=""):
    lines = [f"! {comment}", f"# {unit} S {fmt_name} R 50"]
    for f, m in zip(FREQ_HZ, s):
        row = [fmt(f / scale)]
        for c in (m[0, 0], m[1, 0], m[0, 1], m[1, 1]):
            if fmt_name == "RI":
                row += [fmt(c.real), fmt(c.imag)]
            elif fmt_name == "MA":
                a, d = ma(c)
                row += [fmt(a), fmt(d)]
            else:
                a, d = ma(c)
                row += [fmt(20 * np.log10(a)), fmt(d)]
        lines.append(" ".join(row))
    if noise is not None:
        lines.append("! noise parameters")
        for row in noise:
            lines.append(" ".join(fmt(v) for v in row))
    return "\n".join(lines) + "\n"


def one_port_text(g, comment=""):
    lines = [f"! {comment}", "# HZ S RI R 50"]
    for f, c in zip(FREQ_HZ, g):
        lines.append(f"{fmt(f)} {fmt(c.real)} {fmt(c.imag)}")
    return "\n".join(lines) + "\n"


def read(text, name):
    stream = io.StringIO(text)
    stream.name = name
    return rf.Network(stream)


# Noise block: f (MHz), NFmin dB, |Gopt|, angle, Rn/50. Frequencies restart,
# which is how a 1.x file marks the noise block.
noise_rows = [[f / 1e6, 0.5 + 0.1 * i, 0.3 + 0.05 * i, 40 - 10 * i, 0.2 + 0.02 * i]
              for i, f in enumerate(FREQ_HZ)]

att_text = two_port_text(att_s, "RI", "HZ", 1, comment="attenuator")
lna_text = two_port_text(lna_s, "MA", "MHZ", 1e6, noise=noise_rows, comment="amplifier with noise data")
cable_text = two_port_text(cable_s, "DB", "GHZ", 1e9, comment="cable")
ant_text = one_port_text(ant_g, comment="antenna")
rx_text = one_port_text(rx_g, comment="receiver input")

att = read(att_text, "att.s2p")
lna = read(lna_text, "lna.s2p")
cable = read(cable_text, "cable.s2p")
ant = read(ant_text, "ant.s1p")
rx = read(rx_text, "rx.s1p")

chain = att ** lna ** cable
chain_input = chain ** rx  # one-port: what the antenna sees, receiver on
att_inverse = att.inv
# The antenna swept through the cable from its far (receiver) end.
measured_through_cable = cable.flipped() ** ant
measured_text = one_port_text(measured_through_cable.s[:, 0, 0], comment="antenna through cable")

# Z parameters, Touchstone 1.x (normalized to R = 75), two-port.
z_ohms = 75 * (np.eye(2) + rand_complex((5, 2, 2), 0.3))
z_lines = ["! Z data", "# MHZ Z RI R 75"]
for f, z in zip(FREQ_HZ, z_ohms):
    zn = z / 75
    row = [fmt(f / 1e6)]
    for c in (zn[0, 0], zn[1, 0], zn[0, 1], zn[1, 1]):
        row += [fmt(c.real), fmt(c.imag)]
    z_lines.append(" ".join(row))
z_text = "\n".join(z_lines) + "\n"
z_net = read(z_text, "z.s2p")
z_net50 = z_net.copy()
z_net50.renormalize(50)

# Y parameters, Touchstone 2.0, per-port references 50 and 75.
y_siemens = (np.eye(2) + rand_complex((5, 2, 2), 0.3)) / 60
y_lines = ["[Version] 2.0", "# MHz Y RI", "[Number of Ports] 2", "[Two-Port Data Order] 12_21",
           "[Reference] 50 75", "[Number of Frequencies] 5", "[Network Data]"]
for f, y in zip(FREQ_HZ, y_siemens):
    row = [fmt(f / 1e6)]
    for c in (y[0, 0], y[0, 1], y[1, 0], y[1, 1]):
        row += [fmt(c.real), fmt(c.imag)]
    y_lines.append(" ".join(row))
y_lines.append("[End]")
y_text = "\n".join(y_lines) + "\n"
y_net = read(y_text, "y.ts")
y_net50 = y_net.copy()
y_net50.renormalize(50)

# A four-port (1.x, rows wrap: four values a line), ports 1 and 3 used.
s4 = rand_complex((5, 4, 4), 0.4)
s4_lines = ["! splitter", "# HZ S MA R 50"]
for f, m in zip(FREQ_HZ, s4):
    for r in range(4):
        row = [fmt(f)] if r == 0 else []
        for c in m[r]:
            a, d = ma(c)
            row += [fmt(a), fmt(d)]
        s4_lines.append(" ".join(row))
s4_text = "\n".join(s4_lines) + "\n"
s4_net = read(s4_text, "split.s4p")
s4_pair = s4_net.subnetwork([0, 2])

nf50 = 10 * np.log10(lna.nf(50 * np.ones(len(FREQ_HZ))))

# --- Swift output ------------------------------------------------------------


def swift_complex(c):
    return f"Complex(re: {fmt(c.real)}, im: {fmt(c.imag)})"


def swift_two_port(s):
    out = []
    for m in s:
        out.append("        TwoPortS(s11: %s, s21: %s, s12: %s, s22: %s)," % (
            swift_complex(m[0, 0]), swift_complex(m[1, 0]), swift_complex(m[0, 1]), swift_complex(m[1, 1])))
    return "[\n" + "\n".join(out) + "\n    ]"


def swift_list(values, render):
    return "[" + ", ".join(render(v) for v in values) + "]"


def swift_text(text):
    return '"""\n' + text + '"""'


body = f"""// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Generated by Tools/network_oracle.py with scikit-rf {rf.__version__} (BSD-3-Clause),
// run offline as a reference. Do not edit by hand; run the script again.

@testable import SIGINTProfiles

enum NetworkOracle {{
    static let frequenciesHz: [Double] = {swift_list(FREQ_HZ, fmt)}

    static let attenuator = {swift_text(att_text)}

    static let amplifier = {swift_text(lna_text)}

    static let cable = {swift_text(cable_text)}

    static let antenna = {swift_text(ant_text)}

    static let receiverInput = {swift_text(rx_text)}

    static let antennaThroughCable = {swift_text(measured_text)}

    static let zParameters = {swift_text(z_text)}

    static let yParameters = {swift_text(y_text)}

    static let fourPort = {swift_text(s4_text)}

    /// attenuator ** amplifier ** cable
    static let chain: [TwoPortS] = {swift_two_port(chain.s)}

    /// What the antenna sees looking into that chain with the receiver input on its far end.
    static let chainInput: [Complex] = {swift_list(chain_input.s[:, 0, 0], swift_complex)}

    /// The attenuator's inverse network.
    static let attenuatorInverse: [TwoPortS] = {swift_two_port(att_inverse.s)}

    /// The antenna's reflection (the de-embedding answer).
    static let antennaGamma: [Complex] = {swift_list(ant.s[:, 0, 0], swift_complex)}

    /// The Z file referred to 50 ohms.
    static let zAt50: [TwoPortS] = {swift_two_port(z_net50.s)}

    /// The Y file referred to 50 ohms on both ports.
    static let yAt50: [TwoPortS] = {swift_two_port(y_net50.s)}

    /// Ports 1 and 3 of the four-port.
    static let fourPortPair: [TwoPortS] = {swift_two_port(s4_pair.s)}

    /// The amplifier's noise parameters as scikit-rf reads them.
    static let noiseMinimumDB: [Double] = {swift_list(10 * np.log10(lna.nfmin), fmt)}
    static let noiseOptimum: [Complex] = {swift_list(lna.g_opt, swift_complex)}
    static let noiseResistanceOhms: [Double] = {swift_list(lna.rn, fmt)}
    /// Noise figure with a 50-ohm source, dB.
    static let noiseFigure50DB: [Double] = {swift_list(nf50, fmt)}

    /// Largest singular value squared of the amplifier's S-matrix (numpy).
    static let amplifierLargestPowerGain: [Double] = {swift_list([np.linalg.svd(m, compute_uv=False)[0] ** 2 for m in lna_s], fmt)}
}}
"""

with open(OUT, "w") as handle:
    handle.write(body)
print("wrote", os.path.relpath(OUT), "with scikit-rf", rf.__version__)
