#!/usr/bin/env python3
# open-SIGINT-station: reference results for the synchronization loop tests.
# SPDX-License-Identifier: GPL-3.0-or-later
"""Writes Packages/OpenSIGINTKit/Tests/SIGINTFramesTests/SyncOracleFixtures.swift.

The app's carrier and symbol timing loops (SIGINTFrames/Synchronization.swift)
are written for this project from M. Rice, "Digital Communications: A
Discrete-Time Approach". This script checks them the independent way: it
builds the same test signals as the Swift tests (same xoshiro256** generator,
same formulas), runs them through GNU Radio's costas_loop_cc and
symbol_sync_cc, and writes what GNU Radio settled on into a Swift fixture.
GNU Radio (GPL-3.0) is only run here, in a development environment; none of
its code is copied into the app, and the app does not need it.

    micromamba create -p /tmp/gr -c conda-forge gnuradio-core numpy python=3.12
    /tmp/gr/bin/python -I Tools/sync_oracle.py

Running it again gives the same file unless GNU Radio's answers change.
"""

import math
import os

import numpy as np
from gnuradio import blocks, digital, gr

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "Packages", "OpenSIGINTKit", "Tests", "SIGINTFramesTests", "SyncOracleFixtures.swift")
MASK = (1 << 64) - 1


class SeededRandom:
    """SIGINTSynthesis.SeededRandom: xoshiro256** seeded through SplitMix64."""

    def __init__(self, seed, stream=0):
        s = (seed ^ ((stream * 0x9E3779B97F4A7C15) & MASK) ^ 0xD1B54A32D192ED03) & MASK
        state = []
        for _ in range(4):
            s = (s + 0x9E3779B97F4A7C15) & MASK
            z = s
            z = ((z ^ (z >> 30)) * 0xBF58476D1CE4E5B9) & MASK
            z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & MASK
            state.append(z ^ (z >> 31))
        self.s = state
        self.spare = None

    @staticmethod
    def rotl(x, k):
        return ((x << k) | (x >> (64 - k))) & MASK

    def next(self):
        s = self.s
        result = (self.rotl((s[1] * 5) & MASK, 7) * 9) & MASK
        t = (s[1] << 17) & MASK
        s[2] ^= s[0]
        s[3] ^= s[1]
        s[1] ^= s[2]
        s[0] ^= s[3]
        s[2] ^= t
        s[3] = self.rotl(s[3], 45)
        return result

    def unit(self):
        return (self.next() >> 11) * 2.0 ** -53

    def gaussian(self):
        if self.spare is not None:
            v, self.spare = self.spare, None
            return v
        u1 = 1.0 - self.unit()
        u2 = self.unit()
        r = math.sqrt(-2.0 * math.log(u1))
        a = 2.0 * math.pi * u2
        self.spare = r * math.sin(a)
        return r * math.cos(a)


# The cases, mirrored in the Swift tests' SyncTestSignal.
CASES = [
    # name, order (2 BPSK, 4 QPSK), sample rate, symbol rate, offset Hz, drift Hz/s, timing start (symbols), snr dB, count, seed
    ("bpsk-offset", 2, 48_000.0, 2_400.0, 150.0, 0.0, 0.3, 20.0, 48_000, 1),
    ("qpsk-offset", 4, 48_000.0, 4_800.0, -90.0, 0.0, 0.6, 20.0, 48_000, 2),
    ("bpsk-drift", 2, 100_000.0, 5_000.0, 40.0, 400.0, 0.1, 18.0, 100_000, 3),
    ("bpsk-fractional", 2, 50_000.0, 6_123.4, 0.0, 0.0, 0.45, 25.0, 60_000, 4),
]


def make_signal(order, fs, rs, offset, drift, start, snr_db, count, seed):
    """Rectangular chips, unit amplitude, carrier offset with drift, white
    Gaussian noise at the given SNR per sample. Same arithmetic as Swift."""
    symbols_rng = SeededRandom(seed, 0)
    noise_rng = SeededRandom(seed, 1)
    period = fs / rs
    nsym = int(count / period) + 3
    syms = []
    for _ in range(nsym):
        if order == 2:
            syms.append(complex(1.0 if (symbols_rng.next() >> 63) else -1.0, 0.0))
        else:
            b = symbols_rng.next() >> 62
            s = 1.0 / math.sqrt(2.0)
            syms.append(complex(s if (b & 1) else -s, s if (b & 2) else -s))
    sigma = math.sqrt(10 ** (-snr_db / 10) / 2)
    out = np.zeros(count, dtype=np.complex64)
    for n in range(count):
        k = int(math.floor(n / period + start))
        t = n / fs
        ph = 2 * math.pi * (offset * t + 0.5 * drift * t * t) + 0.4
        c = complex(math.cos(ph), math.sin(ph))
        out[n] = syms[k] * c + complex(sigma * noise_rng.gaussian(), sigma * noise_rng.gaussian())
    return out


