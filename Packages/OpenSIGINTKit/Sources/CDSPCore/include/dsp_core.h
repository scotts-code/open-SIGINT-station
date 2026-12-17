// open-SIGINT-station: C++ DSP core, C interface.
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.
//
// The DSP core is written in C++ and exposed to Swift through this plain C
// interface, so it can be called from Swift without C++ interoperability and
// reused from other languages.
//
// Sample convention: complex baseband samples are interleaved float pairs
// (I0, Q0, I1, Q1, ...). A complex sample of magnitude 1.0 is full scale
// (0 dBFS).

#ifndef OPEN_SIGINT_DSP_CORE_H
#define OPEN_SIGINT_DSP_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Returns 1 when FFTs run on Apple's Accelerate vDSP, 0 for the portable fallback.
int dsp_uses_accelerate(void);

/// Returns 1 when n is a supported FFT size: a power of two from 16 to 1,048,576.
int dsp_fft_size_supported(int n);

// MARK: - FFT

typedef struct dsp_fft dsp_fft;

/// Creates a forward complex FFT of size n. Returns NULL if n is not supported.
dsp_fft *dsp_fft_create(int n);
void dsp_fft_destroy(dsp_fft *fft);
int dsp_fft_size(const dsp_fft *fft);

/// Forward FFT, unnormalised: X[k] = sum x[n] e^(-j 2 pi k n / N).
/// `in` and `out` hold n interleaved complex samples; they may be the same buffer.
void dsp_fft_forward(dsp_fft *fft, const float *in, float *out);

// MARK: - Windows

typedef enum dsp_window {
    DSP_WINDOW_RECTANGULAR = 0,
    DSP_WINDOW_HANN = 1,
    DSP_WINDOW_BLACKMAN_HARRIS = 2,  // 4-term, -92 dB sidelobes
    DSP_WINDOW_FLAT_TOP = 3          // amplitude-accurate, wide main lobe
} dsp_window;

/// Fills `out` with n coefficients of a periodic (DFT-even) window.
void dsp_window_fill(dsp_window window, int n, float *out);

/// Coherent gain: mean of the window coefficients. Scales a tone's amplitude.
double dsp_window_coherent_gain(dsp_window window, int n);

/// Equivalent noise bandwidth in bins: n * sum(w^2) / sum(w)^2.
double dsp_window_enbw_bins(dsp_window window, int n);

// MARK: - Spectrum

typedef struct dsp_spectrum dsp_spectrum;

/// A power spectrum estimator: window, FFT, |X|^2, optional exponential
/// averaging, conversion to dBFS and reordering so the center frequency is
/// in the middle (bin n/2), lowest frequency first.
///
/// Scaling: a full-scale complex tone centered on a bin reads 0 dBFS whatever
/// the window. Noise reads lower than with a rectangular window by the
/// window's ENBW; use dsp_window_enbw_bins to convert to a density.
dsp_spectrum *dsp_spectrum_create(int n, dsp_window window);
void dsp_spectrum_destroy(dsp_spectrum *spectrum);
int dsp_spectrum_size(const dsp_spectrum *spectrum);

/// Averaging factor alpha in (0, 1]: avg = alpha * new + (1 - alpha) * avg.
/// 1 means no averaging. Values outside (0, 1] are clamped.
void dsp_spectrum_set_averaging(dsp_spectrum *spectrum, float alpha);

/// Clears the running average.
void dsp_spectrum_reset(dsp_spectrum *spectrum);

/// Processes one frame of n interleaved complex samples and writes n power
/// values in dBFS to `out_db`, centered (DC at index n/2). Returns the number
/// of frames averaged so far.
int dsp_spectrum_process(dsp_spectrum *spectrum, const float *iq, float *out_db);

/// Adds one frame of n interleaved complex samples to the frames waiting
/// for dsp_spectrum_take, without touching the running average.
void dsp_spectrum_accumulate(dsp_spectrum *spectrum, const float *iq);

/// Folds the frames added since the last take into the running average as
/// their mean (each frame weighted equally; the averaging time is the same
/// as frame by frame) and writes the average in dBFS to `out_db`, centered.
/// Returns the number of frames taken; 0 (and `out_db` untouched) if none.
int dsp_spectrum_take(dsp_spectrum *spectrum, float *out_db);

// MARK: - Sample format conversion

/// Converts interleaved signed 16-bit IQ to float, scaling 32768 to 1.0.
void dsp_convert_ci16_to_cf32(const int16_t *in, float *out, size_t count_complex);

/// Converts interleaved signed 8-bit IQ to float, scaling 128 to 1.0.
void dsp_convert_ci8_to_cf32(const int8_t *in, float *out, size_t count_complex);

/// Converts interleaved unsigned 8-bit IQ (RTL-SDR style, offset 127.5) to float.
void dsp_convert_cu8_to_cf32(const uint8_t *in, float *out, size_t count_complex);

#ifdef __cplusplus
}
#endif

#endif
