// open-SIGINT-station: search for exactly repeating waveforms, C interface.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.
//
// The inner loops of RepeatFinder (SIGINTDetect); the method is described
// there and in Docs/weak-signals.md.

#ifndef OPEN_SIGINT_DSP_REPEAT_H
#define OPEN_SIGINT_DSP_REPEAT_H

#include "dsp_core.h"

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Power spectrum of `count` complex samples, zero-padded to `size` (a
/// supported FFT size) points, bin 0 at 0 Hz. The ends are tapered, and
/// narrow lines are held to `cap` times the level around them. Returns 0, or
/// -1 on bad arguments.
int dsp_repeat_spectrum(const float *iq, size_t count, int size, double cap, float *power);

typedef struct dsp_repeat_match {
    /// Sum of the match at the delay and its next three multiples, over the
    /// mean match at ordinary delays. 0 when nothing stands out.
    double score;
    /// The delay in samples, to about a fifth of the resolvable width.
    double lag;
} dsp_repeat_match;

/// Looks for a delay from `low` to `high` samples at which the signal in
/// bins `from` to `to` (negative below 0 Hz) matches itself. `count` is the
/// number of samples the spectrum was made from. Returns 0 or -1.
int dsp_repeat_search(const float *power, int size, size_t count, int from, int to, int low, int high, dsp_repeat_match *result);

/// The match at a delay that need not be whole samples: the sum of
/// power[k] exp(j 2 pi k delay / size) over bins `from` to `to`.
void dsp_repeat_match_at(const float *power, int size, int from, int to, double delay, double *re, double *im);

/// Adds repeats together: the mean over `repeats` periods, `period` samples
/// long from sample `start`, of iq[t] exp(-j 2 pi shift (t - start)), at
/// `points` even steps of one period. Values between samples are
/// interpolated, for signals within 0.3 of the sample rate from 0 Hz;
/// beyond either end of `iq` there are zeros. With `alternate`, every
/// second repeat is subtracted, which leaves only what does not repeat.
/// With `taper`, the first and last tenth of the repeats fade in and out.
void dsp_repeat_fold(const float *iq, size_t count, double start, double period, int repeats, double shift, int alternate, int taper,
                     int points, float *out);

/// Undoes a sweep of `1 / inverse_rate` Hz per second in the spectrum of one
/// repeat: `count` complex lines `step` Hz apart. Writes the power against
/// time over one repeat to `power` (`fft`'s size, at least `count`) and
/// returns how strongly it is gathered into few points: about 2 for noise,
/// more the shorter the pulses.
double dsp_repeat_unsweep(dsp_fft *fft, const float *lines, int count, double step, double inverse_rate, float *power);

#ifdef __cplusplus
}
#endif

#endif
