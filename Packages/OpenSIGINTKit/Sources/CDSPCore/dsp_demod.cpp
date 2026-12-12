// open-SIGINT-station: audio demodulator.
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.
//
// Filters are Kaiser-windowed sinc designs (Kaiser, "Nonrecursive digital
// filter design using the I0-sinh window function", 1974; length from
// Kaiser's formula N = (A - 8) / (2.285 * 2 pi * transition)). Inner loops
// are plain indexed float loops so Debug builds stay usable.

#include "dsp_demod.h"

#include <algorithm>
#include <cmath>
#include <memory>
#include <new>
#include <vector>

namespace {

constexpr double kPi = 3.14159265358979323846;
/// Stopband attenuation the filters are designed for, dB.
constexpr double kStopbandDB = 70.0;

double bessel_i0(double x) {
    double sum = 1.0, term = 1.0;
    const double q = x * x / 4.0;
    for (int k = 1; k < 50; ++k) {
        term *= q / (double(k) * double(k));
        sum += term;
        if (term < 1e-12 * sum) break;
    }
    return sum;
}

double kaiser_beta(double attenuation) {
    if (attenuation > 50) return 0.1102 * (attenuation - 8.7);
    if (attenuation >= 21) return 0.5842 * std::pow(attenuation - 21, 0.4) + 0.07886 * (attenuation - 21);
    return 0;
}

/// Odd filter length for a transition width given as a fraction of the
/// sample rate.
int kaiser_length(double transition, int max_length) {
    const double t = std::max(transition, 1e-4);
    int n = int(std::ceil((kStopbandDB - 8.0) / (2.285 * 2 * kPi * t))) + 1;
    n = std::clamp(n, 5, max_length);
    return n | 1;
}

double kaiser_window(int n, int length, double beta) {
    const double m = (length - 1) / 2.0;
    const double r = (n - m) / m;
    return bessel_i0(beta * std::sqrt(std::max(0.0, 1 - r * r))) / bessel_i0(beta);
}

double sinc(double x) { return std::fabs(x) < 1e-12 ? 1.0 : std::sin(kPi * x) / (kPi * x); }

/// Low-pass taps with cutoff `fc` (fraction of the sample rate), unity gain at DC.
std::vector<double> lowpass(int length, double fc) {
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

// MARK: Mode facts

double if_rate_for(dsp_demod_mode mode) {
    switch (mode) {
    case DSP_DEMOD_USB:
    case DSP_DEMOD_LSB:
    case DSP_DEMOD_CW: return 12000;
    case DSP_DEMOD_AM: return 24000;
    case DSP_DEMOD_NFM: return 48000;
    case DSP_DEMOD_WFM: return 240000;
    }
    return 48000;
}

/// Lowest audio frequency SSB passes.
constexpr double kSSBLowCut = 200;

double clamp_bandwidth(dsp_demod_mode mode, double bw) {
    switch (mode) {
    case DSP_DEMOD_USB:
    case DSP_DEMOD_LSB: return std::clamp(bw, 300.0, 5000.0);
    case DSP_DEMOD_CW: return std::clamp(bw, 50.0, 3000.0);
    case DSP_DEMOD_AM: return std::clamp(bw, 1000.0, 20000.0);
    case DSP_DEMOD_NFM: return std::clamp(bw, 2500.0, 40000.0);
    case DSP_DEMOD_WFM: return std::clamp(bw, 30000.0, 220000.0);
    }
    return bw;
}

bool usable(const dsp_demod_config &c) {
    return c.input_rate > 0 && c.audio_rate > 0 && std::isfinite(c.offset_hz) && c.bandwidth_hz > 0;
}

}  // namespace

// MARK: - Demodulator

struct dsp_demod {
    dsp_demod_config config{};
    double if_rate = 48000;
    double bandwidth = 0;

