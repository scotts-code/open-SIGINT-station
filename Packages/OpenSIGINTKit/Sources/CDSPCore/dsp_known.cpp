// open-SIGINT-station: C++ DSP core.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#include "dsp_known.h"

#include <algorithm>
#include <cmath>
#include <vector>

int dsp_known_search(const float *iq, int count, const unsigned char *pattern, const int *positions, int pattern_blocks,
                     int block_length, int alternatives, int period, const double *frequencies, int frequency_count,
                     double noise, dsp_known_match *out) {
    if (!iq || !pattern || !positions || !frequencies || !out) return 0;
    if (pattern_blocks < 1 || block_length < 1 || alternatives < 1 || period < 0 || frequency_count < 1) return 0;
    int reach = 0;
    for (int b = 0; b < pattern_blocks; ++b) {
        if (positions[b] < 0) return 0;
        reach = std::max(reach, positions[b] + block_length);
    }
    const int needed = 2 * reach - 1;
    if (count < needed || (period > 0 && count < 2 * period)) return 0;

    // Energy up to each sample, counting every second sample.
    std::vector<double> energy(static_cast<size_t>(count) + 2, 0.0);
    for (int i = 0; i < count; ++i) {
        const double re = iq[2 * i], im = iq[2 * i + 1];
        energy[i + 2] = energy[i] + re * re + im * im;
    }

    const double pi = std::acos(-1.0);
    const int starts = period > 0 ? 2 * period : count - needed + 1;
    const int size = pattern_blocks * block_length;
    std::vector<float> re(static_cast<size_t>(size) * alternatives), im(re.size());
    dsp_known_match best = {0.0, 0, 0.0, 0.0};
    double best_score = 0.0;
    for (int f = 0; f < frequency_count; ++f) {
        // The conjugate of each expected symbol at this carrier offset.
        for (int a = 0; a < alternatives; ++a) {
            for (int b = 0; b < pattern_blocks; ++b) {
                for (int k = 0; k < block_length; ++k) {
                    const int i = (a * pattern_blocks + b) * block_length + k;
                    const double angle = pi / 4 * (pattern[i] & 7) + 2 * pi * frequencies[f] * k;
                    re[i] = static_cast<float>(std::cos(angle));
                    im[i] = static_cast<float>(-std::sin(angle));
                }
            }
        }
        for (int start = 0; start < starts; ++start) {
            double matched = 0.0, total = 0.0, squares = 0.0;
            for (int frame = start;; frame += 2 * period) {
                // A repeating frame may begin before the signal does.
                for (int side = 0; side < (period > 0 && frame == start ? 2 : 1); ++side) {
                    const int origin = side == 0 ? frame : frame - 2 * period;
                    for (int b = 0; b < pattern_blocks; ++b) {
                        const int first = origin + 2 * positions[b];
                        const int last = first + 2 * (block_length - 1);
                        if (first < 0 || last >= count) continue;
                        double strongest = 0.0;
                        for (int a = 0; a < alternatives; ++a) {
                            const float *pr = &re[(a * pattern_blocks + b) * block_length];
                            const float *pi_ = &im[(a * pattern_blocks + b) * block_length];
                            float sr = 0.0f, si = 0.0f;
                            for (int k = 0; k < block_length; ++k) {
                                const float xr = iq[2 * (first + 2 * k)], xi = iq[2 * (first + 2 * k) + 1];
                                sr += xr * pr[k] - xi * pi_[k];
                                si += xr * pi_[k] + xi * pr[k];
                            }
                            strongest = std::max(strongest, static_cast<double>(sr) * sr + static_cast<double>(si) * si);
                        }
                        matched += strongest;
                        const double held = (energy[last + 2] - energy[first]) * block_length;
                        total += held;
                        squares += held * held;
                    }
                }
                if (period == 0 || frame + 2 * period >= count) break;
            }
            if (total <= 0.0) continue;
            const double coherence = matched / total;
            const double blocks = total * total / squares;
            const double score = (coherence - noise) * std::sqrt(blocks);
            if (score > best_score) {
                best_score = score;
                best = {coherence, start, frequencies[f], blocks};
            }
        }
    }
    *out = best;
    return 1;
}
