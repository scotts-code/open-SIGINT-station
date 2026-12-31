// open-SIGINT-station: search for exactly repeating waveforms.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.

#include "dsp_repeat.h"

#include "dsp_core.h"

#include <algorithm>
#include <cmath>
#include <memory>
#include <vector>

namespace {

constexpr double kPi = 3.14159265358979323846;
// The median of exponentially distributed noise power over its mean.
constexpr float kLn2 = 0.69314718f;

struct FFTDeleter {
    void operator()(dsp_fft *f) const { dsp_fft_destroy(f); }
};
using FFT = std::unique_ptr<dsp_fft, FFTDeleter>;

float median(std::vector<float> &v) {
    auto middle = v.begin() + static_cast<std::ptrdiff_t>(v.size() / 2);
    std::nth_element(v.begin(), middle, v.end());
    return *middle;
}

// A phasor that turns by a fixed step, set straight now and then.
struct Phasor {
    double start, step, re = 1, im = 0, stepRe, stepIm;
    size_t n = 0;
    Phasor(double start_, double step_) : start(start_), step(step_), stepRe(std::cos(step_)), stepIm(std::sin(step_)) { set(); }
    void set() {
        re = std::cos(start + step * static_cast<double>(n));
        im = std::sin(start + step * static_cast<double>(n));
    }
    void next() {
        ++n;
        if ((n & 4095) == 0) {
            set();
        } else {
            const double r = re * stepRe - im * stepIm;
            im = re * stepIm + im * stepRe;
            re = r;
        }
    }
};

// Raised-cosine ends, a tenth of the stretch each. Without them a strong
// line spreads over the whole band.
struct Taper {
    size_t count, edge;
    explicit Taper(size_t count_) : count(count_), edge(std::max<size_t>(count_ / 10, 1)) {}
    double operator[](size_t i) const {
        const size_t d = std::min(i, count - 1 - i);
        return d >= edge ? 1.0 : 0.5 - 0.5 * std::cos(kPi * (static_cast<double>(d) + 0.5) / static_cast<double>(edge));
    }
};

// False for the broad match of a narrow or slowly changing signal: a
// repeating waveform matches at one delay and not just beside it.
bool stands_alone(const std::vector<float> &match, int lag, int gap) {
    std::vector<float> beside;
    for (int d = gap; d <= 4 * gap; ++d) {
        if (lag - d >= 0) beside.push_back(match[static_cast<size_t>(lag - d)]);
        if (lag + d < static_cast<int>(match.size())) beside.push_back(match[static_cast<size_t>(lag + d)]);
    }
    return beside.empty() || match[static_cast<size_t>(lag)] > 5 * median(beside);
}

// Two repeats together also repeat, so a shorter delay that matches nearly
// as well is the real one.
int basic_lag(const std::vector<float> &match, int lag, int low) {
    for (int part = 8; part > 1; --part) {
        if (lag / part < low) continue;
        const int centre = static_cast<int>(std::lround(static_cast<double>(lag) / part));
        int at = centre;
        for (int i = std::max(centre - 1, 0); i <= centre + 1 && i < static_cast<int>(match.size()); ++i) {
            if (match[static_cast<size_t>(i)] > match[static_cast<size_t>(at)]) at = i;
        }
        if (match[static_cast<size_t>(at)] > 0.4f * match[static_cast<size_t>(lag)]) return at;
    }
    return lag;
}

} // namespace

