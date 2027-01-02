// open-SIGINT-station: C++ DSP core, C interface.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Two-tone FSK with a known sync word, as weather balloons send it.

#ifndef OPEN_SIGINT_DSP_FSK_H
#define OPEN_SIGINT_DSP_FSK_H

#ifdef __cplusplus
extern "C" {
#endif

/// A place where the sync word was found.
typedef struct dsp_fsk_hit {
    /// Sample at which its first bit starts.
    double start;
    /// Middle between the two tones, hertz from 0.
    double center;
    /// How far a 1 is above the middle, hertz; negative when the tones are swapped.
    double deviation;
    /// How well it matches, 0 to 1.
    double score;
} dsp_fsk_hit;

/// Finds a sync word, with either sense of the tones.
/// - hertz: the frequency at each sample (`dsp_packet_frequency`).
/// - limit: frequencies further than this from 0 count as this far.
/// - sync: one byte a bit, 0 or 1.
/// - least: the score a hit needs.
/// Returns how many hits were written, in order of time.
int dsp_fsk_find(const float *hertz, int count, double limit, double samples_per_bit, const unsigned char *sync, int bits,
                 double least, dsp_fsk_hit *hits, int capacity);

/// Reads `bits` bits from the start of a hit, sync word included. Writes one
/// value a bit to `soft`: positive for a 1, and the larger the surer. Corrects
/// the hit's start, middle and deviation by what is there, the deviation
/// between `least_deviation` and `most_deviation` hertz. `plain` gets the bits by
/// the frequency alone: worse in noise, but it does not mind a signal whose
/// phase is not as expected, as one rebuilt from sound. Returns 1, or 0 when
/// the samples end before the bits do or the sync word does not fit after all.
int dsp_fsk_read(const float *iq, const float *hertz, int count, double sample_rate, double limit, double samples_per_bit,
                 const unsigned char *sync, int sync_bits, double least_deviation, double most_deviation, int bits,
                 dsp_fsk_hit *hit, float *soft, float *plain);

#ifdef __cplusplus
}
#endif

#endif
