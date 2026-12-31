// open-SIGINT-station: C++ DSP core.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#include "dsp_packet.h"

#include <algorithm>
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

// The audio phase moves 5/6 of a turn more in a bit of 2200 Hz than in one of
// 1200 Hz, so there are only six paths, a sixth of a turn apart. With 2100 and
// 1300 Hz it is 4/6 of a turn, on the same six. Each path corrects its own
// phase as it goes, because tones are not exact.
struct dsp_packet_wave {
    static constexpr int grid = 72;
    int size;
    double sample_rate, drift, tone_hz[2], index[2];
    // For each tone, starting phase and sample: the signal, and how it changes with that phase.
    std::vector<float> table;

    const float *at(int tone, int place) const { return &table[static_cast<size_t>(4 * (tone * grid + place) * size)]; }
};

namespace {
constexpr int paths = 6;

/// How many paths up a bit of the high tone comes from.
int climb(const dsp_packet_wave *wave) {
    const double turns = (wave->tone_hz[0] - wave->tone_hz[1]) * wave->size / wave->sample_rate;
    return (static_cast<int>(std::lround(paths * turns)) % paths + paths) % paths;
}
}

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
                         double hold, double pull, double start, double step, int bits, unsigned char *tones, unsigned char *choices,
                         float *margins, int *last) {
    if (!shape) return -1;
    const int size = shape->size;
    if (bits < 1 || start < 0 || start + step * bits + size > count) return -1;
    constexpr double widest = 0.8;
    constexpr int grid = dsp_packet_wave::grid;
    const double drift = shape->drift;
    const double *index = shape->index, *tone_hz = shape->tone_hz;
    const int up = climb(shape);
    std::vector<unsigned char> back(tones ? static_cast<size_t>(bits * paths) : 0);
    std::vector<float> gaps(tones && margins ? static_cast<size_t>(bits * paths) : 0);
    double metric[paths] = {0}, phase[paths], wander[paths] = {0};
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
        // A low bit stays on its path; a high one comes from a path above.
        double best[paths], turned[paths], drifts[paths];
        complexf kept[paths];
        for (int p = 0; p < paths; ++p) {
            const int above = (p + up) % paths;
            const int tone = gain[1][above] > gain[0][p] ? 1 : 0, from = tone ? above : p;
            if (tones) back[static_cast<size_t>(k * paths + p)] = static_cast<unsigned char>(tone);
            if (!gaps.empty()) gaps[static_cast<size_t>(k * paths + p)] = static_cast<float>(std::abs(gain[1][above] - gain[0][p]));
            best[p] = gain[tone][from];
            const complexf known = carrier[from], fresh = sums[tone][from];
            const complexf sum = static_cast<float>(hold) * known + fresh;
            const float length = std::abs(sum);
            // Transmitters' oscillators swing by tens of hertz while they settle and with
            // the sound they carry, so the carrier's own frequency is followed too.
            const float both = std::abs(known) * std::abs(fresh);
            const double slip = both > 0 ? (fresh.imag() * known.real() - fresh.real() * known.imag()) / both : 0;
            drifts[p] = std::clamp(wander[from] + pull * slip, -widest, widest);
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
            kept[p] = sum * std::polar(1.0f, static_cast<float>(drift * step + drifts[p] + 4 * pull * slip - index[tone] * (std::cos(end) - std::cos(begin))));
            turned[p] = phase[from] + tone_hz[tone] * step / shape->sample_rate + follow * error;
        }
        for (int p = 0; p < paths; ++p) {
            metric[p] = best[p];
            carrier[p] = kept[p];
            phase[p] = turned[p];
            wander[p] = drifts[p];
        }
    }
    int p = 0;
    for (int q = 1; q < paths; ++q) {
        if (metric[q] > metric[p]) p = q;
    }
    if (last) *last = p;
    if (tones) {
        if (choices) std::copy(back.begin(), back.end(), choices);
        int q = p;
        for (int k = bits - 1; k >= 0; --k) {
            tones[k] = back[static_cast<size_t>(k * paths + q)];
            if (margins) margins[k] = gaps[static_cast<size_t>(k * paths + q)];
            if (tones[k]) q = (q + up) % paths;
        }
    }
    return energy > 0 ? metric[p] / energy : 0;
}

