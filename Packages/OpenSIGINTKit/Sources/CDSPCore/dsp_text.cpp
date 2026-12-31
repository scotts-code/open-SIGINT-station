// open-SIGINT-station: C++ DSP core.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#include "dsp_text.h"

#include <algorithm>
#include <cmath>
#include <limits>
#include <new>
#include <vector>

namespace {

const double kPi = 3.14159265358979323846;

/// log I0(x), within 0.01 (Abramowitz and Stegun 9.8.1 and 9.8.2, shortened).
double log_bessel(double x) {
    if (x < 3.75) {
        const double t = (x / 3.75) * (x / 3.75);
        return std::log(1 + t * (3.5156229 + t * (3.0899424 + t * (1.2067492 + t * (0.2659732 + t * 0.0360768)))));
    }
    return x - 0.5 * std::log(2 * kPi * x) + std::log(1 + 0.125 / x + 0.0703 / (x * x));
}

bool odd(int x) {
    bool out = false;
    for (; x != 0; x &= x - 1) out = !out;
    return out;
}

}  // namespace

void dsp_text_shift(const float *iq, int count, double radians, double *re, double *im) {
    for (int k = 0; k < count; ++k) {
        const double c = std::cos(radians * k), s = std::sin(radians * k);
        const double x = iq[2 * k], y = iq[2 * k + 1];
        re[k] = x * c - y * s;
        im[k] = x * s + y * c;
    }
}

void dsp_text_decimate(const double *re, const double *im, int count, const double *taps, int half, int factor,
                       double *out_re, double *out_im) {
    for (int k = 0; k < count / factor; ++k) {
        const int center = k * factor;
        const int lo = std::max(0, center - half), hi = std::min(count - 1, center + half);
        double a = 0, b = 0;
        for (int j = lo; j <= hi; ++j) {
            const double t = taps[j - center + half];
            a += t * re[j];
            b += t * im[j];
        }
        out_re[k] = a;
        out_im[k] = b;
    }
}

void dsp_text_interpolate(const double *re, const double *im, int count, const double *table, double fine, double half_width,
                          double step, float *out, int out_count) {
    for (int k = 0; k < out_count; ++k) {
        const double t = k * step;
        const int lo = std::max(0, static_cast<int>(std::ceil(t - half_width)));
        const int hi = std::min(count - 1, static_cast<int>(std::floor(t + half_width)));
        double a = 0, b = 0;
        for (int j = lo; j <= hi; ++j) {
            const double x = std::fabs(j - t) * fine;
            const int i = static_cast<int>(x);
            const double h = table[i] + (x - i) * (table[i + 1] - table[i]);
            a += h * re[j];
            b += h * im[j];
        }
        out[2 * k] = static_cast<float>(a);
        out[2 * k + 1] = static_cast<float>(b);
    }
}

void dsp_text_filter(const float *iq, int count, const float *taps, int half, float *out) {
    for (int k = 0; k < count; ++k) {
        const int lo = std::max(0, k - half), hi = std::min(count - 1, k + half);
        float re = 0, im = 0;
        for (int j = lo; j <= hi; ++j) {
            re += taps[j - k + half] * iq[2 * j];
            im += taps[j - k + half] * iq[2 * j + 1];
        }
        out[2 * k] = re;
        out[2 * k + 1] = im;
    }
}

int dsp_text_spectrum(dsp_fft *fft, const float *iq, int count, const float *window, int size, double *sum) {
    if (!fft || size < 2) return 0;
    try {
        std::vector<float> in(2 * static_cast<size_t>(size)), out(in.size());
        std::fill(sum, sum + size, 0.0);
        int pieces = 0;
        for (int start = 0; start <= count - size; start += size / 2, ++pieces) {
            const float *from = iq + 2 * static_cast<size_t>(start);
            for (int i = 0; i < size; ++i) {
                in[2 * i] = from[2 * i] * window[i];
                in[2 * i + 1] = from[2 * i + 1] * window[i];
            }
            dsp_fft_forward(fft, in.data(), out.data());
            for (int i = 0; i < size; ++i) sum[i] += out[2 * i] * out[2 * i] + out[2 * i + 1] * out[2 * i + 1];
        }
        return pieces;
    } catch (const std::bad_alloc &) {
        return 0;
    }
}

