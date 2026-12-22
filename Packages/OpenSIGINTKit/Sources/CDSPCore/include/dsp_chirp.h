// open-SIGINT-station: C++ DSP core, finding slow frequency sweeps (chirps).
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.
//
// Finds chirp sounders: weak carriers that sweep upward through the whole
// capture at tens to hundreds of kHz per second. Docs/chirp-finder.md
// explains the method for readers new to it.
//
// 1. Spectrogram: Hann-windowed FFTs, half overlapped. The FFT length should
//    be near sample_rate / sqrt(sweep rate), so a sweep crosses about one
//    bin in one frame, which concentrates it best.
// 2. Whitening: each bin is divided by a running median of itself (so a
//    steady carrier becomes ordinary noise), compressed with ln(1 + x) (so
//    speech or a keyed carrier can't dominate a sum), and has the mean of
//    its subband in that frame taken off (so lightning, which fills a whole
//    frame, cancels).
// 3. Stacking: for each sweep rate and subband, cells are added along the
//    sweep's slanted line, for every possible start time. This is the
//    incoherent dedispersion used to find pulsars and fast radio bursts,
//    with a straight line in place of the dispersion curve.
// 4. Tracks: for each start time the run of subbands with the largest sum
//    of (z - penalty) is kept; its ends say where the sweep was heard.
// 5. Search (optional): the same stacks over 64-bin blocks for a whole
//    ladder of rates. A single block above threshold is a hit; hits are
//    linked into tracks by the caller.

#ifndef OPEN_SIGINT_DSP_CHIRP_H
#define OPEN_SIGINT_DSP_CHIRP_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct dsp_chirp dsp_chirp;

typedef struct dsp_chirp_config {
    double sample_rate;
    /// A power of two; the hop is half of it.
    int fft_size;
    /// Bins further than this from the center are left out (filter edges).
    double usable_half_width_hz;
    /// Width of one subband, the step in which a sweep's ends are found.
    double subband_hz;
    /// Known sweep rates to stack at, Hz/s, all positive.
    const double *rates;
    int rate_count;
    /// Range of rates for the search, Hz/s; no search when search_max <= 0.
    double search_min;
    double search_max;
    /// Lowest track score (combined z) reported.
    double track_threshold;
    /// Lowest single-block z reported as a hit.
    double hit_threshold;
} dsp_chirp_config;

/// A sweep at one of the known rates.
typedef struct dsp_chirp_track {
    int rate_index;
    /// Input sample at which the sweep crossed first_hz.
    double crossing_sample;
    /// Offset from the center of the lowest usable frequency.
    double first_hz;
    /// Offsets of the lower and upper end of the part heard.
    double low_hz;
    double high_hz;
    /// 1 when that end is where listening ended (the capture's edge, or the
    /// start or end of the samples), so the sweep may reach further.
    int low_cut;
    int high_cut;
    /// Sum of subband z over the square root of their number.
    double score;
    /// Mean of ln(1 + power / noise) along the sweep, less its mean in noise.
    double cell_excess;
} dsp_chirp_track;

/// One block of the search above threshold.
typedef struct dsp_chirp_hit {
    /// Input sample at which the sweep crossed the block's center.
    double center_sample;
    double center_hz;
    double rate;
    double z;
    double cell_excess;
} dsp_chirp_hit;

/// Returns NULL when the configuration can't work (fewer than four subbands,
/// bad sizes or rates) or memory runs out.
dsp_chirp *dsp_chirp_create(const dsp_chirp_config *config);
void dsp_chirp_destroy(dsp_chirp *chirp);

/// Adds samples that follow on from the last ones. Returns 0 on success, -1
/// when memory ran out (the finder must then be thrown away).
int dsp_chirp_process(dsp_chirp *chirp, const float *iq, size_t count_complex);

/// Ends the stream: sweeps still under way are reported as far as heard.
int dsp_chirp_finish(dsp_chirp *chirp);

/// Takes the next result, oldest first. Returns 1, or 0 when none waits.
int dsp_chirp_take_track(dsp_chirp *chirp, dsp_chirp_track *out);
int dsp_chirp_take_hit(dsp_chirp *chirp, dsp_chirp_hit *out);

/// Width of a search block, Hz.
double dsp_chirp_block_hz(const dsp_chirp *chirp);

#ifdef __cplusplus
}
#endif

#endif
