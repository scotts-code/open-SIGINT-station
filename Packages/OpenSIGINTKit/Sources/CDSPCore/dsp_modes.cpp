// open-SIGINT-station: C++ DSP core, Mode S and ADS-B frames at 1090 MHz.
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.

#include "dsp_modes.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <unordered_set>
#include <vector>

namespace {

constexpr double pi = 3.14159265358979323846;
constexpr double half_bit = 0.5e-6;
/// Half-bit slots of the preamble's pulses, and of its gaps. The slots right
/// after a pulse are left out: a band-limited pulse spills into them.
constexpr int pulses[] = {0, 2, 7, 9};
constexpr int gaps[] = {4, 5, 11, 12, 13, 14};
constexpr int data_slot = 16;
constexpr int slots = data_slot + 2 * 112;
/// How far the pulses must stand above the gaps, as a power ratio.
constexpr float preamble_ratio = 2.5f;
constexpr int taps_per_phase = 16;
/// Lower quartile of noise power over its mean, for noise 2 MHz wide
/// averaged like this (simulated).
constexpr float quartile = 0.42f;

/// The generator polynomial of the Mode S parity, 25 bits without its top one.
constexpr uint32_t polynomial = 0xFFF409;

std::array<uint32_t, 256> make_table() {
    std::array<uint32_t, 256> table{};
    for (uint32_t i = 0; i < 256; ++i) {
        uint32_t c = i << 16;
        for (int k = 0; k < 8; ++k) c = (c & 0x800000) ? ((c << 1) ^ polynomial) : (c << 1);
        table[i] = c & 0xFFFFFF;
    }
    return table;
}

uint32_t parity(const uint8_t *bytes, int length) {
    static const std::array<uint32_t, 256> table = make_table();
    uint32_t c = 0;
    for (int i = 0; i < length - 3; ++i) c = ((c << 8) & 0xFFFFFF) ^ table[((c >> 16) ^ bytes[i]) & 0xFF];
    return c ^ (uint32_t(bytes[length - 3]) << 16 | uint32_t(bytes[length - 2]) << 8 | bytes[length - 1]);
}

/// Which single wrong bit of a 112-bit frame gives this parity, or -1.
int wrong_bit(uint32_t remainder) {
    static const std::array<uint32_t, 112> syndromes = [] {
        std::array<uint32_t, 112> s{};
        for (int bit = 0; bit < 112; ++bit) {
            uint8_t frame[14] = {};
            frame[bit / 8] = uint8_t(0x80 >> (bit % 8));
            s[size_t(bit)] = parity(frame, 14);
        }
        return s;
    }();
    for (int bit = 0; bit < 112; ++bit)
        if (syndromes[size_t(bit)] == remainder) return bit;
    return -1;
}

uint32_t announced(const uint8_t *b) { return uint32_t(b[1]) << 16 | uint32_t(b[2]) << 8 | b[3]; }

/// Interpolates by a whole number and gives the power, averaged over three
/// quarters of half a bit: a filtered pulse has little left at its ends.
class Power {
public:
    Power(double rate) : factor(std::max(1, int(std::ceil(7.9e6 / rate)))), fine_rate(rate * factor) {
        width = std::max(1, int(std::lround(0.75 * half_bit * fine_rate)));
        if (factor == 1) return;
        taps.resize(size_t(factor * taps_per_phase));
        for (int p = 0; p < factor; ++p) {
            double sum = 0;
            for (int k = 0; k < taps_per_phase; ++k) {
                // The tap for input sample k - (taps/2 - 1) at p / factor.
                const double x = double(k - (taps_per_phase / 2 - 1)) - double(p) / factor;
                const double w = std::pow(std::cos(pi * x / (taps_per_phase + 1)), 2);
                const double v = (std::abs(x) < 1e-12 ? 1.0 : std::sin(pi * x) / (pi * x)) * w;
                taps[size_t(p * taps_per_phase + k)] = float(v);
                sum += v;
            }
            for (int k = 0; k < taps_per_phase; ++k) taps[size_t(p * taps_per_phase + k)] /= float(sum);
        }
    }

    const int factor;
    const double fine_rate;
    int width = 1;