int dsp_repeat_spectrum(const float *iq, size_t count, int size, double cap, float *power) {
    if (!iq || !power || count == 0 || size <= 0 || static_cast<size_t>(size) < count) return -1;
    FFT fft(dsp_fft_create(size));
    if (!fft) return -1;
    std::vector<float> work(2 * static_cast<size_t>(size), 0.0f);
    const Taper taper(count);
    for (size_t i = 0; i < count; ++i) {
        const float w = static_cast<float>(taper[i]);
        work[2 * i] = iq[2 * i] * w;
        work[2 * i + 1] = iq[2 * i + 1] * w;
    }
    dsp_fft_forward(fft.get(), work.data(), work.data());
    for (size_t k = 0; k < static_cast<size_t>(size); ++k) power[k] = work[2 * k] * work[2 * k] + work[2 * k + 1] * work[2 * k + 1];
    const int block = std::max(size / 256, 16);
    std::vector<float> sorted;
    for (int start = 0; start < size; start += block) {
        const int end = std::min(start + block, size);
        sorted.assign(power + start, power + end);
        const float most = median(sorted) / kLn2 * static_cast<float>(cap);
        for (int k = start; k < end; ++k) power[k] = std::min(power[k], most);
    }
    return 0;
}

int dsp_repeat_search(const float *power, int size, size_t count, int from, int to, int low, int high, dsp_repeat_match *result) {
    constexpr int harmonics = 4;
    if (!power || !result || size <= 0 || from > to || to - from >= size || low < 1 || high <= low ||
        static_cast<size_t>(high) * harmonics >= count || static_cast<size_t>(size) < 2 * count) {
        return -1;
    }
    result->score = 0;
    result->lag = 0;
    // A narrow band needs fewer delays: a transform of its own bins gives
    // them 2.5 to 5 to the resolvable width.
    const int bins = to - from + 1;
    int points = size;
    while (points / 2 >= 64 && 2 * (points / 2) >= 5 * bins) points /= 2;
    const double scale = static_cast<double>(points) / size;
    const int gap = std::max(4 * points / bins, 4);
    const int first = std::max(static_cast<int>(std::ceil(low * scale)), 2 * gap);
    const int last = static_cast<int>(high * scale);
    if (last <= first + 32) return 0;
    FFT fft(dsp_fft_create(points));
    if (!fft) return -1;
    std::vector<float> work(2 * static_cast<size_t>(points), 0.0f);
    for (int k = from; k <= to; ++k) work[2 * static_cast<size_t>(k - from)] = power[k < 0 ? k + size : k];
    dsp_fft_forward(fft.get(), work.data(), work.data());
    const double span = static_cast<double>(count) * scale;
    const int top = std::min(last * harmonics + 2, static_cast<int>(span) - 1);
    std::vector<float> match(static_cast<size_t>(top) + 1);
    for (int lag = 0; lag <= top; ++lag) {
        const size_t i = 2 * static_cast<size_t>(lag);
        // Longer delays overlap less.
        match[static_cast<size_t>(lag)] = (work[i] * work[i] + work[i + 1] * work[i + 1]) * static_cast<float>(span / (span - lag));
    }
    std::vector<float> sorted(match.begin() + first, match.begin() + last + 1);
    const float mean = median(sorted) / kLn2;
    if (!(mean > 0)) return 0;
    int best = 0;
    for (int lag = first; lag <= last; ++lag) {
        float sum = match[static_cast<size_t>(lag)];
        if (sum < 3 * mean) continue;
        for (int h = 2; h <= harmonics; ++h) {
            // A whole-step delay may miss a multiple by half of h steps.
            float peak = 0;
            for (int i = h * lag - h / 2; i <= h * lag + h / 2 && i <= top; ++i) peak = std::max(peak, match[static_cast<size_t>(i)]);
            sum += peak;
        }
        const double score = sum / mean;
        if (score > result->score && stands_alone(match, lag, gap)) {
            result->score = score;
            best = lag;
        }
    }
    if (result->score > 0) result->lag = basic_lag(match, best, first) / scale;
    return 0;
}

void dsp_repeat_match_at(const float *power, int size, int from, int to, double delay, double *re, double *im) {
    const double step = 2 * kPi * delay / size;
    Phasor turn(step * from, step);
    double sumRe = 0, sumIm = 0;
    for (int k = from; k <= to; ++k, turn.next()) {
        const double p = power[k < 0 ? k + size : k];
        sumRe += p * turn.re;
        sumIm += p * turn.im;
    }
    *re = sumRe;
    *im = sumIm;
}

