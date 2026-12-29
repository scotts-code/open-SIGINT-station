// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// A small, receive-only C interface over libhackrf, written for this project.
//
// libhackrf (Great Scott Gadgets, BSD-3-Clause) is loaded at run time with
// dlopen, so the project builds and tests on machines without it. The few
// libhackrf declarations needed are repeated in oss_hackrf.c; no libhackrf
// header is required.
//
// Receive only: the function table below has no transmit entry, so nothing
// in this project can start the HackRF's transmitter or set a transmit gain.

#ifndef OSS_HACKRF_H
#define OSS_HACKRF_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define OSS_HACKRF_MAX_DEVICES 16
#define OSS_HACKRF_SERIAL_LEN 40

typedef struct {
    char serial[OSS_HACKRF_SERIAL_LEN];
    /// libhackrf USB board ID: 0x6089 is HackRF One, 0x604B Jawbreaker,
    /// 0xCC15 rad1o.
    int usb_board_id;
} oss_hackrf_device_info;

typedef struct {
    double rf_hz;
    double sample_rate_hz;
    /// Baseband filter width in hertz, already rounded to a valid value.
    uint32_t baseband_filter_hz;
    /// RF amplifier (about 11 dB). With it on, -5 dBm at the antenna port
    /// can destroy the front end.
    int amp_enabled;
    /// IF ("LNA") gain, 0 to 40 dB in 8 dB steps.
    uint32_t lna_gain_db;
    /// Baseband ("VGA") gain, 0 to 62 dB in 2 dB steps.
    uint32_t vga_gain_db;
    /// 3.3 V antenna port power, for active antennas. Off unless asked.
    int antenna_power;
    /// Complex samples per block handed to the block callback.
    int block_samples;
} oss_hackrf_config;

/// The same layout as libhackrf's hackrf_transfer.
typedef struct {
    void *device;
    uint8_t *buffer;
    int buffer_length;
    int valid_length;
    void *rx_ctx;
    void *tx_ctx;
} oss_hackrf_transfer;

/// The same layout as libhackrf's hackrf_device_list_t.
typedef struct {
    char **serial_numbers;
    int *usb_board_ids;
    int *usb_device_index;
    int devicecount;
    void **usb_devices;
    int usb_devicecount;
} oss_hackrf_device_list;

typedef int (*oss_hackrf_rx_callback)(oss_hackrf_transfer *transfer);

/// The receive-only subset of libhackrf this project calls. Loaded with
/// dlsym from the library, or installed by tests.
typedef struct {
    int (*initialize)(void);
    oss_hackrf_device_list *(*device_list)(void);
    void (*device_list_free)(oss_hackrf_device_list *list);
    int (*open_by_serial)(const char *serial, void **device);
    int (*close)(void *device);
    int (*start_rx)(void *device, oss_hackrf_rx_callback callback, void *rx_ctx);
    int (*stop_rx)(void *device);
    int (*set_freq)(void *device, uint64_t freq_hz);
    int (*set_sample_rate)(void *device, double freq_hz);
    int (*set_baseband_filter_bandwidth)(void *device, uint32_t bandwidth_hz);
    int (*set_amp_enable)(void *device, uint8_t value);
    int (*set_lna_gain)(void *device, uint32_t value);
    int (*set_vga_gain)(void *device, uint32_t value);
    int (*set_antenna_enable)(void *device, uint8_t value);
    const char *(*error_name)(int code);
    /// Optional (libhackrf 2022.09 or later, firmware USB API 0x0106).
    int (*get_clkin_status)(void *device, uint8_t *status);
    /// Optional.
    const char *(*library_version)(void);
} oss_hackrf_api;

/// Receives `count` interleaved complex float samples (full scale 1.0).
/// `start_index` counts samples since the stream started. Called on
/// libhackrf's transfer thread: copy the data and return quickly.
typedef void (*oss_hackrf_block_fn)(void *context, const float *iq, int count, int64_t start_index);

typedef enum {
    /// value 1: more than 0.1% of a block's samples at full scale (the ADC
    /// clips), value 0: cleared.
    OSS_HACKRF_EVENT_OVERLOAD = 1,
    /// A transfer failed (for example the device was unplugged).
    OSS_HACKRF_EVENT_DEVICE_FAILURE = 2,
} oss_hackrf_event;

typedef void (*oss_hackrf_event_fn)(void *context, oss_hackrf_event event, int value);

/// Loads libhackrf from the first path that opens and initializes it. Safe
/// to call again once it has succeeded. Returns 0, or nonzero with a message.
int oss_hackrf_load(const char *const *paths, int path_count, char *error, int error_length);

/// Replaces the loaded library with a table of functions (for tests).
/// Pass NULL to forget it. The table is copied.
void oss_hackrf_install_api(const oss_hackrf_api *api);

/// 1 when a library or a test table is in use.
int oss_hackrf_is_loaded(void);

/// libhackrf's version string, or an empty string.
const char *oss_hackrf_library_version(void);

/// Lists attached HackRFs. Returns the count, or -1 with a message.
int oss_hackrf_list(oss_hackrf_device_info *devices, int max_devices, char *error, int error_length);

typedef struct oss_hackrf_session oss_hackrf_session;

/// Opens the HackRF with `serial` (NULL for the first), configures it and
/// starts receiving. Returns NULL with a message on failure.
oss_hackrf_session *oss_hackrf_start(const char *serial, const oss_hackrf_config *config, oss_hackrf_block_fn on_block,
                                     oss_hackrf_event_fn on_event, void *context, char *error, int error_length);

/// Applies new settings while receiving. Frequency, gains, amplifier and
/// antenna power change in place. Returns 0 on success, 1 if the change
/// needs a restart (sample rate or filter), or -1 with a message.
int oss_hackrf_update(oss_hackrf_session *session, const oss_hackrf_config *config, char *error, int error_length);

/// 1 if a clock is detected on CLKIN, 0 if not, -1 if unknown (old
/// firmware or library). The HackRF switches to CLKIN when a stream starts.
int oss_hackrf_clkin_status(oss_hackrf_session *session);

/// Stops receiving, turns antenna power off, closes the device and frees
/// the session. No callback runs after this returns.
void oss_hackrf_stop(oss_hackrf_session *session);

/// Converts libhackrf's signed 8-bit I/Q to floats (full scale 1.0) and
/// counts samples at full scale (-128 or 127 on either rail). Returns that
/// count. `bytes` is the byte count (two per complex sample).
int oss_hackrf_convert(const uint8_t *input, int bytes, float *output);

#ifdef __cplusplus
}
#endif

#endif
