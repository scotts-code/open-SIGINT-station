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

#include "dsp_blocks.hpp"

namespace {

using namespace dsp_blocks;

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