    Rotator mixer;
    std::vector<HalfBand> halfbands;
    std::unique_ptr<Resampler> to_if;
    ComplexFIR channel;
    std::unique_ptr<Resampler> to_audio;
    Rotator cw_tone;

    // Demodulator state.
    float last_re = 0, last_im = 0;
    float dc_x = 0, dc_y = 0, dc_r = 0.999f;
    float deemph = 0, deemph_a = 0;
    double level = 1e-20;
    double level_alpha = 0.01;
    bool squelch_open = true;
    float mute_gain = 1;
    float agc_env = 0;
    double rate_after_halfbands = 0;

    // Scratch.
    Split a, b;
    std::vector<float> audio_if, audio_out, unused;

    void build_chain() {
        if_rate = if_rate_for(config.mode);
        halfbands.clear();
        double rate = config.input_rate;
        const double keep = 0.45 * if_rate;
        while (rate / 2 >= if_rate) {
            halfbands.emplace_back(keep / rate);
            rate /= 2;
        }
        rate_after_halfbands = rate;
        to_if = std::make_unique<Resampler>(rate, if_rate, 0.45 * if_rate, true);
        level_alpha = 1 - std::exp(-1.0 / (0.05 * if_rate));
        dc_r = float(1 - 2 * kPi * 30 / if_rate);
        build_channel();
        reset_state();
    }

    /// The channel filter and the audio stage depend on the filter width.
    void build_channel() {
        bandwidth = clamp_bandwidth(config.mode, config.bandwidth_hz);
        double center = 0, half_width = bandwidth / 2;
        double audio_cutoff = 0.45 * config.audio_rate;
        switch (config.mode) {
        case DSP_DEMOD_USB:
            center = kSSBLowCut + bandwidth / 2;
            audio_cutoff = kSSBLowCut + bandwidth;
            break;
        case DSP_DEMOD_LSB:
            center = -(kSSBLowCut + bandwidth / 2);
            audio_cutoff = kSSBLowCut + bandwidth;
            break;
        case DSP_DEMOD_CW:
            audio_cutoff = config.cw_pitch_hz + bandwidth / 2 + 200;
            break;
        case DSP_DEMOD_AM:
            audio_cutoff = bandwidth / 2;
            break;
        case DSP_DEMOD_NFM:
            audio_cutoff = 4000;
            break;
        case DSP_DEMOD_WFM:
            audio_cutoff = 15000;
            break;
        }
        const double transition = std::max(0.15 * bandwidth, 150.0) / if_rate;
        const int length = kaiser_length(transition, 1023);
        const auto proto = lowpass(length, half_width / if_rate);
        std::vector<double> re(proto.size()), im(proto.size());
        const double m = (length - 1) / 2.0;
        for (int n = 0; n < length; ++n) {
            const double phase = 2 * kPi * center * (n - m) / if_rate;
            re[size_t(n)] = proto[size_t(n)] * std::cos(phase);
            im[size_t(n)] = proto[size_t(n)] * std::sin(phase);
        }
        channel = ComplexFIR(re, im);
        to_audio = std::make_unique<Resampler>(if_rate, config.audio_rate, audio_cutoff, false);
        cw_tone.set(config.cw_pitch_hz, if_rate);
        deemph_a = config.deemphasis_us > 0 ? float(1 - std::exp(-1.0 / (config.deemphasis_us * 1e-6 * if_rate))) : 1.0f;
    }

    void reset_state() {
        for (auto &h : halfbands) h.reset();
        if (to_if) to_if->reset();
        channel.reset();
        if (to_audio) to_audio->reset();
        last_re = last_im = 0;
        dc_x = dc_y = 0;
        deemph = 0;
        agc_env = 0;
    }

    void set_offset() { mixer.set(-config.offset_hz, config.input_rate); }

    /// FM discriminator scale: peak deviation maps to +/-1.
    float fm_scale() const {
        const double deviation = config.mode == DSP_DEMOD_WFM ? 75000.0 : std::max(bandwidth / 2 - 3000, 2500.0);
        return float(if_rate / (2 * kPi * deviation));
    }

