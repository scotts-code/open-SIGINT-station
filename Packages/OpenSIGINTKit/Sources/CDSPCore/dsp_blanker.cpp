// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#include "dsp_blanker.h"

#include <algorithm>
#include <cmath>
#include <vector>

struct dsp_blanker {
    size_t lead;     // samples from hearing a click to its leaving
    size_t hold;     // samples to stay silent after the last strong one
    size_t longest;  // anything strong for longer is a signal, not a click
    double follow;   // share of each sample in the average power
    double limit = 1;

    std::vector<float> line;  // the last `lead` samples
    size_t at = 0;
    double average = 0;
    size_t seen = 0;
    size_t left = 0;   // samples of silence still to come
    size_t event = 0;  // how long this click has lasted
    size_t quiet = 0;  // samples since the last strong one
    bool passing = false;
    float gain = 1;
};

dsp_blanker *dsp_blanker_create(double sample_rate, double threshold_db) {
    if (!(sample_rate > 0)) return nullptr;
    auto *b = new dsp_blanker;
    b->lead = std::max<size_t>(static_cast<size_t>(std::lround(10e-6 * sample_rate)), 2);
    b->hold = 2 * b->lead + 1;
    b->longest = std::max<size_t>(static_cast<size_t>(std::lround(1e-3 * sample_rate)), 4 * b->hold);
    b->follow = std::min(1 / (20e-3 * sample_rate), 0.1);
    b->line.assign(2 * b->lead, 0.0f);
    dsp_blanker_set_threshold(b, threshold_db);
    return b;
}

void dsp_blanker_destroy(dsp_blanker *b) { delete b; }

void dsp_blanker_reset(dsp_blanker *b) {
    std::fill(b->line.begin(), b->line.end(), 0.0f);
    b->at = b->seen = b->left = b->event = b->quiet = 0;
    b->average = 0;
    b->passing = false;
    b->gain = 1;
}

void dsp_blanker_set_threshold(dsp_blanker *b, double threshold_db) { b->limit = std::pow(10, threshold_db / 10); }

size_t dsp_blanker_delay(const dsp_blanker *b) { return b->lead; }

size_t dsp_blanker_process(dsp_blanker *b, const float *iq, size_t count, float *out) {
    if (b->seen == 0 && count > 0) {
        // Start from the median, which a click in the first samples doesn't
        // move. For noise it is ln 2 of the mean.
        std::vector<float> first(std::min<size_t>(count, 4096));
        for (size_t i = 0; i < first.size(); ++i) first[i] = iq[2 * i] * iq[2 * i] + iq[2 * i + 1] * iq[2 * i + 1];
        std::nth_element(first.begin(), first.begin() + static_cast<std::ptrdiff_t>(first.size() / 2), first.end());
        b->average = first[first.size() / 2] / 0.693147;
    }
    b->seen = 1;
    const float step = 1.0f / static_cast<float>(b->lead);
    size_t touched = 0;
    for (size_t i = 0; i < count; ++i) {
        const float re = iq[2 * i], im = iq[2 * i + 1];
        const double power = static_cast<double>(re) * re + static_cast<double>(im) * im;
        const double most = b->limit * b->average;
        if (power > most && b->average > 0) {
            b->quiet = 0;
            if (!b->passing) b->left = b->lead + b->hold;
        } else {
            ++b->quiet;
        }
        if (b->quiet <= b->hold) {
            // Still the same click. A signal that has just come on is let
            // through, until the average has caught up with it.
            if (++b->event > b->longest) b->passing = true;
        } else {
            b->event = 0;
            b->passing = false;
        }
        // A click moves the average no more than the strongest noise would.
        if (std::isfinite(power)) b->average += b->follow * ((b->average > 0 ? std::min(power, most) : power) - b->average);

        if (b->left > 0) {
            --b->left;
            b->gain = std::max(b->gain - step, 0.0f);
        } else {
            b->gain = std::min(b->gain + step, 1.0f);
        }
        float *slot = &b->line[2 * b->at];
        const float oldRe = slot[0], oldIm = slot[1];
        slot[0] = std::isfinite(power) ? re : 0.0f;
        slot[1] = std::isfinite(power) ? im : 0.0f;
        b->at = b->at + 1 == b->lead ? 0 : b->at + 1;
        // Untouched samples come out bit for bit.
        if (b->gain < 1) {
            ++touched;
            out[2 * i] = oldRe * b->gain;
            out[2 * i + 1] = oldIm * b->gain;
        } else {
            out[2 * i] = oldRe;
            out[2 * i + 1] = oldIm;
        }
    }
    return touched;
}
