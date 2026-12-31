// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#include "config.h"
#include "oss_freedv.h"
#include "oss_freedv_weights.h"

#include <fcntl.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include "fargan.h"
#include "lpcnet.h"
#include "rade_rx.h"
#include "rade_rx_v2.h"
#include "rade_text.h"

// MARK: Models

/// One file of weights, mapped into memory: the parts in use come and go with
/// memory pressure, and nothing is copied.
typedef struct {
    void *bytes;
    size_t size;
    WeightArray *arrays;
} model_file;

struct oss_freedv_models {
    model_file v1, v2, sync, speech;
};

static void close_file(model_file *file) {
    free(file->arrays);
    if (file->bytes != NULL) munmap(file->bytes, file->size);
    memset(file, 0, sizeof(*file));
}

static bool open_file(model_file *file, const char *path) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;
    struct stat info;
    if (fstat(fd, &info) == 0 && info.st_size > 0 && info.st_size < (1 << 28)) {
        void *bytes = mmap(NULL, (size_t)info.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
        if (bytes != MAP_FAILED) {
            file->bytes = bytes;
            file->size = (size_t)info.st_size;
        }
    }
    close(fd);
    if (file->bytes == NULL) return false;
    // Checks every record's sizes against the file's.
    if (parse_weights(&file->arrays, file->bytes, (int)file->size) <= 0) {
        close_file(file);
        return false;
    }
    return true;
}

static _Thread_local const oss_freedv_models *current_models;

const WeightArray *oss_freedv_v1_weights(void) { return current_models->v1.arrays; }
const WeightArray *oss_freedv_v2_weights(void) { return current_models->v2.arrays; }
const WeightArray *oss_freedv_sync_weights(void) { return current_models->sync.arrays; }

void oss_freedv_models_close(oss_freedv_models *models) {
    if (models == NULL) return;
    close_file(&models->v1);
    close_file(&models->v2);
    close_file(&models->sync);
    close_file(&models->speech);
    free(models);
}

oss_freedv_models *oss_freedv_models_open(const char *v1, const char *v2, const char *v2_sync, const char *speech) {
    oss_freedv_models *models = calloc(1, sizeof(*models));
    if (models == NULL) return NULL;
    if (open_file(&models->v1, v1) && open_file(&models->v2, v2) && open_file(&models->sync, v2_sync)
        && open_file(&models->speech, speech)) return models;
    oss_freedv_models_close(models);
    return NULL;
}

// MARK: Receiver

/// The numbers that describe 10 ms of speech, and the most one call gives.
#define FEATURES_PER_FRAME NB_TOTAL_FEATURES
#define MOST_FEATURES (OSS_FREEDV_MAX_SPEECH / FARGAN_FRAME_SIZE * FEATURES_PER_FRAME)

struct oss_freedv_rx {
    int version;
    rade_rx_state v1;
    rade_rx_v2_state v2;
    FARGANState speech;
    rade_text_t text;
    bool was_synced;
    float features[MOST_FEATURES];
    float *end_bits;
    char heard[OSS_FREEDV_MAX_TEXT];
};

static void text_heard(rade_text_t text, const char *characters, int length, void *state) {
    (void)text;
    oss_freedv_rx *rx = state;
    if (length < 0) return;
    if (length > OSS_FREEDV_MAX_TEXT - 1) length = OSS_FREEDV_MAX_TEXT - 1;
    memcpy(rx->heard, characters, (size_t)length);
    rx->heard[length] = 0;
}

/// The voice starts each transmission from silence.
static void start_speech(oss_freedv_rx *rx) {
    float silence[FARGAN_CONT_SAMPLES] = {0};
    float features[5 * NB_TOTAL_FEATURES] = {0};
    fargan_cont(&rx->speech, silence, features);
}

void oss_freedv_rx_close(oss_freedv_rx *rx) {
    if (rx == NULL) return;
    if (rx->text != NULL) rade_text_destroy(rx->text);
    free(rx->end_bits);
    free(rx);
}