    float dc_block(float x) {
        const float y = x - dc_x + dc_r * dc_y;
        dc_x = x;
        dc_y = y;
        return y;
    }

    size_t process(const float *iq, size_t count, float *out, size_t capacity) {
        // 1. Mix the VFO down to 0 Hz.
        a.re.resize(count);
        a.im.resize(count);
        for (size_t n = 0; n < count; ++n) {
            const float x = iq[2 * n], y = iq[2 * n + 1];
            const float c = float(mixer.re), s = float(mixer.im);
            a.re[n] = x * c - y * s;
            a.im[n] = x * s + y * c;
            mixer.advance();
        }
        // 2. Half-band decimators.
        Split *in = &a, *next = &b;
        for (auto &h : halfbands) {
            h.process(*in, *next);
            std::swap(in, next);
        }
        // 3. To the IF rate.
        to_if->run<true>(in->re.data(), in->im.data(), in->size(), next->re, next->im);
        std::swap(in, next);
        // 4. Channel filter.
        channel.process(*in, *next);
        std::swap(in, next);

        // 5. Demodulate at the IF rate.
        const size_t n_if = in->size();
        audio_if.resize(n_if);
        const float *zr = in->re.data();
        const float *zi = in->im.data();
        const float fm = fm_scale();
        for (size_t n = 0; n < n_if; ++n) {
            const float r = zr[n], i = zi[n];
            const double power = double(r) * r + double(i) * i;
            level += level_alpha * (power - level);
            float y = 0;
            switch (config.mode) {
            case DSP_DEMOD_AM:
                y = dc_block(std::sqrt(float(power)));
                break;
            case DSP_DEMOD_USB:
            case DSP_DEMOD_LSB:
                y = r;
                break;
            case DSP_DEMOD_CW:
                y = r * float(cw_tone.re) - i * float(cw_tone.im);
                cw_tone.advance();
                break;
            case DSP_DEMOD_NFM:
            case DSP_DEMOD_WFM: {
                // Phase step between samples: arg(z[n] conj(z[n-1])).
                const float pr = r * last_re + i * last_im;
                const float pi = i * last_re - r * last_im;
                last_re = r;
                last_im = i;
                y = dc_block(std::atan2(pi, pr) * fm);
                deemph += deemph_a * (y - deemph);
                y = deemph;
                break;
            }
            }
            audio_if[n] = y;
        }
        const double level_db = 10 * std::log10(level + 1e-20);
        if (config.squelch_db > -200) {
            if (squelch_open && level_db < config.squelch_db - 3) squelch_open = false;
            else if (!squelch_open && level_db >= config.squelch_db) squelch_open = true;
        } else {
            squelch_open = true;
        }

        // 6. To the audio rate, through the audio low-pass.
        to_audio->run<false>(audio_if.data(), nullptr, n_if, audio_out, unused);

        // 7. Gain (AGC or fixed) and squelch.
        const bool fm_mode = config.mode == DSP_DEMOD_NFM || config.mode == DSP_DEMOD_WFM;
        const float fixed = fm_mode ? 0.7f : float(std::pow(10.0, config.manual_gain_db / 20));
        const double fs = config.audio_rate;
        const float attack = float(1 - std::exp(-1.0 / (0.002 * fs)));
        const float decay = float(1 - std::exp(-1.0 / ((config.agc == DSP_DEMOD_AGC_FAST ? 0.1 : 1.0) * fs)));
        const bool agc = config.agc != DSP_DEMOD_AGC_OFF && !fm_mode;
        const float target = 0.3f, max_gain = 1e5f;
        const float mute_step = float(1.0 / (0.005 * fs));
        const float mute_target = squelch_open ? 1.0f : 0.0f;
        const size_t produced = std::min(audio_out.size(), capacity);
        for (size_t n = 0; n < produced; ++n) {
            float x = audio_out[n];
            float gain = fixed;
            if (agc) {
                const float magnitude = std::fabs(x);
                agc_env += (magnitude > agc_env ? attack : decay) * (magnitude - agc_env);
                gain = std::min(target / std::max(agc_env, 1e-9f), max_gain);
            }
            if (mute_gain < mute_target) mute_gain = std::min(mute_target, mute_gain + mute_step);
            else if (mute_gain > mute_target) mute_gain = std::max(mute_target, mute_gain - mute_step);
            x *= gain * mute_gain;
            out[n] = std::clamp(x, -1.0f, 1.0f);
        }
        return produced;
    }
};

extern "C" {

void dsp_demod_default_config(dsp_demod_mode mode, double input_rate, dsp_demod_config *config) {
    if (!config) return;
    dsp_demod_config c{};
    c.mode = mode;
    c.input_rate = input_rate;
    c.offset_hz = 0;
    switch (mode) {
    case DSP_DEMOD_AM: c.bandwidth_hz = 8000; break;
    case DSP_DEMOD_USB:
    case DSP_DEMOD_LSB: c.bandwidth_hz = 2700; break;
    case DSP_DEMOD_CW: c.bandwidth_hz = 500; break;
    case DSP_DEMOD_NFM: c.bandwidth_hz = 12500; break;
    case DSP_DEMOD_WFM: c.bandwidth_hz = 180000; break;
    }
    c.cw_pitch_hz = 700;
    c.audio_rate = 48000;
    c.agc = DSP_DEMOD_AGC_SLOW;
    c.manual_gain_db = 60;
    c.squelch_db = -300;
    c.deemphasis_us = mode == DSP_DEMOD_WFM ? 75 : 0;
    *config = c;
}

dsp_demod *dsp_demod_create(const dsp_demod_config *config) {
    if (!config || !usable(*config)) return nullptr;
    auto *demod = new (std::nothrow) dsp_demod();
    if (!demod) return nullptr;
    demod->config = *config;
    demod->build_chain();
    demod->set_offset();
    return demod;
}

void dsp_demod_destroy(dsp_demod *demod) { delete demod; }

int dsp_demod_configure(dsp_demod *demod, const dsp_demod_config *config) {
    if (!demod || !config || !usable(*config)) return -1;
    const dsp_demod_config old = demod->config;
    demod->config = *config;
    if (old.mode != config->mode || old.input_rate != config->input_rate || old.audio_rate != config->audio_rate) {
        demod->build_chain();
    } else if (old.bandwidth_hz != config->bandwidth_hz || old.cw_pitch_hz != config->cw_pitch_hz ||
               old.deemphasis_us != config->deemphasis_us) {
        demod->build_channel();
        demod->channel.reset();
        demod->to_audio->reset();
    }
    if (old.offset_hz != config->offset_hz || old.input_rate != config->input_rate) demod->set_offset();
    return 0;
}

void dsp_demod_reset(dsp_demod *demod) {
    if (demod) demod->reset_state();
}

double dsp_demod_if_rate(const dsp_demod *demod) { return demod ? demod->if_rate : 0; }

size_t dsp_demod_max_output(const dsp_demod *demod, size_t count) {
    if (!demod) return 0;
    return size_t(double(count) * demod->config.audio_rate / demod->config.input_rate) + 64;
}

size_t dsp_demod_process(dsp_demod *demod, const float *iq, size_t count, float *audio, size_t capacity) {
    if (!demod || !iq || !audio || count == 0) return 0;
    return demod->process(iq, count, audio, capacity);
}

double dsp_demod_level_db(const dsp_demod *demod) {
    return demod ? 10 * std::log10(demod->level + 1e-20) : -200;
}

int dsp_demod_squelch_open(const dsp_demod *demod) { return demod && demod->squelch_open ? 1 : 0; }

}  // extern "C"
