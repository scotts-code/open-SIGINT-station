// open-SIGINT-station: C++ DSP core.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#include "dsp_selcal.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <new>
#include <utility>
#include <vector>

namespace {

const double kPi = 3.14159265358979323846;

/// A carrier seen in several pieces.
struct Sighting {
    double sum = 0;     // of its frequency, weighted
    double weight = 0;
    double score = 0;
    int pieces = 0;
    int last = -1;

    double hz() const { return sum / weight; }
};

/// Mean noise near each bin: medians of blocks about 400 Hz wide.
std::vector<float> noise_floor(const std::vector<float> &power, int block) {
    std::vector<float> out;
    std::vector<float> part;
    for (size_t i = 0; i < power.size(); i += block) {
        part.assign(power.begin() + i, power.begin() + std::min(power.size(), i + block));
        std::nth_element(part.begin(), part.begin() + part.size() / 2, part.end());
        // The median of noise power is ln 2 of its mean.
        out.push_back(std::max(part[part.size() / 2] / 0.693f, 1e-30f));
    }
    return out;
}

}  // namespace

int dsp_selcal_spectra(dsp_fft *fft, const float *iq, int count, const float *window, int size, int hop, int lowest, int bins,
                       float *power) {
    const int n = dsp_fft_size(fft);
    if (size > n || hop < 1) return 0;
    try {
        std::vector<float> in(2 * static_cast<size_t>(n)), out(2 * static_cast<size_t>(n));
        int pieces = 0;
        for (int start = 0; start + size <= count; start += hop, ++pieces) {
            const float *x = iq + 2 * static_cast<size_t>(start);
            for (int k = 0; k < size; ++k) {
                in[2 * k] = x[2 * k] * window[k];
                in[2 * k + 1] = x[2 * k + 1] * window[k];
            }
            dsp_fft_forward(fft, in.data(), out.data());
            float *row = power + static_cast<size_t>(pieces) * bins;
            for (int b = 0; b < bins; ++b) {
                const int i = ((lowest + b) % n + n) % n;
                row[b] = out[2 * i] * out[2 * i] + out[2 * i + 1] * out[2 * i + 1];
            }
        }
        return pieces;
    } catch (const std::bad_alloc &) {
        return 0;
    }
}

struct dsp_selcal_band {
    double rate = 0, bin = 0;
    int size = 0, hop = 0, n = 0;
    /// Bins searched for carriers, and bins kept: these reach further up, to the tones.
    int first = 0, last = 0, from = 0, bins = 0;
    int pieces = 0;
    /// `bins` complex values a piece. Piece p starts at sample (p - 1) * hop.
    std::vector<float> spectra;
    /// Size of the inverse transform for one carrier, and the samples of its signal.
    int m = 0, length = 0;
    dsp_fft *inverse = nullptr;

    ~dsp_selcal_band() { dsp_fft_destroy(inverse); }
};

