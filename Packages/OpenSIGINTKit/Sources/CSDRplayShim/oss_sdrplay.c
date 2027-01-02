// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// See include/oss_sdrplay.h. The real implementation is compiled only when
// the SDRplay API headers are installed; the library itself is loaded at run
// time, so nothing links against it.
//
// Calls follow the SDRplay API Specification v3
// (https://www.sdrplay.com/docs/SDRplay_API_Specification_v3.pdf):
// Open, ApiVersion, LockDeviceApi, GetDevices, SelectDevice, UnlockDeviceApi,
// GetDeviceParams, Init, Update, Uninit, ReleaseDevice, Close.

#include "oss_sdrplay.h"

#include <stdio.h>
#include <string.h>

static void set_error(char *error, int length, const char *message) {
    if (error && length > 0) {
        snprintf(error, (size_t)length, "%s", message);
    }
}

#if defined(__has_include)
#if __has_include(<sdrplay_api.h>) && (defined(__APPLE__) || defined(__linux__))
#define OSS_HAVE_SDRPLAY_API 1
#endif
#endif

#ifndef OSS_HAVE_SDRPLAY_API

static const char *unavailable = "This build of open-SIGINT-station was made without the SDRplay API. "
                                 "Install the SDRplay API from sdrplay.com and rebuild.";

int oss_sdrplay_compiled_with_api(void) { return 0; }

int oss_sdrplay_load(const char *const *paths, int path_count, char *error, int error_length) {
    (void)paths;
    (void)path_count;
    set_error(error, error_length, unavailable);
    return -1;
}

float oss_sdrplay_api_version(void) { return 0; }

void oss_sdrplay_set_checker(const char *program, const char *argument) {
    (void)program;
    (void)argument;
}

int oss_sdrplay_check_service(const char *const *paths, int path_count) {
    (void)paths;
    (void)path_count;
    return 1;
}

int oss_sdrplay_needs_check(void) { return 0; }

int oss_sdrplay_reset(char *error, int error_length) {
    set_error(error, error_length, unavailable);
    return -1;
}

int oss_sdrplay_list(oss_sdrplay_device_info *devices, int max_devices, char *error, int error_length) {
    (void)devices;
    (void)max_devices;
    set_error(error, error_length, unavailable);
    return -1;
}

oss_sdrplay_session *oss_sdrplay_start(const char *serial, const oss_sdrplay_config *config,
                                       oss_sdrplay_block_fn on_block, oss_sdrplay_event_fn on_event, void *context,
                                       char *error, int error_length) {
    (void)serial;
    (void)config;
    (void)on_block;
    (void)on_event;
    (void)context;
    set_error(error, error_length, unavailable);
    return NULL;
}

int oss_sdrplay_update(oss_sdrplay_session *session, const oss_sdrplay_config *config, char *error, int error_length) {
    (void)session;
    (void)config;
    set_error(error, error_length, unavailable);
    return -1;
}

void oss_sdrplay_stop(oss_sdrplay_session *session) { (void)session; }

int oss_sdrplay_drain_trace(char *buffer, int length) {
    if (length > 0) buffer[0] = 0;
    return 0;
}

void oss_sdrplay_last_gain_timing(oss_sdrplay_session *session, int *update_ms, int *confirm_ms, int *timed_out) {
    (void)session;
    *update_ms = 0;
    *confirm_ms = 0;
    *timed_out = 0;
}

#else  // OSS_HAVE_SDRPLAY_API

#include <dlfcn.h>
#include <stdarg.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

#include <sdrplay_api.h>

// MARK: Loading

static struct {
    void *library;
    int opened;
    float version;
    sdrplay_api_Open_t Open;
    sdrplay_api_Close_t Close;
    sdrplay_api_ApiVersion_t ApiVersion;
    sdrplay_api_LockDeviceApi_t LockDeviceApi;
    sdrplay_api_UnlockDeviceApi_t UnlockDeviceApi;
    sdrplay_api_GetDevices_t GetDevices;
    sdrplay_api_SelectDevice_t SelectDevice;
    sdrplay_api_ReleaseDevice_t ReleaseDevice;
    sdrplay_api_GetErrorString_t GetErrorString;
    sdrplay_api_GetDeviceParams_t GetDeviceParams;
    sdrplay_api_Init_t Init;
    sdrplay_api_Uninit_t Uninit;
    sdrplay_api_Update_t Update;
} api;

static pthread_mutex_t api_mutex = PTHREAD_MUTEX_INITIALIZER;

/// Sessions started and not yet torn down.
static atomic_int active_sessions;
/// Set when the connection to the SDRplay service looks broken: a session
/// stopped after its samples had stopped coming (the API logs "WaitForResponse
/// ... timed out - suspect Service problem"), or the receiver failed or was
/// unplugged. GetDevices on a broken connection reads garbage and crashed in
/// memmove, so the next start or list first closes and reopens the API.
static atomic_int needs_reset;
/// 1 when Close succeeded and the following Open failed.
static int service_closed;
/// Set when the SDRplay service itself has stopped answering: a call came
/// back with ServiceNotResponding (the API logs "WaitForResponse for device
/// command N timed out - suspect Service problem"), the receiver reported a
/// failure, or a check after a stall failed. Closing and reopening the API
/// does not cure this: GetDevices then writes far past the list it is given
/// (the device count came back as text from the serial number) and crashed in
/// memmove. So from then on nothing here calls into the service, and the app
/// reports what to do instead. Only oss_sdrplay_reset (the Restart button)
/// ends it, once a separate process has found the service well again.
static atomic_int service_broken;
/// Set when a stream stopped after its samples had stopped, with no unplug
/// and no error from the service. A gap of a few seconds does not tell a sick
/// service from a healthy one, so the next reset checks it first. Until then
/// it counts as broken.
static atomic_int service_suspect;

/// The program that checks the service, and its argument; empty for none.
static char checker_program[4096], checker_argument[64];
enum { check_timeout_ms = 5000 };

static const char *service_restart_message =
    "The SDRplay service stopped responding. Unplug the receiver, restart the service (in Terminal: sudo killall "
    "sdrplay_apiService), plug the receiver back in, then click Restart. If that does not help, restart the Mac.";

static const char *service_quit_message =
    "The SDRplay service stopped responding. To keep the SDRplay library from crashing the app, it is not used "
    "again until the app restarts. Quit the app, unplug the receiver, restart the service (in Terminal: sudo "
    "killall sdrplay_apiService) or restart the Mac, then plug the receiver in and open the app again.";

static const char *service_broken_message(void) {
    return checker_program[0] ? service_restart_message : service_quit_message;
}

