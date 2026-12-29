// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// See include/oss_hackrf.h. libhackrf is loaded at run time; its calls follow
// the declarations in libhackrf's hackrf.h
// (https://github.com/greatscottgadgets/hackrf/blob/main/host/libhackrf/src/hackrf.h).
// Only receive functions are looked up. Calls follow hackrf_transfer's order:
// open, sample rate, baseband filter, frequency, amp, LNA, VGA, antenna
// power, start_rx; on stop, stop_rx, antenna power off, close.

#include "oss_hackrf.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(__APPLE__) || defined(__linux__)
#include <dlfcn.h>
#define OSS_HAVE_DLOPEN 1
#endif

static void set_error(char *error, int length, const char *message) {
    if (error && length > 0) {
        snprintf(error, (size_t)length, "%s", message);
    }
}

// MARK: Loading

static oss_hackrf_api api;
static int api_ready = 0;
static void *library = NULL;
static pthread_mutex_t api_mutex = PTHREAD_MUTEX_INITIALIZER;

static void set_hackrf_error(char *error, int length, const char *what, int code) {
    char message[256];
    const char *name = api.error_name ? api.error_name(code) : NULL;
    snprintf(message, sizeof message, "%s failed: %s (%d)", what, name ? name : "unknown error", code);
    set_error(error, length, message);
}

void oss_hackrf_install_api(const oss_hackrf_api *table) {
    pthread_mutex_lock(&api_mutex);
    if (table) {
        api = *table;
        api_ready = 1;
    } else {
        memset(&api, 0, sizeof api);
        api_ready = 0;
    }
    pthread_mutex_unlock(&api_mutex);
}

int oss_hackrf_is_loaded(void) { return api_ready; }

const char *oss_hackrf_library_version(void) {
    const char *version = (api_ready && api.library_version) ? api.library_version() : NULL;
    return version ? version : "";
}

