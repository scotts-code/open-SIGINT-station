// open-SIGINT-station: C++ DSP core.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#include "dsp_packet.h"

#include <cmath>
#include <complex>
#include <new>
#include <vector>

namespace {
constexpr double pi = 3.14159265358979323846;
using complexd = std::complex<double>;
using complexf = std::complex<float>;
}

void dsp_packet_frequency(const float *iq, int count, double sample_rate, float *hertz) {
    if (count < 1) return;
    const float scale = static_cast<float>(sample_rate / (2 * pi));
    hertz[0] = 0;
    for (int n = 1; n < count; ++n) {
        const float a = iq[2 * n], b = iq[2 * n + 1], c = iq[2 * n - 2], d = iq[2 * n - 1];
        hertz[n] = std::atan2(b * c - a * d, a * c + b * d) * scale;
    }
}

void dsp_packet_tone(const float *audio, int count, double radians, int size, float *level) {
    if (size < 1 || count < size) return;
    // The mixed samples, summed over a sliding window. Starting the sum anew
    // now and then keeps rounding errors from piling up.
    std::vector<complexd> mixed(static_cast<size_t>(count));
    const complexd turn = std::polar(1.0, -radians);
    complexd w = 1;
    for (int n = 0; n < count; ++n) {
        if (n % 1024 == 0) w = std::polar(1.0, -radians * n);
        mixed[static_cast<size_t>(n)] = w * static_cast<double>(audio[n]);
        w *= turn;
    }
    complexd sum = 0;
    for (int n = 0; n + size <= count; ++n) {
        if (n % 1024 == 0) {
            sum = 0;
            for (int k = 0; k < size; ++k) sum += mixed[static_cast<size_t>(n + k)];
        } else {
            sum += mixed[static_cast<size_t>(n + size - 1)] - mixed[static_cast<size_t>(n - 1)];
        }
        level[n] = static_cast<float>(std::abs(sum));
    }
}

// The audio phase moves a whole turn in a bit of 1200 Hz and 11/6 turns in one
// of 2200 Hz, so there are only six paths, a sixth of a turn apart. Each
// corrects its own phase as it goes, because tones are not exact.
struct dsp_packet_wave {
    static constexpr int grid = 72;
    int size;
    double sample_rate, drift, tone_hz[2], index[2];
    // For each tone, starting phase and sample: the signal, and how it changes with that phase.
    std::vector<float> table;

    const float *at(int tone, int place) const { return &table[static_cast<size_t>(4 * (tone * grid + place) * size)]; }
};

dsp_packet_wave *dsp_packet_wave_create(int size, double sample_rate, double offset, double low_tone, double high_tone,
                                        double low_deviation, double high_deviation) {
    if (size < 4 || size > 256 || !(sample_rate > 0) || !(low_tone > 0) || !(high_tone > 0)) return nullptr;
    auto *wave = new (std::nothrow) dsp_packet_wave;
    if (!wave) return nullptr;
    wave->size = size;
    wave->sample_rate = sample_rate;
    wave->drift = 2 * pi * offset / sample_rate;
    wave->tone_hz[0] = low_tone;
    wave->tone_hz[1] = high_tone;
    wave->index[0] = low_deviation / low_tone;
    wave->index[1] = high_deviation / high_tone;
    constexpr int grid = dsp_packet_wave::grid;
    wave->table.resize(static_cast<size_t>(4 * 2 * grid * size));
    std::vector<complexd> turned(static_cast<size_t>(size)), begins(grid);
    for (int g = 0; g < grid; ++g) begins[static_cast<size_t>(g)] = std::polar(1.0, 2 * pi * g / grid);
    float *w = wave->table.data();
    for (int tone = 0; tone < 2; ++tone) {
        const double index = wave->index[tone];
        for (int n = 0; n < size; ++n) turned[static_cast<size_t>(n)] = std::polar(1.0, 2 * pi * wave->tone_hz[tone] * (n + 0.5) / sample_rate);
        for (int g = 0; g < grid; ++g) {
            const complexd from = begins[static_cast<size_t>(g)];
            for (int n = 0; n < size; ++n, w += 4) {
                const complexd to = from * turned[static_cast<size_t>(n)];
                const float angle = static_cast<float>(wave->drift * (n + 0.5) - index * (to.real() - from.real()));
                const float slope = static_cast<float>(index * (to.imag() - from.imag()));
                const float c = std::cos(angle), s = std::sin(angle);
                w[0] = c;
                w[1] = s;
                w[2] = -slope * s;
                w[3] = slope * c;
            }
        }
    }
    return wave;
}

