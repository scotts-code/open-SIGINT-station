// open-SIGINT-station: C++ DSP core, samples for the simulated receiver.
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.
//
// The simulated receiver has to keep up with real time in debug builds too,
// where only this core is optimized.

#ifndef OPEN_SIGINT_DSP_SYNTH_H
#define OPEN_SIGINT_DSP_SYNTH_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Fills `iq` with complex Gaussian noise of standard deviation `sigma` in
/// each of I and Q. `state` is that of a SplitMix64 generator (Steele, Lea
/// and Flood, OOPSLA 2014) and carries on from call to call; the pairs are
/// made by Box and Muller's method (1958).
void dsp_synth_noise(uint64_t *state, double sigma, float *iq, size_t count_complex);

/// A transmitter as the receiver hears it.
typedef struct dsp_synth_emitter {
    /// Offset from the receiver's center, Hz.
    double offset_hz;
    double amplitude;
    /// On for `on_seconds` at the start of every `period_seconds`; a period
    /// of 0 is always on.
    double period_seconds;
    double on_seconds;
    /// Sweeps upward over this width, centered on the offset, once every
    /// period (on_seconds is then not used); 0 for no sweep.
    double sweep_hz;
} dsp_synth_emitter;

/// Adds an emitter to `iq`, whose first sample is number `start` of the
/// stream. Nothing is added where it is outside the sampled band. `phase`,
/// in cycles, carries on from call to call.
void dsp_synth_add(const dsp_synth_emitter *emitter, double sample_rate, int64_t start, double *phase,
                   float *iq, size_t count_complex);

#ifdef __cplusplus
}
#endif

#endif
