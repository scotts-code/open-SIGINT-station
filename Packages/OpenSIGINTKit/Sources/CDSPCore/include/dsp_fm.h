// open-SIGINT-station: C++ DSP core.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// The inner loops of the narrowband FM voice receivers (D-STAR, P25, System
// Fusion).

#ifndef DSP_FM_H
#define DSP_FM_H

#ifdef __cplusplus
extern "C" {
#endif

/// Turns `count` interleaved samples by -`radians` a sample, filters them
/// with 2 x `half` + 1 symmetric taps centered on each sample, and writes the
/// phase step to each from the one before, times `scale`. The first is 0.
void dsp_fm_frequency(const float *iq, int count, double radians, const float *taps, int half, float scale, float *out);

/// Filters a real signal; tap `tap_count` / 2 falls on the sample. Where the
/// taps reach past either end, 0 is written.
void dsp_fm_smooth(const float *x, int count, const float *taps, int tap_count, float *out);

/// How a pattern of ones and zeros, `spacing` samples a symbol, fits `x` at
/// `start`.
typedef struct {
    int sample;
    /// Normalized correlation, 0 to 1.
    double quality;
    /// Mean of x where the pattern has ones, and where it has zeros.
    double high, low;
} dsp_fm_match;

/// Returns 0 when the pattern does not lie inside `x` or `x` is constant there.
int dsp_fm_match_at(const float *x, int count, const unsigned char *pattern, int symbols, int spacing, int start, dsp_fm_match *out);

/// Every place the pattern or its inverse fits with at least `threshold` and
/// a step between ones and zeros of `least` to `most` (either sign), the best
/// of each cluster closer than `spacing`. Returns how many there are, and
/// writes at most `capacity` of them.
int dsp_fm_find(const float *x, int count, const unsigned char *pattern, int symbols, int spacing, double threshold, double least,
                double most, dsp_fm_match *out, int capacity);

#ifdef __cplusplus
}
#endif

#endif