dsp_selcal_band *dsp_selcal_band_create(const float *iq, int count, double rate, double lo, double hi) {
    // Half a second at a time: the lines stand out, and each pair of tones
    // fills at least one piece.
    const int hop = static_cast<int>(0.25 * rate), size = 2 * hop;
    int n = 16;
    while (n < size) n *= 2;
    if (size < 16 || count < size || !dsp_fft_size_supported(n)) return nullptr;
    dsp_fft *fft = nullptr;
    dsp_selcal_band *band = nullptr;
    try {
        band = new dsp_selcal_band;
        band->rate = rate;
        band->bin = rate / n;
        band->n = n;
        band->size = size;
        band->hop = hop;
        band->first = std::max(-n / 2, static_cast<int>(std::ceil(lo / band->bin)));
        band->last = std::min(n / 2 - 1, static_cast<int>(std::floor(hi / band->bin)));
        band->from = std::max(-n / 2, band->first - static_cast<int>(600 / band->bin));
        band->bins = std::min(n / 2 - 1, band->last + static_cast<int>(2200 / band->bin)) - band->from + 1;
        if (band->last - band->first < 2) {
            delete band;
            return nullptr;
        }
        band->m = n;
        while (band->m / 2 * band->bin > 5200) band->m /= 2;
        band->length = static_cast<int>(static_cast<int64_t>(count) * band->m / n);
        band->inverse = dsp_fft_create(band->m);
        fft = dsp_fft_create(n);
        std::vector<float> window(size), in(2 * static_cast<size_t>(n)), out(2 * static_cast<size_t>(n));
        // Half overlapped, these windows add up to 1 everywhere.
        for (int k = 0; k < size; ++k) window[k] = static_cast<float>(0.5 - 0.5 * std::cos(2 * kPi * (k + 0.5) / size));
        // One piece more at each end, for the window's slopes.
        band->pieces = (count + hop - 1) / hop + 1;
        band->spectra.resize(2 * static_cast<size_t>(band->bins) * band->pieces);
        if (fft == nullptr || band->inverse == nullptr) throw std::bad_alloc();
        for (int p = 0; p < band->pieces; ++p) {
            const int start = (p - 1) * hop;
            for (int k = 0; k < size; ++k) {
                const int i = start + k;
                const bool held = i >= 0 && i < count;
                in[2 * k] = held ? iq[2 * static_cast<size_t>(i)] * window[k] : 0;
                in[2 * k + 1] = held ? iq[2 * static_cast<size_t>(i) + 1] * window[k] : 0;
            }
            dsp_fft_forward(fft, in.data(), out.data());
            float *row = band->spectra.data() + 2 * static_cast<size_t>(band->bins) * p;
            for (int b = 0; b < band->bins; ++b) {
                const int i = ((band->from + b) % n + n) % n;
                row[2 * b] = out[2 * i];
                row[2 * b + 1] = out[2 * i + 1];
            }
        }
    } catch (const std::bad_alloc &) {
        delete band;
        band = nullptr;
    }
    dsp_fft_destroy(fft);
    return band;
}

void dsp_selcal_band_destroy(dsp_selcal_band *band) { delete band; }

double dsp_selcal_band_rate(const dsp_selcal_band *band) { return band->m * band->bin; }
int dsp_selcal_band_length(const dsp_selcal_band *band) { return band->length; }

double dsp_selcal_band_extract(dsp_selcal_band *band, double hz, float *out) {
    const int m = band->m, middle = static_cast<int>(std::lround(hz / band->bin));
    std::fill(out, out + 2 * static_cast<size_t>(band->length), 0.0f);
    const double ratio = static_cast<double>(m) / band->n;
    const double pass = 1300, edge = 200;
    const int reach = std::min(m / 2 - 1, static_cast<int>((pass + edge) / band->bin));
    try {
        std::vector<float> in(2 * static_cast<size_t>(m)), back(2 * static_cast<size_t>(m));
        for (int p = 0; p < band->pieces; ++p) {
            const double start = static_cast<double>(p - 1) * band->hop * ratio;
            const int whole = static_cast<int>(std::floor(start));
            const double part = start - whole;
            // Each piece counts its phase from its own start.
            const double turn = -2 * kPi * std::fmod(static_cast<double>(middle) * (p - 1) * band->hop / band->n, 1.0);
            std::fill(in.begin(), in.end(), 0.0f);
            const float *row = band->spectra.data() + 2 * static_cast<size_t>(band->bins) * p;
            for (int k = -reach; k <= reach; ++k) {
                const int b = middle + k - band->from;
                if (b < 0 || b >= band->bins) continue;
                const double away = std::fabs(k * band->bin);
                const double gain = (away <= pass ? 1 : 0.5 + 0.5 * std::cos(kPi * (away - pass) / edge)) / band->n;
                // Later by the part of a sample that the piece starts at.
                const double phase = turn - 2 * kPi * k * part / m;
                const double c = gain * std::cos(phase), s = gain * std::sin(phase);
                const double re = row[2 * b] * c - row[2 * b + 1] * s, im = row[2 * b] * s + row[2 * b + 1] * c;
                // The conjugate in and out makes the transform an inverse one.
                const int i = (k + m) % m;
                in[2 * i] = static_cast<float>(re);
                in[2 * i + 1] = static_cast<float>(-im);
            }
            dsp_fft_forward(band->inverse, in.data(), back.data());
            for (int i = 0; i < m; ++i) {
                const int at = whole + i;
                if (at < 0 || at >= band->length) continue;
                out[2 * at] += back[2 * i];
                out[2 * at + 1] -= back[2 * i + 1];
            }
        }
    } catch (const std::bad_alloc &) {
    }
    return middle * band->bin;
}

