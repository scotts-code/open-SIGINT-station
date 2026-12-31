// open-SIGINT-station: C++ DSP core, C interface.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Search for known 8-PSK symbols at fixed places in a repeating frame, for
// recognizing serial-tone modems. Nothing unknown is demodulated: only the
// match with the known symbols is reported.

#ifndef OPEN_SIGINT_DSP_KNOWN_H
#define OPEN_SIGINT_DSP_KNOWN_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct dsp_known_match {
    /// Share of the energy in the known symbols that the pattern explains:
    /// 1 is perfect, noise gives about 1 / block length.
    double coherence;
    /// Start of the frame, input samples (two per symbol).
    int offset;
    /// Offset of the carrier from 0 Hz, cycles per symbol.
    double frequency;
    /// How much longer the sender's symbols are than nominal, as a fraction.
    double stretch;
    /// Blocks of known symbols compared, counting those with little energy
    /// for less: a signal's edge has the energy of one block, not of all.
    double blocks;
} dsp_known_match;

/// Best match of a pattern with the signal, over every frame start and the
/// given carrier offsets: the one furthest above `noise`, the coherence noise
/// gives, for the number of blocks it rests on. The signal is interleaved IQ, two samples per
/// symbol, `count` complex samples.
///
/// The pattern is `pattern_blocks` blocks of `block_length` symbols, each
/// 0 to 7 (steps of 45 degrees), the k-th block starting at symbol
/// `positions[k]` of the frame. Each block is matched on its own, so the
/// phase may wander between blocks. With `alternatives` above 1, `pattern`
/// holds that many versions of every block, one version after the other, and
/// the best version of each block counts.
///
/// `period` is the frame length in symbols: every repeat of the frame in the
/// signal is added up. 0 looks for one frame only, anywhere.
/// `stretches` are the clock errors to try: sound cards differ by up to about
/// a thousandth, which moves the symbols by several over a few seconds.
/// Returns 0 when the signal is too short or an argument is out of range.
int dsp_known_search(const float *iq, int count, const unsigned char *pattern, const int *positions, int pattern_blocks,
                     int block_length, int alternatives, int period, const double *frequencies, int frequency_count,
                     const double *stretches, int stretch_count, double noise, dsp_known_match *out);

/// How well words of `word` groups of three soft bits that are sent three
/// times over repeat (ALE): for a word starting at each of `places` groups, the
/// normalized correlation of its 3 * `word` bits with themselves `lag` bits
/// later, -1 to 1, without the mean of each bit place. `bits` holds at least
/// 3 * (places + word - 1) values.
void dsp_word_repeats(const float *bits, int places, int word, int lag, float *out);

#ifdef __cplusplus
}
#endif

#endif
