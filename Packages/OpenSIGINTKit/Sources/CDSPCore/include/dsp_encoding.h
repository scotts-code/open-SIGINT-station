// open-SIGINT-station: how a signal is modulated, C interface.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// The inner loops of EncodingAnalyzer (SIGINTDetect); the method is
// described there and in Docs/signal-decode.md.

#ifndef OPEN_SIGINT_DSP_ENCODING_H
#define OPEN_SIGINT_DSP_ENCODING_H

#include "dsp_core.h"

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Mean power spectrum of `count` complex samples over half-overlapping Hann
/// windows of `size` points (a power of two), bin 0 at 0 Hz. Shorter input
/// is padded with zeros. Returns the windows averaged, 0 on bad arguments.
int dsp_encoding_power(const float *iq, size_t count, int size, double *power);

/// Follows the strongest line: for each window of `window` samples, one every
/// `hop`, its frequency in cycles per sample and the share of the window's
/// power it holds. Returns the windows written, at most `capacity`.
int dsp_encoding_track(const float *iq, size_t count, int window, int hop, int capacity, float *frequency, float *share);

/// The step of a regular grid the values sit on, anywhere from 0: the
/// largest step from `low` to `high` whose fit is at least `keep` times the
/// best. The fit is 1 for a perfect grid and near 0 for no grid. Returns it.
double dsp_encoding_grid(const double *values, int count, double low, double high, int steps, double keep, double *step);

/// Which of `tones` tones, `base + k * spacing` cycles per sample, is
/// strongest around each sample, over `length` samples. Returns 0 or -1.
int dsp_encoding_strongest(const float *iq, size_t count, double base, double spacing, int tones, int length, uint8_t *strongest);

#ifdef __cplusplus
}
#endif

#endif
