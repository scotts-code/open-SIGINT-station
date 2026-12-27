// open-SIGINT-station: C++ DSP core, detection and pulse measurement.
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.
//
// The algorithms and their sources are described in include/dsp_detect.h.
// No C++ exception crosses the C boundary: every entry point that allocates
// catches std::bad_alloc and reports failure through its return value.

#include "dsp_detect.h"
#include "dsp_core.h"

#include <algorithm>
#include <cmath>
#include <complex>
#include <cstring>
#include <limits>
#include <new>
#include <numeric>
#include <vector>

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr double kLn2 = 0.69314718055994530942;

using cd = std::complex<double>;

/// Quantile q in [0, 1] of `values` (copied, so the input is untouched).
double quantile(std::vector<double> values, double q) {
    if (values.empty()) return 0;
    const size_t k = std::min(values.size() - 1, static_cast<size_t>(q * static_cast<double>(values.size() - 1) + 0.5));
    std::nth_element(values.begin(), values.begin() + static_cast<std::ptrdiff_t>(k), values.end());
    return values[k];
}

/// Blackman window, symmetric, length n.
double blackman(int j, int n) {
    if (n <= 1) return 1;
    const double x = 2 * kPi * j / (n - 1);
    return 0.42 - 0.5 * std::cos(x) + 0.08 * std::cos(2 * x);
}

double sinc(double x) {
    if (std::fabs(x) < 1e-12) return 1;
    return std::sin(kPi * x) / (kPi * x);
}

/// Frequency of x[first ... last] (inclusive) from the lag-one autocorrelation.
/// `noise_r1` is the noise's own lag-one autocorrelation per sample,
/// subtracted for each product: in a channel, noise is centered on the
/// channel, and left in it pulls the estimate of an off-center signal
/// towards the channel center by about (N / S) times the offset.
double lag_one_frequency(const float *iq, int64_t first, int64_t last, double fs, cd noise_r1 = cd(0, 0)) {
    cd r(0, 0);
    for (int64_t n = first; n < last; ++n) {
        const cd a(iq[2 * n], iq[2 * n + 1]);
        const cd b(iq[2 * n + 2], iq[2 * n + 3]);
        r += b * std::conj(a);
    }
    r -= static_cast<double>(last - first) * noise_r1;
    if (std::abs(r) == 0) return 0;
    return std::arg(r) * fs / (2 * kPi);
}

struct LineFit {
    double slope = 0, intercept = 0, residual_std = 0;
};

LineFit fit_line(const std::vector<double> &x, const std::vector<double> &y) {
    LineFit fit;
    const size_t n = x.size();
    if (n < 2) return fit;
    const double mx = std::accumulate(x.begin(), x.end(), 0.0) / static_cast<double>(n);
    const double my = std::accumulate(y.begin(), y.end(), 0.0) / static_cast<double>(n);
    double sxx = 0, sxy = 0;
    for (size_t i = 0; i < n; ++i) {
        sxx += (x[i] - mx) * (x[i] - mx);
        sxy += (x[i] - mx) * (y[i] - my);
    }
    if (sxx <= 0) return fit;
    fit.slope = sxy / sxx;
    fit.intercept = my - fit.slope * mx;
    double ss = 0;
    for (size_t i = 0; i < n; ++i) {
        const double e = y[i] - (fit.intercept + fit.slope * x[i]);
        ss += e * e;
    }
    fit.residual_std = n > 2 ? std::sqrt(ss / static_cast<double>(n - 2)) : 0;
    return fit;
}

}  // namespace

// MARK: - Channelizer

extern "C" size_t dsp_channelize_output_count(size_t count, int decimation) {
    if (decimation < 1) return 0;
    return (count + static_cast<size_t>(decimation) - 1) / static_cast<size_t>(decimation);
}

