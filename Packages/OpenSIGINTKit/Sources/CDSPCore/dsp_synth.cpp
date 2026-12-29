// open-SIGINT-station: C++ DSP core, samples for the simulated receiver.
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.

#include "dsp_synth.h"

#include <cmath>

namespace {

constexpr double kTwoPi = 6.283185307179586476925286766559;

/// Uniform in (0, 1], never 0, so its logarithm is finite.
inline double next_unit(uint64_t &state) {
    state += 0x9E3779B97F4A7C15u;
    uint64_t z = state;
    z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9u;
    z = (z ^ (z >> 27)) * 0x94D049BB133111EBu;
    z ^= z >> 31;
    return (static_cast<double>(z >> 11) + 1) / 9007199254740992.0;
}

} // namespace

extern "C" void dsp_synth_noise(uint64_t *state, double sigma, float *iq, size_t count_complex) {
    uint64_t s = *state;
    for (size_t n = 0; n < count_complex; ++n) {
        const double radius = std::sqrt(-2 * std::log(next_unit(s)));
        const double angle = kTwoPi * next_unit(s);
        iq[2 * n] = static_cast<float>(radius * std::cos(angle) * sigma);
        iq[2 * n + 1] = static_cast<float>(radius * std::sin(angle) * sigma);
    }
    *state = s;
}

extern "C" void dsp_synth_add(const dsp_synth_emitter *emitter, double sample_rate, int64_t start, double *phase,
                              float *iq, size_t count_complex) {
    const dsp_synth_emitter e = *emitter;
    double p = *phase;
    for (size_t n = 0; n < count_complex; ++n) {
        double frequency = e.offset_hz;
        bool on = true;
        if (e.period_seconds > 0) {
            const double t = static_cast<double>(start + static_cast<int64_t>(n)) / sample_rate;
            const double into = std::fmod(t, e.period_seconds);
            if (e.sweep_hz > 0) {
                frequency += e.sweep_hz * (into / e.period_seconds - 0.5);
            } else {
                on = into < e.on_seconds;
            }
        }
        if (on && std::fabs(frequency) < sample_rate / 2) {
            const double angle = kTwoPi * p;
            iq[2 * n] += static_cast<float>(e.amplitude * std::cos(angle));
            iq[2 * n + 1] += static_cast<float>(e.amplitude * std::sin(angle));
        }
        p += frequency / sample_rate;
        p -= std::floor(p);
    }
    *phase = p;
}
