// open-SIGINT-station: C++ DSP core, zoom band extraction.
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.

#include "dsp_zoom.h"

#include <algorithm>
#include <cmath>
#include <vector>

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr size_t kLanes = 8;

/// Modified Bessel function of the first kind, order zero (Kaiser window).
double bessel_i0(double x) {
    double sum = 1, term = 1;
    for (int k = 1; k < 60; ++k) {
        term *= (x / (2 * k)) * (x / (2 * k));
        sum += term;
        if (term < 1e-16 * sum) break;
    }
    return sum;
}

/// Kaiser-windowed sinc: passes to 0.25 of the output rate, stops from 0.75
/// (which folds onto 0.25), about 100 dB. Its length grows with the
/// decimation, so the work per input sample is the same at any zoom.
std::vector<float> low_pass(int decimation) {
    const int count = (13 * decimation) | 1;
    const double cutoff = 0.5 / decimation;
    const double beta = 10.06;
    const double middle = (count - 1) / 2.0;
    std::vector<double> taps(count);
    double sum = 0;
    for (int n = 0; n < count; ++n) {
        const double x = n - middle;
        const double sinc = x == 0 ? 2 * cutoff : std::sin(2 * kPi * cutoff * x) / (kPi * x);
        const double r = x / middle;
        taps[n] = sinc * bessel_i0(beta * std::sqrt(std::max(0.0, 1 - r * r))) / bessel_i0(beta);
        sum += taps[n];
    }
    std::vector<float> out(count);
    for (int n = 0; n < count; ++n) out[n] = static_cast<float>(taps[n] / sum);
    return out;
}

/// Dot product in independent lanes, so it vectorizes without -ffast-math.
float dot(const float *a, const float *b, size_t n) {
    float lanes[kLanes] = {0};
    size_t i = 0;
    for (; i + kLanes <= n; i += kLanes)
        for (size_t l = 0; l < kLanes; ++l) lanes[l] += a[i + l] * b[i + l];
    float sum = 0;
    for (; i < n; ++i) sum += a[i] * b[i];
    for (float lane : lanes) sum += lane;
    return sum;
}

}  // namespace

struct dsp_zoom {
    int decimation;
    std::vector<float> taps;
    /// Shifted samples, I and Q apart: the filter's history, then new ones.
    std::vector<float> re, im;
    /// Input samples to skip before the next output's newest sample.
    size_t phase = 0;
    // The oscillator: one phasor per lane, all stepped kLanes samples at once.
    double cosine[kLanes], sine[kLanes];
    double step_cosine, step_sine;
    double shift;
    /// Lane the next sample takes (blocks need not be a multiple of kLanes).
    size_t lane = 0;

    void restart() {
        re.assign(taps.size() - 1, 0.0f);
        im.assign(taps.size() - 1, 0.0f);
        phase = 0;
        lane = 0;
        for (size_t l = 0; l < kLanes; ++l) {
            cosine[l] = std::cos(-2 * kPi * shift * static_cast<double>(l));
            sine[l] = std::sin(-2 * kPi * shift * static_cast<double>(l));
        }
    }

    void advance() {
        for (size_t l = 0; l < kLanes; ++l) {
            const double c = cosine[l] * step_cosine - sine[l] * step_sine;
            const double s = cosine[l] * step_sine + sine[l] * step_cosine;
            // One Newton step back onto the unit circle.
            const double g = 1.5 - 0.5 * (c * c + s * s);
            cosine[l] = c * g;
            sine[l] = s * g;
        }
    }

    void mix(const float *in, size_t count, float *out_re, float *out_im) {
        size_t k = 0;
        while (k < count) {
            if (lane == 0 && k + kLanes <= count) {
                float c[kLanes], s[kLanes];
                for (size_t l = 0; l < kLanes; ++l) {
                    c[l] = static_cast<float>(cosine[l]);
                    s[l] = static_cast<float>(sine[l]);
                }
                for (size_t l = 0; l < kLanes; ++l) {
                    const float i = in[2 * (k + l)], q = in[2 * (k + l) + 1];
                    out_re[k + l] = i * c[l] - q * s[l];
                    out_im[k + l] = i * s[l] + q * c[l];
                }
                advance();
                k += kLanes;
            } else {
                const float i = in[2 * k], q = in[2 * k + 1];
                const float c = static_cast<float>(cosine[lane]), s = static_cast<float>(sine[lane]);
                out_re[k] = i * c - q * s;
                out_im[k] = i * s + q * c;
                if (++lane == kLanes) {
                    lane = 0;
                    advance();
                }
                ++k;
            }
        }
    }
};

dsp_zoom *dsp_zoom_create(double shift, int decimation) {
    if (decimation < 1 || decimation > 4096 || !std::isfinite(shift)) return nullptr;
    auto *zoom = new dsp_zoom;
    zoom->decimation = decimation;
    zoom->taps = decimation == 1 ? std::vector<float>{1.0f} : low_pass(decimation);
    zoom->shift = shift;
    zoom->step_cosine = std::cos(-2 * kPi * shift * kLanes);
    zoom->step_sine = std::sin(-2 * kPi * shift * kLanes);
    zoom->restart();
    return zoom;
}

void dsp_zoom_destroy(dsp_zoom *zoom) { delete zoom; }

void dsp_zoom_reset(dsp_zoom *zoom) { zoom->restart(); }

size_t dsp_zoom_process(dsp_zoom *zoom, const float *in, size_t count, float *out) {
    const size_t carried = zoom->taps.size() - 1;
    zoom->re.resize(carried + count);
    zoom->im.resize(carried + count);
    zoom->mix(in, count, zoom->re.data() + carried, zoom->im.data() + carried);
    const float *taps = zoom->taps.data();
    const size_t length = zoom->taps.size();
    size_t written = 0;
    size_t at = zoom->phase;
    for (; at < count; at += static_cast<size_t>(zoom->decimation)) {
        // The taps are symmetric, so forward order is convolution.
        out[2 * written] = dot(taps, zoom->re.data() + at, length);
        out[2 * written + 1] = dot(taps, zoom->im.data() + at, length);
        ++written;
    }
    zoom->phase = at - count;
    std::copy(zoom->re.end() - static_cast<std::ptrdiff_t>(carried), zoom->re.end(), zoom->re.begin());
    std::copy(zoom->im.end() - static_cast<std::ptrdiff_t>(carried), zoom->im.end(), zoom->im.begin());
    return written;
}