extern "C" int dsp_channelize(const float *iq, size_t count, double fs, double offset_hz,
                              double bandwidth_hz, int decimation, float *out, size_t capacity,
                              dsp_channel_info *info) {
    if (!iq || !out || count == 0 || !(fs > 0) || !(bandwidth_hz > 0)) return 0;
    if (bandwidth_hz > fs) bandwidth_hz = fs;
    int d = decimation;
    if (d <= 0) d = std::max(1, static_cast<int>(std::floor(fs / (2.5 * bandwidth_hz))));
    const size_t n_out = dsp_channelize_output_count(count, d);
    if (capacity < n_out) return 0;

    // Transition band of 20% of the bandwidth, placed outside the passband,
    // so the band itself is flat. A Blackman-windowed sinc needs about
    // 5.5 / (transition / fs) taps (Lyons, table 5-x; Smith, "The Scientist
    // and Engineer's Guide to DSP", ch. 16).
    const double transition = 0.2 * bandwidth_hz;
    const bool full_band = bandwidth_hz >= fs * 0.999 && d == 1;
    int taps = full_band ? 1 : static_cast<int>(std::ceil(5.5 * fs / transition));
    taps = std::clamp(taps | 1, 1, 8191);
    const int mid = taps / 2;
    const double cutoff = std::min(0.5 * fs, 0.5 * bandwidth_hz + 0.5 * transition);

    std::vector<double> h;
    try {
        h.resize(static_cast<size_t>(taps));
    } catch (...) {
        return 0;
    }
    double sum = 0;
    for (int j = 0; j < taps; ++j) {
        const double t = j - mid;
        h[static_cast<size_t>(j)] = (taps == 1) ? 1.0 : 2 * cutoff / fs * sinc(2 * cutoff / fs * t) * blackman(j, taps);
        sum += h[static_cast<size_t>(j)];
    }
    double h2 = 0;
    for (double &v : h) {
        v /= sum;
        h2 += v * v;
    }

    // Mix the wanted band to 0 Hz. The oscillator is turned by a constant
    // step and set again from the sample index every 256 samples, so its
    // rounding error stays near 1e-14 and it does not drift.
    std::vector<double> mixed_re, mixed_im;
    try {
        mixed_re.resize(count);
        mixed_im.resize(count);
    } catch (...) {
        return 0;
    }
    const double w = -2 * kPi * offset_hz / fs;
    const double step_re = std::cos(w), step_im = std::sin(w);
    for (size_t start = 0; start < count; start += 256) {
        const double phase = std::fmod(w * static_cast<double>(start), 2 * kPi);
        double c = std::cos(phase), s = std::sin(phase);
        const size_t end = std::min(count, start + 256);
        for (size_t n = start; n < end; ++n) {
            const double re = iq[2 * n], im = iq[2 * n + 1];
            mixed_re[n] = re * c - im * s;
            mixed_im[n] = re * s + im * c;
            const double turned = c * step_re - s * step_im;
            s = c * step_im + s * step_re;
            c = turned;
        }
    }

    // y[k] = sum_j h[j] x[k d + mid - j]: centering the filter on sample k d
    // removes its group delay. Samples outside the buffer count as zero. The
    // filter is symmetric, so h can run the same way as x. Four running sums
    // let the compiler use vector instructions.
    const int64_t n_in = static_cast<int64_t>(count);
    for (size_t k = 0; k < n_out; ++k) {
        const int64_t center = static_cast<int64_t>(k) * d;
        const int64_t x_lo = std::max<int64_t>(0, center - mid);
        const int64_t x_hi = std::min<int64_t>(n_in - 1, center + mid);
        const int64_t length = x_hi - x_lo + 1;
        const double *hp = h.data() + (x_lo - (center - mid));
        const double *re = mixed_re.data() + x_lo;
        const double *im = mixed_im.data() + x_lo;
        double sum_re[4] = {0, 0, 0, 0}, sum_im[4] = {0, 0, 0, 0};
        int64_t j = 0;
        for (; j + 4 <= length; j += 4) {
            for (int lane = 0; lane < 4; ++lane) {
                sum_re[lane] += hp[j + lane] * re[j + lane];
                sum_im[lane] += hp[j + lane] * im[j + lane];
            }
        }
        for (; j < length; ++j) {
            sum_re[0] += hp[j] * re[j];
            sum_im[0] += hp[j] * im[j];
        }
        out[2 * k] = static_cast<float>(sum_re[0] + sum_re[1] + sum_re[2] + sum_re[3]);
        out[2 * k + 1] = static_cast<float>(sum_im[0] + sum_im[1] + sum_im[2] + sum_im[3]);
    }

    if (info) {
        info->count = n_out;
        info->sample_rate = fs / d;
        info->decimation = d;
        info->noise_bandwidth_hz = h2 * fs;
        info->taps = taps;
    }
    return 1;
}