/// Notes a result that shows the service has stopped answering.
static void note_service(int err) {
    if (err == sdrplay_api_ServiceNotResponding) atomic_store(&service_broken, 1);
}

static int64_t now_ns(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (int64_t)t.tv_sec * 1000000000 + t.tv_nsec;
}

// Driver trace for the event log (oss_sdrplay_drain_trace): a small ring of
// text lines, so a dropout or a slow gain change can be read afterwards.
enum { trace_lines = 512, trace_width = 160 };
static char trace_ring[trace_lines][trace_width];
static int trace_head, trace_count;
static pthread_mutex_t trace_mutex = PTHREAD_MUTEX_INITIALIZER;

static void trace(const char *format, ...) __attribute__((format(printf, 1, 2)));
static void trace(const char *format, ...) {
    char line[trace_width];
    int64_t ms10 = (now_ns() / 100000) % 100000000; // 0.1 ms, wraps after ~2.8 h
    int prefix = snprintf(line, sizeof line, "t=%lld.%01lld ms ", (long long)(ms10 / 10), (long long)(ms10 % 10));
    va_list args;
    va_start(args, format);
    vsnprintf(line + prefix, sizeof line - (size_t)prefix, format, args);
    va_end(args);
    pthread_mutex_lock(&trace_mutex);
    memcpy(trace_ring[(trace_head + trace_count) % trace_lines], line, sizeof line);
    if (trace_count < trace_lines) trace_count++;
    else trace_head = (trace_head + 1) % trace_lines;
    pthread_mutex_unlock(&trace_mutex);
}

// Overload events and their acknowledgments come by the hundred a second in
// a strong overload, so the trace counts them and writes one summary line a
// second instead of a line each (see summarize_overloads).
static atomic_int overloads_detected[2], overloads_corrected[2], acks_sent, slowest_ack_ms;
static int64_t last_overload_summary_ns;

static void summarize_overloads(void) {
    int64_t now = now_ns();
    if (now - last_overload_summary_ns < 1000000000) return;
    int d0 = atomic_exchange(&overloads_detected[0], 0), c0 = atomic_exchange(&overloads_corrected[0], 0);
    int d1 = atomic_exchange(&overloads_detected[1], 0), c1 = atomic_exchange(&overloads_corrected[1], 0);
    int sent = atomic_exchange(&acks_sent, 0), slowest = atomic_exchange(&slowest_ack_ms, 0);
    if (!(d0 | c0 | d1 | c1 | sent)) return;
    trace("Overload events since the last summary: tuner A %d detected, %d corrected; tuner B %d detected, "
          "%d corrected; %d acknowledged, slowest %d ms", d0, c0, d1, c1, sent, slowest);
    last_overload_summary_ns = now;
}

int oss_sdrplay_drain_trace(char *buffer, int length) {
    int used = 0;
    if (length > 0) buffer[0] = 0;
    summarize_overloads();
    pthread_mutex_lock(&trace_mutex);
    while (trace_count > 0) {
        const char *line = trace_ring[trace_head];
        int size = (int)strlen(line);
        if (used + size + 2 > length) break;
        memcpy(buffer + used, line, (size_t)size);
        used += size;
        buffer[used++] = '\n';
        buffer[used] = 0;
        trace_head = (trace_head + 1) % trace_lines;
        trace_count--;
    }
    pthread_mutex_unlock(&trace_mutex);
    return used;
}

/// A session whose last samples came longer ago than this when it stopped
/// is taken as stalled. Normal stops and retunes stop a flowing stream.
static const int64_t stall_ns = 2000000000;

int oss_sdrplay_compiled_with_api(void) { return 1; }

static void set_api_error(char *error, int length, const char *what, sdrplay_api_ErrT err) {
    note_service(err);
    if (atomic_load(&service_broken)) {
        trace("%s failed, result %d", what, (int)err);
        set_error(error, length, service_broken_message());
        return;
    }
    char message[512];
    const char *reason = api.GetErrorString ? api.GetErrorString(err) : "unknown error";
    snprintf(message, sizeof message, "%s failed: %s", what, reason ? reason : "unknown error");
    set_error(error, length, message);
}

/// Closes and reopens the API. Call with `api_mutex` held and no session
/// running. Returns the Open result.
static sdrplay_api_ErrT reopen_locked(void) {
    if (!service_closed) api.Close();
    service_closed = 1;
    sdrplay_api_ErrT err = api.Open();
    if (err == sdrplay_api_Success) {
        service_closed = 0;
        atomic_store(&needs_reset, 0);
    }
    return err;
}

/// Closes the API once, when nothing uses it, so a sick service can let go of
/// the receiver. Call with `api_mutex` held.
static void close_locked(void) {
    if (service_closed || atomic_load(&active_sessions) != 0) return;
    api.Close();
    service_closed = 1;
}

/// Reopens the API first if the service connection looks broken and no
/// session is using it. Refuses while the service is broken or unchecked.
/// Returns 0, or -1 with a message.
static int reset_if_needed(char *error, int error_length) {
    if (atomic_load(&service_broken) || atomic_load(&service_suspect)) {
        pthread_mutex_lock(&api_mutex);
        close_locked();
        pthread_mutex_unlock(&api_mutex);
        set_error(error, error_length, service_broken_message());
        return -1;
    }
    if (!atomic_load(&needs_reset) && !service_closed) return 0;
    pthread_mutex_lock(&api_mutex);
    sdrplay_api_ErrT err = sdrplay_api_Success;
    if ((atomic_load(&needs_reset) || service_closed) && atomic_load(&active_sessions) == 0) err = reopen_locked();
    pthread_mutex_unlock(&api_mutex);
    if (err != sdrplay_api_Success) {
        set_api_error(error, error_length, "Reconnecting to the SDRplay API (is the SDRplay API service running?)", err);
        return -1;
    }
    return 0;
}

/// After a stall or a failure: has a separate process talk to the service,
/// with this one's connection closed. Returns 0 if the service is well, and
/// then clears the flags. Call with `api_mutex` held.
static int check_service_locked(void) {
    if (!atomic_load(&service_broken) && !atomic_load(&service_suspect)) return 0;
    if (atomic_load(&active_sessions) != 0) return -1;
    close_locked();
    int64_t start = now_ns();
    oss_check_result result = oss_run_check(checker_program, checker_argument, check_timeout_ms);
    static const char *const names[] = {"passed", "failed", "timed out", "could not run"};
    trace("Service check %s after %lld ms", names[result], (long long)((now_ns() - start) / 1000000));
    atomic_store(&service_broken, result != OSS_CHECK_PASSED);
    atomic_store(&service_suspect, 0);
    return result == OSS_CHECK_PASSED ? 0 : -1;
}