    /// Power from input sample `from` on, `length` input samples; samples
    /// outside the input count as nothing.
    void run(const float *iq, size_t count, long from, size_t length, float dc_i, float dc_q, std::vector<float> &out) {
        const size_t before = taps_per_phase / 2 - 1;
        const size_t n = length + taps_per_phase;
        re.assign(n, 0.0f);
        im.assign(n, 0.0f);
        for (size_t k = 0; k < n; ++k) {
            const long s = from + long(k) - long(before);
            if (s < 0 || s >= long(count)) continue;
            re[k] = iq[2 * s] - dc_i;
            im[k] = iq[2 * s + 1] - dc_q;
        }
        raw.resize(length * size_t(factor));
        if (factor == 1) {
            for (size_t k = 0; k < length; ++k) raw[k] = re[k + before] * re[k + before] + im[k + before] * im[k + before];
        } else {
            for (int p = 0; p < factor; ++p) {
                const float *h = &taps[size_t(p * taps_per_phase)];
                // Tap by tap over the whole stretch, which compilers vectorize.
                sum_re.assign(length, 0.0f);
                sum_im.assign(length, 0.0f);
                for (int t = 0; t < taps_per_phase; ++t) {
                    const float c = h[t];
                    const float *xr = &re[size_t(t)], *xi = &im[size_t(t)];
                    float *yr = sum_re.data(), *yi = sum_im.data();
                    for (size_t k = 0; k < length; ++k) yr[k] += c * xr[k];
                    for (size_t k = 0; k < length; ++k) yi[k] += c * xi[k];
                }
                for (size_t k = 0; k < length; ++k) raw[k * size_t(factor) + size_t(p)] = sum_re[k] * sum_re[k] + sum_im[k] * sum_im[k];
            }
        }
        const size_t w = size_t(width);
        out.assign(raw.size(), 0.0f);
        const float scale = 1.0f / float(width);
        if (raw.size() < w) return;
        const size_t whole = raw.size() - w + 1;
        for (size_t j = 0; j < w; ++j)
            for (size_t k = 0; k < whole; ++k) out[k] += scale * raw[k + j];
    }

private:
    std::vector<float> taps, re, im, sum_re, sum_im, raw;
};

}  // namespace

extern "C" uint32_t dsp_modes_parity(const uint8_t *bytes, int length) {
    return bytes && length > 3 ? parity(bytes, length) : 0;
}

