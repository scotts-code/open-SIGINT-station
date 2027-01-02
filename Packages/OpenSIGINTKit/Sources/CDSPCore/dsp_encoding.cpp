// open-SIGINT-station: how a signal is modulated.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#include "dsp_encoding.h"

#include <algorithm>
#include <cmath>
#include <memory>
#include <vector>

namespace {

constexpr double kTwoPi = 6.28318530717958647692;

struct FFTDeleter {
    void operator()(dsp_fft *f) const { dsp_fft_destroy(f); }
};
using FFT = std::unique_ptr<dsp_fft, FFTDeleter>;

// A Hann window without the zeros at its ends.
std::vector<float> hann(int n) {
    std::vector<float> w(static_cast<size_t>(n));
    for (int i = 0; i < n; ++i) w[static_cast<size_t>(i)] = static_cast<float>(0.5 - 0.5 * std::cos(kTwoPi * (i + 1) / (n + 1)));
    return w;
}

} // namespace

int dsp_encoding_power(const float *iq, size_t count, int size, double *power) {
    if (!iq || !power || count == 0 || !dsp_fft_size_supported(size)) return 0;
    FFT fft(dsp_fft_create(size));
    if (!fft) return 0;
    const auto n = static_cast<size_t>(size);
    const std::vector<float> w = hann(size);
    std::vector<float> buffer(2 * n);
    std::fill(power, power + n, 0.0);
    int windows = 0;
    for (size_t start = 0; start == 0 || start + n <= count; start += n / 2) {
        for (size_t i = 0; i < n; ++i) {
            const bool inside = start + i < count;
            buffer[2 * i] = inside ? iq[2 * (start + i)] * w[i] : 0.0F;
            buffer[2 * i + 1] = inside ? iq[2 * (start + i) + 1] * w[i] : 0.0F;
        }
        dsp_fft_forward(fft.get(), buffer.data(), buffer.data());
        for (size_t k = 0; k < n; ++k) {
            const double re = buffer[2 * k], im = buffer[2 * k + 1];
            power[k] += re * re + im * im;
        }
        ++windows;
    }
    for (size_t k = 0; k < n; ++k) power[k] /= windows;
    return windows;
}

int dsp_encoding_track(const float *iq, size_t count, int window, int hop, int capacity, float *frequency, float *share) {
    if (!iq || !frequency || !share || window < 4 || hop < 1 || capacity < 1 || count < static_cast<size_t>(window)) return 0;
    int size = 16;
    while (size < 4 * window) size *= 2;
    FFT fft(dsp_fft_create(size));
    if (!fft) return 0;
    const std::vector<float> w = hann(window);
    std::vector<float> buffer(2 * static_cast<size_t>(size)), power(static_cast<size_t>(size));
    const int reach = static_cast<int>(std::lround(2.0 * size / window));
    const int mask = size - 1;
    int frames = 0;
    for (size_t start = 0; start + static_cast<size_t>(window) <= count && frames < capacity; start += static_cast<size_t>(hop)) {
        std::fill(buffer.begin(), buffer.end(), 0.0F);
        for (int i = 0; i < window; ++i) {
            const size_t j = start + static_cast<size_t>(i);
            buffer[2 * static_cast<size_t>(i)] = iq[2 * j] * w[static_cast<size_t>(i)];
            buffer[2 * static_cast<size_t>(i) + 1] = iq[2 * j + 1] * w[static_cast<size_t>(i)];
        }
        dsp_fft_forward(fft.get(), buffer.data(), buffer.data());
        double total = 0;
        int best = 0;
        for (int k = 0; k < size; ++k) {
            const float re = buffer[2 * static_cast<size_t>(k)], im = buffer[2 * static_cast<size_t>(k) + 1];
            const float p = re * re + im * im;
            power[static_cast<size_t>(k)] = p;
            total += p;
            if (p > power[static_cast<size_t>(best)]) best = k;
        }
        auto at = [&](int k) { return static_cast<double>(power[static_cast<size_t>(k & mask)]); };
        double near = 0;
        for (int d = -reach; d <= reach; ++d) near += at(best + d);
        const double l = std::log(at(best - 1) + 1e-30), c = std::log(at(best) + 1e-30), r = std::log(at(best + 1) + 1e-30);
        const double bend = l - 2 * c + r;
        const double delta = bend < 0 ? std::clamp(0.5 * (l - r) / bend, -0.5, 0.5) : 0.0;
        frequency[frames] = static_cast<float>(((best < size / 2 ? best : best - size) + delta) / size);
        share[frames] = total > 0 ? static_cast<float>(std::min(near / total, 1.0)) : 0.0F;
        ++frames;
    }
    return frames;
}

double dsp_encoding_grid(const double *values, int count, double low, double high, int steps, double keep, double *step) {
    if (!values || !step || count < 1 || steps < 3 || !(low > 0) || !(high > low)) return 0;
    std::vector<double> fit(static_cast<size_t>(steps));
    auto inverse = [&](int i) { return 1 / high + (1 / low - 1 / high) * i / (steps - 1); };
    for (int i = 0; i < steps; ++i) {
        const double turns = kTwoPi * inverse(i);
        double re = 0, im = 0;
        for (int j = 0; j < count; ++j) {
            re += std::cos(turns * values[j]);
            im += std::sin(turns * values[j]);
        }
        fit[static_cast<size_t>(i)] = std::hypot(re, im) / count;
    }
    const double best = *std::max_element(fit.begin(), fit.end());
    size_t i = 0;
    while (fit[i] < keep * best) ++i;
    while (i + 1 < fit.size() && fit[i + 1] > fit[i]) ++i;
    double at = static_cast<double>(i);
    if (i > 0 && i + 1 < fit.size()) {
        const double bend = fit[i - 1] - 2 * fit[i] + fit[i + 1];
        if (bend < 0) at += std::clamp(0.5 * (fit[i - 1] - fit[i + 1]) / bend, -0.5, 0.5);
    }
    *step = 1 / (1 / high + (1 / low - 1 / high) * at / (steps - 1));
    return fit[i];
}

int dsp_encoding_strongest(const float *iq, size_t count, double base, double spacing, int tones, int length, uint8_t *strongest) {
    if (!iq || !strongest || count == 0 || tones < 1 || tones > 64 || length < 1) return -1;
    std::vector<double> best(count, -1.0), re(count + 1), im(count + 1);
    for (int tone = 0; tone < tones; ++tone) {
        const double turn = kTwoPi * (base + tone * spacing);
        const double stepRe = std::cos(turn), stepIm = -std::sin(turn);
        double pr = 1, pi = 0;
        re[0] = im[0] = 0;
        for (size_t i = 0; i < count; ++i) {
            if ((i & 1023) == 0) {
                pr = std::cos(turn * static_cast<double>(i));
                pi = -std::sin(turn * static_cast<double>(i));
            }
            const double a = iq[2 * i], b = iq[2 * i + 1];
            re[i + 1] = re[i] + a * pr - b * pi;
            im[i + 1] = im[i] + a * pi + b * pr;
            const double next = pr * stepRe - pi * stepIm;
            pi = pr * stepIm + pi * stepRe;
            pr = next;
        }
        for (size_t i = 0; i < count; ++i) {
            const auto half = static_cast<size_t>(length / 2);
            const size_t from = i > half ? i - half : 0, to = std::min(count, from + static_cast<size_t>(length));
            const double r = re[to] - re[from], m = im[to] - im[from], e = r * r + m * m;
            if (e > best[i]) {
                best[i] = e;
                strongest[i] = static_cast<uint8_t>(tone);
            }
        }
    }
    return 0;
}