// MARK: - Spectrogram

extern "C" int dsp_spectrogram(const float *iq, size_t count, int fft_size, int hop, float *out_power,
                               int max_frames) {
    if (!iq || !out_power || !dsp_fft_size_supported(fft_size) || hop < 1 || max_frames < 1) return 0;
    if (count < static_cast<size_t>(fft_size)) return 0;
    const int frames = static_cast<int>(std::min<int64_t>(max_frames, static_cast<int64_t>((count - static_cast<size_t>(fft_size)) / static_cast<size_t>(hop) + 1)));
    dsp_fft *fft = dsp_fft_create(fft_size);
    if (!fft) return 0;
    std::vector<float> window, frame;
    try {
        window.resize(static_cast<size_t>(fft_size));
        frame.resize(2 * static_cast<size_t>(fft_size));
    } catch (...) {
        dsp_fft_destroy(fft);
        return 0;
    }
    dsp_window_fill(DSP_WINDOW_HANN, fft_size, window.data());
    double wsum = 0;
    for (float v : window) wsum += v;
    const double scale = 1.0 / (wsum * wsum);
    const int half = fft_size / 2;
    for (int f = 0; f < frames; ++f) {
        const float *x = iq + 2 * static_cast<size_t>(f) * static_cast<size_t>(hop);
        for (int i = 0; i < fft_size; ++i) {
            frame[2 * i] = x[2 * i] * window[i];
            frame[2 * i + 1] = x[2 * i + 1] * window[i];
        }
        dsp_fft_forward(fft, frame.data(), frame.data());
        float *row = out_power + static_cast<size_t>(f) * static_cast<size_t>(fft_size);
        for (int i = 0; i < fft_size; ++i) {
            const int k = (i + half) % fft_size;  // output i holds FFT bin i - n/2
            const double re = frame[2 * k], im = frame[2 * k + 1];
            row[i] = static_cast<float>((re * re + im * im) * scale);
        }
    }
    dsp_fft_destroy(fft);
    return frames;
}

// MARK: - Emission detection