/// GetDevices with its answer checked. A sick service has made it write far
/// past the list, so it gets a list with room for thousands, and a count or a
/// serial number that makes no sense marks the service as broken. `found`
/// holds SDRPLAY_MAX_DEVICES.
static sdrplay_api_ErrT get_devices(sdrplay_api_DeviceT *found, unsigned int *count) {
    enum { room = 4096 };
    *count = 0;
    sdrplay_api_DeviceT *list = calloc(room, sizeof *list);
    if (!list) return sdrplay_api_Fail;
    unsigned int listed = 0;
    sdrplay_api_ErrT err = api.GetDevices(list, &listed, SDRPLAY_MAX_DEVICES);
    if (err == sdrplay_api_Success) {
        int sound = listed <= SDRPLAY_MAX_DEVICES;
        for (unsigned int i = 0; sound && i < listed; i++) {
            size_t length = strnlen(list[i].SerNo, sizeof list[i].SerNo);
            sound = length < sizeof list[i].SerNo;
            for (size_t c = 0; sound && c < length; c++) sound = list[i].SerNo[c] >= 32 && list[i].SerNo[c] < 127;
        }
        if (sound) {
            memcpy(found, list, listed * sizeof *list);
            *count = listed;
        } else {
            trace("GetDevices gave a list that makes no sense (count %u)", listed);
            atomic_store(&service_broken, 1);
            err = sdrplay_api_ServiceNotResponding;
        }
    }
    free(list);
    return err;
}