void dsp_repeat_fold(const float *iq, size_t count, double start, double period, int repeats, double shift, int alternate, int taper,
                     int points, float *out) {
    // Hann-windowed sinc, stepped finely enough to need no interpolation of
    // its own.
    constexpr int reach = 8, phases = 512;
    static const std::vector<float> table = [] {
        std::vector<float> t(static_cast<size_t>((phases + 1) * 2 * reach));
        for (int p = 0; p <= phases; ++p) {
            for (int i = 0; i < 2 * reach; ++i) {
                const double x = i - (reach - 1) - static_cast<double>(p) / phases;
                const double sinc = std::abs(x) < 1e-9 ? 1.0 : std::sin(kPi * x) / (kPi * x);
                const double w = std::abs(x) >= reach ? 0.0 : 0.5 + 0.5 * std::cos(kPi * x / reach);
                t[static_cast<size_t>(p * 2 * reach + i)] = static_cast<float>(sinc * w);
            }
        }
        return t;
    }();
    std::vector<double> sum(2 * static_cast<size_t>(points), 0.0);
    const size_t length = static_cast<size_t>(repeats) * static_cast<size_t>(points);
    const Taper weight(length);
    Phasor turn(0, -2 * kPi * shift * period / points);
    size_t n = 0;
    for (int r = 0; r < repeats; ++r) {
        const double sign = alternate && (r & 1) ? -1.0 : 1.0;
        for (int j = 0; j < points; ++j, ++n, turn.next()) {
            const double t = start + (r + static_cast<double>(j) / points) * period;
            const double whole = std::floor(t);
            const auto base = static_cast<std::ptrdiff_t>(whole) - (reach - 1);
            const float *h = &table[static_cast<size_t>(std::lround((t - whole) * phases)) * 2 * reach];
            float re = 0, im = 0;
            if (base >= 0 && base + 2 * reach <= static_cast<std::ptrdiff_t>(count)) {
                const float *x = iq + 2 * base;
                for (int i = 0; i < 2 * reach; ++i) {
                    re += x[2 * i] * h[i];
                    im += x[2 * i + 1] * h[i];
                }
            }
            const double w = taper ? sign * weight[n] : sign;
            sum[2 * static_cast<size_t>(j)] += w * (re * turn.re - im * turn.im);
            sum[2 * static_cast<size_t>(j) + 1] += w * (re * turn.im + im * turn.re);
        }
    }
    for (size_t i = 0; i < sum.size(); ++i) out[i] = static_cast<float>(sum[i] / repeats);
}

double dsp_repeat_unsweep(dsp_fft *fft, const float *lines, int count, double step, double inverse_rate, float *power) {
    const int size = dsp_fft_size(fft);
    if (count <= 0 || count > size) return 0;
    std::vector<float> work(2 * static_cast<size_t>(size), 0.0f);
    const double middle = (count - 1) / 2.0;
    for (int i = 0; i < count; ++i) {
        const double f = (i - middle) * step, angle = kPi * f * f * inverse_rate;
        const double c = std::cos(angle), s = std::sin(angle), re = lines[2 * i], im = lines[2 * i + 1];
        // Conjugated, so that the forward transform goes to time.
        work[2 * static_cast<size_t>(i)] = static_cast<float>(re * c - im * s);
        work[2 * static_cast<size_t>(i) + 1] = static_cast<float>(-(re * s + im * c));
    }
    dsp_fft_forward(fft, work.data(), work.data());
    double sum = 0, squares = 0;
    for (int i = 0; i < size; ++i) {
        const size_t j = 2 * static_cast<size_t>(i);
        power[i] = work[j] * work[j] + work[j + 1] * work[j + 1];
        sum += power[i];
        squares += static_cast<double>(power[i]) * power[i];
    }
    return sum > 0 ? squares / (sum * sum) * size : 0;
}
