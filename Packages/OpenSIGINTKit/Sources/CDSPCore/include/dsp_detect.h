// open-SIGINT-station: C++ DSP core, detection and pulse measurement.
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.
//
// Sample-level building blocks of the Phase 2 "detect and measure externals"
// pipeline. Everything here works on a whole buffer at once (a capture or a
// slice of a recording); higher-level analysis (PRI, scan, grouping, reports)
// is in the Swift SIGINTMeasure module.
//
// Conventions are those of dsp_core.h: interleaved float IQ, magnitude 1.0 is
// full scale. Times are in seconds from the first sample of the buffer.
// Functions never throw; they return 0 or a negative code on bad input.

#ifndef OPEN_SIGINT_DSP_DETECT_H
#define OPEN_SIGINT_DSP_DETECT_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// MARK: - Channelizer (band selection)

/// Result of dsp_channelize.
typedef struct dsp_channel_info {
    /// Complex samples written to the output buffer.
    size_t count;
    /// Output sample rate: input rate divided by the decimation.
    double sample_rate;
    /// Decimation actually used.
    int decimation;
    /// Noise-equivalent bandwidth of the filter in hertz: white noise of
    /// density N0 (power per hertz) comes out with power N0 * this value.
    double noise_bandwidth_hz;
    /// Number of FIR taps used.
    int taps;
} dsp_channel_info;

/// Number of output samples dsp_channelize writes for `count` input samples.
size_t dsp_channelize_output_count(size_t count, int decimation);

/// Selects one band from a complex baseband buffer: shifts `offset_hz` to
/// 0 Hz, low-pass filters to +/- bandwidth_hz / 2 with a Blackman-windowed
/// sinc FIR, and decimates by `decimation` (1 keeps every sample; 0 chooses
/// the largest decimation that keeps the output rate at least 2.5 times the
/// bandwidth).
///
/// The filter is linear phase and its group delay is removed, so output
/// sample k is at input time k * decimation: times measured on the output
/// need no correction. The filter has unit gain at 0 Hz, so a tone inside
/// the band keeps its power.
///
/// Returns 1 on success, 0 on bad arguments or if `capacity` (complex
/// samples) is too small. See Lyons, "Understanding Digital Signal
/// Processing", 3rd ed., 5.3 and 10.1, for windowed-sinc design and
/// decimation.
int dsp_channelize(const float *iq, size_t count, double sample_rate,
                   double offset_hz, double bandwidth_hz, int decimation,
                   float *out, size_t capacity, dsp_channel_info *info);

// MARK: - Spectrogram and emission detection

/// Computes a power spectrogram: frames of `fft_size` samples every `hop`
/// samples, Hann window, |X|^2 normalized so that a full-scale tone centered
/// on a bin reads 1.0 (0 dBFS), reordered so DC is at bin fft_size / 2.
/// Writes frames * fft_size linear power values, row by row (frame major).
/// Returns the number of frames written, at most `max_frames`.
///
/// With this scaling, complex white noise of total power s2 reads
/// s2 * enbw / fft_size per bin on average, where enbw = 1.5 for Hann.
int dsp_spectrogram(const float *iq, size_t count, int fft_size, int hop,
                    float *out_power, int max_frames);

/// Parameters for dsp_detect_emissions.
typedef struct dsp_detect_params {
    /// Probability of false alarm per time-frequency cell, e.g. 1e-6. The
    /// threshold is -ln(pfa) times the local noise mean, which is exact for
    /// a single periodogram cell of complex Gaussian noise (exponentially
    /// distributed power). Richards, "Fundamentals of Radar Signal
    /// Processing", 2nd ed., 6.2.
    double pfa;
    /// Half-width, in bins, of the frequency window used to estimate the
    /// noise floor of each bin (0 chooses fft_size / 16).
    int noise_window_bins;
    /// Bins next to the bin under test that the noise estimate ignores.
    int guard_bins;
    /// Components with fewer cells than this are discarded as false alarms.
    int min_cells;
    /// Known noise power per bin (dsp_spectrogram scaling), used for every
    /// bin instead of the estimate below. 0 or less: estimate it.
    double noise_power;
} dsp_detect_params;

/// One detected emission: a connected region of above-threshold cells.
typedef struct dsp_emission_box {
    int frame_first, frame_last;  // inclusive
    int bin_first, bin_last;      // inclusive, in centered bin numbering
    int cells;                    // cells above threshold
    int label;                    // value used for this box in `labels`
    double peak_power;            // linear, highest cell
    double energy;                // sum of (power - noise) over its cells
    double peak_snr;              // peak_power / noise at that bin
} dsp_emission_box;

