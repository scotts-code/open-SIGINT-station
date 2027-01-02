// open-SIGINT-station: C++ DSP core.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#include "dsp_fm.h"

#include <algorithm>
#include <cmath>
#include <new>
#include <vector>

void dsp_fm_frequency(const float *iq, int count, double radians, const float *taps, int half, float scale, float *out) {
    if (count <= 0) return;
    const size_t length = static_cast<size_t>(count) + 2 * static_cast<size_t>(half);
    std::vector<float> re, im;
    try {
        re.resize(length);
        im.resize(length);
    } catch (const std::bad_alloc &) {
        std::fill(out, out + count, 0.0f);
        return;
    }
    for (int k = 0; k < count; ++k) {
        const float c = static_cast<float>(std::cos(radians * k)), s = static_cast<float>(-std::sin(radians * k));
        re[k + half] = iq[2 * k] * c - iq[2 * k + 1] * s;
        im[k + half] = iq[2 * k] * s + iq[2 * k + 1] * c;
    }
    float before_re = 0, before_im = 0;
    for (int k = 0; k < count; ++k) {
        const float *x = re.data() + k, *y = im.data() + k;
        float a = taps[half] * x[half], b = taps[half] * y[half];
        for (int j = 0; j < half; ++j) {
            a += taps[j] * (x[j] + x[2 * half - j]);
            b += taps[j] * (y[j] + y[2 * half - j]);
        }
        out[k] = k > 0 ? std::atan2(b * before_re - a * before_im, a * before_re + b * before_im) * scale : 0;
        before_re = a;
        before_im = b;
    }
}

void dsp_fm_smooth(const float *x, int count, const float *taps, int tap_count, float *out) {
    const int before = tap_count / 2, after = tap_count - before;
    for (int k = 0; k < count; ++k) {
        float sum = 0;
        if (k >= before && k < count - after) {
            for (int j = 0; j < tap_count; ++j) sum += taps[j] * x[k - before + j];
        }
        out[k] = sum;
    }
}

int dsp_fm_match_at(const float *x, int count, const unsigned char *pattern, int symbols, int spacing, int start, dsp_fm_match *out) {
    if (start < 0 || symbols <= 0 || static_cast<long long>(start) + static_cast<long long>(symbols - 1) * spacing >= count) return 0;
    double sum = 0, squares = 0, ones = 0, sum_ones = 0;
    for (int i = 0; i < symbols; ++i) {
        const double v = x[start + i * spacing];
        sum += v;
        squares += v * v;
        if (pattern[i] == 1) {
            ones += 1;
            sum_ones += v;
        }
    }
    const double zeros = symbols - ones, variance = squares - sum * sum / symbols;
    if (!(variance > 0) || ones == 0 || zeros == 0) return 0;
    const double high = sum_ones / ones, low = (sum - sum_ones) / zeros;
    *out = {start, std::sqrt((high - low) * (high - low) * ones * zeros / symbols / variance), high, low};
    return 1;
}

int dsp_fm_find(const float *x, int count, const unsigned char *pattern, int symbols, int spacing, double threshold, double least,
                double most, dsp_fm_match *out, int capacity) {
    int found = 0;
    dsp_fm_match last = {0, 0, 0, 0};
    for (int s = 0; s < count - (symbols - 1) * spacing; ++s) {
        dsp_fm_match m;
        if (!dsp_fm_match_at(x, count, pattern, symbols, spacing, s, &m) || m.quality < threshold) continue;
        const double step = std::fabs(m.high - m.low);
        if (!(step >= least && step <= most)) continue;
        if (found > 0 && s - last.sample < spacing) {
            if (m.quality <= last.quality) continue;
        } else {
            ++found;
        }
        last = m;
        if (found <= capacity) out[found - 1] = m;
    }
    return found;
}