int dsp_tones_power(dsp_fft *fft, const float *iq, int count, int size, int phase, const float *turn, int lowest, int bins,
                    float *power) {
    if (!fft || size < 1 || phase < 0) return 0;
    try {
        std::vector<float> in(2 * static_cast<size_t>(size)), out(in.size());
        const int symbols = std::max(0, (count - phase) / size);
        for (int s = 0; s < symbols; ++s) {
            const float *from = iq + 2 * (static_cast<size_t>(phase) + static_cast<size_t>(s) * size);
            for (int i = 0; i < size; ++i) {
                const float re = from[2 * i], im = from[2 * i + 1];
                in[2 * i] = re * turn[2 * i] - im * turn[2 * i + 1];
                in[2 * i + 1] = re * turn[2 * i + 1] + im * turn[2 * i];
            }
            dsp_fft_forward(fft, in.data(), out.data());
            float *row = power + static_cast<size_t>(s) * bins;
            for (int b = 0; b < bins; ++b) {
                const int i = 2 * (((b + lowest) % size + size) % size);
                row[b] = out[i] * out[i] + out[i + 1] * out[i + 1];
            }
        }
        return symbols;
    } catch (const std::bad_alloc &) {
        return 0;
    }
}

void dsp_tones_excess(const float *power, int symbols, int bins, int tones, float *excess) {
    const int places = bins - tones + 1;
    std::fill(excess, excess + places, 0.0f);
    for (int s = 0; s < symbols; ++s) {
        const float *row = power + static_cast<size_t>(s) * bins;
        for (int first = 0; first < places; ++first) {
            float most = 0, sum = 0;
            for (int b = first; b < first + tones; ++b) {
                most = std::max(most, row[b]);
                sum += row[b];
            }
            excess[first] += most - (sum - most) / 3;
        }
    }
}

double dsp_tones_bits(const float *power, int symbols, int bins, int first, int reversed, double *bits, double *strengths) {
    const int tones = 16;
    if (symbols < 1 || first < 0 || first + tones > bins) return 0;
    try {
        const size_t count = static_cast<size_t>(symbols);
        std::vector<float> all;
        all.reserve(count * tones);
        for (size_t s = 0; s < count; ++s) all.insert(all.end(), power + s * bins + first, power + s * bins + first + tones);
        const auto middle = all.begin() + static_cast<std::ptrdiff_t>(all.size() * 15 / 32);
        std::nth_element(all.begin(), middle, all.end());
        // The median of noise power is 0.69 of its mean; one tone in 16 holds signal.
        const double floor = std::max(*middle / 0.69, 1e-30);
        std::vector<double> sums(count + 1, 0.0);
        for (size_t s = 0; s < count; ++s) {
            const float *row = power + s * bins + first;
            const double above = std::max(0.0, *std::max_element(row, row + tones) - 3.4 * floor) + 0.5 * floor;
            strengths[s] = above / floor;
            sums[s + 1] = sums[s] + above;
        }
        for (int s = 0; s < symbols; ++s) {
            const float *row = power + static_cast<size_t>(s) * bins + first;
            const int a = std::max(0, s - 6), b = std::min(symbols, s + 7);
            const double signal = (sums[b] - sums[a]) / (b - a);
            // A strong signal is held to a modest one, or single hits count for everything.
            const double noise = std::max(floor, signal / 30);
            double likely[tones], top = 0;
            for (int t = 0; t < tones; ++t) {
                const double x = 2 * std::sqrt(signal * row[reversed ? tones - 1 - t : t]) / noise;
                // Logarithm of the Bessel function I0, nearly: 0 at 0.
                likely[t] = x < 0.2 ? x * x / 4 : x - 0.5 * std::log(1 + 2 * kPi * x) + 0.1 / (1 + x);
                top = t == 0 ? likely[t] : std::max(top, likely[t]);
            }
            double one[4] = {0, 0, 0, 0}, zero[4] = {0, 0, 0, 0};
            for (int t = 0; t < tones; ++t) {
                const double v = std::exp(likely[t] - top);
                // Gray code: neighboring tones differ in one bit.
                const int gray = t ^ (t >> 1);
                for (int k = 0; k < 4; ++k) ((gray >> (3 - k)) & 1 ? one : zero)[k] += v;
            }
            for (int k = 0; k < 4; ++k) {
                bits[4 * s + k] = std::max(-20.0, std::min(20.0, std::log(std::max(one[k], 1e-12) / std::max(zero[k], 1e-12))));
            }
        }
        return sums[count] / symbols / floor;
    } catch (const std::bad_alloc &) {
        return 0;
    }
}

