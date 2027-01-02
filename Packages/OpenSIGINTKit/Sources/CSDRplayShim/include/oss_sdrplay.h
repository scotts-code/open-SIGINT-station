// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// A small C interface over the SDRplay API, written for this project.
//
// The SDRplay API is proprietary: neither its headers nor its library are in
// this repository. This shim is compiled against
// the API headers only when they are installed (normally in
// /usr/local/include, by SDRplay's installer), and it loads the API library
// at run time with dlopen. Without the headers every function here reports
// that the API is unavailable, so the project still builds and tests on
// machines and CI runners that do not have it.
//
// Only this file's types cross into Swift; no SDRplay type does.

#ifndef OSS_SDRPLAY_H
#define OSS_SDRPLAY_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define OSS_SDRPLAY_MAX_DEVICES 16
#define OSS_SDRPLAY_SERIAL_LEN 64

typedef struct {
    char serial[OSS_SDRPLAY_SERIAL_LEN];
    /// SDRplay hardware ID: 3 is the RSPduo.
    int hardware_id;
} oss_sdrplay_device_info;

typedef enum {
    /// One tuner, zero IF, 2 to 10.66 MS/s.
    OSS_SDRPLAY_SINGLE_TUNER_1 = 0,
    OSS_SDRPLAY_SINGLE_TUNER_2 = 1,
    /// RSPduo both tuners at once: low IF, two 2 MS/s streams.
    OSS_SDRPLAY_DUAL_TUNER = 2,
} oss_sdrplay_mode;

typedef struct {
    double rf_hz;
    /// IF gain reduction, 20 to 59 dB.
    int gain_reduction_db;
    /// RF gain reduction step; the range depends on frequency and port.
    int lna_state;
    int agc_enabled;
    /// Tuner 1 only: the Hi-Z (AM port 1) input instead of the 50-ohm one.
    int hiz_port;
    /// Tuner 2 only: bias-T power on the antenna input.
    int bias_t;
    int rf_notch;
    int dab_notch;
    /// Tuner 1 Hi-Z only: AM broadcast band notch.
    int am_notch;
} oss_sdrplay_tuner_config;

typedef struct {
    oss_sdrplay_mode mode;
    /// Output sample rate. In dual-tuner mode this must be 2e6.
    double sample_rate_hz;
    /// IF filter bandwidth in kHz: 200, 300, 600, 1536, 5000, 6000, 7000 or 8000.
    int bandwidth_khz;
    /// Reference correction in parts per million.
    double ppm;
    /// Complex samples per block handed to the block callback.
    int block_samples;
    /// Index 0 is tuner 1 (or the only tuner); index 1 is tuner 2 in dual mode.
    oss_sdrplay_tuner_config tuner[2];
} oss_sdrplay_config;

/// Receives `count` interleaved complex float samples (full scale 1.0) for a
/// channel (0 or 1). `start_index` counts samples on that channel since the
/// stream started, including any the API dropped, so a gap shows as a jump.
/// Called on the API's own thread: copy the data and return quickly.
typedef void (*oss_sdrplay_block_fn)(void *context, int channel, const float *iq, int count, int64_t start_index);

typedef enum {
    OSS_SDRPLAY_EVENT_OVERLOAD = 1,          // value 1: overload detected, 0: cleared
    OSS_SDRPLAY_EVENT_GAIN_CHANGED = 2,      // value: new gain reduction in dB
    OSS_SDRPLAY_EVENT_DEVICE_REMOVED = 3,
    OSS_SDRPLAY_EVENT_DEVICE_FAILURE = 4,
    OSS_SDRPLAY_EVENT_SYSTEM_GAIN = 5,       // value: gain from the input to the samples, hundredths of a dB
} oss_sdrplay_event;

typedef void (*oss_sdrplay_event_fn)(void *context, oss_sdrplay_event event, int channel, int value);

/// 1 if this build was compiled against the SDRplay API headers.
int oss_sdrplay_compiled_with_api(void);

