// open-SIGINT-station: C++ DSP core, C interface.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Inner loop of the SELCAL decoder: a quick look through a band, which may
// hold many channels, for carriers with pairs of SELCAL tones above them.

#ifndef OPEN_SIGINT_DSP_SELCAL_H
#define OPEN_SIGINT_DSP_SELCAL_H

#include "dsp_core.h"

#ifdef __cplusplus
extern "C" {
#endif

/// The spectra of a band, half a second at a time. They show the carriers,
/// and give back the signal around each one without going over the whole
/// band again.
typedef struct dsp_selcal_band dsp_selcal_band;

/// Takes in `count` interleaved samples, of which the offsets from `lo` to
/// `hi` Hz are searched. NULL when there are too few, or no memory.
dsp_selcal_band *dsp_selcal_band_create(const float *iq, int count, double rate, double lo, double hi);
void dsp_selcal_band_destroy(dsp_selcal_band *band);

/// Offsets in hertz, from the center of the samples, of carriers that have
/// two of the `tones` above them for long enough to be looked at closely. The
/// likeliest come first. Returns how many, at most `most`.
int dsp_selcal_band_carriers(const dsp_selcal_band *band, const double *tones, int tone_count, double *out, int most);

/// Sample rate of the pieces of signal below, and how many samples they have.
double dsp_selcal_band_rate(const dsp_selcal_band *band);
int dsp_selcal_band_length(const dsp_selcal_band *band);

/// The signal within about 1.3 kHz of `hz`, as `dsp_selcal_band_length`
/// interleaved samples from the same start. Returns the offset in hertz that
/// is now at 0 Hz: the spectrum line nearest to `hz`.
double dsp_selcal_band_extract(dsp_selcal_band *band, double hz, float *out);

/// Power spectra of pieces of `size` samples every `hop`, each multiplied by
/// `window` and padded with zeros to the FFT's size. Writes `bins` values a
/// piece, from bin `lowest` (may be negative). Returns the number of pieces.
int dsp_selcal_spectra(dsp_fft *fft, const float *iq, int count, const float *window, int size, int hop, int lowest, int bins,
                       float *power);

#ifdef __cplusplus
}
#endif

#endif