extern "C" int dsp_detect_emissions(const float *power, int frames, int bins, const dsp_detect_params *params,
                                    dsp_emission_box *boxes, int capacity, float *noise_out,
                                    int32_t *labels) {
    if (!power || frames < 1 || bins < 4 || !params || capacity < 0) return 0;
    const double pfa = (params->pfa > 0 && params->pfa < 1) ? params->pfa : 1e-6;
    const int window = params->noise_window_bins > 0 ? params->noise_window_bins : std::max(4, bins / 16);
    const int guard = std::max(0, params->guard_bins);
    const int min_cells = std::max(1, params->min_cells);
    const double factor = -std::log(pfa);

    try {
        // Stage 1: median over time per bin, as a noise mean.
        std::vector<double> stage1(static_cast<size_t>(bins));
        std::vector<double> column(static_cast<size_t>(frames));
        for (int k = 0; k < bins; ++k) {
            for (int f = 0; f < frames; ++f) column[static_cast<size_t>(f)] = power[static_cast<size_t>(f) * bins + k];
            stage1[static_cast<size_t>(k)] = quantile(column, 0.5) / kLn2;
        }
        // Stage 2: median over neighboring bins, guard excluded, capped at
        // 6 dB above the band's 25th percentile so that a persistent signal
        // wider than the window cannot hide itself.
        const double global = quantile(stage1, 0.25);
        std::vector<double> noise(static_cast<size_t>(bins));
        std::vector<double> neighbors;
        neighbors.reserve(static_cast<size_t>(2 * window));
        for (int k = 0; k < bins; ++k) {
            neighbors.clear();
            for (int j = std::max(0, k - window); j <= std::min(bins - 1, k + window); ++j) {
                if (std::abs(j - k) > guard) neighbors.push_back(stage1[static_cast<size_t>(j)]);
            }
            double n = neighbors.empty() ? stage1[static_cast<size_t>(k)] : quantile(neighbors, 0.5);
            n = std::min(n, 4.0 * global);
            if (params->noise_power > 0) n = params->noise_power;
            noise[static_cast<size_t>(k)] = std::max(n, 1e-30);
            if (noise_out) noise_out[k] = static_cast<float>(noise[static_cast<size_t>(k)]);
        }

        // Threshold and 8-connected components (iterative flood fill).
        const size_t cells = static_cast<size_t>(frames) * static_cast<size_t>(bins);
        std::vector<int32_t> label(cells, 0);
        std::vector<uint8_t> hit(cells, 0);
        for (int f = 0; f < frames; ++f) {
            for (int k = 0; k < bins; ++k) {
                const size_t i = static_cast<size_t>(f) * bins + k;
                hit[i] = power[i] > factor * noise[static_cast<size_t>(k)];
            }
        }
        // Persistent bins: above threshold in at least 80% of frames (a
        // carrier). Cells connect only to cells of the same kind, so that a
        // sweep or pulse crossing a carrier stays separate from it instead
        // of chaining every signal it touches into one component.
        std::vector<uint8_t> persistent(static_cast<size_t>(bins), 0);
        if (frames >= 8) {
            for (int k = 0; k < bins; ++k) {
                int on = 0;
                for (int f = 0; f < frames; ++f) on += hit[static_cast<size_t>(f) * bins + k];
                persistent[static_cast<size_t>(k)] = on >= 0.8 * frames;
            }
        }
        std::vector<dsp_emission_box> found;
        std::vector<size_t> stack;
        int32_t next = 0;
        for (size_t start = 0; start < cells; ++start) {
            if (!hit[start] || label[start]) continue;
            ++next;
            dsp_emission_box box{};
            box.frame_first = frames;
            box.bin_first = bins;
            box.frame_last = box.bin_last = -1;
            box.label = next;
            stack.push_back(start);
            label[start] = next;
            while (!stack.empty()) {
                const size_t i = stack.back();
                stack.pop_back();
                const int f = static_cast<int>(i / bins), k = static_cast<int>(i % bins);
                const double p = power[i], nk = noise[static_cast<size_t>(k)];
                box.frame_first = std::min(box.frame_first, f);
                box.frame_last = std::max(box.frame_last, f);
                box.bin_first = std::min(box.bin_first, k);
                box.bin_last = std::max(box.bin_last, k);
                box.cells += 1;
                box.energy += p - nk;
                if (p > box.peak_power) {
                    box.peak_power = p;
                    box.peak_snr = p / nk;
                }
                for (int df = -1; df <= 1; ++df) {
                    for (int dk = -1; dk <= 1; ++dk) {
                        const int ff = f + df, kk = k + dk;
                        if (ff < 0 || ff >= frames || kk < 0 || kk >= bins) continue;
                        const size_t j = static_cast<size_t>(ff) * bins + kk;
                        if (hit[j] && !label[j] && persistent[static_cast<size_t>(kk)] == persistent[static_cast<size_t>(k)]) {
                            label[j] = next;
                            stack.push_back(j);
                        }
                    }
                }
            }
            found.push_back(box);
        }

        // Fold sidelobe fragments into their parent: a small component (under
        // 8 cells) within one frame and four bins of a component at least
        // four times its size is the edge of that emission's spectrum (a
        // pulse's sinc sidelobes), not a separate emission.
        std::vector<int32_t> parent(static_cast<size_t>(next) + 1);
        for (int32_t i = 0; i <= next; ++i) parent[static_cast<size_t>(i)] = i;
        // Possible parents (4 cells or more) by the stretch of time they
        // touch, so that each fragment is compared with its neighbors only:
        // seconds of impulse noise hold a hundred thousand fragments.
        constexpr int kStretch = 16;
        std::vector<std::vector<size_t>> parents(static_cast<size_t>(frames / kStretch) + 1);
        auto enlist = [&](size_t index, int from, int to) {
            for (int s = from / kStretch; s <= to / kStretch; ++s) parents[static_cast<size_t>(s)].push_back(index);
        };
        for (size_t i = 0; i < found.size(); ++i)
            if (found[i].cells >= 4) enlist(i, found[i].frame_first, found[i].frame_last);
        std::vector<size_t> nearby;
        for (auto &small : found) {
            if (small.cells >= 8) continue;
            nearby.clear();
            const int from = std::max(0, small.frame_first - 1), to = std::min(frames - 1, small.frame_last + 1);
            for (int s = from / kStretch; s <= to / kStretch; ++s) {
                const auto &list = parents[static_cast<size_t>(s)];
                nearby.insert(nearby.end(), list.begin(), list.end());
            }
            // The earliest found wins, as if all were searched in order.
            std::sort(nearby.begin(), nearby.end());
            for (const size_t index : nearby) {
                auto &big = found[index];
                if (&big == &small || big.cells < 4 * small.cells || parent[static_cast<size_t>(big.label)] != big.label) continue;
                const bool near_time = small.frame_first <= big.frame_last + 1 && big.frame_first <= small.frame_last + 1;
                const bool near_freq = small.bin_first <= big.bin_last + 4 && big.bin_first <= small.bin_last + 4;
                if (!near_time || !near_freq) continue;
                parent[static_cast<size_t>(small.label)] = big.label;
                if (small.frame_first < big.frame_first) enlist(index, small.frame_first, big.frame_first);
                if (small.frame_last > big.frame_last) enlist(index, big.frame_last, small.frame_last);
                big.frame_first = std::min(big.frame_first, small.frame_first);
                big.frame_last = std::max(big.frame_last, small.frame_last);
                big.bin_first = std::min(big.bin_first, small.bin_first);
                big.bin_last = std::max(big.bin_last, small.bin_last);
                big.cells += small.cells;
                big.energy += small.energy;
                if (small.peak_power > big.peak_power) {
                    big.peak_power = small.peak_power;
                    big.peak_snr = small.peak_snr;
                }
                small.cells = 0;  // folded
                break;
            }
        }
        for (size_t i = 0; i < cells; ++i) label[i] = parent[static_cast<size_t>(label[i])];

        // Drop small components, keep the strongest `capacity`.
        std::vector<dsp_emission_box> kept;
        for (const auto &b : found)
            if (b.cells >= min_cells) kept.push_back(b);
        std::sort(kept.begin(), kept.end(), [](const auto &a, const auto &b) { return a.energy > b.energy; });
        if (static_cast<int>(kept.size()) > capacity) kept.resize(static_cast<size_t>(capacity));
        // Report in time order, then frequency, which is easier to read.
        std::sort(kept.begin(), kept.end(), [](const auto &a, const auto &b) {
            return a.frame_first != b.frame_first ? a.frame_first < b.frame_first : a.bin_first < b.bin_first;
        });
        if (labels) {
            std::vector<uint8_t> keep(static_cast<size_t>(next) + 1, 0);
            for (const auto &b : kept) keep[static_cast<size_t>(b.label)] = 1;
            for (size_t i = 0; i < cells; ++i) labels[i] = keep[static_cast<size_t>(label[i])] ? label[i] : 0;
        }
        if (boxes)
            for (size_t i = 0; i < kept.size(); ++i) boxes[i] = kept[i];
        return static_cast<int>(kept.size());
    } catch (...) {
        return 0;
    }
}

