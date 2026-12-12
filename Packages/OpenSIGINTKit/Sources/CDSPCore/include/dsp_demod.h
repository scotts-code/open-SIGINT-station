// open-SIGINT-station: audio demodulator, C interface.
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.
//
// Turns one channel of a wideband IQ capture into listenable mono audio:
//
//   mix the VFO to 0 Hz -> half-band decimators -> resample to the mode's
//   IF rate -> channel filter (the "filter width") -> demodulate -> resample
//   to the audio rate (with the audio low-pass) -> AGC -> squelch.
//
// IF rates: 12 kHz for SSB and CW, 24 kHz for AM, 48 kHz for NFM and
// 240 kHz for WFM. Audio is mono float, nominally within +/-1.

#ifndef OPEN_SIGINT_DSP_DEMOD_H
#define OPEN_SIGINT_DSP_DEMOD_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum dsp_demod_mode {
    DSP_DEMOD_AM = 0,
    DSP_DEMOD_USB = 1,
    DSP_DEMOD_LSB = 2,
    DSP_DEMOD_CW = 3,
    DSP_DEMOD_NFM = 4,
    DSP_DEMOD_WFM = 5
} dsp_demod_mode;

typedef enum dsp_demod_agc {
    DSP_DEMOD_AGC_OFF = 0,
    DSP_DEMOD_AGC_FAST = 1,
    DSP_DEMOD_AGC_SLOW = 2
} dsp_demod_agc;

typedef struct dsp_demod_config {
    dsp_demod_mode mode;
    /// Complex input samples per second.
    double input_rate;
    /// Where the signal sits in the baseband: VFO minus capture center, Hz.
    double offset_hz;
    /// Filter width in Hz. AM, NFM, WFM and CW: the whole passband, centered
    /// on the VFO. USB and LSB: the audio passband width above the low cut.
    double bandwidth_hz;
    /// CW: the tone heard for a carrier exactly on the VFO.
    double cw_pitch_hz;
    /// Output samples per second, usually 48,000.
    double audio_rate;
    dsp_demod_agc agc;
    /// Fixed audio gain in dB used when the AGC is off (AM, SSB, CW).
    double manual_gain_db;
    /// Squelch threshold on the channel power in dBFS; at or below -200 the
    /// squelch is always open.
    double squelch_db;
    /// FM de-emphasis time constant in microseconds (75 in the Americas, 50
    /// elsewhere for WFM); 0 turns it off.
    double deemphasis_us;
} dsp_demod_config;

typedef struct dsp_demod dsp_demod;

/// Fills `config` with defaults for `mode`: 48 kHz audio, slow AGC, squelch
/// open, a typical filter width, 75 us de-emphasis for WFM.
void dsp_demod_default_config(dsp_demod_mode mode, double input_rate, dsp_demod_config *config);

/// Returns NULL if the configuration is unusable (rates not positive).
dsp_demod *dsp_demod_create(const dsp_demod_config *config);
void dsp_demod_destroy(dsp_demod *demod);

/// Applies a new configuration. A change of offset, AGC, gain or squelch
/// takes effect without a gap; a new filter width rebuilds the channel
/// filter; a new mode or rate rebuilds the chain. Returns 0, or -1 if the
/// configuration is unusable (the old one stays).
int dsp_demod_configure(dsp_demod *demod, const dsp_demod_config *config);

/// Clears all filter history, as after a gap in the input.
void dsp_demod_reset(dsp_demod *demod);

/// The IF rate the current mode works at.
double dsp_demod_if_rate(const dsp_demod *demod);

/// Room `audio` needs for `count` input samples.
size_t dsp_demod_max_output(const dsp_demod *demod, size_t count);

/// Demodulates `count` interleaved complex samples. Writes at most
/// `capacity` audio samples and returns how many it wrote.
size_t dsp_demod_process(dsp_demod *demod, const float *iq, size_t count, float *audio, size_t capacity);

/// Smoothed power in the channel filter, dBFS.
double dsp_demod_level_db(const dsp_demod *demod);

/// 1 while the squelch is open.
int dsp_demod_squelch_open(const dsp_demod *demod);

#ifdef __cplusplus
}
#endif

#endif
