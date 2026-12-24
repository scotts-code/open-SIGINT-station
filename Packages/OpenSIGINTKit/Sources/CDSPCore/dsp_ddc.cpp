// open-SIGINT-station: streaming channelizer (digital down-converter).
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.

#include "dsp_ddc.h"

#include <algorithm>
#include <cmath>
#include <new>
#include <vector>

#include "dsp_blocks.hpp"

using namespace dsp_blocks;

namespace {

/// Low-pass that keeps one output in `factor`, on a complex stream.
struct DecimatingFIR {
    std::vector<float> taps;
    int factor = 1;
    Split history;
    size_t phase = 0;  // first history index of the next output

    DecimatingFIR() = default;
    DecimatingFIR(const std::vector<double> &h, int factor_) : factor(std::max(1, factor_)) {
        taps.assign(h.begin(), h.end());
        reset();
    }

    void reset() {
        history.clear();
        history.re.assign(taps.empty() ? 0 : taps.size() - 1, 0.0f);
        history.im.assign(taps.empty() ? 0 : taps.size() - 1, 0.0f);
        phase = 0;
    }

    void process(const Split &in, Split &out) {
        history.append(in.re.data(), in.im.data(), in.size());
        out.clear();
        const size_t length = taps.size();
        const float *xr = history.re.data();
        const float *xi = history.im.data();
        const float *h = taps.data();
        size_t s = phase;
        for (; s + length <= history.size(); s += size_t(factor)) {
            float ar = 0, ai = 0;
            for (size_t k = 0; k < length; ++k) {
                ar += h[k] * xr[s + k];
                ai += h[k] * xi[s + k];
            }
            out.re.push_back(ar);
            out.im.push_back(ai);
        }
        history.drop_front(s);
        phase = 0;
    }
};

}  // namespace

struct dsp_ddc {
    dsp_ddc_config config{};
    int decimation = 1;
    double delay = 0;
    Rotator mixer;
    std::vector<HalfBand> halfbands;
    DecimatingFIR last;
    Split a, b;

    bool build() {
        const double fs = config.input_rate;
        const double bw = std::min(config.bandwidth_hz, fs);
        int d = config.decimation;
        if (d <= 0) d = dsp_ddc_preferred_decimation(fs, bw, 2.5 * bw);
        decimation = d;
        // Half-bands while the decimation left is even and the band stays
        // well inside the lower half (at least 3x the width).
        const double keep = 0.6 * bw;  // half the band plus its transition
        double rate = fs;
        int left = d;
        double scale = 1;  // input samples per sample at this stage
        delay = 0;
        halfbands.clear();
        while (left % 2 == 0 && rate >= 3 * bw && keep / rate <= 0.2) {
            halfbands.emplace_back(keep / rate);
            delay += scale * (halfbands.back().length - 1) / 2.0;
            rate /= 2;
            left /= 2;
            scale *= 2;
        }
        // The last filter: the band edges, and the rest of the decimation.
        const double transition = 0.2 * bw;
        const double cutoff = std::min(0.5 * rate, 0.5 * bw + 0.5 * transition);
        int length = kaiser_length(transition / rate, 4095);
        if (bw >= fs * 0.999 && left == 1) length = 1;
        std::vector<double> h = length == 1 ? std::vector<double>{1.0} : lowpass(length, cutoff / rate);
        last = DecimatingFIR(h, left);
        delay += scale * (length - 1) / 2.0;
        mixer = Rotator();
        mixer.set(-config.offset_hz, fs);
        return true;
    }

    size_t process(const float *iq, size_t count, float *out, size_t capacity) {
        a.re.resize(count);
        a.im.resize(count);
        for (size_t n = 0; n < count; ++n) {
            const float x = iq[2 * n], y = iq[2 * n + 1];
            const float c = float(mixer.re), s = float(mixer.im);
            a.re[n] = x * c - y * s;
            a.im[n] = x * s + y * c;
            mixer.advance();
        }
        Split *in = &a, *next = &b;
        for (auto &h : halfbands) {
            h.process(*in, *next);
            std::swap(in, next);
        }
        last.process(*in, *next);
        std::swap(in, next);
        const size_t n_out = std::min(in->size(), capacity);
        for (size_t n = 0; n < n_out; ++n) {
            out[2 * n] = in->re[n];
            out[2 * n + 1] = in->im[n];
        }
        return n_out;
    }
};

extern "C" dsp_ddc *dsp_ddc_create(const dsp_ddc_config *config) {
    if (!config || !(config->input_rate > 0) || !(config->bandwidth_hz > 0) || !std::isfinite(config->offset_hz)) return nullptr;
    auto *ddc = new (std::nothrow) dsp_ddc();
    if (!ddc) return nullptr;
    ddc->config = *config;
    try {
        ddc->build();
    } catch (...) {
        delete ddc;
        return nullptr;
    }
    return ddc;
}

extern "C" int dsp_ddc_preferred_decimation(double input_rate, double bandwidth_hz, double minimum_rate) {
    if (!(input_rate > 0) || !(bandwidth_hz > 0)) return 1;
    const double bw = std::min(bandwidth_hz, input_rate);
    const int most = std::max(1, int(std::floor(input_rate / std::max(minimum_rate, 1e-9))));
    // As many half-band stages as the band allows (the rate before each at
    // least 3x the width), then the rest as a multiple of them.
    int power = 1;
    while (power * 2 <= most && input_rate / power >= 3 * bw) power *= 2;
    return power * (most / power);
}

extern "C" void dsp_ddc_destroy(dsp_ddc *ddc) { delete ddc; }

extern "C" void dsp_ddc_set_offset(dsp_ddc *ddc, double offset_hz) {
    if (!ddc || !std::isfinite(offset_hz)) return;
    ddc->config.offset_hz = offset_hz;
    ddc->mixer.set(-offset_hz, ddc->config.input_rate);
}

extern "C" void dsp_ddc_reset(dsp_ddc *ddc) {
    if (!ddc) return;
    for (auto &h : ddc->halfbands) h.reset();
    ddc->last.reset();
    ddc->mixer.re = 1;
    ddc->mixer.im = 0;
}

extern "C" int dsp_ddc_decimation(const dsp_ddc *ddc) { return ddc ? ddc->decimation : 0; }
extern "C" double dsp_ddc_output_rate(const dsp_ddc *ddc) { return ddc ? ddc->config.input_rate / ddc->decimation : 0; }
extern "C" double dsp_ddc_delay(const dsp_ddc *ddc) { return ddc ? ddc->delay : 0; }
extern "C" int dsp_ddc_halfbands(const dsp_ddc *ddc) { return ddc ? int(ddc->halfbands.size()) : 0; }
extern "C" int dsp_ddc_taps(const dsp_ddc *ddc) { return ddc ? int(ddc->last.taps.size()) : 0; }

extern "C" size_t dsp_ddc_max_output(const dsp_ddc *ddc, size_t count) {
    if (!ddc) return 0;
    return count / size_t(ddc->decimation) + 2;
}

extern "C" size_t dsp_ddc_process(dsp_ddc *ddc, const float *iq, size_t count, float *out, size_t capacity) {
    if (!ddc || !iq || !out || count == 0) return 0;
    try {
        return ddc->process(iq, count, out, capacity);
    } catch (...) {
        return 0;
    }
}
