// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#pragma once

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Noise blanker: silences I/Q samples while a short, strong click passes.
/// It has to run before any narrow filter, which would stretch the click.
/// Samples come out `dsp_blanker_delay` late, so that the signal can fade
/// out before the click begins.
typedef struct dsp_blanker dsp_blanker;

/// A click is a sample more than `threshold_db` above the average power.
/// Null when the rate is not above zero.
dsp_blanker *dsp_blanker_create(double sample_rate, double threshold_db);
void dsp_blanker_destroy(dsp_blanker *blanker);
void dsp_blanker_reset(dsp_blanker *blanker);
void dsp_blanker_set_threshold(dsp_blanker *blanker, double threshold_db);
/// Samples of delay.
size_t dsp_blanker_delay(const dsp_blanker *blanker);
/// `count` interleaved I/Q samples in and out; `out` may be `iq`. Returns
/// how many samples were silenced or faded.
size_t dsp_blanker_process(dsp_blanker *blanker, const float *iq, size_t count, float *out);

#ifdef __cplusplus
}
#endif