def run_costas(x, order, loop_bw):
    src = blocks.vector_source_c(x.tolist(), False)
    costas = digital.costas_loop_cc(loop_bw, order, False)
    sink = blocks.vector_sink_c()
    frq = blocks.vector_sink_f()
    tb = gr.top_block()
    tb.connect(src, costas, sink)
    tb.connect((costas, 1), frq)
    tb.run()
    return np.array(sink.data()), np.array(frq.data())


def moving_average(x, length):
    kernel = np.ones(length) / length
    return np.convolve(x, kernel)[: len(x)]


def run_symbol_sync(x, sps, loop_bw):
    src = blocks.vector_source_c(x.tolist(), False)
    sync = digital.symbol_sync_cc(digital.TED_GARDNER, sps, loop_bw, 1.0, 1.0, 1.5, 1,
                                  digital.constellation_bpsk().base(), digital.IR_MMSE_8TAP, 128, [])
    out = blocks.vector_sink_c()
    err = blocks.vector_sink_f()
    inst = blocks.vector_sink_f()
    avg = blocks.vector_sink_f()
    tb = gr.top_block()
    tb.connect(src, sync, out)
    tb.connect((sync, 1), err)
    tb.connect((sync, 2), inst)
    tb.connect((sync, 3), avg)
    tb.run()
    return np.array(out.data()), np.array(avg.data())


def main():
    lines = [
        "// open-SIGINT-station",
        "// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0",
        "// Generated by Tools/sync_oracle.py with GNU Radio " + gr.version() + ". Do not edit.",
        "",
        "/// What GNU Radio's costas_loop_cc and symbol_sync_cc settled on for the",
        "/// same test signals as SyncLoopTests (reference only; no GNU Radio code",
        "/// is in the app).",
        "struct SyncOracleCase {",
        "    let name: String",
        "    /// Mean Costas loop frequency over the second half, hertz.",
        "    let costasFrequency: Double",
        "    /// Its standard deviation over the second half, hertz.",
        "    let costasFrequencySpread: Double",
        "    /// symbol_sync_cc's average clock period over the second half, as a rate.",
        "    let symbolRate: Double",
        "    let symbolRateSpread: Double",
        "}",
        "",
        "enum SyncOracleFixtures {",
        "    static let cases: [SyncOracleCase] = [",
    ]
    for name, order, fs, rs, offset, drift, start, snr, count, seed in CASES:
        x = make_signal(order, fs, rs, offset, drift, start, snr, count, seed)
        sps = fs / rs
        # Costas loop bandwidth in rad/sample, about 2 % of the symbol rate.
        bw = 2 * math.pi * 0.02 * rs / fs
        corrected, frq = run_costas(x, order, bw)
        half = frq[len(frq) // 2:] * fs / (2 * math.pi)
        if drift == 0:
            f, fsd = float(np.mean(half)), float(np.std(half))
        else:
            # With drift, report the frequency at the end (last tenth).
            tail = frq[-len(frq) // 10:] * fs / (2 * math.pi)
            f, fsd = float(np.mean(tail)), float(np.std(tail))
        mf = moving_average(corrected, int(round(sps)))
        _, avg = run_symbol_sync(mf.astype(np.complex64), sps, 2 * math.pi * 0.01)
        tail = avg[len(avg) // 2:]
        rate = fs / float(np.mean(tail))
        rate_sd = float(np.std(fs / tail))
        print(f"{name}: costas {f:.3f} Hz (sd {fsd:.3f}), symbol rate {rate:.3f} (sd {rate_sd:.3f})")
        lines.append(f'        SyncOracleCase(name: "{name}", costasFrequency: {f:.6f}, costasFrequencySpread: {fsd:.6f},')
        lines.append(f"                       symbolRate: {rate:.6f}, symbolRateSpread: {rate_sd:.6f}),")
    lines += ["    ]", "}", ""]
    with open(OUT, "w") as handle:
        handle.write("\n".join(lines))
    print("wrote", os.path.relpath(OUT))


if __name__ == "__main__":
    main()
