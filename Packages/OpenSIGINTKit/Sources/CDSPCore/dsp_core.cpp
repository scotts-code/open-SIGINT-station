// open-SIGINT-station: C++ DSP core.
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.

#include "dsp_core.h"

#include <algorithm>
#include <cmath>
#include <complex>
#include <memory>
#include <new>
#include <vector>

#if defined(__APPLE__)
#include <Accelerate/Accelerate.h>
#define DSP_USE_ACCELERATE 1
#else
#define DSP_USE_ACCELERATE 0
#endif

namespace {

constexpr double kPi = 3.14159265358979323846;

bool is_power_of_two(int n) { return n > 0 && (n & (n - 1)) == 0; }

#if !DSP_USE_ACCELERATE
int log2_int(int n) {
    int r = 0;
    while ((1 << r) < n) ++r;
    return r;
}
#endif

// Power floor so that log10 never sees zero: -300 dBFS.
constexpr float kPowerFloor = 1e-30f;

}  // namespace

// MARK: - FFT

struct dsp_fft {
    int n = 0;
#if DSP_USE_ACCELERATE
    vDSP_DFT_Setup setup = nullptr;
    std::vector<float> in_re, in_im, out_re, out_im;
#else
    // Portable iterative radix-2 FFT, used on non-Apple systems so the core
    // can be built and tested anywhere.
    std::vector<int> bitrev;
    std::vector<std::complex<double>> twiddle;
    std::vector<std::complex<double>> work;
#endif
};

extern "C" int dsp_uses_accelerate(void) { return DSP_USE_ACCELERATE; }

extern "C" int dsp_fft_size_supported(int n) {
    return is_power_of_two(n) && n >= 16 && n <= (1 << 20);
}

extern "C" dsp_fft *dsp_fft_create(int n) {
    if (!dsp_fft_size_supported(n)) return nullptr;
    auto fft = std::unique_ptr<dsp_fft>(new (std::nothrow) dsp_fft());
    if (!fft) return nullptr;
    fft->n = n;
#if DSP_USE_ACCELERATE
    fft->setup = vDSP_DFT_zop_CreateSetup(nullptr, static_cast<vDSP_Length>(n), vDSP_DFT_FORWARD);
    if (!fft->setup) return nullptr;
    fft->in_re.resize(n);
    fft->in_im.resize(n);
    fft->out_re.resize(n);
    fft->out_im.resize(n);
#else
    const int bits = log2_int(n);
    fft->bitrev.resize(n);
    for (int i = 0; i < n; ++i) {
        int r = 0;
        for (int b = 0; b < bits; ++b) r |= ((i >> b) & 1) << (bits - 1 - b);
        fft->bitrev[i] = r;
    }
    fft->twiddle.resize(n / 2);
    for (int k = 0; k < n / 2; ++k) {
        const double a = -2.0 * kPi * k / n;
        fft->twiddle[k] = {std::cos(a), std::sin(a)};
    }
    fft->work.resize(n);
#endif
    return fft.release();
}

extern "C" void dsp_fft_destroy(dsp_fft *fft) {
    if (!fft) return;
#if DSP_USE_ACCELERATE
    if (fft->setup) vDSP_DFT_DestroySetup(fft->setup);
#endif
    delete fft;
}

extern "C" int dsp_fft_size(const dsp_fft *fft) { return fft ? fft->n : 0; }

extern "C" void dsp_fft_forward(dsp_fft *fft, const float *in, float *out) {
    const int n = fft->n;
#if DSP_USE_ACCELERATE
    DSPSplitComplex split_in{fft->in_re.data(), fft->in_im.data()};
    vDSP_ctoz(reinterpret_cast<const DSPComplex *>(in), 2, &split_in, 1, static_cast<vDSP_Length>(n));
    vDSP_DFT_Execute(fft->setup, fft->in_re.data(), fft->in_im.data(), fft->out_re.data(), fft->out_im.data());
    DSPSplitComplex split_out{fft->out_re.data(), fft->out_im.data()};
    vDSP_ztoc(&split_out, 1, reinterpret_cast<DSPComplex *>(out), 2, static_cast<vDSP_Length>(n));
#else
    auto &w = fft->work;
    for (int i = 0; i < n; ++i) {
        const int j = fft->bitrev[i];
        w[j] = {in[2 * i], in[2 * i + 1]};
    }
    for (int len = 2; len <= n; len <<= 1) {
        const int half = len / 2;
        const int step = n / len;
        for (int start = 0; start < n; start += len) {
            for (int k = 0; k < half; ++k) {
                const auto t = fft->twiddle[k * step] * w[start + k + half];
                const auto u = w[start + k];
                w[start + k] = u + t;
                w[start + k + half] = u - t;
            }
        }
    }
    for (int i = 0; i < n; ++i) {
        out[2 * i] = static_cast<float>(w[i].real());
        out[2 * i + 1] = static_cast<float>(w[i].imag());
    }
#endif
}