/// Loads the API library from the first path that opens, and opens the API.
/// Safe to call again once it has succeeded. Returns 0 on success, or
/// nonzero with a message in `error`.
int oss_sdrplay_load(const char *const *paths, int path_count, char *error, int error_length);

/// Closes and reopens the API's connection to the SDRplay service, which can
/// break when the Mac sleeps (the API then logs heartbeat errors and no
/// receiver starts). Call only with no receiver streaming. Returns 0 on
/// success, or nonzero with a message in `error`.
///
/// After a stall or a service failure a separate process first checks the
/// service (see oss_sdrplay_set_checker), which can take 5 s; the library is
/// used again only if that passes.
int oss_sdrplay_reset(char *error, int error_length);

/// How a check by a separate process ended.
typedef enum {
    OSS_CHECK_PASSED = 0,
    OSS_CHECK_FAILED = 1,       // it found a fault, or crashed
    OSS_CHECK_TIMED_OUT = 2,    // and was ended
    OSS_CHECK_UNAVAILABLE = 3,  // no program to run, or it could not start
} oss_check_result;

/// Runs `program` with one argument and waits for it, at most `timeout_ms`.
/// It passes when the program exits with 0.
oss_check_result oss_run_check(const char *program, const char *argument, int timeout_ms);

/// Names the program (this app itself) that runs oss_sdrplay_check_service
/// when started with `argument`. Call once, before anything else here.
/// Without it, a stall keeps the library locked out until the app restarts.
void oss_sdrplay_set_checker(const char *program, const char *argument);

/// For the separate process: opens the library, lists the receivers twice and
/// returns 0 if the answers make sense, nonzero otherwise. A crash on the way
/// ends the process with a nonzero status and no crash report.
int oss_sdrplay_check_service(const char *const *paths, int path_count);

/// 1 after a stream stopped with its samples missing: whether the service is
/// well is then not known, and nothing starts or is listed until
/// oss_sdrplay_reset has checked it.
int oss_sdrplay_needs_check(void);

/// API version reported by the loaded library, or 0.
float oss_sdrplay_api_version(void);

/// Lists attached SDRplay receivers. Returns the count, or -1 with a message.
int oss_sdrplay_list(oss_sdrplay_device_info *devices, int max_devices, char *error, int error_length);

typedef struct oss_sdrplay_session oss_sdrplay_session;

/// Selects the receiver with `serial`, configures it and starts streaming.
/// Returns NULL with a message on failure.
oss_sdrplay_session *oss_sdrplay_start(const char *serial, const oss_sdrplay_config *config,
                                       oss_sdrplay_block_fn on_block, oss_sdrplay_event_fn on_event, void *context,
                                       char *error, int error_length);

/// Applies new settings while streaming. Frequency, gain, AGC, ports, notches
/// and bias-T change in place. Returns 0 on success, 1 if the change needs a
/// restart (mode, sample rate or bandwidth), or -1 with a message.
int oss_sdrplay_update(oss_sdrplay_session *session, const oss_sdrplay_config *config, char *error, int error_length);

/// Timing of the last oss_sdrplay_update that changed a gain, for the event
/// log: milliseconds in sdrplay_api_Update, milliseconds waiting for the
/// receiver's confirmation, and whether that wait ran out. Zeros if none.
void oss_sdrplay_last_gain_timing(oss_sdrplay_session *session, int *update_ms, int *confirm_ms, int *timed_out);

/// Copies the driver trace recorded since the last call (every Update with
/// its tuner, reasons, caller and duration; gain-changed flags in the stream;
/// GainChange and overload events), one line per entry, into `buffer`, and
/// forgets it. Returns the number of bytes written (0 if nothing).
int oss_sdrplay_drain_trace(char *buffer, int length);

/// Stops streaming, releases the receiver and frees the session. No callback
/// reaches the app after this returns. Safe to call from inside a callback:
/// the release then finishes on a thread of its own.
void oss_sdrplay_stop(oss_sdrplay_session *session);

#ifdef __cplusplus
}
#endif

#endif