oss_freedv_rx *oss_freedv_rx_open(const oss_freedv_models *models, int version) {
    if (models == NULL || (version != 1 && version != 2)) return NULL;
    oss_freedv_rx *rx = calloc(1, sizeof(*rx));
    if (rx == NULL) return NULL;
    rx->version = version;
    current_models = models;
    // V1: the model as FreeDV sends it (bottleneck 3, with a data bit); input filter on.
    bool ready = version == 2 ? rade_rx_v2_init(&rx->v2, 1) == 0 : rade_rx_init(&rx->v1, NULL, 3, 1, 1) == 0;
    current_models = NULL;
    if (version == 2) {
        rx->text = rade_text_create();
        if (rx->text != NULL) rade_text_set_rx_callback(rx->text, text_heard, rx);
        ready = ready && rx->text != NULL && rade_rx_v2_n_features_out() <= MOST_FEATURES;
    } else {
        rx->v1.verbose = 0;
        rx->end_bits = calloc((size_t)rade_rx_n_eoo_bits(&rx->v1) + 1, sizeof(float));
        ready = ready && rx->end_bits != NULL && rade_rx_n_features_out(&rx->v1) <= MOST_FEATURES;
    }
    if (ready) {
        fargan_init(&rx->speech);
        ready = fargan_load_model(&rx->speech, models->speech.bytes, (int)models->speech.size) == 0;
    }
    if (!ready) {
        oss_freedv_rx_close(rx);
        return NULL;
    }
    start_speech(rx);
    return rx;
}

int oss_freedv_rx_needed(const oss_freedv_rx *rx) {
    return rx->version == 2 ? rade_rx_v2_nin(&rx->v2) : rade_rx_nin(&rx->v1);
}

int oss_freedv_rx_most_needed(const oss_freedv_rx *rx) {
    return rx->version == 2 ? rade_rx_v2_nin_max() : rade_rx_nin_max(&rx->v1);
}

/// Speech from one frame's features, which come from the air: a pitch no voice
/// has would make the synthesizer read outside its memory.
static void speak(oss_freedv_rx *rx, float *features, float *speech) {
    for (int i = 0; i < FEATURES_PER_FRAME; i++) {
        if (!isfinite(features[i])) features[i] = 0;
    }
    features[NB_BANDS] = fminf(fmaxf(features[NB_BANDS], -1.6f), 4.0f);
    fargan_synthesize(&rx->speech, speech, features);
}

oss_freedv_result oss_freedv_rx_process(oss_freedv_rx *rx, const float *iq, float *speech) {
    oss_freedv_result result;
    memset(&result, 0, sizeof(result));
    const RADE_COMP *samples = (const RADE_COMP *)iq;
    int flags, count;
    if (rx->version == 2) {
        flags = rade_rx_v2_process(&rx->v2, rx->features, samples);
        count = rade_rx_v2_n_features_out();
        result.synced = rx->v2.state == RADE_RX_V2_SYNC;
        result.snr_db = rx->v2.snr_est_dB;
        result.offset_hz = rx->v2.freq_offset;
    } else {
        flags = rade_rx_process(&rx->v1, rx->features, rx->end_bits, samples);
        count = rade_rx_n_features_out(&rx->v1);
        result.synced = rade_rx_sync(&rx->v1);
        result.snr_db = rade_rx_snrdB_3k_est(&rx->v1);
        result.offset_hz = rade_rx_freq_offset(&rx->v1);
    }
    result.ended = (flags & 2) != 0;
    if (result.synced && !rx->was_synced) start_speech(rx);
    if (!result.synced && rx->was_synced && rx->text != NULL) rade_text_rx_reset(rx->text);
    rx->was_synced = result.synced;
    if (flags & 1) {
        rx->heard[0] = 0;
        if (rx->text != NULL) rade_text_rx_symbol(rx->text, rade_rx_v2_get_data_symbol(&rx->v2));
        memcpy(result.text, rx->heard, sizeof(result.text));
        for (int at = 0; at + FEATURES_PER_FRAME <= count; at += FEATURES_PER_FRAME) {
            speak(rx, rx->features + at, speech + result.speech_count);
            result.speech_count += FARGAN_FRAME_SIZE;
        }
    }
    return result;
}
