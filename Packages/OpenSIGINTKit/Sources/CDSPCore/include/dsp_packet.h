// open-SIGINT-station: C++ DSP core, C interface.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Inner loops of the packet radio (AX.25 at 1200 baud, Bell 202) decoder.

#ifndef OPEN_SIGINT_DSP_PACKET_H
#define OPEN_SIGINT_DSP_PACKET_H

#ifdef __cplusplus
extern "C" {
#endif

/// Hertz between each sample of interleaved IQ and the one before it.
void dsp_packet_frequency(const float *iq, int count, double sample_rate, float *hertz);

/// Level of a tone over `size` samples from each sample on. Writes
/// `count` - `size` + 1 values.
void dsp_packet_tone(const float *audio, int count, double radians, int size, float *level);

/// What an FM signal with two audio tones looks like, for one bit of either
/// tone and every phase the tone may start with.
typedef struct dsp_packet_wave dsp_packet_wave;

/// - size: samples in a bit.
/// - offset: how far the carrier is from 0 Hz.
/// - low_tone, high_tone: frequencies of the two tones, close to 1200 and 2200 Hz, or 1300 and 2100 Hz.
/// - low_deviation, high_deviation: peak deviation while each is sent, hertz.
/// Returns null on bad input or when there is no memory.
dsp_packet_wave *dsp_packet_wave_create(int size, double sample_rate, double offset, double low_tone, double high_tone,
                                        double low_deviation, double high_deviation);
void dsp_packet_wave_destroy(dsp_packet_wave *wave);

/// Most likely sequence of tones in the IQ from sample `start` on, following
/// the carrier's phase. `phase` is the audio's phase at `start` in turns (0
/// to 1/6), and `follow` how quickly it is corrected, in turns a bit. The
/// carrier's phase is averaged over earlier bits, each counting `hold` (0 to
/// 1) times as much as the one after it, and `pull` is how quickly its
/// frequency is corrected, radians a bit: less hold and more pull keep up
/// with an unsteady carrier, more hold reads a steady one better. `step` is
/// the exact length of a bit in samples. Writes one byte a bit to `tones`,
/// if given, 1 for the high tone. If given with it, `margins` gets how narrowly
/// each bit was decided, `choices` 6 values a bit, what was decided on each
/// path, and `last` the path that won: see `dsp_packet_other`. Returns how well the signal fits, 0 to
/// 1, or -1 on bad input.
double dsp_packet_follow(const dsp_packet_wave *wave, const float *iq, int count, double phase, double follow,
                         double hold, double pull, double start, double step, int bits, unsigned char *tones, unsigned char *choices,
                         float *margins, int *last);

/// The tones if the decision at `bit`, on the best path, had gone the other
/// way. `choices` and `last` come from `dsp_packet_follow`. Returns the first
/// bit whose tone changes, or -1 on bad input.
int dsp_packet_other(const dsp_packet_wave *wave, const unsigned char *choices, int last, int bit, int bits, unsigned char *tones);

/// The IQ without the swings of its carrier, which are measured with `tones`
/// as read by `dsp_packet_follow` (same arguments, and the path it gave in
/// `last`), over the bits before and after each. `steady` has room for all of
/// `iq`. Returns 0, or -1 on bad input.
int dsp_packet_steady(const dsp_packet_wave *wave, const float *iq, int count, double phase, double follow, double start, double step,
                      int bits, const unsigned char *tones, int last, double hold, float *steady);

#ifdef __cplusplus
}
#endif

#endif