// MARK: - Pulses

namespace {

/// Crossing of `level` scanning backward from `from` (where amp >= level):
/// the fractional index between the last sample below and the next one.
/// Returns NaN if the scan reaches `limit` without going below.
double crossing_backward(const std::vector<double> &amp, int64_t from, int64_t limit, double level) {
    for (int64_t n = from; n > limit; --n) {
        if (amp[static_cast<size_t>(n - 1)] < level) {
            const double a0 = amp[static_cast<size_t>(n - 1)], a1 = amp[static_cast<size_t>(n)];
            return static_cast<double>(n - 1) + (a1 > a0 ? (level - a0) / (a1 - a0) : 1.0);
        }
    }
    return std::numeric_limits<double>::quiet_NaN();
}

double crossing_forward(const std::vector<double> &amp, int64_t from, int64_t limit, double level) {
    for (int64_t n = from; n < limit; ++n) {
        if (amp[static_cast<size_t>(n + 1)] < level) {
            const double a0 = amp[static_cast<size_t>(n)], a1 = amp[static_cast<size_t>(n + 1)];
            return static_cast<double>(n) + (a0 > a1 ? (a0 - level) / (a0 - a1) : 0.0);
        }
    }
    return std::numeric_limits<double>::quiet_NaN();
}

}  // namespace

