// open-SIGINT-station: C++ DSP core, C interface.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Receiver for short transmissions of slowly keyed tones with known sync
// blocks and a low-density parity-check code, such as FT4. The Swift code
// describes the mode, judges what is found and reads the message.

#ifndef OPEN_SIGINT_DSP_SLOTS_H
#define OPEN_SIGINT_DSP_SLOTS_H

#include "dsp_core.h"

#ifdef __cplusplus
extern "C" {
#endif

// MARK: Error correction

typedef struct dsp_code dsp_code;

/// A code given by its parity checks: `checks` rows of `width` bit numbers,
/// counted from 0, with -1 where a row has fewer. The payload is `payload`
/// bits from bit `payload_start` on; the parity bits are the others. The last
/// `crc_bits` of the payload are the remainder of the bits before them,
/// followed by zeros up to `crc_length` bits, for the polynomial `crc_poly`
/// (without its top bit), XORed with `crc_xor`.
/// Returns null when the checks do not settle every parity bit.
dsp_code *dsp_code_create(const int *check_bits, int checks, int width, int bits, int payload, int payload_start, int crc_bits,
                          unsigned crc_poly, int crc_length, unsigned crc_xor);
void dsp_code_destroy(dsp_code *code);

/// The codeword for the payload's message bits (those before the CRC).
void dsp_code_encode(const dsp_code *code, const unsigned char *message, unsigned char *codeword);

/// Corrects one received word. `llr` is the logarithm of the odds of a 0 for
/// each bit. Belief propagation comes first; when it does not settle and
/// `depth` is above 0, the likeliest codeword within `depth` (1 or 2) changes
/// of the most reliable independent bits. Returns 0 when nothing with a right
/// CRC was found, 1 for belief propagation, 2 for the search.
int dsp_code_decode(const dsp_code *code, const double *llr, int iterations, int depth, unsigned char *codeword);

// MARK: Tones

/// A mode's waveform. All lengths are at the rate the samples come in.
typedef struct dsp_slot_mode {
    int tones;
    int symbols;
    /// Samples in a symbol, a power of two and a multiple of 32.
    int symbol_samples;
    /// Sync blocks of `sync_length` symbols, from symbols `sync_starts` on.
    int sync_blocks;
    int sync_length;
    const int *sync_starts;
    const int *sync_tones;
    int bits_per_symbol;
    /// Tone for each value of a symbol's bits, first bit highest.
    const int *tone_map;
    /// Bandwidth-time product of the Gaussian smoothing, 0 for none.
    double smoothing;
} dsp_slot_mode;

typedef struct dsp_slot_candidate {
    /// First sample of the first symbol, and the lowest tone's frequency in
    /// cycles a sample.
    double start;
    double frequency;
    /// How far the sync tones stand out, in standard deviations of noise.
    double score;
} dsp_slot_candidate;

/// Places where the sync blocks stand out, best first. Looks for the lowest
/// tone from `low` to `high` cycles a sample, starting from sample
/// `first_start` to `last_start`. Returns how many were written.
int dsp_slot_search(const dsp_slot_mode *mode, const float *iq, int count, double low, double high, int first_start, int last_start,
                    double least_score, dsp_slot_candidate *found, int most);

/// Settles the exact time and frequency of a candidate and measures every
/// tone of every symbol. `spectra` holds 2 * `symbols` * `tones` floats.
/// Returns the share of sync symbols whose own tone is the strongest.
double dsp_slot_refine(const dsp_slot_mode *mode, const float *iq, int count, dsp_slot_candidate *candidate, float *spectra);

/// Reads the data bits of a transmission from its tones and corrects them,
/// joining `joined` symbols in a row by their carrier phase. The tones and the
/// code are read in turns, up to `rounds` times, each helped by the other.
/// `depth` as in `dsp_code_decode`, and so is the result.
int dsp_slot_read(const dsp_slot_mode *mode, const dsp_code *code, const float *spectra, int joined, int rounds, int depth,
                  unsigned char *codeword);

/// How well the `tones` sent fit what was received.
typedef struct dsp_slot_fit {
    /// Mean power of the sent tones over the mean of the other tones.
    double ratio;
    /// Share of data symbols whose own tone is the strongest.
    double right;
    /// Share of the power, each symbol counted alike, that is in the sent tones.
    double share;
    /// Mean power of the sent tones, 1024 for a signal of amplitude 1 without noise.
    double power;
    /// Data bits heard, and those whose strongest tone says otherwise.
    int bits;
    int wrong_bits;
} dsp_slot_fit;

dsp_slot_fit dsp_slot_measure(const dsp_slot_mode *mode, const float *spectra, const int *tones);

/// Noise power of one sample, from the median over the band from `low` to
/// `high` cycles a sample, which signals in less than half of it barely move.
/// Parts without any signal at all (before the capture) are left out.
double dsp_slot_noise(const float *iq, int count, int size, double low, double high);

/// One transmission as complex samples, added to `iq` with amplitude 1 at
/// phase `phase`.
void dsp_slot_modulate(const dsp_slot_mode *mode, const int *tones, double start, double frequency, double amplitude, double phase,
                       float *iq, int count);

/// Takes a decoded transmission out of the samples, following its fading over
/// about `window` symbols.
void dsp_slot_subtract(const dsp_slot_mode *mode, const int *tones, double start, double frequency, double window, float *iq, int count);

#ifdef __cplusplus
}
#endif

#endif
