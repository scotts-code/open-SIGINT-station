// open-SIGINT-station: C++ DSP core.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#include "dsp_known.h"

#include <algorithm>
#include <cmath>
#include <vector>

int dsp_known_search(const float *iq, int count, const unsigned char *pattern, const int *positions, int pattern_blocks,
                     int block_length, int alternatives, int period, const double *frequencies, int frequency_count,
                     const double *stretches, int stretch_count, double noise, dsp_known_match *out) {
    if (!iq || !pattern || !positions || !frequencies || !stretches || !out) return 0;
    if (pattern_blocks < 1 || block_length < 1 || alternatives < 1 || period < 0 || frequency_count < 1 || stretch_count < 1) return 0;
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
    std::vector<float> fit(static_cast<size_t>(pattern_blocks) * count);
    dsp_known_match best = {0.0, 0, 0.0, 0.0, 0.0};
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
        // How well each block fits at each sample, once for all starts and
        // clock errors.
        const int span = 2 * (block_length - 1) + 1;
        const int places = count - span + 1;
        for (int b = 0; b < pattern_blocks; ++b) {
            float *row = &fit[static_cast<size_t>(b) * count];
            for (int first = 0; first < places; ++first) {
                float strongest = 0.0f;
                for (int a = 0; a < alternatives; ++a) {
                    const float *pr = &re[(a * pattern_blocks + b) * block_length];
                    const float *pi_ = &im[(a * pattern_blocks + b) * block_length];
                    float sr = 0.0f, si = 0.0f;
                    for (int k = 0; k < block_length; ++k) {
                        const float xr = iq[2 * (first + 2 * k)], xi = iq[2 * (first + 2 * k) + 1];
                        sr += xr * pr[k] - xi * pi_[k];
                        si += xr * pi_[k] + xi * pr[k];
                    }
                    strongest = std::max(strongest, sr * sr + si * si);
                }
                row[first] = strongest;
            }
        }
        for (int s = 0; s < stretch_count; ++s) {
            for (int start = 0; start < starts; ++start) {
                double matched = 0.0, total = 0.0, squares = 0.0;
                // A repeating frame may begin before the signal does.
                for (int frame = period > 0 ? start - 2 * period : start; frame < count; frame += 2 * period) {
                    for (int b = 0; b < pattern_blocks; ++b) {
                        const int nominal = frame + 2 * positions[b];
                        const int first = nominal + static_cast<int>(std::lround(stretches[s] * nominal));
                        if (first < 0 || first >= places) continue;
                        matched += fit[static_cast<size_t>(b) * count + first];
                        const double held = (energy[first + span + 1] - energy[first]) * block_length;
                        total += held;
                        squares += held * held;
                    }
                    if (period == 0) break;
                }
                if (total <= 0.0) continue;
                const double coherence = matched / total;
                const double blocks = total * total / squares;
                const double score = (coherence - noise) * std::sqrt(blocks);
                if (score > best_score) {
                    best_score = score;
                    best = {coherence, start, frequencies[f], stretches[s], blocks};
                }
            }
        }
    }
    *out = best;
    return 1;
}

void dsp_word_repeats(const float *bits, int places, int word, int lag, float *out) {
    if (!bits || !out || word < 1 || lag < 1) return;
    const int all = 3 * word;
    std::vector<float> x(static_cast<size_t>(all));
    for (int place = 0; place < places; ++place) {
        const float *b = bits + 3 * place;
        // Without the mean of each bit place, so that a steady tone, which
        // repeats too, counts for nothing.
        float mean[3] = {0.0f, 0.0f, 0.0f};
        for (int i = 0; i < all; ++i) mean[i % 3] += b[i];
        for (float &m : mean) m /= static_cast<float>(word);
        for (int i = 0; i < all; ++i) x[i] = b[i] - mean[i % 3];
        float product = 0.0f, early = 1e-6f, late = 1e-6f;
        for (int i = 0; i + lag < all; ++i) {
            product += x[i] * x[i + lag];
            early += x[i] * x[i];
            late += x[i + lag] * x[i + lag];
        }
        out[place] = product / std::sqrt(early * late);
    }
}
