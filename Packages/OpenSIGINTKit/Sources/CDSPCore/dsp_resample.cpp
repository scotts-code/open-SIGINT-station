// open-SIGINT-station: streaming resampler.
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.

#include "dsp_resample.h"

#include <algorithm>
#include <cmath>
#include <vector>

#include "dsp_blocks.hpp"

struct dsp_resampler {
    dsp_blocks::Resampler core;
    std::vector<float> in_re, in_im, out_re, out_im;

    dsp_resampler(double in_rate, double out_rate, double cutoff) : core(in_rate, out_rate, cutoff, true) {}
};

extern "C" dsp_resampler *dsp_resampler_create(double input_rate, double output_rate, double cutoff_hz) {
    if (!(input_rate > 0) || !(output_rate > 0) || !(cutoff_hz > 0)) return nullptr;
    if (!std::isfinite(input_rate) || !std::isfinite(output_rate)) return nullptr;
    try {
        return new dsp_resampler(input_rate, output_rate, cutoff_hz);
    } catch (...) {
        return nullptr;
    }
}

extern "C" void dsp_resampler_destroy(dsp_resampler *resampler) { delete resampler; }

extern "C" size_t dsp_resampler_max_output(const dsp_resampler *resampler, size_t count) {
    if (!resampler) return 0;
    return size_t(std::ceil(double(count) / resampler->core.step)) + 2;
}

extern "C" size_t dsp_resampler_process(dsp_resampler *resampler, const float *in, size_t count, float *out, size_t capacity) {
    if (!resampler || !in || !out || count == 0) return 0;
    try {
        auto &r = *resampler;
        r.in_re.resize(count);
        r.in_im.resize(count);
        for (size_t k = 0; k < count; ++k) {
            r.in_re[k] = in[2 * k];
            r.in_im[k] = in[2 * k + 1];
        }
        r.core.run<true>(r.in_re.data(), r.in_im.data(), count, r.out_re, r.out_im);
        const size_t n = std::min(capacity, r.out_re.size());
        for (size_t k = 0; k < n; ++k) {
            out[2 * k] = r.out_re[k];
            out[2 * k + 1] = r.out_im[k];
        }
        return n;
    } catch (...) {
        return 0;
    }
}
