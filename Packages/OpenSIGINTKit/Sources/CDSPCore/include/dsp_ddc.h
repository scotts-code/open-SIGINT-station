// open-SIGINT-station: streaming channelizer (digital down-converter), C interface.
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.
//
// Cuts one channel out of a wideband IQ stream, block after block:
//
//   mix the channel to 0 Hz -> half-band decimators (by 2 each, while the
//   rate stays at least 3 times the bandwidth) -> one decimating low-pass
//   for the rest of the decimation and the channel's own band edges.
//
// Decimating early keeps the long filter at a low rate: where a full-rate
// filter for a 3 kHz band out of 2 MS/s needs thousands of taps per output
// sample, the half-band stages bring the rate down first with a few taps
// each. The filter has unit gain at 0 Hz.
//
// Output sample n corresponds to input sample n * decimation - delay,
// counting input samples from the first one given after create or reset;
// `dsp_ddc_delay` gives the delay (an integer). The mixer's phase carries
// across blocks and across `dsp_ddc_set_offset`.

#ifndef OPEN_SIGINT_DSP_DDC_H
#define OPEN_SIGINT_DSP_DDC_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct dsp_ddc_config {
    /// Input sample rate, Hz.
    double input_rate;
    /// Centre of the channel relative to the input's 0 Hz, Hz.
    double offset_hz;
    /// Two-sided width to keep, Hz. Above it, a transition of 20% of the
    /// width (as `dsp_channelize`), then the stopband (70 dB).
    double bandwidth_hz;
    /// Total decimation; 0 picks `dsp_ddc_preferred_decimation` with a
    /// minimum output rate of 2.5 times the bandwidth.
    int decimation;
} dsp_ddc_config;

typedef struct dsp_ddc dsp_ddc;

/// A decimation that keeps the output at `minimum_rate` or more and is a
/// multiple of as many factors of 2 as the band allows for half-band
/// stages, so the last filter runs at a low rate and stays short.
int dsp_ddc_preferred_decimation(double input_rate, double bandwidth_hz, double minimum_rate);

/// Returns NULL on bad settings (non-positive rate or bandwidth) or when
/// out of memory.
dsp_ddc *dsp_ddc_create(const dsp_ddc_config *config);
void dsp_ddc_destroy(dsp_ddc *ddc);

/// Moves the channel without a jump in the mixer's phase. The filters keep
/// their state (a short transient follows a big move).
void dsp_ddc_set_offset(dsp_ddc *ddc, double offset_hz);

/// Forgets the filters' history and the mixer phase (after a gap).
void dsp_ddc_reset(dsp_ddc *ddc);

int dsp_ddc_decimation(const dsp_ddc *ddc);
double dsp_ddc_output_rate(const dsp_ddc *ddc);
/// Delay in input samples (see above).
double dsp_ddc_delay(const dsp_ddc *ddc);
/// Number of half-band stages and taps of the last filter (for tests).
int dsp_ddc_halfbands(const dsp_ddc *ddc);
int dsp_ddc_taps(const dsp_ddc *ddc);

/// Most output samples one call with `count` input samples can write.
size_t dsp_ddc_max_output(const dsp_ddc *ddc, size_t count);

/// Takes `count` complex samples (interleaved floats) and writes the
/// channel's new output samples (interleaved) to `out`, at most `capacity`
/// complex samples. Returns how many were written.
size_t dsp_ddc_process(dsp_ddc *ddc, const float *iq, size_t count, float *out, size_t capacity);

#ifdef __cplusplus
}
#endif

#endif