#define LOAD_SYMBOL(field, name)                                                  \
    do {                                                                          \
        api.field = (name##_t)dlsym(library, #name);                              \
        if (!api.field) {                                                         \
            set_error(error, error_length, "The SDRplay API library lacks " #name \
                                           "; reinstall the SDRplay API.");       \
            dlclose(library);                                                     \
            memset(&api, 0, sizeof api);                                          \
            return -1;                                                            \
        }                                                                         \
    } while (0)

static int load_locked(const char *const *paths, int path_count, char *error, int error_length) {
    if (api.opened) return 0;

    void *library = NULL;
    for (int i = 0; i < path_count && !library; i++) {
        library = dlopen(paths[i], RTLD_NOW | RTLD_LOCAL);
    }
    if (!library) {
        set_error(error, error_length, "The SDRplay API is not installed. Install it from sdrplay.com/api.");
        return -1;
    }
    api.library = library;
    LOAD_SYMBOL(Open, sdrplay_api_Open);
    LOAD_SYMBOL(Close, sdrplay_api_Close);
    LOAD_SYMBOL(ApiVersion, sdrplay_api_ApiVersion);
    LOAD_SYMBOL(LockDeviceApi, sdrplay_api_LockDeviceApi);
    LOAD_SYMBOL(UnlockDeviceApi, sdrplay_api_UnlockDeviceApi);
    LOAD_SYMBOL(GetDevices, sdrplay_api_GetDevices);
    LOAD_SYMBOL(SelectDevice, sdrplay_api_SelectDevice);
    LOAD_SYMBOL(ReleaseDevice, sdrplay_api_ReleaseDevice);
    LOAD_SYMBOL(GetErrorString, sdrplay_api_GetErrorString);
    LOAD_SYMBOL(GetDeviceParams, sdrplay_api_GetDeviceParams);
    LOAD_SYMBOL(Init, sdrplay_api_Init);
    LOAD_SYMBOL(Uninit, sdrplay_api_Uninit);
    LOAD_SYMBOL(Update, sdrplay_api_Update);

    sdrplay_api_ErrT err = api.Open();
    if (err != sdrplay_api_Success) {
        // Usually the API service is not running.
        set_api_error(error, error_length, "Opening the SDRplay API (is the SDRplay API service running?)", err);
        dlclose(library);
        memset(&api, 0, sizeof api);
        return -1;
    }
    float version = 0;
    err = api.ApiVersion(&version);
    float difference = version - SDRPLAY_API_VERSION;
    if (err != sdrplay_api_Success || difference > 0.001f || difference < -0.001f) {
        // The service and library disagree with the headers this was built
        // against: the structures below would be misread, so stop here.
        char message[256];
        snprintf(message, sizeof message,
                 "The installed SDRplay API (version %.2f) does not match the headers this app was built with "
                 "(%.2f). Rebuild the app.",
                 version, (double)SDRPLAY_API_VERSION);
        set_error(error, error_length, message);
        api.Close();
        dlclose(library);
        memset(&api, 0, sizeof api);
        return -1;
    }
    api.version = version;
    api.opened = 1;
    return 0;
}

int oss_sdrplay_load(const char *const *paths, int path_count, char *error, int error_length) {
    pthread_mutex_lock(&api_mutex);
    int result = load_locked(paths, path_count, error, error_length);
    pthread_mutex_unlock(&api_mutex);
    return result;
}

float oss_sdrplay_api_version(void) { return api.version; }

int oss_sdrplay_reset(char *error, int error_length) {
    pthread_mutex_lock(&api_mutex);
    if (!api.opened) {
        pthread_mutex_unlock(&api_mutex);
        set_error(error, error_length, "The SDRplay API is not loaded.");
        return -1;
    }
    if (check_service_locked() != 0) {
        pthread_mutex_unlock(&api_mutex);
        set_error(error, error_length, service_broken_message());
        return -1;
    }
    sdrplay_api_ErrT err = reopen_locked();
    pthread_mutex_unlock(&api_mutex);
    if (err != sdrplay_api_Success) {
        set_api_error(error, error_length, "Reopening the SDRplay API (is the SDRplay API service running?)", err);
        return -1;
    }
    return 0;
}

void oss_sdrplay_set_checker(const char *program, const char *argument) {
    snprintf(checker_program, sizeof checker_program, "%s", program ? program : "");
    snprintf(checker_argument, sizeof checker_argument, "%s", argument ? argument : "");
}

int oss_sdrplay_needs_check(void) { return atomic_load(&service_suspect); }

static void end_check(int signal_number) {
    (void)signal_number;
    _exit(2);
}

int oss_sdrplay_check_service(const char *const *paths, int path_count) {
    // A crash in the library is an answer here, not something to report.
    static const int signals[] = {SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGTRAP, SIGFPE, SIGALRM};
    for (size_t i = 0; i < sizeof signals / sizeof *signals; i++) signal(signals[i], end_check);
    // In case the app is gone and cannot end this.
    alarm(2 * check_timeout_ms / 1000);
    char error[256];
    if (oss_sdrplay_load(paths, path_count, error, sizeof error) != 0) return 1;
    // No LockDeviceApi: ending this process while it held that lock could
    // keep it from every other program.
    for (int i = 0; i < 2; i++) {
        sdrplay_api_DeviceT found[SDRPLAY_MAX_DEVICES];
        unsigned int count = 0;
        if (get_devices(found, &count) != sdrplay_api_Success) return 1;
    }
    return api.Close() == sdrplay_api_Success ? 0 : 1;
}

int oss_sdrplay_list(oss_sdrplay_device_info *devices, int max_devices, char *error, int error_length) {
    if (!api.opened) {
        set_error(error, error_length, "The SDRplay API is not loaded.");
        return -1;
    }
    if (reset_if_needed(error, error_length) != 0) return -1;
    sdrplay_api_DeviceT found[SDRPLAY_MAX_DEVICES];
    unsigned int count = 0;
    api.LockDeviceApi();
    sdrplay_api_ErrT err = get_devices(found, &count);
    api.UnlockDeviceApi();
    if (err != sdrplay_api_Success) {
        set_api_error(error, error_length, "Listing SDRplay receivers", err);
        return -1;
    }
    int written = 0;
    for (unsigned int i = 0; i < count && written < max_devices; i++) {
        snprintf(devices[written].serial, OSS_SDRPLAY_SERIAL_LEN, "%s", found[i].SerNo);
        devices[written].hardware_id = found[i].hwVer;
        written++;
    }
    return written;
}

// MARK: Streaming

struct oss_sdrplay_session {
    sdrplay_api_DeviceT device;
    sdrplay_api_DeviceParamsT *params;
    oss_sdrplay_config config;
    oss_sdrplay_block_fn on_block;
    oss_sdrplay_event_fn on_event;
    void *context;

    // Per channel: the block being filled and the sample count so far.
    float *buffer[2];
    int filled[2];
    int64_t produced[2];
    int64_t block_start[2];
    unsigned int expected_first[2];
    int have_expected[2];
    // Per channel: when counting started and `produced` then, to check a
    // gap against the clock.
    int64_t clock_start_ns[2];
    int64_t clock_start_produced[2];

    /// Set once stopping starts; callbacks then return without calling the
    /// app, which may already have let go of `context`.
    atomic_int stopping;
    /// When samples last arrived (or the session started), from now_ns().
    _Atomic int64_t last_samples_ns;
    /// Set when the API said the receiver was unplugged: a stall then is
    /// the unplug, not a sick service.
    atomic_int removed;
    /// Held for every sdrplay_api_Update of this session, the app's and the
    /// overload acknowledgments alike, so no two ever reach the service at
    /// once (see handle_event).
    pthread_mutex_t update_lock;
    /// Overload acknowledgments waiting to be sent, per tuner (A, B), and
    /// the worker thread that sends them under update_lock.
    pthread_mutex_t ack_mutex;
    /// config.mode, fixed for the session, for the API's threads to read.
    int mode;
    pthread_cond_t ack_cond;
    int ack_pending[2];
    int ack_worker_stop;
    int ack_worker_started;
    pthread_t ack_worker;
    /// Per channel: set by the API's GainChange event, which says a gain
    /// change has taken effect. A gain Update waits for it (up to
    /// 100 ms) before the next Update goes out. SoapySDRPlay3 waits up to
    /// 500 ms, but with that a drag reached the receiver only every second
    /// or so; 100 ms keeps the pace the slider had before (a7d16f8).
    pthread_mutex_t gain_mutex;
    pthread_cond_t gain_cond;
    int gain_done[2];
    /// The last gain change's timing (see oss_sdrplay_last_gain_timing).
    atomic_int last_update_ms, last_confirm_ms, last_timed_out;
};

/// Nonzero while this thread is inside one of the API's callbacks. The API's
/// own threads run them, and calling Uninit or ReleaseDevice from there tears
/// down the thread that is running the call: after a receiver is unplugged
/// that crashed in pthread_mutex_lock on freed memory.
static _Thread_local int in_api_callback;

/// 16-bit samples to floats with full scale 1.0.
static const float sample_scale = 1.0f / 32768.0f;

static void stream(struct oss_sdrplay_session *session, int channel, const short *xi, const short *xq,
                   const sdrplay_api_StreamCbParamsT *params, unsigned int count, unsigned int reset) {
    atomic_store(&session->last_samples_ns, now_ns());
    if (params->grChanged || params->rfChanged || params->fsChanged) {
        trace("Stream channel %d: grChanged %d rfChanged %d fsChanged %d at sample %u", channel, params->grChanged,
              params->rfChanged, params->fsChanged, params->firstSampleNum);
    }
    if (reset) {
        session->have_expected[channel] = 0;
    }
    // firstSampleNum counts samples on the receiver (a 32-bit counter that
    // wraps); a jump means the API dropped samples, so the index jumps too.
    int64_t now = now_ns();
    if (!session->have_expected[channel]) {
        session->clock_start_ns[channel] = now;
        session->clock_start_produced[channel] = session->produced[channel];
    }
    if (session->have_expected[channel] && params->firstSampleNum != session->expected_first[channel]) {
        unsigned int gap = params->firstSampleNum - session->expected_first[channel];
        // No more samples can have been lost than the clock allows: with both
        // RSPduo tuners running, firstSampleNum has jumped after gain changes
        // with no samples missing, and the dropped count climbed by hundreds
        // of millions while the waterfall ran on. Half a second of slack
        // covers samples that arrive in bursts.
        double rate = session->config.sample_rate_hz;
        int64_t allowed = session->clock_start_produced[channel]
            + (int64_t)((double)(now - session->clock_start_ns[channel]) * 1e-9 * rate + 0.5 * rate)
            - session->produced[channel] - (int64_t)count;
        if (gap < 0x80000000u && (int64_t)gap > allowed) gap = allowed > 0 ? (unsigned int)allowed : 0;
        if (gap > 0 && gap < 0x80000000u) {
            // Flush what was collected, then skip the missing samples.
            if (session->filled[channel] > 0) {
                session->on_block(session->context, channel, session->buffer[channel], session->filled[channel],
                                  session->block_start[channel]);
                session->filled[channel] = 0;
            }
            session->produced[channel] += gap;
        }
    }
    session->expected_first[channel] = params->firstSampleNum + count;
    session->have_expected[channel] = 1;

    const int block = session->config.block_samples;
    for (unsigned int n = 0; n < count; n++) {
        if (session->filled[channel] == 0) session->block_start[channel] = session->produced[channel];
        float *out = session->buffer[channel] + 2 * session->filled[channel];
        out[0] = (float)xi[n] * sample_scale;
        out[1] = (float)xq[n] * sample_scale;
        session->produced[channel]++;
        if (++session->filled[channel] == block) {
            session->on_block(session->context, channel, session->buffer[channel], block, session->block_start[channel]);
            session->filled[channel] = 0;
        }
    }
}

static void stream_a(short *xi, short *xq, sdrplay_api_StreamCbParamsT *params, unsigned int count,
                     unsigned int reset, void *context) {
    struct oss_sdrplay_session *session = (struct oss_sdrplay_session *)context;
    if (atomic_load(&session->stopping)) return;
    in_api_callback = 1;
    stream(session, 0, xi, xq, params, count, reset);
    in_api_callback = 0;
}

static void stream_b(short *xi, short *xq, sdrplay_api_StreamCbParamsT *params, unsigned int count,
                     unsigned int reset, void *context) {
    struct oss_sdrplay_session *session = (struct oss_sdrplay_session *)context;
    if (atomic_load(&session->stopping)) return;
    in_api_callback = 1;
    stream(session, 1, xi, xq, params, count, reset);
    in_api_callback = 0;
}

/// sdrplay_api_Update, traced: who called (app, event or start), the tuner,
/// the reason flags, how long it took and the result.
static sdrplay_api_ErrT traced_update(HANDLE dev, sdrplay_api_TunerSelectT tuner, unsigned int reasons,
                                      const char *caller) {
    int64_t start = now_ns();
    trace("Update start %s tuner %d reasons 0x%x", caller, (int)tuner, reasons);
    sdrplay_api_ErrT err = api.Update(dev, tuner, (sdrplay_api_ReasonForUpdateT)reasons, sdrplay_api_Update_Ext1_None);
    trace("Update end %s tuner %d reasons 0x%x: %lld ms, result %d", caller, (int)tuner, reasons,
          (long long)((now_ns() - start) / 1000000), (int)err);
    return err;
}

/// Sends the overload acknowledgments waiting for this session. The caller
/// holds update_lock, so these never overlap an app Update.
static void send_pending_acks(struct oss_sdrplay_session *session, const char *before) {
    int pending[2];
    pthread_mutex_lock(&session->ack_mutex);
    pending[0] = session->ack_pending[0];
    pending[1] = session->ack_pending[1];
    session->ack_pending[0] = session->ack_pending[1] = 0;
    pthread_mutex_unlock(&session->ack_mutex);
    for (int index = 0; index < 2; index++) {
        if (!pending[index] || atomic_load(&session->stopping)) continue;
        sdrplay_api_TunerSelectT tuner = index ? sdrplay_api_Tuner_B : sdrplay_api_Tuner_A;
        int64_t start = now_ns();
        sdrplay_api_ErrT err = api.Update(session->device.dev, tuner, sdrplay_api_Update_Ctrl_OverloadMsgAck,
                                          sdrplay_api_Update_Ext1_None);
        note_service(err);
        int ms = (int)((now_ns() - start) / 1000000);
        atomic_fetch_add(&acks_sent, 1);
        int slowest = atomic_load(&slowest_ack_ms);
        while (ms > slowest && !atomic_compare_exchange_weak(&slowest_ack_ms, &slowest, ms)) {}
        if (before || ms > 5 || err != sdrplay_api_Success) {
            trace("Overload acknowledged tuner %d%s%s: %d ms, result %d", (int)tuner, before ? " before " : "",
                  before ? before : "", ms, (int)err);
        }
    }
}

static void *ack_worker_main(void *argument) {
    struct oss_sdrplay_session *session = (struct oss_sdrplay_session *)argument;
    pthread_mutex_lock(&session->ack_mutex);
    while (!session->ack_worker_stop) {
        if (!session->ack_pending[0] && !session->ack_pending[1]) {
            pthread_cond_wait(&session->ack_cond, &session->ack_mutex);
            continue;
        }
        pthread_mutex_unlock(&session->ack_mutex);
        pthread_mutex_lock(&session->update_lock);
        send_pending_acks(session, NULL);
        pthread_mutex_unlock(&session->update_lock);
        pthread_mutex_lock(&session->ack_mutex);
    }
    pthread_mutex_unlock(&session->ack_mutex);
    return NULL;
}

static void stop_ack_worker(struct oss_sdrplay_session *session) {
    if (!session->ack_worker_started) return;
    pthread_mutex_lock(&session->ack_mutex);
    session->ack_worker_stop = 1;
    pthread_cond_signal(&session->ack_cond);
    pthread_mutex_unlock(&session->ack_mutex);
    pthread_join(session->ack_worker, NULL);
    session->ack_worker_started = 0;
}

static void handle_event(struct oss_sdrplay_session *session, sdrplay_api_EventT event_id,
                         sdrplay_api_TunerSelectT tuner, sdrplay_api_EventParamsT *params) {
    // `mode`, not config.mode: an app Update rewrites config meanwhile.
    int channel = (tuner == sdrplay_api_Tuner_B && session->mode == OSS_SDRPLAY_DUAL_TUNER) ? 1 : 0;
    switch (event_id) {
    case sdrplay_api_PowerOverloadChange: {
        int detected = params->powerOverloadParams.powerOverloadChangeType == sdrplay_api_Overload_Detected;
        atomic_fetch_add(detected ? &overloads_detected[tuner == sdrplay_api_Tuner_B]
                                  : &overloads_corrected[tuner == sdrplay_api_Tuner_B], 1);
        // The API holds further overload messages until this one is
        // acknowledged, with an Update. SDRplay's example sends it right
        // here, but an acknowledgment sent from this callback while one of
        // the app's Updates was still waiting for its answer hung both calls
        // and the service with them (Scott's trace on d0a2d62: the gain
        // Update failed after 5 s, the acknowledgment after 15 s, and the
        // samples stopped). So the callback only marks it, and the worker
        // thread sends it under update_lock; an app Update sends any waiting
        // acknowledgment just before its own. Never call Update from here.
        pthread_mutex_lock(&session->ack_mutex);
        session->ack_pending[tuner == sdrplay_api_Tuner_B] = 1;
        pthread_cond_signal(&session->ack_cond);
        pthread_mutex_unlock(&session->ack_mutex);
        session->on_event(session->context, OSS_SDRPLAY_EVENT_OVERLOAD, channel, detected);
        break;
    }
    case sdrplay_api_GainChange:
        trace("Event gain change tuner %d gRdB %u lnaGRdB %u system %.1f", (int)tuner, params->gainParams.gRdB,
              params->gainParams.lnaGRdB, params->gainParams.currGain);
        pthread_mutex_lock(&session->gain_mutex);
        session->gain_done[channel] = 1;
        pthread_cond_broadcast(&session->gain_cond);
        pthread_mutex_unlock(&session->gain_mutex);
        session->on_event(session->context, OSS_SDRPLAY_EVENT_GAIN_CHANGED, channel, (int)params->gainParams.gRdB);
        session->on_event(session->context, OSS_SDRPLAY_EVENT_SYSTEM_GAIN, channel, (int)(params->gainParams.currGain * 100));
        break;
    case sdrplay_api_DeviceRemoved:
        trace("Event device removed");
        atomic_store(&session->removed, 1);
        atomic_store(&needs_reset, 1);
        session->on_event(session->context, OSS_SDRPLAY_EVENT_DEVICE_REMOVED, channel, 0);
        break;
    case sdrplay_api_DeviceFailure:
        trace("Event device failure");
        atomic_store(&service_broken, 1);
        atomic_store(&needs_reset, 1);
        session->on_event(session->context, OSS_SDRPLAY_EVENT_DEVICE_FAILURE, channel, 0);
        break;
    default:
        break;
    }
}

static void event(sdrplay_api_EventT event_id, sdrplay_api_TunerSelectT tuner, sdrplay_api_EventParamsT *params,
                  void *context) {
    struct oss_sdrplay_session *session = (struct oss_sdrplay_session *)context;
    if (atomic_load(&session->stopping)) return;
    in_api_callback = 1;
    handle_event(session, event_id, tuner, params);
    in_api_callback = 0;
}

static sdrplay_api_RxChannelParamsT *channel_params(struct oss_sdrplay_session *session, int channel) {
    if (session->config.mode == OSS_SDRPLAY_DUAL_TUNER) {
        return channel == 0 ? session->params->rxChannelA : session->params->rxChannelB;
    }
    // In single-tuner mode the selected tuner's parameters are its own
    // channel's: rxChannelB when tuner 2 is selected.
    if (channel != 0) return NULL;
    return session->config.mode == OSS_SDRPLAY_SINGLE_TUNER_2 ? session->params->rxChannelB : session->params->rxChannelA;
}

/// Which physical tuner a channel uses.
static sdrplay_api_TunerSelectT tuner_of(const oss_sdrplay_config *config, int channel) {
    switch (config->mode) {
    case OSS_SDRPLAY_SINGLE_TUNER_2: return sdrplay_api_Tuner_B;
    case OSS_SDRPLAY_DUAL_TUNER: return channel == 0 ? sdrplay_api_Tuner_A : sdrplay_api_Tuner_B;
    default: return sdrplay_api_Tuner_A;
    }
}

static void write_tuner(struct oss_sdrplay_session *session, int channel) {
    sdrplay_api_RxChannelParamsT *rx = channel_params(session, channel);
    if (!rx) return;
    const oss_sdrplay_tuner_config *t = &session->config.tuner[channel];
    rx->tunerParams.rfFreq.rfHz = t->rf_hz;
    rx->tunerParams.gain.gRdB = t->gain_reduction_db;
    rx->tunerParams.gain.LNAstate = (unsigned char)t->lna_state;
    // Measurement mode needs fixed gain (requirement A-05).
    rx->ctrlParams.agc.enable = t->agc_enabled ? sdrplay_api_AGC_50HZ : sdrplay_api_AGC_DISABLE;
    int on_tuner_1 = tuner_of(&session->config, channel) == sdrplay_api_Tuner_A;
    rx->rspDuoTunerParams.tuner1AmPortSel = (on_tuner_1 && t->hiz_port) ? sdrplay_api_RspDuo_AMPORT_1 : sdrplay_api_RspDuo_AMPORT_2;
    rx->rspDuoTunerParams.tuner1AmNotchEnable = (unsigned char)(on_tuner_1 && t->hiz_port && t->am_notch);
    rx->rspDuoTunerParams.biasTEnable = (unsigned char)(!on_tuner_1 && t->bias_t);
    rx->rspDuoTunerParams.rfNotchEnable = (unsigned char)t->rf_notch;
    rx->rspDuoTunerParams.rfDabNotchEnable = (unsigned char)t->dab_notch;
}

static void write_stream_format(struct oss_sdrplay_session *session) {
    const oss_sdrplay_config *c = &session->config;
    for (int channel = 0; channel < 2; channel++) {
        sdrplay_api_RxChannelParamsT *rx = channel_params(session, channel);
        if (!rx) continue;
        if (c->mode == OSS_SDRPLAY_DUAL_TUNER) {
            // Dual tuner: the ADCs run at 6 MHz with a 1.62 MHz low IF, and
            // the API mixes down and decimates by 3 to 2 MS/s per tuner,
            // with the IF filter limited to 1.536 MHz.
            rx->tunerParams.ifType = sdrplay_api_IF_1_620;
            rx->tunerParams.bwType = sdrplay_api_BW_1_536;
        } else {
            rx->tunerParams.ifType = sdrplay_api_IF_Zero;
            rx->tunerParams.bwType = (sdrplay_api_Bw_MHzT)c->bandwidth_khz;
        }
        rx->ctrlParams.decimation.enable = 0;
        rx->ctrlParams.decimation.decimationFactor = 1;
        rx->ctrlParams.dcOffset.DCenable = 1;
        rx->ctrlParams.dcOffset.IQenable = 1;
    }
    if (session->params->devParams) {
        if (c->mode != OSS_SDRPLAY_DUAL_TUNER) session->params->devParams->fsFreq.fsHz = c->sample_rate_hz;
        session->params->devParams->ppm = c->ppm;
    }
}

oss_sdrplay_session *oss_sdrplay_start(const char *serial, const oss_sdrplay_config *config,
                                       oss_sdrplay_block_fn on_block, oss_sdrplay_event_fn on_event, void *context,
                                       char *error, int error_length) {
    if (!api.opened) {
        set_error(error, error_length, "The SDRplay API is not loaded.");
        return NULL;
    }
    if (config->block_samples <= 0) {
        set_error(error, error_length, "Block size must be positive.");
        return NULL;
    }
    if (reset_if_needed(error, error_length) != 0) return NULL;

    struct oss_sdrplay_session *session = calloc(1, sizeof *session);
    if (!session) {
        set_error(error, error_length, "Out of memory.");
        return NULL;
    }
    session->config = *config;
    session->mode = config->mode;
    pthread_mutex_init(&session->update_lock, NULL);
    pthread_mutex_init(&session->ack_mutex, NULL);
    pthread_cond_init(&session->ack_cond, NULL);
    pthread_mutex_init(&session->gain_mutex, NULL);
    pthread_cond_init(&session->gain_cond, NULL);
    session->on_block = on_block;
    session->on_event = on_event;
    session->context = context;
    for (int channel = 0; channel < 2; channel++) {
        session->buffer[channel] = malloc(sizeof(float) * 2 * (size_t)config->block_samples);
        if (!session->buffer[channel]) {
            free(session->buffer[0]);
            free(session);
            set_error(error, error_length, "Out of memory.");
            return NULL;
        }
    }

    // Find and claim the receiver.
    sdrplay_api_DeviceT found[SDRPLAY_MAX_DEVICES];
    unsigned int count = 0;
    api.LockDeviceApi();
    sdrplay_api_ErrT err = get_devices(found, &count);
    int index = -1;
    for (unsigned int i = 0; err == sdrplay_api_Success && i < count; i++) {
        if (strncmp(found[i].SerNo, serial, SDRPLAY_MAX_SER_NO_LEN) == 0) index = (int)i;
    }
    if (err != sdrplay_api_Success || index < 0) {
        api.UnlockDeviceApi();
        if (err != sdrplay_api_Success) set_api_error(error, error_length, "Listing SDRplay receivers", err);
        else set_error(error, error_length, "The receiver is no longer attached.");
        goto fail_free;
    }
    session->device = found[index];
    if (session->device.hwVer == SDRPLAY_RSPduo_ID) {
        if (config->mode == OSS_SDRPLAY_DUAL_TUNER) {
            session->device.tuner = sdrplay_api_Tuner_Both;
            session->device.rspDuoMode = sdrplay_api_RspDuoMode_Dual_Tuner;
            session->device.rspDuoSampleFreq = 6000000.0;
        } else {
            session->device.tuner = tuner_of(config, 0);
            session->device.rspDuoMode = sdrplay_api_RspDuoMode_Single_Tuner;
        }
    } else if (config->mode != OSS_SDRPLAY_SINGLE_TUNER_1) {
        api.UnlockDeviceApi();
        set_error(error, error_length, "Only the RSPduo has a second tuner.");
        goto fail_free;
    }
    err = api.SelectDevice(&session->device);
    api.UnlockDeviceApi();
    if (err != sdrplay_api_Success) {
        set_api_error(error, error_length, "Selecting the receiver (is another program using it?)", err);
        goto fail_free;
    }

    err = api.GetDeviceParams(session->device.dev, &session->params);
    if (err != sdrplay_api_Success || !session->params) {
        set_api_error(error, error_length, "Reading the receiver's parameters", err);
        goto fail_release;
    }
    write_stream_format(session);
    write_tuner(session, 0);
    if (config->mode == OSS_SDRPLAY_DUAL_TUNER) write_tuner(session, 1);

    sdrplay_api_CallbackFnsT callbacks;
    callbacks.StreamACbFn = stream_a;
    callbacks.StreamBCbFn = stream_b;
    callbacks.EventCbFn = event;
    atomic_store(&session->last_samples_ns, now_ns());
    err = api.Init(session->device.dev, &callbacks, session);
    if (err != sdrplay_api_Success) {
        set_api_error(error, error_length, "Starting the receiver", err);
        goto fail_release;
    }
    // Overload acknowledgments go out from this thread (see handle_event);
    // events that come before it starts wait in ack_pending.
    session->ack_worker_started = pthread_create(&session->ack_worker, NULL, ack_worker_main, session) == 0;
    // In dual-tuner mode sdrplay_api_Init copies channel A's parameters over
    // channel B's, so tuner B ran on tuner 1's frequency and gain until its
    // first retune (Scott saw his HF antenna's interference on Tuner 2's
    // 1090 MHz view). Write tuner B's own settings again and send them.
    if (config->mode == OSS_SDRPLAY_DUAL_TUNER) {
        write_tuner(session, 1);
        unsigned int reasons = sdrplay_api_Update_Tuner_Frf | sdrplay_api_Update_Tuner_Gr | sdrplay_api_Update_Ctrl_Agc
            | sdrplay_api_Update_RspDuo_BiasTControl | sdrplay_api_Update_RspDuo_RfNotchControl
            | sdrplay_api_Update_RspDuo_RfDabNotchControl;
        pthread_mutex_lock(&session->update_lock);
        send_pending_acks(session, "tuner 2 setup");
        err = traced_update(session->device.dev, tuner_of(config, 1), reasons, "start-tuner2");
        pthread_mutex_unlock(&session->update_lock);
        if (err != sdrplay_api_Success) {
            set_api_error(error, error_length, "Setting up tuner 2", err);
            atomic_store(&session->stopping, 1);
            stop_ack_worker(session);
            note_service(api.Uninit(session->device.dev));
            goto fail_release;
        }
    }
    // The gain at the start, for a channel that hasn't reported a change.
    for (int channel = 0; channel < (config->mode == OSS_SDRPLAY_DUAL_TUNER ? 2 : 1); channel++) {
        sdrplay_api_RxChannelParamsT *rx = channel_params(session, channel);
        pthread_mutex_lock(&session->gain_mutex);
        int reported = session->gain_done[channel];
        pthread_mutex_unlock(&session->gain_mutex);
        if (rx && !reported && rx->tunerParams.gain.gainVals.curr > 0) {
            on_event(context, OSS_SDRPLAY_EVENT_SYSTEM_GAIN, channel, (int)(rx->tunerParams.gain.gainVals.curr * 100));
        }
    }
    atomic_fetch_add(&active_sessions, 1);
    return session;

fail_release:
    api.ReleaseDevice(&session->device);
fail_free:
    free(session->buffer[0]);
    free(session->buffer[1]);
    pthread_mutex_destroy(&session->update_lock);
    pthread_mutex_destroy(&session->ack_mutex);
    pthread_cond_destroy(&session->ack_cond);
    pthread_mutex_destroy(&session->gain_mutex);
    pthread_cond_destroy(&session->gain_cond);
    free(session);
    return NULL;
}

static int update_locked(oss_sdrplay_session *session, const oss_sdrplay_config *config, char *error, int error_length);

int oss_sdrplay_update(oss_sdrplay_session *session, const oss_sdrplay_config *config, char *error, int error_length) {
    if (atomic_load(&service_broken)) {
        set_error(error, error_length, service_broken_message());
        return -1;
    }
    const oss_sdrplay_config *old = &session->config;
    if (config->mode != old->mode || config->sample_rate_hz != old->sample_rate_hz ||
        config->bandwidth_khz != old->bandwidth_khz || config->block_samples != old->block_samples) {
        return 1;
    }
    pthread_mutex_lock(&session->update_lock);
    int result = update_locked(session, config, error, error_length);
    pthread_mutex_unlock(&session->update_lock);
    return result;
}

/// Waits up to 100 ms for the API to report that a gain change has
/// taken effect, so the next Update does not reach the receiver while it is
/// still busy with this one.
static int wait_for_gain_change(struct oss_sdrplay_session *session, int channel) {
    struct timespec deadline;
    clock_gettime(CLOCK_REALTIME, &deadline);
    deadline.tv_nsec += 100000000;
    if (deadline.tv_nsec >= 1000000000) {
        deadline.tv_sec += 1;
        deadline.tv_nsec -= 1000000000;
    }
    pthread_mutex_lock(&session->gain_mutex);
    while (!session->gain_done[channel]) {
        if (pthread_cond_timedwait(&session->gain_cond, &session->gain_mutex, &deadline) != 0) break;
    }
    int done = session->gain_done[channel];
    pthread_mutex_unlock(&session->gain_mutex);
    return done;
}

void oss_sdrplay_last_gain_timing(oss_sdrplay_session *session, int *update_ms, int *confirm_ms, int *timed_out) {
    *update_ms = atomic_load(&session->last_update_ms);
    *confirm_ms = atomic_load(&session->last_confirm_ms);
    *timed_out = atomic_load(&session->last_timed_out);
}

static int update_locked(oss_sdrplay_session *session, const oss_sdrplay_config *config, char *error, int error_length) {
    int channels = config->mode == OSS_SDRPLAY_DUAL_TUNER ? 2 : 1;
    oss_sdrplay_config previous = session->config;
    session->config = *config;
    for (int channel = 0; channel < channels; channel++) {
        const oss_sdrplay_tuner_config *a = &previous.tuner[channel];
        const oss_sdrplay_tuner_config *b = &config->tuner[channel];
        unsigned int reasons = 0;
        if (a->rf_hz != b->rf_hz) reasons |= sdrplay_api_Update_Tuner_Frf;
        if (a->gain_reduction_db != b->gain_reduction_db || a->lna_state != b->lna_state) reasons |= sdrplay_api_Update_Tuner_Gr;
        if (a->agc_enabled != b->agc_enabled) reasons |= sdrplay_api_Update_Ctrl_Agc;
        if (a->hiz_port != b->hiz_port) reasons |= sdrplay_api_Update_RspDuo_AmPortSelect;
        if (a->am_notch != b->am_notch) reasons |= sdrplay_api_Update_RspDuo_Tuner1AmNotchControl;
        if (a->bias_t != b->bias_t) reasons |= sdrplay_api_Update_RspDuo_BiasTControl;
        if (a->rf_notch != b->rf_notch) reasons |= sdrplay_api_Update_RspDuo_RfNotchControl;
        if (a->dab_notch != b->dab_notch) reasons |= sdrplay_api_Update_RspDuo_RfDabNotchControl;
        if (!reasons) continue;
        write_tuner(session, channel);
        int gain = (reasons & sdrplay_api_Update_Tuner_Gr) != 0;
        if (gain) {
            pthread_mutex_lock(&session->gain_mutex);
            session->gain_done[channel] = 0;
            pthread_mutex_unlock(&session->gain_mutex);
        }
        send_pending_acks(session, "app Update");
        int64_t sent = now_ns();
        sdrplay_api_ErrT err = traced_update(session->device.dev, tuner_of(config, channel), reasons, "app");
        if (err != sdrplay_api_Success) {
            set_api_error(error, error_length, "Changing the receiver's settings", err);
            return -1;
        }
        if (gain) {
            int64_t updated = now_ns();
            int confirmed = wait_for_gain_change(session, channel);
            atomic_store(&session->last_update_ms, (int)((updated - sent) / 1000000));
            atomic_store(&session->last_confirm_ms, (int)((now_ns() - updated) / 1000000));
            atomic_store(&session->last_timed_out, !confirmed);
        }
    }
    if (config->ppm != previous.ppm && session->params->devParams) {
        session->params->devParams->ppm = config->ppm;
        sdrplay_api_ErrT err = traced_update(session->device.dev, tuner_of(config, 0), sdrplay_api_Update_Dev_Ppm, "app-ppm");
        if (err != sdrplay_api_Success) {
            set_api_error(error, error_length, "Changing the frequency correction", err);
            return -1;
        }
    }
    return 0;
}

static void teardown(struct oss_sdrplay_session *session) {
    // Uninit returns once the API's streaming thread has stopped. After an
    // unplug the API has already ended its own threads, and the
    // specification still asks for Uninit and ReleaseDevice.
    stop_ack_worker(session);
    note_service(api.Uninit(session->device.dev));
    api.LockDeviceApi();
    note_service(api.ReleaseDevice(&session->device));
    api.UnlockDeviceApi();
    atomic_fetch_sub(&active_sessions, 1);
    free(session->buffer[0]);
    free(session->buffer[1]);
    pthread_mutex_destroy(&session->update_lock);
    pthread_mutex_destroy(&session->ack_mutex);
    pthread_cond_destroy(&session->ack_cond);
    pthread_mutex_destroy(&session->gain_mutex);
    pthread_cond_destroy(&session->gain_cond);
    free(session);
}

static void *teardown_thread(void *argument) {
    teardown((struct oss_sdrplay_session *)argument);
    return NULL;
}

void oss_sdrplay_stop(oss_sdrplay_session *session) {
    if (!session) return;
    // From here on no callback reaches the app.
    atomic_store(&session->stopping, 1);
    if (now_ns() - atomic_load(&session->last_samples_ns) > stall_ns) {
        atomic_store(&needs_reset, 1);
        if (!atomic_load(&session->removed)) atomic_store(&service_suspect, 1);
    }
    if (in_api_callback) {
        // Called from inside one of the API's callbacks (for example the app
        // stopping when told the receiver was unplugged). Tearing down here
        // would end the thread we are running on, so finish on a thread of
        // our own once this callback has returned.
        pthread_t thread;
        pthread_attr_t attributes;
        pthread_attr_init(&attributes);
        pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
        int failed = pthread_create(&thread, &attributes, teardown_thread, session);
        pthread_attr_destroy(&attributes);
        // If no thread can be made, leaving the session allocated is safer
        // than tearing it down under the API.
        (void)failed;
        return;
    }
    teardown(session);
}

#endif  // OSS_HAVE_SDRPLAY_API
