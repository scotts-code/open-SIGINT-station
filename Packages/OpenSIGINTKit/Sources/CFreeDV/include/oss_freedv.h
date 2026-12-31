// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// A receive-only C interface over the FreeDV project's RADE receiver
// (ThirdParty/README.md). RADE sends speech as the output of a neural network
// on narrow carriers; this gives back the speech and the call sign.
//
// None of it is thread-safe: one receiver on one thread at a time. A set of
// models may be shared by receivers on different threads.

#ifndef OSS_FREEDV_H
#define OSS_FREEDV_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Input: complex samples at this rate, with the upper sideband dial at 0 Hz,
/// so the signal is centered on +1500 Hz.
#define OSS_FREEDV_INPUT_RATE 8000
/// Output: mono speech, -1 to 1, at this rate.
#define OSS_FREEDV_SPEECH_RATE 16000
/// The most speech one call to `oss_freedv_rx_process` gives.
#define OSS_FREEDV_MAX_SPEECH 1920
/// Longest call sign text, with its ending zero.
#define OSS_FREEDV_MAX_TEXT 64

typedef struct oss_freedv_models oss_freedv_models;
typedef struct oss_freedv_rx oss_freedv_rx;

/// Opens the models at these paths. They stay on disk and are read as needed.
/// NULL when a file is missing or is not what it should be.
oss_freedv_models *oss_freedv_models_open(const char *v1, const char *v2, const char *v2_sync, const char *speech);
/// Call after every receiver made from it is closed.
void oss_freedv_models_close(oss_freedv_models *models);

/// A receiver for RADE V1 or V2 (`version` 1 or 2); the two cannot read each
/// other. NULL when it cannot be made.
oss_freedv_rx *oss_freedv_rx_open(const oss_freedv_models *models, int version);
void oss_freedv_rx_close(oss_freedv_rx *rx);

typedef struct {
    /// Locked onto a signal.
    bool synced;
    /// This call ended a transmission.
    bool ended;
    /// Signal to noise in 3 kHz, dB; meaningful while locked.
    float snr_db;
    /// How far the signal is from +1500 Hz, Hz; meaningful while locked.
    float offset_hz;
    /// Samples written to `speech`.
    int speech_count;
    /// The call sign, when this call completed one; otherwise empty.
    char text[OSS_FREEDV_MAX_TEXT];
} oss_freedv_result;

/// Samples (I and Q pairs) the next call needs, and the most it ever needs.
int oss_freedv_rx_needed(const oss_freedv_rx *rx);
int oss_freedv_rx_most_needed(const oss_freedv_rx *rx);
/// Takes exactly `oss_freedv_rx_needed` samples, I and Q interleaved.
/// `speech` has room for `OSS_FREEDV_MAX_SPEECH`.
oss_freedv_result oss_freedv_rx_process(oss_freedv_rx *rx, const float *iq, float *speech);

#ifdef __cplusplus
}
#endif

#endif
