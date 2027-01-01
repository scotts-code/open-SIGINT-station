#!/usr/bin/env python3
# open-SIGINT-station: brings in the FreeDV RADE receiver.
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Copies the receive side of the FreeDV project's RADE library into
Sources/CFreeDV/ThirdParty, and writes its trained models as binary files into
Sources/SIGINTFreeDV/Resources.

Run it only to move to a newer version of the library:

  Tools/vendor_freedv.py RADE_C OPUS FREEDV_BACKEND

  RADE_C          a checkout of github.com/freedv/rade_c
  OPUS            Opus 1.6.1, unpacked, the version rade_c names
  FREEDV_BACKEND  a checkout of github.com/freedv/freedv-backend

What changes on the way, and nothing else:
  * The upstream model files hold the weights as C arrays (66 MB of source).
    Here they become Opus weight files, which hold the same numbers, and the
    C files keep only the code that reads them.
  * rade_rx.c and rade_rx_v2.c take their models from those files.
  * nnet.c gets the larger buffer that rade_c's own build gives it.
  * The call sign code's log lines go nowhere.
Each changed file says so at its top. The transmitter is not copied.
"""

import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
KIT = ROOT / "Packages" / "OpenSIGINTKit" / "Sources"
THIRD = KIT / "CFreeDV" / "ThirdParty"
MODELS = KIT / "SIGINTFreeDV" / "Resources"
CHANGED = "/* Changed for open-SIGINT-station by Tools/vendor_freedv.py: {} */\n"

RADE = ["rade_rx.c", "rade_rx_v2.c", "rade_dec.c", "rade_dec_v2.c", "rade_sync.c", "rade_acq.c", "rade_ofdm.c",
        "rade_v2_ofdm.c", "rade_dsp.c", "rade_bpf.c"]
RADE_DATA = ["rade_dec_data.c", "rade_dec_v2_data.c", "rade_sync_data.c"]
OPUS = ["dnn/fargan.c", "dnn/nnet.c", "dnn/nnet_default.c", "dnn/parse_lpcnet_weights.c"]
OPUS_DATA = ["dnn/fargan_data.c"]
OPUS_DIRS = ["include", "celt", "dnn"]
# Headers for the processors the app runs on, which this computer's compiler
# does not ask for.
OPUS_OTHER = ["dnn/vec_neon.h", "dnn/vec_avx.h", "celt/x86/x86_arch_macros.h", "celt/float_cast.h"]
BACKEND = ["pipeline/rade_text.cpp", "pipeline/rade_text.h", "pipeline/ldpc_code.h", "pipeline/HRA_56_56.h",
           "util/audio_spin_mutex.h", "util/freedv_sanitizers.h"]
# File name: the arrays in it.
WEIGHTS = {"rade-v1.weights": ("rade_dec_data.c", "radedec_arrays"),
           "rade-v2.weights": ("rade_dec_v2_data.c", "radedecv2_arrays"),
           "rade-v2-sync.weights": ("rade_sync_data.c", "radesync_arrays"),
           "fargan.weights": ("dnn/fargan_data.c", "fargan_arrays")}


def without_weights(text):
    """Drops the parts between `#ifndef USE_WEIGHTS_FILE` and its `#endif`."""
    kept, depth = [], 0
    for line in text.splitlines(keepends=True):
        directive = re.match(r"\s*#\s*(if|ifdef|ifndef|endif)\b", line)
        if depth:
            if directive:
                depth += -1 if directive.group(1) == "endif" else 1
            continue
        if re.match(r"\s*#\s*ifndef\s+USE_WEIGHTS_FILE\b", line):
            depth = 1
            continue
        kept.append(line)
    return re.sub(r"\n{3,}", "\n\n", "".join(kept))


def swap(text, old, new):
    if text.count(old) != 1:
        sys.exit(f"expected once, found {text.count(old)} times: {old}")
    return text.replace(old, new)


def headers(sources, includes, roots):
    """Every header of theirs that the compiler reads for `sources`."""
    found = set()
    for source in sources:
        out = subprocess.run(["cc", "-MM", *[f"-I{i}" for i in includes], str(source)], check=True, capture_output=True, text=True).stdout
        for name in out.replace("\\\n", " ").split()[1:]:
            path = Path(name).resolve()
            if path.suffix == ".h" and any(path.is_relative_to(r) for r in roots):
                found.add(path)
    return found


def write_weights(rade, opus, config):
    MODELS.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as work:
        for name, (data, array) in WEIGHTS.items():
            source = (opus if data.startswith("dnn/") else rade) / data
            program = Path(work) / "write.c"
            program.write_text(f"""
#include <stdio.h>
#include <string.h>
#include "config.h"
#undef USE_WEIGHTS_FILE
#include "{source}"
int linear_init(LinearLayer *l, const WeightArray *a, const char *b, const char *c, const char *d, const char *e, const char *f,
                const char *g, const char *h, int i, int o) {{ return 1; }}