int dsp_code_correct(const double *soft, int count, int first, int second, unsigned char *bits, double *agree) {
    if (count < 1) return 0;
    try {
        double sign_a[128], sign_b[128];
        for (int i = 0; i < 128; ++i) {
            sign_a[i] = odd(i & first) ? 1 : -1;
            sign_b[i] = odd(i & second) ? 1 : -1;
        }
        double score[64] = {0}, next[64];
        std::vector<unsigned char> from(64 * static_cast<size_t>(count));
        for (int i = 0; i < count; ++i) {
            const double a = soft[2 * i], b = soft[2 * i + 1];
            unsigned char *row = &from[64 * static_cast<size_t>(i)];
            for (int state = 0; state < 64; ++state) {
                // The state holds the last six bits; the seventh is one of two.
                const double low = score[state >> 1] + a * sign_a[state] + b * sign_b[state];
                const double high = score[(state >> 1) | 32] + a * sign_a[state | 64] + b * sign_b[state | 64];
                next[state] = std::max(low, high);
                row[state] = high > low;
            }
            std::copy(next, next + 64, score);
        }
        int state = static_cast<int>(std::max_element(score, score + 64) - score);
        for (int i = count - 1; i >= 0; --i) {
            bits[i] = state & 1;
            const int whole = from[64 * static_cast<size_t>(i) + state] ? state | 64 : state;
            agree[i] = soft[2 * i] * sign_a[whole] + soft[2 * i + 1] * sign_b[whole];
            state = whole >> 1;
        }
        return 1;
    } catch (const std::bad_alloc &) {
        return 0;
    }
}

void dsp_key_power(const double *re, const double *im, int count, int start, double step, const double *taps, int half,
                   int steps, double *power) {
    for (int i = 0; i < steps; ++i) {
        const int center = start + static_cast<int>(std::floor((i + 0.5) * step));
        const int lo = std::max(0, center - half), hi = std::min(count - 1, center + half);
        double a = 0, b = 0;
        for (int k = lo; k <= hi; ++k) {
            const double w = taps[k - center + half];
            a += w * re[k];
            b += w * im[k];
        }
        power[i] = a * a + b * b;
    }
}

void dsp_key_evidence(const double *power, const double *level, int steps, double noise, double floor, double ceiling, double weight,
                      double *sum) {
    sum[0] = 0;
    for (int i = 0; i < steps; ++i) {
        const double near = std::max(level[i], floor);
        const double variance = std::max(noise, near / ceiling);
        const double x = 2 * std::sqrt(power[i] * near) / variance;
        sum[i + 1] = sum[i] + weight * (log_bessel(x) - near / variance);
    }
}

void dsp_key_search(const double *sum, int steps, const dsp_key_lengths *marks, int mark_count, dsp_key_open carrier,
                    const dsp_key_lengths *gaps, int gap_count, dsp_key_open pause, double *down_score, int *down_from,
                    unsigned char *down_kind, double *up_score, int *up_from, unsigned char *up_kind) {
    const double none = -std::numeric_limits<double>::infinity();
    down_score[0] = none;
    up_score[0] = 0;
    down_from[0] = up_from[0] = 0;
    down_kind[0] = static_cast<unsigned char>(carrier.kind);
    up_kind[0] = static_cast<unsigned char>(pause.kind);
    // Open pause and open steady carrier: best score and where each began.
    // Before the first mark there may be a pause of any length, at no cost.
    double open_gap = 0, open_mark = none;
    int gap_start = 0, mark_start = 0;
    for (int t = 1; t <= steps; ++t) {
        double best = none;
        int from = 0, kind = carrier.kind;
        for (int m = 0; m < mark_count; ++m) {
            const dsp_key_lengths &list = marks[m];
            const int most = std::min(list.count, t - list.first + 1);
            for (int i = 0; i < most; ++i) {
                const int at = t - list.first - i;
                const double s = up_score[at] - sum[at] + list.cost[i] + sum[t];
                if (s > best) { best = s; from = at; kind = list.kind; }
            }
        }
        const int c = t - carrier.least;
        if (c >= 0 && up_score[c] - sum[c] + carrier.cost > open_mark) {
            open_mark = up_score[c] - sum[c] + carrier.cost;
            mark_start = c;
        }
        if (open_mark + sum[t] > best) { best = open_mark + sum[t]; from = mark_start; kind = carrier.kind; }
        down_score[t] = best;
        down_from[t] = from;
        down_kind[t] = static_cast<unsigned char>(kind);

        best = none;
        from = 0;
        kind = pause.kind;
        for (int g = 0; g < gap_count; ++g) {
            const dsp_key_lengths &list = gaps[g];
            const int most = std::min(list.count, t - list.first + 1);
            for (int i = 0; i < most; ++i) {
                const int at = t - list.first - i;
                const double s = down_score[at] + list.cost[i];
                if (s > best) { best = s; from = at; kind = list.kind; }
            }
        }
        const int g = t - pause.least;
        if (g >= 1 && down_score[g] + pause.cost > open_gap) {
            open_gap = down_score[g] + pause.cost;
            gap_start = g;
        }
        if (open_gap > best) { best = open_gap; from = gap_start; kind = pause.kind; }
        up_score[t] = best;
        up_from[t] = from;
        up_kind[t] = static_cast<unsigned char>(kind);
    }
}