// MARK: - Windows

extern "C" void dsp_window_fill(dsp_window window, int n, float *out) {
    // Periodic windows (denominator n, not n - 1) are the right choice for
    // spectral analysis: they tile exactly and give the textbook ENBW.
    for (int i = 0; i < n; ++i) {
        const double x = 2.0 * kPi * i / n;
        double w = 1.0;
        switch (window) {
            case DSP_WINDOW_RECTANGULAR:
                w = 1.0;
                break;
            case DSP_WINDOW_HANN:
                w = 0.5 - 0.5 * std::cos(x);
                break;
            case DSP_WINDOW_BLACKMAN_HARRIS:
                // Harris (1978), 4-term minimum sidelobe.
                w = 0.35875 - 0.48829 * std::cos(x) + 0.14128 * std::cos(2 * x) - 0.01168 * std::cos(3 * x);
                break;
            case DSP_WINDOW_FLAT_TOP:
                // SRS / HFT-style 5-term flat top as used by MATLAB flattopwin.
                w = 0.21557895 - 0.41663158 * std::cos(x) + 0.277263158 * std::cos(2 * x) -
                    0.083578947 * std::cos(3 * x) + 0.006947368 * std::cos(4 * x);
                break;
        }
        out[i] = static_cast<float>(w);
    }
}

extern "C" double dsp_window_coherent_gain(dsp_window window, int n) {
    if (n <= 0) return 0.0;
    std::vector<float> w(n);
    dsp_window_fill(window, n, w.data());
    double sum = 0.0;
    for (float v : w) sum += v;
    return sum / n;
}

extern "C" double dsp_window_enbw_bins(dsp_window window, int n) {
    if (n <= 0) return 0.0;
    std::vector<float> w(n);
    dsp_window_fill(window, n, w.data());
    double sum = 0.0, sum_sq = 0.0;
    for (float v : w) {
        sum += v;
        sum_sq += static_cast<double>(v) * v;
    }
    return n * sum_sq / (sum * sum);
}

// MARK: - Spectrum

struct dsp_spectrum {
    int n = 0;
    dsp_fft *fft = nullptr;
    std::vector<float> window;
    std::vector<float> frame;   // windowed input, interleaved
    std::vector<float> power;   // running average, linear, FFT order
    std::vector<float> sum;     // frames accumulated for the next take, linear
    float alpha = 1.0f;
    int frames = 0;
    int pending = 0;            // frames in `sum`
    float scale = 1.0f;         // 1 / (sum w)^2
    ~dsp_spectrum() { dsp_fft_destroy(fft); }
};

extern "C" dsp_spectrum *dsp_spectrum_create(int n, dsp_window window) {
    auto s = std::unique_ptr<dsp_spectrum>(new (std::nothrow) dsp_spectrum());
    if (!s) return nullptr;
    s->fft = dsp_fft_create(n);
    if (!s->fft) return nullptr;
    s->n = n;
    s->window.resize(n);
    dsp_window_fill(window, n, s->window.data());
    double sum = 0.0;
    for (float v : s->window) sum += v;
    s->scale = static_cast<float>(1.0 / (sum * sum));
    s->frame.resize(2 * static_cast<size_t>(n));
    s->power.assign(n, 0.0f);
    s->sum.assign(n, 0.0f);
    return s.release();
}

extern "C" void dsp_spectrum_destroy(dsp_spectrum *spectrum) { delete spectrum; }

extern "C" int dsp_spectrum_size(const dsp_spectrum *spectrum) { return spectrum ? spectrum->n : 0; }

extern "C" void dsp_spectrum_set_averaging(dsp_spectrum *spectrum, float alpha) {
    if (!(alpha > 0.0f)) alpha = 1e-3f;  // also catches NaN
    spectrum->alpha = std::min(alpha, 1.0f);
}

