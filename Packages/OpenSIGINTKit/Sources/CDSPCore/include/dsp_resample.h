// open-SIGINT-station: streaming resampler, C interface.
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.
//
// Changes the rate of a stream of sample pairs (I and Q, or left and
// right), block after block, by any ratio: a windowed-sinc low-pass read
// between its 256 phases, so the output rate is exact over any length.

#ifndef OPEN_SIGINT_DSP_RESAMPLE_H
#define OPEN_SIGINT_DSP_RESAMPLE_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct dsp_resampler dsp_resampler;

/// `cutoff_hz` is the middle of the low-pass's edge, whose transition is a
/// fifth of it (70 dB stopband); it is kept below half of either rate.
/// Returns NULL on bad settings or when out of memory.
dsp_resampler *dsp_resampler_create(double input_rate, double output_rate, double cutoff_hz);
void dsp_resampler_destroy(dsp_resampler *resampler);

/// Most output pairs one call with `count` input pairs can write.
size_t dsp_resampler_max_output(const dsp_resampler *resampler, size_t count);

/// Takes `count` pairs (interleaved floats) and writes the new output pairs
/// (interleaved) to `out`, at most `capacity`. Returns how many were written.
size_t dsp_resampler_process(dsp_resampler *resampler, const float *in, size_t count, float *out, size_t capacity);

#ifdef __cplusplus
}
#endif

#endif
