// open-SIGINT-station: sound mixing.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#include "dsp_sound.h"

#include <algorithm>
#include <cmath>
#include <new>

namespace {

constexpr size_t kTaps = DSP_SOUND_BEFORE + 1 + DSP_SOUND_AFTER;
constexpr size_t kPhases = 256;

double bessel_i0(double x) {
    double sum = 1, term = 1;
    for (int k = 1; k < 40; ++k) {
        term *= (x / (2 * k)) * (x / (2 * k));
        sum += term;
    }
    return sum;
}

/// A sinc cut at half the sample rate under a Kaiser window, for each
/// 1/256 of the way between two samples. At phase 0 it is 1 at the sample
/// itself and 0 at all others.
struct ReadTable {
    float taps[kPhases + 1][kTaps];

    ReadTable() {
        const double beta = 6, half = double(kTaps) / 2, edge = bessel_i0(beta);
        for (size_t p = 0; p <= kPhases; ++p) {
            const double phase = double(p) / double(kPhases);
            double sum = 0, row[kTaps];
            for (size_t k = 0; k < kTaps; ++k) {
                const double t = double(k) - double(DSP_SOUND_BEFORE) - phase;
                const double x = t / half;
                const double window = std::fabs(x) < 1 ? bessel_i0(beta * std::sqrt(1 - x * x)) / edge : 0;
                const bool whole = p == 0 || p == kPhases;
                const double sinc = whole ? (std::fabs(t) < 0.5 ? 1 : 0) : std::sin(M_PI * t) / (M_PI * t);
                row[k] = sinc * window;
                sum += row[k];
            }
            for (size_t k = 0; k < kTaps; ++k) taps[p][k] = float(row[k] / sum);
        }
    }
};

const ReadTable &table() {
    static const ReadTable t;
    return t;
}

constexpr size_t kWindow = DSP_LIMITER_DELAY + 1;

} // namespace

extern "C" void dsp_sound_prepare(void) { (void)table(); }

extern "C" size_t dsp_sound_read(const float *ring, size_t capacity, size_t start, size_t count, double *phase, double rate, float *out,
                                 size_t frames, size_t *used) {
    if (used) *used = 0;
    if (!ring || !phase || !out || !used || capacity < 2 * kTaps || !(rate > 0)) return 0;
    const ReadTable &t = table();
    double position = *phase;
    size_t n = 0;
    for (; n < frames; ++n) {
        const size_t whole = size_t(position);
        if (whole + DSP_SOUND_AFTER >= count) break;
        const double between = (position - double(whole)) * double(kPhases);
        const size_t p = std::min(size_t(between), kPhases - 1);
        const float mix = float(between - double(p));
        const float *a = t.taps[p], *b = t.taps[p + 1];
        size_t at = (start + whole + capacity - DSP_SOUND_BEFORE) % capacity;
        float sa = 0, sb = 0;
        for (size_t k = 0; k < kTaps; ++k) {
            sa += a[k] * ring[at];
            sb += b[k] * ring[at];
            if (++at == capacity) at = 0;
        }
        out[n] = sa + mix * (sb - sa);
        position += rate;
    }
    const size_t whole = std::min(size_t(position), count);
    *used = whole;
    *phase = position - double(whole);
    return n;
}

struct dsp_limiter {
    float left[kWindow] = {}, right[kWindow] = {};
    double gains[kWindow];
    size_t at = 0;
    size_t hold = 0;
    /// Gains in the window that are not exactly 1.
    size_t lowered = 0;
    double gain = 1, sum = double(kWindow), release;

    explicit dsp_limiter(double samples) : release(1 / std::max(samples, 1.0)) { std::fill(gains, gains + kWindow, 1.0); }
};

extern "C" dsp_limiter *dsp_limiter_create(double release_samples) {
    if (!std::isfinite(release_samples)) return nullptr;
    return new (std::nothrow) dsp_limiter(release_samples);
}

extern "C" void dsp_limiter_destroy(dsp_limiter *limiter) { delete limiter; }

extern "C" void dsp_limiter_process(dsp_limiter *limiter, float *left, float *right, size_t count) {
    if (!limiter || !left || !right) return;
    dsp_limiter &s = *limiter;
    // How much the gain can rise while a sample waits: one that needs less
    // than that above the gain now must hold it down.
    const double slack = s.release * double(DSP_LIMITER_DELAY);
    for (size_t n = 0; n < count; ++n) {
        const float l = std::isfinite(left[n]) ? left[n] : 0, r = std::isfinite(right[n]) ? right[n] : 0;
        const double peak = std::max(std::fabs(l), std::fabs(r));
        const double need = peak > 1 ? 1 / peak : 1;
        if (need <= s.gain) {
            s.gain = need;
            s.hold = need < 1 ? DSP_LIMITER_DELAY : 0;
        } else if (need < s.gain + (1 - s.gain) * slack) {
            s.hold = DSP_LIMITER_DELAY;
        } else if (s.hold > 0) {
            --s.hold;
        } else if (s.gain < 1) {
            s.gain += (1 - s.gain) * s.release;
            if (s.gain > 0.99999) s.gain = 1;
        }
        s.left[s.at] = l;
        s.right[s.at] = r;
        // The mean of the last 64 gains: each was low enough for the sample
        // that leaves now.
        double &slot = s.gains[s.at];
        if (slot != 1) --s.lowered;
        if (s.gain != 1) ++s.lowered;
        s.sum += s.gain - slot;
        slot = s.gain;
        if (s.lowered == 0) s.sum = double(kWindow);
        s.at = s.at + 1 == kWindow ? 0 : s.at + 1;
        const double g = s.lowered == 0 ? 1 : s.sum / double(kWindow);
        left[n] = std::clamp(float(s.left[s.at] * g), -1.0f, 1.0f);
        right[n] = std::clamp(float(s.right[s.at] * g), -1.0f, 1.0f);
    }
}