int main(int argc, char **argv) {{
    FILE *out = fopen(argv[1], "wb");
    static const char zeros[WEIGHT_BLOCK_SIZE];
    for (const WeightArray *w = {array}; w->name; w++) {{
        WeightHead h = {{{{'D', 'N', 'N', 'w'}}, WEIGHT_BLOB_VERSION, w->type, w->size, 0, ""}};
        h.block_size = (h.size + WEIGHT_BLOCK_SIZE - 1) / WEIGHT_BLOCK_SIZE * WEIGHT_BLOCK_SIZE;
        if (strlen(w->name) >= sizeof(h.name)) return 1;
        strcpy(h.name, w->name);
        fwrite(&h, 1, sizeof(h), out);
        fwrite(w->data, 1, h.size, out);
        fwrite(zeros, 1, h.block_size - h.size, out);
    }}
    return fclose(out);
}}
""")
            binary = Path(work) / "write"
            subprocess.run(["cc", "-w", f"-I{config}", f"-I{rade}", *[f"-I{opus / d}" for d in OPUS_DIRS], str(program), "-o", str(binary)],
                           check=True)
            subprocess.run([str(binary), str(MODELS / name)], check=True)
            print(f"{name}: {(MODELS / name).stat().st_size} bytes")


def main():
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    checkout, opus, backend = (Path(a).resolve() for a in sys.argv[1:])
    rade = checkout / "src"
    config = KIT / "CFreeDV"
    shutil.rmtree(THIRD / "rade_c", ignore_errors=True)
    shutil.rmtree(THIRD / "opus", ignore_errors=True)
    shutil.rmtree(THIRD / "freedv-backend", ignore_errors=True)

    def put(path, base, name, change=None, why=""):
        target = THIRD / name / path.relative_to(base)
        target.parent.mkdir(parents=True, exist_ok=True)
        text = path.read_text(encoding="utf-8", errors="strict")
        if change:
            text = CHANGED.format(why) + change(text)
        target.write_text(text, encoding="utf-8")

    def larger_buffer(text):
        text, n = re.subn(r"#define MAX_CONV_INPUTS_ALL [^\n]*", "#define MAX_CONV_INPUTS_ALL 2048", text)
        if n != 1:
            sys.exit("MAX_CONV_INPUTS_ALL not found once")
        return text

    def models_from_files(text):
        text = swap(text, "init_radedecv2(&rx->dec_model, radedecv2_arrays)", "init_radedecv2(&rx->dec_model, oss_freedv_v2_weights())")
        text = swap(text, "init_radesync(&rx->sync_model, radesync_arrays)", "init_radesync(&rx->sync_model, oss_freedv_sync_weights())")
        return swap(text, '#include "rade_rx_v2.h"\n', '#include "rade_rx_v2.h"\n#include "oss_freedv_weights.h"\n')

    def v1_from_file(text):
        text = swap(text, "init_radedec(&rx->dec_model, radedec_arrays, output_dim)", "init_radedec(&rx->dec_model, oss_freedv_v1_weights(), output_dim)")
        return swap(text, '#include "rade_rx.h"\n', '#include "rade_rx.h"\n#include "oss_freedv_weights.h"\n')

    # Opus first: both have a kiss_fft.h, and only Opus's files ask for one.
    includes = [config, *[opus / d for d in OPUS_DIRS], opus, rade]
    for name in RADE:
        if name == "rade_rx_v2.c":
            put(rade / name, rade, "rade_c", models_from_files, "its models come from files")
        elif name == "rade_rx.c":
            put(rade / name, rade, "rade_c", v1_from_file, "its model comes from a file")
        else:
            put(rade / name, rade, "rade_c")
    for name in RADE_DATA:
        put(rade / name, rade, "rade_c", without_weights, "the weights are in a file")
    for name in OPUS:
        if name == "dnn/nnet.c":
            put(opus / name, opus, "opus", larger_buffer, "a larger buffer, as rade_c's build makes it")
        else:
            put(opus / name, opus, "opus")
    for name in OPUS_DATA:
        put(opus / name, opus, "opus", without_weights, "the weights are in a file")
    sources = [rade / n for n in RADE + RADE_DATA] + [opus / n for n in OPUS + OPUS_DATA]
    wanted = headers(sources, includes, [rade, opus]) | {(opus / n).resolve() for n in OPUS_OTHER}
    for path in sorted(wanted):
        if path.name != "config.h":
            put(path, *((rade, "rade_c") if path.is_relative_to(rade) else (opus, "opus")))
    for name in BACKEND:
        put(backend / "src" / name, backend / "src", "freedv-backend")
    log = THIRD / "freedv-backend" / "util" / "logging" / "ulog.h"
    log.parent.mkdir(parents=True)
    log.write_text("// open-SIGINT-station\n// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0\n//\n"
                   "// Stands in for the logger the call sign code was written for: decoded text\n// must not end up in a log.\n\n"
                   "#pragma once\n\n#define log_debug(...) ((void)0)\n#define log_info(...) ((void)0)\n")
    shutil.copyfile(checkout / "LICENSE", THIRD / "rade_c" / "LICENSE")
    shutil.copyfile(opus / "COPYING", THIRD / "opus" / "COPYING")
    shutil.copyfile(backend / "LICENSE", THIRD / "freedv-backend" / "LICENSE")
    write_weights(rade, opus, config)


if __name__ == "__main__":
    main()
