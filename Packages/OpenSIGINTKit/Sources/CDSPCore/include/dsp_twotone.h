// open-SIGINT-station: C++ DSP core, C interface.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Two-tone signals (FSK): the loops over samples of the RTTY and FSK decoders.

#ifndef OPEN_SIGINT_DSP_TWOTONE_H
#define OPEN_SIGINT_DSP_TWOTONE_H

#include "dsp_core.h"

#ifdef __cplusplus
extern "C" {
#endif

/// Power of a tone over each bit, and how fast its phase turns in it (hertz).
/// `places` bits start `step` samples apart, each `steps` steps long.
/// Returns 0, or -1 when there is no memory.
int dsp_twotone_tone(const float *iq, int count, double sample_rate, double hertz, double baud, double step, int steps, int places, double *power,
                     double *drift);

/// Judges at each place which of two tones was sent. Each tone's level is
/// followed by itself over `reach` places either side, because fading often
/// takes one and leaves the other. `evidence` is above zero for the lower
/// tone, in natural-log units, and held to `limit`. Each of the `rounds`
/// sharpens the levels. Returns 0, or -1 when there is no memory.
int dsp_twotone_judge(const double *upper, const double *lower, int places, double noise, int reach, int steps, int rounds, double limit, double *evidence,
                      double *upper_level, double *lower_level);

/// Power spectrum of the changes of a value over `reach` places, `size` / 2
/// lines of it. `size` is the FFT's. Returns 0, or -1 when there is no memory.
int dsp_twotone_changes(dsp_fft *fft, const double *values, int count, int reach, int size, double *power);

/// Phase of a signal so far, in turns: `count` + 1 values.
void dsp_twotone_turns(const float *iq, int count, double *turns);

#ifdef __cplusplus
}
#endif

#endif