int dsp_packet_other(const dsp_packet_wave *shape, const unsigned char *choices, int last, int bit, int bits, unsigned char *tones) {
    if (!shape || bit < 0 || bit >= bits || last < 0 || last >= paths) return -1;
    const int up = climb(shape);
    int first = -1;
    // Back along the best path, and from `bit` on along the one that lost there too, until they meet.
    for (int k = bits - 1, best = last, other = last; k >= 0; --k) {
        const unsigned char chosen = choices[k * paths + best];
        const unsigned char tone = k == bit ? !chosen : k < bit && other != best ? choices[k * paths + other] : chosen;
        tones[k] = tone;
        if (tone != chosen) first = k;
        if (tone) other = (other + up) % paths;
        if (chosen) best = (best + up) % paths;
        if (k > bit) other = best;
    }
    return first;
}

int dsp_packet_steady(const dsp_packet_wave *shape, const float *iq, int count, double first_phase, double follow, double start,
                      double step, int bits, const unsigned char *tones, int last, double hold, float *steady) {
    if (!shape || bits < 1 || start < 0 || start + step * bits + shape->size > count || last < 0 || last >= paths) return -1;
    const int size = shape->size, up = climb(shape);
    constexpr int grid = dsp_packet_wave::grid;
    int path = last;
    for (int k = bits - 1; k >= 0; --k) {
        if (tones[k]) path = (path + up) % paths;
    }
    // Each bit's carrier, less what the tones do to it.
    std::vector<complexf> carrier(static_cast<size_t>(bits));
    double phase = first_phase + static_cast<double>(path) / paths, turn = 0;
    complexf known = 0;
    for (int k = 0; k < bits; ++k) {
        const float *x = iq + 2 * std::lround(start + step * k);
        const int tone = tones[k] ? 1 : 0;
        phase -= std::floor(phase);
        const int place = static_cast<int>(std::lround(phase * grid)) % grid;
        const float *w = shape->at(tone, place);
        complexf sum = 0, slope = 0;
        float power = 0;
        for (int n = 0; n < size; ++n) {
            const complexf in(x[2 * n], x[2 * n + 1]);
            sum += in * complexf(w[4 * n], -w[4 * n + 1]);
            slope += in * complexf(w[4 * n + 2], -w[4 * n + 3]);
            power += std::norm(in);
        }
        carrier[static_cast<size_t>(k)] = sum * std::polar(1.0f, static_cast<float>(-turn));
        known = static_cast<float>(hold) * known + carrier[static_cast<size_t>(k)];
        const complexf at = known * std::polar(1.0f, static_cast<float>(turn));
        double error = 0;
        if (k > 2 && power > 0 && std::abs(at) > 0) error = (slope * std::conj(at)).real() / std::abs(at) / std::sqrt(static_cast<double>(power) * size);
        const double begin = 2 * pi * place / grid, end = begin + 2 * pi * shape->tone_hz[tone] * step / shape->sample_rate;
        turn += shape->drift * step - shape->index[tone] * (std::cos(end) - std::cos(begin));
        phase += shape->tone_hz[tone] * step / shape->sample_rate + follow * error;
    }
    // Averaged over the bits before and after.
    std::vector<complexf> after(carrier);
    for (int k = bits - 2; k >= 0; --k) after[static_cast<size_t>(k)] += static_cast<float>(hold) * after[static_cast<size_t>(k + 1)];
    std::vector<double> angle(static_cast<size_t>(bits));
    complexf before = 0;
    for (int k = 0; k < bits; ++k) {
        const size_t at = static_cast<size_t>(k);
        const double now = std::arg(before + after[at]);
        angle[at] = k ? angle[at - 1] + std::remainder(now - angle[at - 1], 2 * pi) : now;
        before = static_cast<float>(hold) * (before + carrier[at]);
    }
    for (int n = 0; n < count; ++n) {
        const double at = std::clamp((n - start) / step - 0.5, 0.0, bits - 1.0);
        const int k = std::min(static_cast<int>(at), std::max(0, bits - 2));
        const double a = bits > 1 ? angle[static_cast<size_t>(k)] + (at - k) * (angle[static_cast<size_t>(k + 1)] - angle[static_cast<size_t>(k)]) : angle[0];
        const complexf y = complexf(iq[2 * n], iq[2 * n + 1]) * std::polar(1.0f, static_cast<float>(-a));
        steady[2 * n] = y.real();
        steady[2 * n + 1] = y.imag();
    }
    return 0;
}