extern "C" void dsp_spectrum_reset(dsp_spectrum *spectrum) {
    std::fill(spectrum->power.begin(), spectrum->power.end(), 0.0f);
    std::fill(spectrum->sum.begin(), spectrum->sum.end(), 0.0f);
    spectrum->frames = 0;
    spectrum->pending = 0;
}

/// Window and FFT one frame into s->frame (|X|^2 still to take).
static void spectrum_transform(dsp_spectrum *s, const float *iq) {
    const int n = s->n;
    float *frame = s->frame.data();
    for (int i = 0; i < n; ++i) {
        frame[2 * i] = iq[2 * i] * s->window[i];
        frame[2 * i + 1] = iq[2 * i + 1] * s->window[i];
    }
    dsp_fft_forward(s->fft, frame, frame);
}

/// The running average in dBFS, centered.
static void spectrum_output(const dsp_spectrum *s, float *out_db) {
    const int n = s->n;
    const int half = n / 2;
    for (int k = 0; k < n; ++k) {
        const int src = (k + half) % n;
        out_db[k] = 10.0f * std::log10(std::max(s->power[src], kPowerFloor));
    }
}

extern "C" void dsp_spectrum_accumulate(dsp_spectrum *s, const float *iq) {
    spectrum_transform(s, iq);
    const float *frame = s->frame.data();
    for (int k = 0; k < s->n; ++k) {
        const float re = frame[2 * k], im = frame[2 * k + 1];
        s->sum[k] += (re * re + im * im) * s->scale;
    }
    s->pending += 1;
}

extern "C" int dsp_spectrum_take(dsp_spectrum *s, float *out_db) {
    const int count = s->pending;
    if (count == 0) return 0;
    // The frames' mean enters the average with the weight `count` frames
    // would have had one by one, so the averaging time is the same however
    // many frames a line holds. The first take seeds the average.
    const float a = (s->frames == 0) ? 1.0f
        : 1.0f - static_cast<float>(std::pow(1.0 - static_cast<double>(s->alpha), count));
    const float inverse = 1.0f / static_cast<float>(count);
    for (int k = 0; k < s->n; ++k) {
        s->power[k] = a * (s->sum[k] * inverse) + (1.0f - a) * s->power[k];
        s->sum[k] = 0.0f;
    }
    s->frames += count;
    s->pending = 0;
    spectrum_output(s, out_db);
    return count;
}

extern "C" int dsp_spectrum_process(dsp_spectrum *s, const float *iq, float *out_db) {
    const int n = s->n;
    spectrum_transform(s, iq);
    const float *frame = s->frame.data();

    // The first frame seeds the average so the display does not ramp up from zero.
    const float a = (s->frames == 0) ? 1.0f : s->alpha;
    for (int k = 0; k < n; ++k) {
        const float re = frame[2 * k], im = frame[2 * k + 1];
        const float p = (re * re + im * im) * s->scale;
        s->power[k] = a * p + (1.0f - a) * s->power[k];
    }
    s->frames += 1;
    spectrum_output(s, out_db);
    return s->frames;
}

// MARK: - Sample format conversion

extern "C" void dsp_convert_ci16_to_cf32(const int16_t *in, float *out, size_t count_complex) {
#if DSP_USE_ACCELERATE
    const size_t n = 2 * count_complex;
    vDSP_vflt16(in, 1, out, 1, static_cast<vDSP_Length>(n));
    const float scale = 1.0f / 32768.0f;
    vDSP_vsmul(out, 1, &scale, out, 1, static_cast<vDSP_Length>(n));
#else
    for (size_t i = 0; i < 2 * count_complex; ++i) out[i] = in[i] / 32768.0f;
#endif
}

extern "C" void dsp_convert_ci8_to_cf32(const int8_t *in, float *out, size_t count_complex) {
    for (size_t i = 0; i < 2 * count_complex; ++i) out[i] = in[i] / 128.0f;
}

extern "C" void dsp_convert_cu8_to_cf32(const uint8_t *in, float *out, size_t count_complex) {
    for (size_t i = 0; i < 2 * count_complex; ++i) out[i] = (static_cast<float>(in[i]) - 127.5f) / 127.5f;
}