void dsp_packet_wave_destroy(dsp_packet_wave *wave) { delete wave; }

double dsp_packet_follow(const dsp_packet_wave *shape, const float *iq, int count, double first_phase, double follow,
                         double start, double step, int bits, unsigned char *tones) {
    if (!shape) return -1;
    const int size = shape->size;
    if (bits < 1 || start < 0 || start + step * bits + size > count) return -1;
    constexpr int paths = 6, grid = dsp_packet_wave::grid;
    const double drift = shape->drift;
    const double *index = shape->index, *tone_hz = shape->tone_hz;
    std::vector<unsigned char> back(tones ? static_cast<size_t>(bits * paths) : 0);
    double metric[paths] = {0}, phase[paths];
    complexf carrier[paths];
    for (int p = 0; p < paths; ++p) {
        carrier[p] = 0;
        phase[p] = first_phase + static_cast<double>(p) / paths;
    }
    double energy = 0;
    for (int k = 0; k < bits; ++k) {
        const float *x = iq + 2 * std::lround(start + step * k);
        float power = 0;
        for (int n = 0; n < 2 * size; ++n) power += x[n] * x[n];
        energy += std::sqrt(static_cast<double>(power) * size);
        double gain[2][paths];
        complexf sums[2][paths];
        int place[paths];
        for (int p = 0; p < paths; ++p) {
            phase[p] -= std::floor(phase[p]);
            place[p] = static_cast<int>(std::lround(phase[p] * grid)) % grid;
        }
        for (int tone = 0; tone < 2; ++tone) {
            for (int p = 0; p < paths; ++p) {
                const float *w = shape->at(tone, place[p]);
                float re = 0, im = 0;
                for (int n = 0; n < size; ++n) {
                    re += x[2 * n] * w[4 * n] + x[2 * n + 1] * w[4 * n + 1];
                    im += x[2 * n + 1] * w[4 * n] - x[2 * n] * w[4 * n + 1];
                }
                const complexf known = carrier[p];
                const float length = std::abs(known);
                sums[tone][p] = {re, im};
                gain[tone][p] = metric[p] + (length > 0 ? (re * known.real() + im * known.imag()) / length : std::hypot(re, im));
            }
        }
        // A 1200 Hz bit stays on its path; a 2200 Hz one comes from the path above.
        double best[paths], turned[paths];
        complexf kept[paths];
        for (int p = 0; p < paths; ++p) {
            const int above = (p + 1) % paths;
            const int tone = gain[1][above] > gain[0][p] ? 1 : 0, from = tone ? above : p;
            if (tones) back[static_cast<size_t>(k * paths + p)] = static_cast<unsigned char>(tone);
            best[p] = gain[tone][from];
            const complexf sum = 0.85f * carrier[from] + sums[tone][from];
            const float length = std::abs(sum);
            // Which way the phase should move for a better fit.
            double error = 0;
            if (follow > 0 && length > 0 && k > 2 && power > 0) {
                const float *w = shape->at(tone, place[from]);
                float re = 0, im = 0;
                for (int n = 0; n < size; ++n) {
                    re += x[2 * n] * w[4 * n + 2] + x[2 * n + 1] * w[4 * n + 3];
                    im += x[2 * n + 1] * w[4 * n + 2] - x[2 * n] * w[4 * n + 3];
                }
                error = (re * sum.real() + im * sum.imag()) / length / std::sqrt(static_cast<double>(power) * size);
            }
            const double begin = 2 * pi * place[from] / grid;
            const double end = begin + 2 * pi * tone_hz[tone] * step / shape->sample_rate;
            kept[p] = sum * std::polar(1.0f, static_cast<float>(drift * step - index[tone] * (std::cos(end) - std::cos(begin))));
            turned[p] = phase[from] + tone_hz[tone] * step / shape->sample_rate + follow * error;
        }
        for (int p = 0; p < paths; ++p) {
            metric[p] = best[p];
            carrier[p] = kept[p];
            phase[p] = turned[p];
        }
    }
    int p = 0;
    for (int q = 1; q < paths; ++q) {
        if (metric[q] > metric[p]) p = q;
    }
    if (tones) {
        int q = p;
        for (int k = bits - 1; k >= 0; --k) {
            tones[k] = back[static_cast<size_t>(k * paths + q)];
            if (tones[k]) q = (q + 1) % paths;
        }
    }
    return energy > 0 ? metric[p] / energy : 0;
}