int dsp_selcal_band_carriers(const dsp_selcal_band *band, const double *tones, int tone_count, double *out, int most) {
    int found = 0;
    try {
        const double bin = band->bin;
        const int first = band->first, bins = band->last - band->first + 1;
        const int block = std::max(16, static_cast<int>(400 / bin));
        // Where each tone's place starts and ends, in bins above the carrier.
        std::vector<std::pair<int, int>> places;
        for (int t = 0; t < tone_count; ++t) {
            const double reach = std::max(3.0, 0.005 * tones[t]);
            places.emplace_back(static_cast<int>(std::floor((tones[t] - reach) / bin)), static_cast<int>(std::ceil((tones[t] + reach) / bin)));
        }
        std::vector<Sighting> seen;
        std::vector<float> power(bins);
        for (int piece = 0; piece < band->pieces; ++piece) {
            const float *row = band->spectra.data() + 2 * (static_cast<size_t>(band->bins) * piece + (first - band->from));
            for (int b = 0; b < bins; ++b) power[b] = row[2 * b] * row[2 * b] + row[2 * b + 1] * row[2 * b + 1];
            const std::vector<float> noise = noise_floor(power, block);
            for (int c = 1; c + 1 < bins; ++c) {
                const float p = power[c];
                if (p < 10 * noise[c / block] || p < power[c - 1] || p <= power[c + 1]) continue;
                // The second strongest tone over the noise says whether there is a pair.
                float best = 0, second = 0;
                for (const std::pair<int, int> &place : places) {
                    const int a = c + place.first, b = std::min(bins - 1, c + place.second);
                    if (a >= bins) continue;
                    float top = 0;
                    for (int i = std::max(a, 0); i <= b; ++i) top = std::max(top, power[i]);
                    top /= noise[std::min(a, bins - 1) / block];
                    if (top > best) {
                        second = best;
                        best = top;
                    } else if (top > second) {
                        second = top;
                    }
                }
                if (second < 6) continue;
                // The peak between the bins, on a logarithmic parabola.
                const double l = std::log(power[c - 1] + 1e-30), m = std::log(p + 1e-30), r = std::log(power[c + 1] + 1e-30);
                const double bend = l - 2 * m + r;
                const double hz = (first + c + (bend < 0 ? std::min(0.5, std::max(-0.5, 0.5 * (l - r) / bend)) : 0)) * bin;
                Sighting *same = nullptr;
                for (Sighting &s : seen) {
                    if (std::fabs(s.hz() - hz) < 2.5 && (same == nullptr || std::fabs(s.hz() - hz) < std::fabs(same->hz() - hz))) same = &s;
                }
                if (same == nullptr) {
                    seen.emplace_back();
                    same = &seen.back();
                }
                same->sum += p * hz;
                same->weight += p;
                same->score += std::log(second);
                if (same->last != piece) ++same->pieces;
                same->last = piece;
            }
        }
        seen.erase(std::remove_if(seen.begin(), seen.end(), [](const Sighting &s) { return s.pieces < 3; }), seen.end());
        std::sort(seen.begin(), seen.end(), [](const Sighting &a, const Sighting &b) { return a.score > b.score; });
        for (const Sighting &s : seen) {
            if (found >= most) break;
            out[found++] = s.hz();
        }
    } catch (const std::bad_alloc &) {
        found = 0;
    }
    return found;
}
