// open-SIGINT-station: sound mixing, C interface.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// What the sound output's mixer runs on the sound card's own thread: no
// call here but create and destroy allocates, locks or waits.

#ifndef OPEN_SIGINT_DSP_SOUND_H
#define OPEN_SIGINT_DSP_SOUND_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Samples before and after a place in the queue that reading there needs.
#define DSP_SOUND_BEFORE 15
#define DSP_SOUND_AFTER 16

/// Builds the read filter's table, so that the first read doesn't.
void dsp_sound_prepare(void);

/// Reads a queue of samples at a rate close to 1, between its samples: the
/// result is flat to about 20 kHz at 48 kHz, and exact at a rate of 1 from a
/// whole sample.
///
/// The queue is a ring of `capacity` samples with `count` waiting from
/// `start` on; the DSP_SOUND_BEFORE samples before `start` must still be
/// there. `*phase` (0 to 1) is how far past `start` the next output lies,
/// and is moved on. Writes at most `frames` samples to `out`, returns how
/// many, and puts the whole samples used up in `*used`.
size_t dsp_sound_read(const float *ring, size_t capacity, size_t start, size_t count, double *phase, double rate, float *out,
                      size_t frames, size_t *used);

/// Keeps a left and a right signal within -1...1, with the same gain on
/// both. It looks 63 samples (1.3 ms at 48 kHz) ahead, so the gain is down
/// smoothly before a peak arrives; while no peak is over, the samples pass
/// unchanged, 63 samples later.
typedef struct dsp_limiter dsp_limiter;
#define DSP_LIMITER_DELAY 63

/// `release_samples` is the time constant of the gain's way back up.
dsp_limiter *dsp_limiter_create(double release_samples);
void dsp_limiter_destroy(dsp_limiter *limiter);
void dsp_limiter_process(dsp_limiter *limiter, float *left, float *right, size_t count);

#ifdef __cplusplus
}
#endif

#endif
