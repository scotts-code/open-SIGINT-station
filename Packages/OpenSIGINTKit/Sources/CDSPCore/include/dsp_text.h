// open-SIGINT-station: C++ DSP core, C interface.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Inner loops of the decoders for keyed text (CW, PSK31 and MFSK16), and of
// the resampler that all decoders share. The Swift code sets them up and
// judges what they give.

#ifndef OPEN_SIGINT_DSP_TEXT_H
#define OPEN_SIGINT_DSP_TEXT_H

#include "dsp_core.h"

#ifdef __cplusplus
extern "C" {
#endif

/// Turns interleaved IQ by `radians` a sample, into separate parts.
void dsp_text_shift(const float *iq, int count, double radians, double *re, double *im);

/// Every `factor`-th sample through a symmetric filter of 2 * `half` + 1 taps.
/// Writes `count` / `factor` samples.
void dsp_text_decimate(const double *re, const double *im, int count, const double *taps, int half, int factor,
                       double *out_re, double *out_im);

/// Samples `step` input samples apart, interleaved. `table` holds one side of
/// the filter, `fine` values a sample, for `half_width` samples and two values more.
void dsp_text_interpolate(const double *re, const double *im, int count, const double *table, double fine, double half_width,
                          double step, float *out, int out_count);

/// Interleaved IQ through a symmetric filter of 2 * `half` + 1 taps, as many samples as came in.
void dsp_text_filter(const float *iq, int count, const float *taps, int half, float *out);

/// Adds up the power spectra of windowed pieces that overlap by half, in FFT
/// order. Returns the number of pieces, 0 when there is no memory.
int dsp_text_spectrum(dsp_fft *fft, const float *iq, int count, const float *window, int size, double *sum);

// MARK: One tone of several at a time

/// Power in `bins` FFT bins from `lowest` (may be negative), for each whole
/// symbol of `size` samples from `phase` on, one symbol after another. Each
/// symbol is multiplied by `turn` first. `power` holds `bins` values a symbol.
/// Returns the number of symbols, 0 when there is no memory.
int dsp_tones_power(dsp_fft *fft, const float *iq, int count, int size, int phase, const float *turn, int lowest, int bins,
                    float *power);

/// For each place of `tones` bins in a row: how far the strongest stands out
/// from the others, added over all symbols. `excess` holds `bins` - `tones` + 1 values.
void dsp_tones_excess(const float *power, int symbols, int bins, int tones, float *excess);

/// What 16 tones from bin `first` say about the four Gray-coded bits of each
/// symbol: the logarithm of the odds that a bit is one, 4 a symbol, in `bits`.
/// `strengths` gets the strongest tone's power over the noise for each symbol.
/// `reversed` is nonzero when the highest tone stands for zero. Returns the
/// mean strength, 0 when there is nothing to measure or no memory.
double dsp_tones_bits(const float *power, int symbols, int bins, int first, int reversed, double *bits, double *strengths);

/// Most likely bits of a rate 1/2, length 7 convolutional code: `count` bits
/// from 2 * `count` soft ones. The newest bit is the lowest of the
/// polynomials. `agree` gets how far the two soft bits of each bit agree with
/// the bits chosen. Returns 0 when there is no memory.
int dsp_code_correct(const double *soft, int count, int first, int second, unsigned char *bits, double *agree);

// MARK: Keying

/// Power of a carrier at 0 Hz at `steps` instants, `step` samples apart, smoothed
/// by 2 * `half` + 1 taps. `start` is the first sample.
void dsp_key_power(const double *re, const double *im, int count, int start, double step, const double *taps, int half,
                   int steps, double *power);

/// Running sum (`steps` + 1 values) of the logarithm of how much likelier the
/// key is down than up. `level` is the key-down power near each step, never
/// taken lower than `floor`; `ceiling` is the highest signal-to-noise ratio
/// believed; each step counts `weight`.
void dsp_key_evidence(const double *power, const double *level, int steps, double noise, double floor, double ceiling, double weight,
                      double *sum);

/// What lengths a mark or gap may have: `first`, `first` + 1 and so on, in steps, and
/// the logarithm of how likely each is.
typedef struct dsp_key_lengths {
    int kind;
    int first;
    int count;
    const double *cost;
} dsp_key_lengths;

/// A mark or gap of any length from `least` on, at a fixed cost.
typedef struct dsp_key_open {
    int kind;
    int least;
    double cost;
} dsp_key_open;

/// The likeliest marks and gaps, taking turns, from a gap at the start. For the
/// first t steps, ending with the key down or up: the best score, and where its
/// last mark or gap began and of what kind it is. All outputs hold `steps` + 1 values.
void dsp_key_search(const double *sum, int steps, const dsp_key_lengths *marks, int mark_count, dsp_key_open carrier,
                    const dsp_key_lengths *gaps, int gap_count, dsp_key_open pause, double *down_score, int *down_from,
                    unsigned char *down_kind, double *up_score, int *up_from, unsigned char *up_kind);

#ifdef __cplusplus
}
#endif

#endif
