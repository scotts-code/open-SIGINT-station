// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Build settings for the parts of Opus in ThirdParty, in place of the file its
// configure script writes. The processor's own vector instructions (NEON on
// Apple silicon, SSE2 on Intel) are picked by the compiler, so Opus's run-time
// choice between them is left out.

#ifndef OSS_FREEDV_CONFIG_H
#define OSS_FREEDV_CONFIG_H

#define OPUS_BUILD 1
#define VAR_ARRAYS 1
#define FLOAT_APPROX 1
#define HAVE_LRINT 1
#define HAVE_LRINTF 1
#define HAVE_STDINT_H 1
#define DISABLE_DEBUG_FLOAT 1
// The weights are read from files, not compiled in.
#define USE_WEIGHTS_FILE 1
#define SUPPRESS_PERF_WARNINGS 1

#endif