/// Detects emissions in a spectrogram from dsp_spectrogram.
///
/// Noise floor (two stages, so that narrow signals that are on all the time,
/// such as a carrier, do not raise their own noise estimate):
///  1. per bin, the median power over time, divided by ln 2 (the median of
///     an exponential variable is ln 2 times its mean);
///  2. per bin, the 25th percentile of stage 1 over the neighboring bins
///     within noise_window_bins, guard bins excluded. This ordered-statistic
///     step follows OS-CFAR (Rohling, IEEE Trans. AES-19(4), 1983).
///
/// Cells above threshold are grouped into 8-connected components. A bin
/// above threshold in at least 80% of frames (8 frames or more) is
/// persistent, and cells connect only to cells of the same kind (persistent
/// or transient), so a sweep or pulse crossing a carrier is not chained to
/// it. Small
/// components (under 8 cells) next to a component at least four times their
/// size (within a frame and four bins) are folded into it: they are the
/// sidelobes of a pulse's spectrum, not separate emissions. Writes
/// the noise floor per bin (linear) to `noise_out` (fft_size values, may be
/// NULL) and a label per cell to `labels` (frames * fft_size ints, 0 for
/// background, may be NULL). Returns the number of boxes found; if more
/// than `capacity` exist, the strongest by energy are kept.
int dsp_detect_emissions(const float *power, int frames, int fft_size,
                         const dsp_detect_params *params,
                         dsp_emission_box *boxes, int capacity,
                         float *noise_out, int32_t *labels);

// MARK: - Pulses

/// Parameters for dsp_extract_pulses.
typedef struct dsp_pulse_params {
    /// Sample rate of the buffer, samples per second.
    double sample_rate;
    /// Noise power per complex sample (linear). 0 or less: estimate it from
    /// the buffer's lower power quantile, which assumes the signal is off for
    /// at least 30% of the time.
    double noise_power;
    /// Detection threshold above the noise power, in dB. 0 or less uses 13 dB.
    double threshold_db;
    /// A pulse ends when the power drops below threshold minus this many dB.
    double hysteresis_db;
    /// Moving-average length, in samples, applied to |x|^2 before edge
    /// detection. 1 means none. Symmetric, so it does not bias TOA.
    int smoothing;
    /// Pulses shorter than this many samples (between threshold crossings)
    /// are dropped.
    int min_samples;
    /// Two pulses separated by fewer than this many samples below threshold
    /// are merged into one (bridges noise dips inside a pulse).
    int merge_gap_samples;
} dsp_pulse_params;

/// Pulse flags.
enum {
    DSP_PULSE_TRUNCATED_START = 1,  // the pulse was already on at the buffer start
    DSP_PULSE_TRUNCATED_END = 2,    // the pulse was still on at the buffer end
    DSP_PULSE_EDGES_UNRESOLVED = 4  // a 10-90% edge is shorter than one sample
};

/// A pulse descriptor word: the externals of one pulse.
typedef struct dsp_pdw {
    /// Time of arrival: the leading edge's 50%-amplitude point, linearly
    /// interpolated between samples. Seconds from the buffer start.
    double toa;
    /// Pulse width: 50% leading edge to 50% trailing edge, seconds.
    double pulse_width;
    /// 10% to 90% amplitude rise and 90% to 10% fall times, seconds.
    double rise_time, fall_time;
    /// Pulse-top power (median power between the 90% points), linear
    /// (1.0 = full scale), and the highest sample power.
    double top_power, peak_power;
    /// top_power over the noise power, in dB.
    double snr_db;
    /// Carrier frequency offset from 0 Hz, from the phase of the lag-one
    /// autocorrelation over the pulse top (Kay, IEEE Trans. ASSP 37(12),
    /// 1989, eq. 4 with uniform weights).
    double frequency_hz;
    /// Linear FM slope inside the pulse (Hz per second) from a straight-line
    /// fit to the frequency of up to 16 segments of the pulse top. 0 when
    /// the top is too short to fit.
    double chirp_hz_per_s;
    /// Standard deviation of the segment frequencies about that line, Hz:
    /// large values mean non-linear frequency or phase modulation.
    double frequency_residual_hz;
    /// Samples between the threshold crossings.
    int64_t first_sample, last_sample;
    int flags;
} dsp_pdw;

/// Finds the pulses in a buffer and measures each one. Returns the number
/// of pulses written (at most `capacity`; extra pulses are counted but not
/// written, so a return value above `capacity` means the buffer was too
/// small). Writes the noise power used to `noise_used` if not NULL.
int dsp_extract_pulses(const float *iq, size_t count,
                       const dsp_pulse_params *params,
                       dsp_pdw *out, int capacity, double *noise_used);

// MARK: - Frequency

/// Mean frequency of a buffer, in hertz, from the phase of its lag-one
/// autocorrelation (power-weighted mean frequency). Also returns, through
/// `segment_std_hz`, the standard deviation of the same estimate over
/// `segments` equal parts (pass 0 to skip), for a Type A uncertainty.
double dsp_mean_frequency(const float *iq, size_t count, double sample_rate,
                          int segments, double *segment_std_hz);

#ifdef __cplusplus
}
#endif

#endif
