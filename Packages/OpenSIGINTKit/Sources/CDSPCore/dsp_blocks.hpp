// open-SIGINT-station: filter building blocks shared by the C++ DSP files.
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.
//
// Internal to CDSPCore (not in include/). Filters are Kaiser-windowed sinc
// designs (Kaiser, "Nonrecursive digital filter design using the I0-sinh
// window function", 1974; length from Kaiser's formula
// N = (A - 8) / (2.285 * 2 pi * transition)). Inner loops are plain indexed
// float loops so Debug builds stay usable.

#ifndef OPEN_SIGINT_DSP_BLOCKS_HPP
#define OPEN_SIGINT_DSP_BLOCKS_HPP

#include <algorithm>
#include <cmath>
#include <vector>

namespace dsp_blocks {

constexpr double kPi = 3.14159265358979323846;
/// Stopband attenuation the filters are designed for, dB.
constexpr double kStopbandDB = 70.0;

inline double bessel_i0(double x) {
    double sum = 1.0, term = 1.0;
    const double q = x * x / 4.0;
    for (int k = 1; k < 50; ++k) {
        term *= q / (double(k) * double(k));
        sum += term;
        if (term < 1e-12 * sum) break;
    }
    return sum;
}

inline double kaiser_beta(double attenuation) {
    if (attenuation > 50) return 0.1102 * (attenuation - 8.7);
    if (attenuation >= 21) return 0.5842 * std::pow(attenuation - 21, 0.4) + 0.07886 * (attenuation - 21);
    return 0;
}

/// Odd filter length for a transition width given as a fraction of the
/// sample rate.
inline int kaiser_length(double transition, int max_length) {
    const double t = std::max(transition, 1e-4);
    int n = int(std::ceil((kStopbandDB - 8.0) / (2.285 * 2 * kPi * t))) + 1;
    n = std::clamp(n, 5, max_length);
    return n | 1;
}

inline double kaiser_window(int n, int length, double beta) {
    const double m = (length - 1) / 2.0;
    const double r = (n - m) / m;
    return bessel_i0(beta * std::sqrt(std::max(0.0, 1 - r * r))) / bessel_i0(beta);
}

inline double sinc(double x) { return std::fabs(x) < 1e-12 ? 1.0 : std::sin(kPi * x) / (kPi * x); }

/// Low-pass taps with cutoff `fc` (fraction of the sample rate), unity gain at DC.
inline std::vector<double> lowpass(int length, double fc) {
    const double beta = kaiser_beta(kStopbandDB);
    std::vector<double> h(static_cast<size_t>(length));
    const double m = (length - 1) / 2.0;
    double sum = 0;
    for (int n = 0; n < length; ++n) {
        h[size_t(n)] = 2 * fc * sinc(2 * fc * (n - m)) * kaiser_window(n, length, beta);
        sum += h[size_t(n)];
    }
    for (auto &v : h) v /= sum;
    return h;
}

// MARK: Building blocks

/// Complex buffer kept as separate real and imaginary arrays.
struct Split {
    std::vector<float> re, im;
    size_t size() const { return re.size(); }
    void clear() { re.clear(); im.clear(); }
    void append(const float *r, const float *i, size_t n) {
        re.insert(re.end(), r, r + n);
        im.insert(im.end(), i, i + n);
    }
    void drop_front(size_t n) {
        n = std::min(n, re.size());
        re.erase(re.begin(), re.begin() + long(n));
        im.erase(im.begin(), im.begin() + long(n));
    }
};

/// Decimate-by-2 half-band low-pass. Only the non-zero taps are kept.
struct HalfBand {
    std::vector<int> offsets;
    std::vector<float> taps;
    int length = 0;
    Split history;
    size_t phase = 0;

    /// `passband` is the highest frequency to keep, as a fraction of the
    /// input rate (below 0.25).
    explicit HalfBand(double passband) {
        // Everything above 0.5 - passband folds onto the band we keep.
        const double transition = std::max(0.5 - 2 * passband, 0.01);
        length = kaiser_length(transition, 255);
        if ((length - 1) % 4 != 2) length += 2;  // center tap plus odd-offset taps
        const auto h = lowpass(length, 0.25);
        const int center = (length - 1) / 2;
        for (int n = 0; n < length; ++n) {
            if (n == center || (n - center) % 2 != 0) {
                offsets.push_back(n);
                taps.push_back(float(h[size_t(n)]));
            }
        }
        reset();
    }

    void reset() {
        history.clear();
        history.re.assign(size_t(length - 1), 0.0f);
        history.im.assign(size_t(length - 1), 0.0f);
        phase = 0;
    }

    void process(const Split &in, Split &out) {
        history.append(in.re.data(), in.im.data(), in.size());
        out.clear();
        const size_t total = history.size();
        const size_t span = size_t(length);
        const size_t count = taps.size();
        const float *xr = history.re.data();
        const float *xi = history.im.data();
        const int *off = offsets.data();
        const float *h = taps.data();
        size_t s = phase;
        for (; s + span <= total; s += 2) {
            float ar = 0, ai = 0;
            for (size_t k = 0; k < count; ++k) {
                const size_t j = s + size_t(off[k]);
                ar += h[k] * xr[j];
                ai += h[k] * xi[j];
            }
            out.re.push_back(ar);
            out.im.push_back(ai);
        }
        history.drop_front(s);
        phase = 0;
    }
};

/// Windowed-sinc resampler from `in_rate` to `out_rate` with a low-pass at
/// `cutoff` Hz. Works on one (real) or two (complex) streams.
struct Resampler {
    static constexpr int kPhases = 256;
    int half = 8;           // taps either side
    int width = 16;         // taps per output
    double step = 1;        // input samples per output sample
    double position = 0;    // next output, in input samples from history start
    std::vector<float> table;  // (kPhases + 1) rows of `width` taps
    std::vector<float> history_re, history_im;
    bool complex = true;