extern "C" size_t dsp_modes_find(const float *iq, size_t count, double sample_rate, const uint32_t *known, size_t known_count,
                                 dsp_modes_frame *frames, size_t capacity, size_t *preambles) {
    if (preambles) *preambles = 0;
    if (!iq || !frames || capacity == 0 || !(sample_rate >= DSP_MODES_MINIMUM_RATE)) return 0;
    try {
        std::unordered_set<uint32_t> addresses(known, known + (known ? known_count : 0));
        Power power(sample_rate);
        const double per_slot = half_bit * power.fine_rate;
        std::array<int, slots> at{};
        for (int s = 0; s < slots; ++s) at[size_t(s)] = int(std::lround(s * per_slot));
        // One bit's start moments to try: up to a quarter of a bit either way.
        const int spread = std::max(1, int(std::lround(0.25e-6 * power.fine_rate)));

        // The receiver's own spike at the center.
        double sum_i = 0, sum_q = 0;
        for (size_t n = 0; n < count; ++n) {
            sum_i += iq[2 * n];
            sum_q += iq[2 * n + 1];
        }
        const float dc_i = count ? float(sum_i / double(count)) : 0, dc_q = count ? float(sum_q / double(count)) : 0;

        const size_t step = 1 << 16;
        // A whole frame after the last start looked at, and the search around it.
        const size_t tail = size_t(std::ceil((slots + 4) * half_bit * sample_rate)) + 2;
        std::vector<float> p, sorted, score;
        size_t found = 0, seen = 0;
        long free_from = 0;  // first fine sample not inside a frame already read
        for (size_t base = 0; base < count; base += step) {
            // `margin` input samples before, for the search around a start.
            const size_t margin = size_t(spread) + 1;
            const size_t starts = std::min(step, count - base);
            power.run(iq, count, long(base) - long(margin), margin + starts + tail, dc_i, dc_q, p);
            const long offset = (long(base) - long(margin)) * power.factor;
            const size_t first = margin * size_t(power.factor), last = first + starts * size_t(power.factor);

            // The band with nothing in it: the lower quartile of the power.
            sorted.clear();
            for (size_t k = first; k < last; k += 37) sorted.push_back(p[k]);
            const size_t quarter = sorted.size() / 4;
            std::nth_element(sorted.begin(), sorted.begin() + long(quarter), sorted.end());
            const float noise = std::max(sorted[quarter] / quartile, 1e-20f);

            score.assign(last + size_t(spread) + 1, 0.0f);
            for (size_t k = first - size_t(spread); k < score.size(); ++k) {
                const float high = p[k + size_t(at[0])] + p[k + size_t(at[2])] + p[k + size_t(at[7])] + p[k + size_t(at[9])];
                float low = 0;
                for (int g : gaps) low += p[k + size_t(at[size_t(g)])];
                const float mean_high = high * 0.25f, mean_low = low / float(std::size(gaps));
                score[k] = mean_high > preamble_ratio * mean_low ? mean_high - mean_low : 0.0f;
            }
            for (size_t k = first; k < last && found < capacity; ++k) {
                const float s = score[k];
                if (s <= noise) continue;
                if (offset + long(k) < free_from) continue;
                bool top = true;
                for (int d = 1; d <= spread && top; ++d) top = score[k - size_t(d)] < s && score[k + size_t(d)] <= s;
                if (!top) continue;
                // Every pulse must be there, not only their sum.
                bool all = true;
                for (int q : pulses) all = all && p[k + size_t(at[size_t(q)])] > 0.25f * s;
                if (!all) continue;
                ++seen;

                dsp_modes_frame best{};
                bool ok = false;
                for (int pass = 0; pass < 2 && !ok; ++pass) {  // intact, then one bit put right
                    for (int t = 0; t <= 2 * spread && !ok; ++t) {
                        // 0, 1, -1, 2, -2, ...
                        const int shift = (t % 2 ? 1 : -1) * ((t + 1) / 2);
                        const float *x = &p[size_t(long(k) + shift)];
                        uint8_t b[14] = {};
                        float level = 0, contrast = 0;
                        int bits = 112;
                        for (int i = 0; i < bits; ++i) {
                            const float early = x[at[size_t(data_slot + 2 * i)]], late = x[at[size_t(data_slot + 2 * i + 1)]];
                            if (early > late) b[i / 8] = uint8_t(b[i / 8] | (0x80 >> (i % 8)));
                            level += std::max(early, late);
                            contrast += std::abs(early - late) / (early + late + 1e-30f);
                            if (i == 4 && !(b[0] & 0x80)) bits = 56;
                        }
                        const int format = b[0] >> 3, length = bits / 8;
                        const uint32_t rest = parity(b, length);
                        uint32_t address = 0;
                        int corrected = 0;
                        if (pass == 1) {
                            if (format != 17 && format != 18) continue;
                            const int wrong = wrong_bit(rest);
                            if (wrong < 5) continue;
                            b[wrong / 8] = uint8_t(b[wrong / 8] ^ (0x80 >> (wrong % 8)));
                            address = announced(b);
                            // One frame in 150,000 of pure noise gets here, so only for aircraft already heard.
                            if (!addresses.count(address)) continue;
                            corrected = 1;
                        } else if (format == 17 || format == 18) {
                            if (rest != 0) continue;
                            address = announced(b);
                        } else if (format == 11) {
                            address = announced(b);
                            if (rest != 0 && ((rest & ~uint32_t(0x7F)) || !addresses.count(address))) continue;
                        } else if (format == 0 || format == 4 || format == 5 || format == 16 || format == 20 || format == 21) {
                            // Noise reads as evenly matched halves.
                            if (contrast < 0.4f * float(bits) || !addresses.count(rest)) continue;
                            address = rest;
                        } else {
                            continue;
                        }
                        if (address == 0) continue;
                        best.start = double(offset + long(k) + shift) / power.factor;
                        best.length = length;
                        std::memcpy(best.bytes, b, sizeof b);
                        best.address = address;
                        best.corrected = corrected;
                        best.signal_power = std::max(level / float(bits) - noise, 0.0f);
                        best.noise_power = noise;
                        ok = true;
                    }
                }
                if (!ok) continue;
                const int format = best.bytes[0] >> 3;
                if (!best.corrected && (format == 11 || format == 17)) addresses.insert(best.address);
                if (format == 18 && !best.corrected) addresses.insert(best.address);
                free_from = offset + long(k) + long((data_slot + 16 * best.length) * per_slot);
                frames[found++] = best;
            }
            if (found >= capacity) break;
        }
        if (preambles) *preambles = seen;
        return found;
    } catch (...) {
        return 0;
    }
}
