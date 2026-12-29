// open-SIGINT-station: C++ DSP core, Mode S and ADS-B frames at 1090 MHz.
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.
//
// Written from the public description of the signal (ICAO Annex 10, volume
// IV; J. Sun, "The 1090 Megahertz Riddle", 2nd edition). A frame is on-off
// keyed: a preamble of four 0.5 us pulses at 0, 1, 3.5 and 4.5 us, then from
// 8 us on 56 or 112 bits of 1 us, each with its pulse in the first half (1)
// or the second half (0). The last 24 bits are a parity check.
//
// 1. The band is interpolated to at least 8 MS/s, so a frame can be read at
//    the right moment whatever the receiver's sample timing.
// 2. The power is averaged over most of half a bit.
// 3. A preamble is four pulses that stand out from the gaps between them.
// 4. Each bit is the stronger half. A few start moments around the
//    preamble are tried until the parity check holds.
//
// What counts as holding depends on the frame. ADS-B (formats 17 and 18)
// has a plain check. All-call replies (11) mix in an interrogator number of
// 7 bits. Other replies mix in the aircraft's address, so they count only
// when that address was heard in one of the first two kinds.

#ifndef OPEN_SIGINT_DSP_MODES_H
#define OPEN_SIGINT_DSP_MODES_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct dsp_modes_frame {
    /// Start of the preamble, in input samples (with a fraction).
    double start;
    /// 7 or 14.
    int length;
    uint8_t bytes[14];
    /// The aircraft's 24-bit address.
    uint32_t address;
    /// Bits put right with the parity check: 0 or 1.
    int corrected;
    /// Mean power of the pulses, and of the band with nothing in it.
    float signal_power;
    float noise_power;
} dsp_modes_frame;

/// Lowest sample rate that holds the 0.5 us pulses.
#define DSP_MODES_MINIMUM_RATE 1.95e6

/// Finds frames in `count` complex samples (interleaved floats), 1090 MHz
/// near 0 Hz. `known` holds `known_count` addresses heard lately. Writes at
/// most `capacity` frames in time order; returns how many. `preambles`, if not
/// NULL, gets how many preambles were found, whether or not they could be read.
size_t dsp_modes_find(const float *iq, size_t count, double sample_rate, const uint32_t *known, size_t known_count,
                      dsp_modes_frame *frames, size_t capacity, size_t *preambles);

/// The 24-bit Mode S parity of all but the last three bytes, exclusive-or the last three:
/// 0 for an intact ADS-B frame.
uint32_t dsp_modes_parity(const uint8_t *bytes, int length);

#ifdef __cplusplus
}
#endif

#endif