int oss_hackrf_load(const char *const *paths, int path_count, char *error, int error_length) {
#ifdef OSS_HAVE_DLOPEN
    pthread_mutex_lock(&api_mutex);
    if (api_ready) {
        pthread_mutex_unlock(&api_mutex);
        return 0;
    }
    void *handle = NULL;
    for (int i = 0; i < path_count && !handle; i++) {
        handle = dlopen(paths[i], RTLD_NOW | RTLD_LOCAL);
    }
    if (!handle) {
        pthread_mutex_unlock(&api_mutex);
        set_error(error, error_length, "libhackrf is not installed. Install it with Homebrew (brew install hackrf).");
        return -1;
    }
    oss_hackrf_api table;
    memset(&table, 0, sizeof table);
#define REQUIRED(field, name)                                                                  \
    do {                                                                                       \
        *(void **)(&table.field) = dlsym(handle, #name);                                       \
        if (!table.field) {                                                                    \
            dlclose(handle);                                                                   \
            pthread_mutex_unlock(&api_mutex);                                                  \
            set_error(error, error_length, "The installed libhackrf lacks " #name "; update it."); \
            return -1;                                                                         \
        }                                                                                      \
    } while (0)
    REQUIRED(initialize, hackrf_init);
    REQUIRED(device_list, hackrf_device_list);
    REQUIRED(device_list_free, hackrf_device_list_free);
    REQUIRED(open_by_serial, hackrf_open_by_serial);
    REQUIRED(close, hackrf_close);
    REQUIRED(start_rx, hackrf_start_rx);
    REQUIRED(stop_rx, hackrf_stop_rx);
    REQUIRED(set_freq, hackrf_set_freq);
    REQUIRED(set_sample_rate, hackrf_set_sample_rate);
    REQUIRED(set_baseband_filter_bandwidth, hackrf_set_baseband_filter_bandwidth);
    REQUIRED(set_amp_enable, hackrf_set_amp_enable);
    REQUIRED(set_lna_gain, hackrf_set_lna_gain);
    REQUIRED(set_vga_gain, hackrf_set_vga_gain);
    REQUIRED(set_antenna_enable, hackrf_set_antenna_enable);
    REQUIRED(error_name, hackrf_error_name);
#undef REQUIRED
    *(void **)(&table.get_clkin_status) = dlsym(handle, "hackrf_get_clkin_status");
    *(void **)(&table.library_version) = dlsym(handle, "hackrf_library_version");

    int result = table.initialize();
    if (result != 0) {
        api = table;
        set_hackrf_error(error, error_length, "Starting libhackrf", result);
        memset(&api, 0, sizeof api);
        dlclose(handle);
        pthread_mutex_unlock(&api_mutex);
        return -1;
    }
    api = table;
    library = handle;
    api_ready = 1;
    pthread_mutex_unlock(&api_mutex);
    return 0;
#else
    (void)paths;
    (void)path_count;
    set_error(error, error_length, "The HackRF driver needs macOS or Linux.");
    return -1;
#endif
}

int oss_hackrf_list(oss_hackrf_device_info *devices, int max_devices, char *error, int error_length) {
    if (!api_ready) {
        set_error(error, error_length, "libhackrf is not loaded.");
        return -1;
    }
    oss_hackrf_device_list *list = api.device_list();
    if (!list) {
        set_error(error, error_length, "Listing HackRF devices failed.");
        return -1;
    }
    int written = 0;
    for (int i = 0; i < list->devicecount && written < max_devices; i++) {
        const char *serial = list->serial_numbers ? list->serial_numbers[i] : NULL;
        snprintf(devices[written].serial, OSS_HACKRF_SERIAL_LEN, "%s", serial ? serial : "");
        devices[written].usb_board_id = list->usb_board_ids ? list->usb_board_ids[i] : 0;
        written++;
    }
    api.device_list_free(list);
    return written;
}

// MARK: Conversion

int oss_hackrf_convert(const uint8_t *input, int bytes, float *output) {
    int clipped = 0;
    for (int i = 0; i < bytes; i++) {
        int8_t value = (int8_t)input[i];
        if (value == 127 || value == -128) clipped++;
        output[i] = (float)value / 128.0f;
    }
    return clipped;
}

// MARK: Streaming

struct oss_hackrf_session {
    void *device;
    oss_hackrf_config config;
    oss_hackrf_block_fn on_block;
    oss_hackrf_event_fn on_event;
    void *context;
    int clkin;

    pthread_mutex_t mutex;
    int stopping;
    int64_t produced;
    int overloaded;
    float *scratch;
    int scratch_floats;
};

static int rx_callback(oss_hackrf_transfer *transfer) {
    oss_hackrf_session *session = (oss_hackrf_session *)transfer->rx_ctx;
    if (!session) return -1;
    pthread_mutex_lock(&session->mutex);
    if (session->stopping) {
        pthread_mutex_unlock(&session->mutex);
        return -1;
    }
    int bytes = transfer->valid_length & ~1;
    if (bytes > session->scratch_floats) {
        float *bigger = realloc(session->scratch, (size_t)bytes * sizeof(float));
        if (!bigger) {
            pthread_mutex_unlock(&session->mutex);
            return 0;
        }
        session->scratch = bigger;
        session->scratch_floats = bytes;
    }
    int clipped = oss_hackrf_convert(transfer->buffer, bytes, session->scratch);
    int samples = bytes / 2;
    int block = session->config.block_samples > 0 ? session->config.block_samples : samples;
    for (int offset = 0; offset < samples; offset += block) {
        int count = samples - offset < block ? samples - offset : block;
        if (session->on_block) session->on_block(session->context, session->scratch + 2 * offset, count, session->produced);
        session->produced += count;
    }
    // Overload with hysteresis: on above 0.1% of values at full scale, off
    // below 0.01%.
    if (bytes > 0 && session->on_event) {
        double fraction = (double)clipped / (double)bytes;
        if (!session->overloaded && fraction > 1e-3) {
            session->overloaded = 1;
            session->on_event(session->context, OSS_HACKRF_EVENT_OVERLOAD, 1);
        } else if (session->overloaded && fraction < 1e-4) {
            session->overloaded = 0;
            session->on_event(session->context, OSS_HACKRF_EVENT_OVERLOAD, 0);
        }
    }
    pthread_mutex_unlock(&session->mutex);
    return 0;
}

static int apply_tuning(oss_hackrf_session *session, const oss_hackrf_config *config, char *error, int error_length) {
    int result;
    if ((result = api.set_freq(session->device, (uint64_t)(config->rf_hz + 0.5))) != 0) {
        set_hackrf_error(error, error_length, "Setting the frequency", result);
        return -1;
    }
    if ((result = api.set_amp_enable(session->device, config->amp_enabled ? 1 : 0)) != 0) {
        set_hackrf_error(error, error_length, "Setting the RF amplifier", result);
        return -1;
    }
    if ((result = api.set_lna_gain(session->device, config->lna_gain_db)) != 0) {
        set_hackrf_error(error, error_length, "Setting the IF gain", result);
        return -1;
    }
    if ((result = api.set_vga_gain(session->device, config->vga_gain_db)) != 0) {
        set_hackrf_error(error, error_length, "Setting the baseband gain", result);
        return -1;
    }
    if ((result = api.set_antenna_enable(session->device, config->antenna_power ? 1 : 0)) != 0) {
        set_hackrf_error(error, error_length, "Setting antenna power", result);
        return -1;
    }
    return 0;
}

static void free_session(oss_hackrf_session *session) {
    pthread_mutex_destroy(&session->mutex);
    free(session->scratch);
    free(session);
}

oss_hackrf_session *oss_hackrf_start(const char *serial, const oss_hackrf_config *config, oss_hackrf_block_fn on_block,
                                     oss_hackrf_event_fn on_event, void *context, char *error, int error_length) {
    if (!api_ready) {
        set_error(error, error_length, "libhackrf is not loaded.");
        return NULL;
    }
    oss_hackrf_session *session = calloc(1, sizeof *session);
    if (!session) {
        set_error(error, error_length, "Out of memory.");
        return NULL;
    }
    pthread_mutex_init(&session->mutex, NULL);
    session->config = *config;
    session->on_block = on_block;
    session->on_event = on_event;
    session->context = context;
    session->clkin = -1;

    int result = api.open_by_serial((serial && serial[0]) ? serial : NULL, &session->device);
    if (result != 0 || !session->device) {
        set_hackrf_error(error, error_length, "Opening the HackRF", result);
        free_session(session);
        return NULL;
    }
    const char *step = NULL;
    if ((result = api.set_sample_rate(session->device, config->sample_rate_hz)) != 0) {
        step = "Setting the sample rate";
    } else if ((result = api.set_baseband_filter_bandwidth(session->device, config->baseband_filter_hz)) != 0) {
        step = "Setting the baseband filter";
    }
    if (step) {
        set_hackrf_error(error, error_length, step, result);
        api.close(session->device);
        free_session(session);
        return NULL;
    }
    if (apply_tuning(session, config, error, error_length) != 0) {
        api.set_antenna_enable(session->device, 0);
        api.close(session->device);
        free_session(session);
        return NULL;
    }
    if ((result = api.start_rx(session->device, rx_callback, session)) != 0) {
        set_hackrf_error(error, error_length, "Starting to receive", result);
        api.set_antenna_enable(session->device, 0);
        api.close(session->device);
        free_session(session);
        return NULL;
    }
    // CLKIN is checked when a stream starts, so read it now.
    if (api.get_clkin_status) {
        uint8_t status = 0;
        if (api.get_clkin_status(session->device, &status) == 0) session->clkin = status ? 1 : 0;
    }
    return session;
}

int oss_hackrf_update(oss_hackrf_session *session, const oss_hackrf_config *config, char *error, int error_length) {
    if (!session) {
        set_error(error, error_length, "No HackRF session.");
        return -1;
    }
    if (config->sample_rate_hz != session->config.sample_rate_hz ||
        config->baseband_filter_hz != session->config.baseband_filter_hz) {
        return 1;
    }
    if (apply_tuning(session, config, error, error_length) != 0) return -1;
    pthread_mutex_lock(&session->mutex);
    session->config = *config;
    pthread_mutex_unlock(&session->mutex);
    return 0;
}

int oss_hackrf_clkin_status(oss_hackrf_session *session) { return session ? session->clkin : -1; }

void oss_hackrf_stop(oss_hackrf_session *session) {
    if (!session) return;
    pthread_mutex_lock(&session->mutex);
    session->stopping = 1;
    pthread_mutex_unlock(&session->mutex);
    api.stop_rx(session->device);
    api.set_antenna_enable(session->device, 0);
    // hackrf_close joins libhackrf's transfer thread, so no callback runs
    // after it returns.
    api.close(session->device);
    free_session(session);
}
