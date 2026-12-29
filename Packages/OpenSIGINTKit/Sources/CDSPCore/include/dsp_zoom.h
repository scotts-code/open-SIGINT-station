// open-SIGINT-station: C++ DSP core, zoom band extraction.
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.

#ifndef OPEN_SIGINT_DSP_ZOOM_H
#define OPEN_SIGINT_DSP_ZOOM_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Moves one part of a wide capture to 0 Hz and lowers its sample rate, so
/// a modest FFT resolves it finely.
///
/// The part within a quarter of the output rate each side of 0 Hz passes
/// with unity gain (flat to 0.001 dB) and everything that would fold into
/// it is at least 90 dB down. With a decimation of 1 there is no filter:
/// the capture is only shifted.
typedef struct dsp_zoom dsp_zoom;

/// `shift` is the frequency to bring to 0 Hz as a fraction of the input
/// sample rate (-0.5 to 0.5). Returns NULL if decimation is not 1 to 4096.
dsp_zoom *dsp_zoom_create(double shift, int decimation);
void dsp_zoom_destroy(dsp_zoom *zoom);

/// Forgets the samples held in the filter (after a gap).
void dsp_zoom_reset(dsp_zoom *zoom);

/// Takes `count` interleaved complex samples and writes the outputs they
/// complete to `out`, which must have room for `count / decimation + 1`
/// complex samples. Returns how many were written.
size_t dsp_zoom_process(dsp_zoom *zoom, const float *in, size_t count, float *out);

#ifdef __cplusplus
}
#endif

#endif
