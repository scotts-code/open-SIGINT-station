// open-SIGINT-station: C++ DSP core, C interface.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Inner loops of the slow-scan television (SSTV) decoder. The Swift code
// knows the picture formats and judges what these give.

#ifndef OPEN_SIGINT_DSP_SSTV_H
#define OPEN_SIGINT_DSP_SSTV_H

#include "dsp_core.h"

#ifdef __cplusplus
extern "C" {
#endif

/// Turns interleaved IQ down by `radians` a sample (the first sample by
/// `phase`), filters it with a windowed sinc (`cutoff` as a fraction of the
/// input rate, `half` samples a side) and takes `out_count` samples, `step`
/// apart, from position `first`. Input before and after the buffer counts as zero,
/// and so do samples that are not numbers.
void dsp_sstv_resample(const float *iq, int count, double phase, double radians, double cutoff, double half,
                       double first, double step, float *out, int out_count);

/// Frequency of each sample of `iq`, as a fraction of `limit` radians a sample,
/// as interleaved samples with an imaginary part of 0. `last` holds the sample
/// before the first, and gets the last one.
void dsp_sstv_discriminate(const float *iq, int count, double limit, float last[2], float *out);

/// Power of the tone at `radians` a sample in windows of `window` samples that
/// start `hop` samples apart, and the whole power in them, both as mean square.
/// `total` may be null. Writes `steps` values; windows past the end give 0.
void dsp_sstv_tone(const float *iq, int count, double radians, int window, int hop, int steps, float *tone, float *total);

/// Mean square of some samples.
float dsp_sstv_power(const float *iq, int count);

/// Power spectra of windows of `window` samples that start `hop` apart, `bins`
/// FFT bins from `lowest` (may be negative), as mean square of a tone. Returns
/// the number of spectra, 0 when there is no memory.
int dsp_sstv_spectra(dsp_fft *fft, int size, const float *iq, int count, int window, int hop, int lowest, int bins, float *power);

/// A header that names the picture's format.
typedef struct dsp_sstv_header {
    /// Row where it begins, and place of the leader in bins.
    int row;
    float bin;
    /// 1 when higher audio is a higher frequency, -1 the other way.
    int way;
    int code;
    float score;
} dsp_sstv_header;

/// Looks for headers in spectra of 30 ms, 5 ms apart: a steady leader of 0.6 s,
/// a start bit, 7 bits and a parity bit, and a stop bit, 30 ms each. `lowest`
/// to `highest` are the bins the leader may be in; `shifts` are the bins from
/// the leader to the tones for one, sync, zero, black and the leader; `codes`
/// are those that exist. The same header is found in several rows. Returns how
/// many it wrote, at most `most`.
int dsp_sstv_headers(const float *power, int rows, int bins, int lowest, int highest, const int shifts[5], int both_ways, int code_count,
                     const unsigned char *codes, dsp_sstv_header *out, int most);

/// Sums of the samples in each hop, turned down by each of `rows` frequencies
/// from `lowest` radians a sample. Writes `rows` x `hops` complex values.
void dsp_sstv_waterfall(const float *iq, int count, double lowest, double spacing, int rows, int hop, int hops, float *sums);

/// Share of the power that is one tone, in windows of `wide` hops, from one
/// row of `dsp_sstv_waterfall` and the summed power of each hop.
void dsp_sstv_shares(const float *sums, int hops, const float *power, int hop, int wide, int steps, float *share);

/// Looks for pulses that come every `period` steps in `rows` rows of `steps`
/// values. For each row the best mean over the phases, less the row's mean, its
/// phase, and the best at least `apart` steps from it.
void dsp_sstv_fold(const float *values, int rows, int steps, double period, int apart, float *best, float *second, int *phase);

/// The straight line through the sync pulses: tries `starts` starts from
/// `start`, `start_step` apart, and `periods` periods from `period`,
/// `period_step` apart (all in steps of `values`), and adds up `values` over
/// `lines` lines. Returns the best sum.
double dsp_sstv_align(const float *values, int count, int lines, double start, double start_step, int starts, double period,
                      double period_step, int periods, double *best_start, double *best_period);

/// Frequency of `columns` places `step` samples apart, from the turn of the
/// signal from sample to sample over `width` samples about each, in radians a
/// sample. `first` is the middle of the first.
void dsp_sstv_turns(const float *iq, int count, double first, double step, int columns, double width, float *out);

/// Log-likelihood of `levels` frequencies from `lowest` radians a sample,
/// `spacing` apart, at `columns` places, each from `window` samples about it.
/// `amplitude` and `noise` (mean square) are the signal's; each place counts
/// `weight`. `floor` (or null) is the interference at each frequency, as a
/// multiple of the noise. Writes `columns` x `levels` values, the best of a column 0.
void dsp_sstv_likelihood(const float *iq, int count, double first, double step, int columns, int window, double lowest,
                         double spacing, int levels, double amplitude, double noise, double weight, const float *floor,
                         float *out);

/// Mean level (0 to `levels` - 1) of each column, given that levels change
/// little from column to column: a change of one level costs `cost`, any change
/// at most about `most`. Returns 0 when there is no memory.
int dsp_sstv_smooth(const float *likelihood, int columns, int levels, double cost, double most, float *out);

#ifdef __cplusplus
}
#endif

#endif
