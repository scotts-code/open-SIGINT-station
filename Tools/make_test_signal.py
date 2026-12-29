#!/usr/bin/env python3
# open-SIGINT-station: synthetic SigMF test recordings.
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Writes a synthetic SigMF recording (cf32_le) for testing playback and,
later, measurements. Every signal's parameters are written into the metadata
as annotations, so the "truth" is known exactly.

The default scene, at 1 MS/s centered on 10 MHz:
  * a continuous tone at +100 kHz, -20 dBFS
  * a linear FM sweep (like an ionosonde or chirp sounder) from -400 kHz to
    +400 kHz every 0.5 s, -30 dBFS
  * a pulsed carrier at -250 kHz: 100 us pulses every 2 ms, -25 dBFS
  * complex white Gaussian noise, -60 dBFS total

Uses only the Python standard library.

    python3 Tools/make_test_signal.py --out Samples/synthetic_scene --seconds 2
"""

import argparse
import array
import datetime
import json
import math
import os
import random
import sys


def db_to_amplitude(db):
    return 10 ** (db / 20)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", required=True, help="output path without extension")
    parser.add_argument("--seconds", type=float, default=2.0)
    parser.add_argument("--rate", type=float, default=1_000_000, help="sample rate in S/s")
    parser.add_argument("--center", type=float, default=10_000_000, help="center frequency in Hz")
    parser.add_argument("--seed", type=int, default=1)
    args = parser.parse_args()

    meta_path = args.out + ".sigmf-meta"
    data_path = args.out + ".sigmf-data"
    for path in (meta_path, data_path):
        if os.path.exists(path):
            sys.exit(f"{path} already exists")
    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)

    rate = args.rate
    n = int(args.seconds * rate)
    rng = random.Random(args.seed)

    tone_f, tone_a = 100e3, db_to_amplitude(-20)
    sweep_f0, sweep_f1, sweep_period, sweep_a = -400e3, 400e3, 0.5, db_to_amplitude(-30)
    pulse_f, pulse_width, pulse_pri, pulse_a = -250e3, 100e-6, 2e-3, db_to_amplitude(-25)
    noise_total_db = -60
    noise_sigma = db_to_amplitude(noise_total_db) / math.sqrt(2)  # per component
    sweep_rate = (sweep_f1 - sweep_f0) / sweep_period  # Hz/s

    out = array.array("f")
    two_pi = 2 * math.pi
    for i in range(n):
        t = i / rate
        # Tone
        phase = two_pi * tone_f * t
        re = tone_a * math.cos(phase)
        im = tone_a * math.sin(phase)
        # Linear FM sweep, restarting every period
        ts = t % sweep_period
        phase = two_pi * (sweep_f0 * ts + 0.5 * sweep_rate * ts * ts)
        re += sweep_a * math.cos(phase)
        im += sweep_a * math.sin(phase)
        # Pulsed carrier
        if (t % pulse_pri) < pulse_width:
            phase = two_pi * pulse_f * t
            re += pulse_a * math.cos(phase)
            im += pulse_a * math.sin(phase)
        # Noise
        re += rng.gauss(0, noise_sigma)
        im += rng.gauss(0, noise_sigma)
        out.append(re)
        out.append(im)

    if sys.byteorder != "little":
        out.byteswap()
    with open(data_path, "wb") as f:
        out.tofile(f)

    def freq_edges(offset_low, offset_high):
        return {"core:freq_lower_edge": args.center + offset_low, "core:freq_upper_edge": args.center + offset_high}

    annotations = [
        {"core:sample_start": 0, "core:sample_count": n, "core:label": "tone",
         "core:comment": f"CW tone, {tone_f:+.0f} Hz offset, -20 dBFS", **freq_edges(tone_f, tone_f)},
        {"core:sample_start": 0, "core:sample_count": n, "core:label": "lfm sweep",
         "core:comment": f"linear FM, {sweep_f0:+.0f} to {sweep_f1:+.0f} Hz every {sweep_period} s "
                         f"({sweep_rate / 1e6:.3f} MHz/s), -30 dBFS", **freq_edges(sweep_f0, sweep_f1)},
        {"core:sample_start": 0, "core:sample_count": n, "core:label": "pulsed carrier",
         "core:comment": f"PW {pulse_width * 1e6:.0f} us, PRI {pulse_pri * 1e3:.1f} ms, {pulse_f:+.0f} Hz offset, -25 dBFS",
         **freq_edges(pulse_f - 1 / pulse_width, pulse_f + 1 / pulse_width)},
    ]
    meta = {
        "global": {
            "core:datatype": "cf32_le",
            "core:sample_rate": rate,
            "core:version": "1.2.0",
            "core:description": "Synthetic test scene: tone, LFM sweep, pulsed carrier and noise",
            "core:recorder": "open-SIGINT-station Tools/make_test_signal.py",
            "core:license": "https://creativecommons.org/publicdomain/zero/1.0/",
        },
        "captures": [{
            "core:sample_start": 0,
            "core:frequency": args.center,
            "core:datetime": datetime.datetime.now(datetime.timezone.utc).isoformat().replace("+00:00", "Z"),
        }],
        "annotations": annotations,
    }
    with open(meta_path, "w") as f:
        json.dump(meta, f, indent=2, sort_keys=True)
        f.write("\n")
    print(f"wrote {data_path} ({n} samples) and {meta_path}")


if __name__ == "__main__":
    main()