extern "C" int dsp_extract_pulses(const float *iq, size_t count, const dsp_pulse_params *params, dsp_pdw *out,
                                  int capacity, double *noise_used) {
    if (!iq || !params || count < 4 || !(params->sample_rate > 0)) return 0;
    const double fs = params->sample_rate;
    const int64_t n = static_cast<int64_t>(count);
    try {
        std::vector<double> raw(count);
        for (size_t i = 0; i < count; ++i) raw[i] = double(iq[2 * i]) * iq[2 * i] + double(iq[2 * i + 1]) * iq[2 * i + 1];

        // Noise: given, or from the 30th percentile of |x|^2. For complex
        // Gaussian noise |x|^2 is exponential, whose q-quantile is
        // -ln(1 - q) times the mean.
        double noise = params->noise_power;
        if (!(noise > 0)) noise = quantile(raw, 0.3) / -std::log(0.7);
        noise = std::max(noise, 1e-30);
        if (noise_used) *noise_used = noise;

        // Optional centered moving average.
        const int len = std::max(1, params->smoothing) | 1;
        std::vector<double> pw(count);
        if (len == 1) {
            pw = raw;
        } else {
            std::vector<double> prefix(count + 1, 0);
            for (size_t i = 0; i < count; ++i) prefix[i + 1] = prefix[i] + raw[i];
            const int64_t h = len / 2;
            for (int64_t i = 0; i < n; ++i) {
                const int64_t a = std::max<int64_t>(0, i - h), b = std::min<int64_t>(n - 1, i + h);
                pw[static_cast<size_t>(i)] = (prefix[static_cast<size_t>(b + 1)] - prefix[static_cast<size_t>(a)]) / double(b - a + 1);
            }
        }
        std::vector<double> amp(count);
        for (size_t i = 0; i < count; ++i) amp[i] = std::sqrt(pw[i]);

        const double thr_db = params->threshold_db > 0 ? params->threshold_db : 13.0;
        const double hi = noise * std::pow(10.0, thr_db / 10);
        const double lo = noise * std::pow(10.0, (thr_db - std::max(0.0, params->hysteresis_db)) / 10);

        // Regions above threshold, with hysteresis.
        struct Region {
            int64_t first, last;
        };
        std::vector<Region> regions;
        bool on = false;
        int64_t first = 0;
        for (int64_t i = 0; i < n; ++i) {
            const double p = pw[static_cast<size_t>(i)];
            if (!on && p >= hi) {
                on = true;
                first = i;
            } else if (on && p < lo) {
                on = false;
                regions.push_back({first, i - 1});
            }
        }
        if (on) regions.push_back({first, n - 1});

        // Merge regions split by short dips. Then merge regions whose envelope
        // never falls below half the smaller pulse-top amplitude between
        // them: by the 50%-point definition of pulse width they are one
        // pulse, and measuring them apart would give two pulses with the same
        // leading edge.
        auto top_amplitude = [&](const Region &r) {
            double peak = 0;
            for (int64_t i = r.first; i <= r.last; ++i) peak = std::max(peak, pw[static_cast<size_t>(i)]);
            std::vector<double> top;
            for (int64_t i = r.first; i <= r.last; ++i)
                if (pw[static_cast<size_t>(i)] >= 0.5 * peak) top.push_back(pw[static_cast<size_t>(i)]);
            return std::sqrt(quantile(top, 0.5));
        };
        std::vector<Region> merged;
        for (const auto &r : regions) {
            if (merged.empty()) {
                merged.push_back(r);
                continue;
            }
            Region &prev = merged.back();
            bool join = r.first - prev.last - 1 < params->merge_gap_samples;
            if (!join) {
                double dip = std::numeric_limits<double>::infinity();
                for (int64_t i = prev.last + 1; i < r.first; ++i) dip = std::min(dip, amp[static_cast<size_t>(i)]);
                join = dip >= 0.5 * std::min(top_amplitude(prev), top_amplitude(r));
            }
            if (join)
                prev.last = r.last;
            else
                merged.push_back(r);
        }
        // Noise lag-one autocorrelation from samples outside every region
        // (and their neighbors), for the frequency estimates.
        cd noise_r1(0, 0);
        {
            std::vector<uint8_t> busy(static_cast<size_t>(n), 0);
            for (const auto &r : merged)
                for (int64_t i = std::max<int64_t>(0, r.first - 2); i <= std::min<int64_t>(n - 1, r.last + 2); ++i) busy[static_cast<size_t>(i)] = 1;
            int64_t used = 0;
            for (int64_t i = 0; i + 1 < n; ++i) {
                if (busy[static_cast<size_t>(i)] || busy[static_cast<size_t>(i + 1)]) continue;
                const cd a(iq[2 * i], iq[2 * i + 1]);
                const cd b(iq[2 * i + 2], iq[2 * i + 3]);
                noise_r1 += b * std::conj(a);
                ++used;
            }
            noise_r1 = used >= 64 ? noise_r1 / static_cast<double>(used) : cd(0, 0);
        }
        int written = 0, total = 0;
        for (const auto &r : merged) {
            if (r.last - r.first + 1 < std::max(1, params->min_samples)) continue;
            ++total;
            if (written >= capacity || !out) continue;

            dsp_pdw pdw{};
            pdw.first_sample = r.first;
            pdw.last_sample = r.last;
            if (r.first == 0) pdw.flags |= DSP_PULSE_TRUNCATED_START;
            if (r.last == n - 1) pdw.flags |= DSP_PULSE_TRUNCATED_END;

            // Pulse top: median power of the samples within 3 dB of the peak.
            double peak = 0;
            for (int64_t i = r.first; i <= r.last; ++i) peak = std::max(peak, pw[static_cast<size_t>(i)]);
            std::vector<double> top;
            for (int64_t i = r.first; i <= r.last; ++i)
                if (pw[static_cast<size_t>(i)] >= 0.5 * peak) top.push_back(pw[static_cast<size_t>(i)]);
            const double top_power = quantile(top, 0.5);
            const double a = std::sqrt(top_power);
            pdw.top_power = top_power;
            double raw_peak = 0;
            for (int64_t i = r.first; i <= r.last; ++i) raw_peak = std::max(raw_peak, raw[static_cast<size_t>(i)]);
            pdw.peak_power = raw_peak;
            pdw.snr_db = 10 * std::log10(top_power / noise);

            // First and last samples at or above 90% amplitude.
            int64_t k_first = r.first, k_last = r.last;
            while (k_first < r.last && amp[static_cast<size_t>(k_first)] < 0.9 * a) ++k_first;
            while (k_last > k_first && amp[static_cast<size_t>(k_last)] < 0.9 * a) --k_last;

            // Edges. Scans may leave the threshold region, but not the buffer.
            const double l50 = crossing_backward(amp, k_first, 0, 0.5 * a);
            const double t50 = crossing_forward(amp, k_last, n - 1, 0.5 * a);
            const double l90 = crossing_backward(amp, k_first, 0, 0.9 * a);
            const double t90 = crossing_forward(amp, k_last, n - 1, 0.9 * a);
            // The 10% points are only meaningful above the noise: require the
            // 10% amplitude 3 dB over the noise rms, that is SNR >= 23 dB.
            const bool tenth_ok = 0.1 * a > std::sqrt(2 * noise);
            const double nan = std::numeric_limits<double>::quiet_NaN();
            const double l10 = tenth_ok ? crossing_backward(amp, k_first, 0, 0.1 * a) : nan;
            const double t10 = tenth_ok ? crossing_forward(amp, k_last, n - 1, 0.1 * a) : nan;

            pdw.toa = (std::isnan(l50) ? double(r.first) : l50) / fs;
            const double trail = std::isnan(t50) ? double(r.last) : t50;
            pdw.pulse_width = trail / fs - pdw.toa;
            if (std::isnan(l50)) pdw.flags |= DSP_PULSE_TRUNCATED_START;
            if (std::isnan(t50)) pdw.flags |= DSP_PULSE_TRUNCATED_END;
            pdw.rise_time = (std::isnan(l10) || std::isnan(l90)) ? nan : (l90 - l10) / fs;
            pdw.fall_time = (std::isnan(t10) || std::isnan(t90)) ? nan : (t10 - t90) / fs;
            if ((!std::isnan(pdw.rise_time) && pdw.rise_time * fs < 1) ||
                (!std::isnan(pdw.fall_time) && pdw.fall_time * fs < 1))
                pdw.flags |= DSP_PULSE_EDGES_UNRESOLVED;

            // Frequency between the 50% points (symmetric about the middle of
            // a chirp, where the 90% points need not be when the channel
            // ripples the envelope), or the whole region if those are
            // missing or under 4 samples apart; and a line fit across up to
            // 16 segments.
            int64_t f0 = std::isnan(l50) ? r.first : static_cast<int64_t>(std::ceil(l50));
            int64_t f1 = std::isnan(t50) ? r.last : static_cast<int64_t>(std::floor(t50));
            if (f1 - f0 < 3) {
                f0 = r.first;
                f1 = r.last;
            }
            if (f1 > f0) pdw.frequency_hz = lag_one_frequency(iq, f0, f1, fs, noise_r1);
            const int64_t span = f1 - f0 + 1;
            const int segments = static_cast<int>(std::min<int64_t>(16, span / 8));
            if (segments >= 3) {
                std::vector<double> ts, fsg;
                for (int s = 0; s < segments; ++s) {
                    const int64_t a0 = f0 + span * s / segments, a1 = f0 + span * (s + 1) / segments - 1;
                    if (a1 <= a0) continue;
                    ts.push_back(0.5 * double(a0 + a1) / fs);
                    fsg.push_back(lag_one_frequency(iq, a0, a1, fs, noise_r1));
                }
                const LineFit fit = fit_line(ts, fsg);
                pdw.chirp_hz_per_s = fit.slope;
                pdw.frequency_residual_hz = fit.residual_std;
            }
            out[written++] = pdw;
        }
        return total;
    } catch (...) {
        return 0;
    }
}

// MARK: - Frequency

extern "C" double dsp_mean_frequency(const float *iq, size_t count, double fs, int segments,
                                     double *segment_std_hz) {
    if (!iq || count < 2 || !(fs > 0)) return 0;
    const int64_t n = static_cast<int64_t>(count);
    const double f = lag_one_frequency(iq, 0, n - 1, fs);
    if (segment_std_hz) {
        *segment_std_hz = 0;
        if (segments >= 2 && n / segments >= 4) {
            std::vector<double> v;
            for (int s = 0; s < segments; ++s) {
                const int64_t a = n * s / segments, b = n * (s + 1) / segments - 1;
                // Unwrap each segment's estimate around the overall one so a
                // tone near +/- fs/2 does not split into two clusters.
                double fsg = lag_one_frequency(iq, a, b, fs);
                while (fsg - f > fs / 2) fsg -= fs;
                while (fsg - f < -fs / 2) fsg += fs;
                v.push_back(fsg);
            }
            const double m = std::accumulate(v.begin(), v.end(), 0.0) / double(v.size());
            double ss = 0;
            for (double x : v) ss += (x - m) * (x - m);
            *segment_std_hz = std::sqrt(ss / double(v.size() - 1));
        }
    }
    return f;
}