    Resampler(double in_rate, double out_rate, double cutoff, bool complex_stream) : complex(complex_stream) {
        step = in_rate / out_rate;
        const double fc = std::min(cutoff, 0.49 * std::min(in_rate, out_rate)) / in_rate;
        // Transition about a fifth of the cutoff, at least 1% of the input rate.
        const double transition = std::max(fc * 0.2, 0.01);
        const int length = kaiser_length(transition, 1024);
        half = std::max(4, (length + 1) / 2);
        width = 2 * half;
        const double beta = kaiser_beta(kStopbandDB);
        table.assign(size_t((kPhases + 1) * width), 0.0f);
        for (int p = 0; p <= kPhases; ++p) {
            const double frac = double(p) / kPhases;
            double sum = 0;
            std::vector<double> row(static_cast<size_t>(width));
            for (int k = 0; k < width; ++k) {
                const double d = frac + half - 1 - k;  // distance from tap k to the output
                const double r = d / half;
                const double w = std::fabs(r) >= 1 ? 0 : bessel_i0(beta * std::sqrt(1 - r * r)) / bessel_i0(beta);
                row[size_t(k)] = 2 * fc * sinc(2 * fc * d) * w;
                sum += row[size_t(k)];
            }
            for (int k = 0; k < width; ++k) table[size_t(p * width + k)] = float(row[size_t(k)] / sum);
        }
        reset();
    }

    void reset() {
        history_re.assign(size_t(width), 0.0f);
        history_im.assign(complex ? size_t(width) : 0, 0.0f);
        position = half - 1;
    }

    template <bool Complex>
    void run(const float *re, const float *im, size_t n, std::vector<float> &out_re, std::vector<float> &out_im) {
        history_re.insert(history_re.end(), re, re + n);
        if (Complex) history_im.insert(history_im.end(), im, im + n);
        out_re.clear();
        out_im.clear();
        const double last = double(history_re.size()) - half;  // floor(position) + half <= size - 1
        const float *xr = history_re.data();
        const float *xi = Complex ? history_im.data() : nullptr;
        while (position < last) {
            const double base = std::floor(position);
            const double frac = position - base;
            const double where = frac * kPhases;
            const int p = std::min(int(where), kPhases - 1);
            const float mix = float(where - p);
            const float *t0 = &table[size_t(p * width)];
            const float *t1 = t0 + width;
            const size_t first = size_t(base) + 1 - size_t(half);
            float ar = 0, ai = 0;
            for (int k = 0; k < width; ++k) {
                const float h = t0[k] + mix * (t1[k] - t0[k]);
                ar += h * xr[first + size_t(k)];
                if (Complex) ai += h * xi[first + size_t(k)];
            }
            out_re.push_back(ar);
            if (Complex) out_im.push_back(ai);
            position += step;
        }
        const double keep_from = std::floor(position) + 1 - half;
        if (keep_from > 0) {
            const size_t drop = std::min(size_t(keep_from), history_re.size());
            history_re.erase(history_re.begin(), history_re.begin() + long(drop));
            if (Complex) history_im.erase(history_im.begin(), history_im.begin() + long(drop));
            position -= double(drop);
        }
    }
};

/// Complex-tap FIR on a complex stream, one output per input.
struct ComplexFIR {
    std::vector<float> tre, tim;  // reversed taps
    Split history;

    ComplexFIR() = default;
    ComplexFIR(const std::vector<double> &re, const std::vector<double> &im) {
        tre.assign(re.rbegin(), re.rend());
        for (auto &v : tre) v = float(v);
        tim.resize(im.size());
        for (size_t k = 0; k < im.size(); ++k) tim[k] = float(im[im.size() - 1 - k]);
        reset();
    }

    void reset() {
        history.clear();
        history.re.assign(tre.empty() ? 0 : tre.size() - 1, 0.0f);
        history.im.assign(tre.empty() ? 0 : tre.size() - 1, 0.0f);
    }

    void process(const Split &in, Split &out) {
        history.append(in.re.data(), in.im.data(), in.size());
        out.clear();
        const size_t length = tre.size();
        if (length == 0 || history.size() < length) return;
        const size_t count = history.size() - length + 1;
        out.re.resize(count);
        out.im.resize(count);
        const float *xr = history.re.data();
        const float *xi = history.im.data();
        const float *hr = tre.data();
        const float *hi = tim.data();
        for (size_t n = 0; n < count; ++n) {
            float ar = 0, ai = 0;
            const float *a = xr + n;
            const float *b = xi + n;
            for (size_t k = 0; k < length; ++k) {
                ar += hr[k] * a[k] - hi[k] * b[k];
                ai += hr[k] * b[k] + hi[k] * a[k];
            }
            out.re[n] = ar;
            out.im[n] = ai;
        }
        history.drop_front(count);
    }
};

/// A phase-continuous complex oscillator e^(j 2 pi f n / fs).
struct Rotator {
    double re = 1, im = 0, step_re = 1, step_im = 0;
    int count = 0;

    void set(double frequency, double rate) {
        const double w = 2 * kPi * frequency / rate;
        step_re = std::cos(w);
        step_im = std::sin(w);
    }

    void advance() {
        const double r = re * step_re - im * step_im;
        im = re * step_im + im * step_re;
        re = r;
        if (++count >= 4096) {
            count = 0;
            const double m = 1.0 / std::sqrt(re * re + im * im);
            re *= m;
            im *= m;
        }
    }
};

}  // namespace dsp_blocks

#endif
