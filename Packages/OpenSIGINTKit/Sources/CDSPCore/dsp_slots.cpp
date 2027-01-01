// open-SIGINT-station: C++ DSP core.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#include "dsp_slots.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <complex>
#include <cstdint>
#include <new>
#include <vector>

namespace {

const double kPi = 3.14159265358979323846;

/// Up to 192 bits, enough for the codes used here.
struct Bits {
    std::array<std::uint64_t, 3> w{};
    bool get(int i) const { return (w[i >> 6] >> (i & 63)) & 1; }
    void set(int i) { w[i >> 6] |= std::uint64_t(1) << (i & 63); }
    void flip(int i) { w[i >> 6] ^= std::uint64_t(1) << (i & 63); }
    Bits &operator^=(const Bits &o) {
        for (int k = 0; k < 3; ++k) w[k] ^= o.w[k];
        return *this;
    }
};

typedef std::complex<float> cfloat;
typedef std::complex<double> cdouble;

}  // namespace

// MARK: Error correction

struct dsp_code {
    int bits = 0, payload = 0, payload_start = 0, crc_bits = 0, crc_length = 0;
    unsigned crc_poly = 0, crc_xor = 0;
    /// Bits of each check, and for each bit its places in the message list.
    std::vector<std::vector<int>> check_bits;
    std::vector<int> edge_start;
    std::vector<std::vector<int>> bit_edges;
    int edges = 0;
    /// Codeword of each single payload bit.
    std::vector<Bits> generator;

    unsigned crc(const unsigned char *message) const {
        const unsigned mask = (1u << crc_bits) - 1;
        unsigned r = 0;
        for (int i = 0; i < crc_length + crc_bits; ++i) {
            const unsigned in = i < payload - crc_bits ? message[i] & 1u : 0u;
            const unsigned top = (r >> (crc_bits - 1)) & 1u;
            r = ((r << 1) | in) & mask;
            if (top) r ^= crc_poly;
        }
        return (r ^ crc_xor) & mask;
    }

    bool crc_right(const unsigned char *codeword) const {
        const unsigned char *p = codeword + payload_start;
        unsigned sent = 0;
        bool any = false;
        for (int i = 0; i < payload; ++i) any = any || p[i];
        for (int i = payload - crc_bits; i < payload; ++i) sent = (sent << 1) | p[i];
        return any && sent == crc(p);
    }

    bool holds(const unsigned char *codeword) const {
        for (const auto &row : check_bits) {
            unsigned p = 0;
            for (int b : row) p ^= codeword[b];
            if (p) return false;
        }
        return true;
    }
};

dsp_code *dsp_code_create(const int *check_bits, int checks, int width, int bits, int payload, int payload_start, int crc_bits,
                          unsigned crc_poly, int crc_length, unsigned crc_xor) {
    if (bits > 192 || payload <= crc_bits || crc_bits < 1 || crc_bits > 24 || payload_start + payload > bits) return nullptr;
    auto *code = new (std::nothrow) dsp_code();
    if (!code) return nullptr;
    code->bits = bits;
    code->payload = payload;
    code->payload_start = payload_start;
    code->crc_bits = crc_bits;
    code->crc_length = crc_length;
    code->crc_poly = crc_poly;
    code->crc_xor = crc_xor;
    code->bit_edges.resize(bits);
    std::vector<Bits> rows(checks);
    for (int r = 0; r < checks; ++r) {
        std::vector<int> list;
        code->edge_start.push_back(code->edges);
        for (int k = 0; k < width; ++k) {
            const int b = check_bits[r * width + k];
            if (b < 0 || b >= bits) continue;
            rows[r].flip(b);
            code->bit_edges[b].push_back(code->edges++);
            list.push_back(b);
        }
        code->check_bits.push_back(list);
    }
    // Solve the checks for the parity bits.
    std::vector<int> row_of(bits, -1);
    int used = 0;
    for (int b = 0; b < bits; ++b) {
        if (b >= payload_start && b < payload_start + payload) continue;
        int pivot = -1;
        for (int r = used; r < checks && pivot < 0; ++r)
            if (rows[r].get(b)) pivot = r;
        if (pivot < 0) {
            delete code;
            return nullptr;
        }
        std::swap(rows[pivot], rows[used]);
        for (int r = 0; r < checks; ++r)
            if (r != used && rows[r].get(b)) rows[r] ^= rows[used];
        row_of[b] = used++;
    }
    code->generator.resize(payload);
    for (int p = 0; p < payload; ++p) {
        code->generator[p].set(payload_start + p);
        for (int b = 0; b < bits; ++b)
            if (row_of[b] >= 0 && rows[row_of[b]].get(payload_start + p)) code->generator[p].set(b);
    }
    return code;
}

void dsp_code_destroy(dsp_code *code) { delete code; }

void dsp_code_encode(const dsp_code *code, const unsigned char *message, unsigned char *codeword) {
    const int size = code->payload - code->crc_bits;
    const unsigned crc = code->crc(message);
    Bits word;
    for (int i = 0; i < size; ++i)
        if (message[i] & 1) word ^= code->generator[i];
    for (int i = 0; i < code->crc_bits; ++i)
        if ((crc >> (code->crc_bits - 1 - i)) & 1) word ^= code->generator[size + i];
    for (int b = 0; b < code->bits; ++b) codeword[b] = word.get(b);
}

namespace {

/// Belief propagation (sum and product). `total` gets the odds after the last round.
bool propagate(const dsp_code &code, const double *llr, int iterations, unsigned char *word, double *total) {
    std::vector<double> to_bit(code.edges, 0.0), t(code.edges);
    const int checks = static_cast<int>(code.check_bits.size());
    int stuck = 0, fewest = 1 << 30;
    for (int round = 0; round <= iterations; ++round) {
        for (int b = 0; b < code.bits; ++b) {
            double sum = llr[b];
            for (int e : code.bit_edges[b]) sum += to_bit[e];
            total[b] = sum;
            word[b] = sum < 0;
        }
        int failed = 0;
        for (const auto &row : code.check_bits) {
            unsigned p = 0;
            for (int b : row) p ^= word[b];
            failed += p;
        }
        if (failed == 0) return true;
        // Give up on words that stay far from any codeword.
        stuck = failed < fewest ? 0 : stuck + 1;
        fewest = std::min(fewest, failed);
        if (round >= 10 && stuck >= 5 && failed > 15) return false;
        if (round == iterations) break;
        for (int r = 0; r < checks; ++r) {
            const auto &row = code.check_bits[r];
            const int n = static_cast<int>(row.size()), e0 = code.edge_start[r];
            for (int k = 0; k < n; ++k) t[k] = std::tanh(0.5 * std::max(-18.0, std::min(18.0, total[row[k]] - to_bit[e0 + k])));
            // Products of all the others, from the left and from the right.
            double left[16], right = 1;
            left[0] = 1;
            for (int k = 1; k < n; ++k) left[k] = left[k - 1] * t[k - 1];
            for (int k = n - 1; k >= 0; --k) {
                const double x = std::max(-0.9999999, std::min(0.9999999, left[k] * right));
                to_bit[e0 + k] = 2 * std::atanh(x);
                right *= t[k];
            }
        }
    }
    return false;
}

/// Ordered-statistics search: takes the most reliable independent bits as
/// received, and changes up to `depth` of them, for the codeword nearest to
/// what was received.
void search_codewords(const dsp_code &code, const double *llr, int depth, unsigned char *word) {
    const int n = code.bits, k = code.payload;
    std::vector<int> order(n);
    for (int i = 0; i < n; ++i) order[i] = i;
    std::stable_sort(order.begin(), order.end(), [&](int a, int b) { return std::fabs(llr[a]) > std::fabs(llr[b]); });
    std::vector<double> weight(n);
    Bits hard;
    // Bits numbered by reliability from here on.
    std::vector<Bits> rows(k);
    for (int i = 0; i < n; ++i) {
        weight[i] = std::fabs(llr[order[i]]);
        if (llr[order[i]] < 0) hard.set(i);
        for (int r = 0; r < k; ++r)
            if (code.generator[r].get(order[i])) rows[r].set(i);
    }
    std::vector<int> basis;
    int used = 0;
    for (int i = 0; i < n && used < k; ++i) {
        int pivot = -1;
        for (int r = used; r < k && pivot < 0; ++r)
            if (rows[r].get(i)) pivot = r;
        if (pivot < 0) continue;
        std::swap(rows[pivot], rows[used]);
        for (int r = 0; r < k; ++r)
            if (r != used && rows[r].get(i)) rows[r] ^= rows[used];
        basis.push_back(i);
        ++used;
    }
    Bits base;
    for (int r = 0; r < used; ++r)
        if (hard.get(basis[r])) base ^= rows[r];
    // The distance of a word is a sum over bytes of its difference from what was received.
    std::vector<std::array<float, 256>> table((n + 7) / 8);
    for (std::size_t b = 0; b < table.size(); ++b)
        for (int v = 0; v < 256; ++v) {
            float sum = 0;
            for (int j = 0; j < 8; ++j)
                if ((v >> j & 1) && static_cast<int>(8 * b) + j < n) sum += static_cast<float>(weight[8 * b + j]);
            table[b][v] = sum;
        }
    const int bytes = static_cast<int>(table.size());
    auto distance = [&](const Bits &d, float limit) {
        float sum = 0;
        for (int b = 0; b < bytes; ++b) {
            sum += table[b][(d.w[b >> 3] >> (8 * (b & 7))) & 255];
            if (sum >= limit) return limit;
        }
        return sum;
    };
    Bits difference = base;
    difference ^= hard;
    Bits best = difference;
    float nearest = distance(difference, 1e30f);
    for (int a = used - 1; a >= 0 && depth >= 1; --a) {
        Bits one = difference;
        one ^= rows[a];
        const float d = distance(one, nearest);
        if (d < nearest) {
            nearest = d;
            best = one;
        }
        if (depth < 2) continue;
        const float start = static_cast<float>(weight[basis[a]]);
        for (int b = a - 1; b >= 0; --b) {
            // The two changed bits alone already cost this much.
            if (start + static_cast<float>(weight[basis[b]]) >= nearest) break;
            Bits two = one;
            two ^= rows[b];
            const float e = distance(two, nearest);
            if (e < nearest) {
                nearest = e;
                best = two;
            }
        }
    }
    best ^= hard;
    for (int i = 0; i < n; ++i) word[order[i]] = best.get(i);
}

}  // namespace

int dsp_code_decode(const dsp_code *code, const double *llr, int iterations, int depth, unsigned char *codeword) {
    std::vector<double> total(code->bits);
    if (propagate(*code, llr, iterations, codeword, total.data())) return code->crc_right(codeword) ? 1 : 0;
    if (depth < 1) return 0;
    search_codewords(*code, llr, depth, codeword);
    return code->crc_right(codeword) ? 2 : 0;
}

// MARK: Tones

namespace {

/// Samples in a symbol once a candidate is cut out.
const int kFine = 32;

int sync_tone(const dsp_slot_mode &m, int block, int k) { return m.sync_tones[block * m.sync_length + k]; }

bool is_sync(const dsp_slot_mode &m, int symbol) {
    for (int b = 0; b < m.sync_blocks; ++b)
        if (symbol >= m.sync_starts[b] && symbol < m.sync_starts[b] + m.sync_length) return true;
    return false;
}

/// The part of the band around a candidate at 32 samples a symbol, its middle
/// tone near 0 Hz. Sample 0 is at `start`; `lead` samples come before it.
struct Cut {
    std::vector<cfloat> x;
    int lead = 0;
    /// Cycles a cut sample from the lowest tone to 0 Hz.
    double lowest = 0;
};

Cut cut_out(const dsp_slot_mode &m, const float *iq, int count, double start, double frequency) {
    const int factor = m.symbol_samples / kFine;
    Cut cut;
    cut.lead = kFine;
    const int length = m.symbols * kFine + 2 * cut.lead;
    const double middle = 0.5 * (m.tones - 1) / m.symbol_samples;
    const double center = frequency + middle;
    cut.lowest = -middle * factor;
    cut.x.assign(length, cfloat(0, 0));
    // A Hann-shaped filter twice the step long to each side is flat enough
    // over the tones, and rejects what would fold onto them.
    const int half = 2 * factor;
    std::vector<float> taps(2 * half + 1);
    double sum = 0;
    for (int i = -half; i <= half; ++i) {
        const double u = static_cast<double>(i) / factor;
        const double s = i == 0 ? 1 : std::sin(kPi * u * 0.8) / (kPi * u * 0.8);
        const double w = 0.5 + 0.5 * std::cos(kPi * i / (half + 1));
        taps[i + half] = static_cast<float>(s * w);
        sum += s * w;
    }
    for (float &t : taps) t = static_cast<float>(t / sum);
    const int origin = static_cast<int>(std::lround(start));
    // Turned to 0 Hz first, over the part needed.
    const int from = origin - cut.lead * factor - half, to = origin + (length - cut.lead) * factor + half;
    std::vector<cfloat> turned(to - from, cfloat(0, 0));
    const cdouble step = std::polar(1.0, -2 * kPi * center);
    cdouble w = 1;
    for (int i = std::max(from, 0); i < std::min(to, count); ++i) {
        if ((i & 1023) == 0 || i == std::max(from, 0)) w = std::polar(1.0, -2 * kPi * std::fmod(center * (i - origin), 1.0));
        turned[i - from] = cfloat(iq[2 * i], iq[2 * i + 1]) * cfloat(w);
        w *= step;
    }
    for (int k = 0; k < length; ++k) {
        const cfloat *p = turned.data() + k * factor;
        float re = 0, im = 0;
        for (int i = 0; i < 2 * half; ++i) {
            re += taps[i] * p[i].real();
            im += taps[i] * p[i].imag();
        }
        cut.x[k] = cfloat(re, im);
    }
    return cut;
}

/// The sync blocks as they should arrive, at 32 samples a symbol.
std::vector<cfloat> sync_waves(const dsp_slot_mode &m, double lowest) {
    std::vector<cfloat> out;
    out.reserve(m.sync_blocks * m.sync_length * kFine);
    for (int b = 0; b < m.sync_blocks; ++b) {
        for (int k = 0; k < m.sync_length; ++k) {
            const double f = lowest + static_cast<double>(sync_tone(m, b, k)) / kFine;
            const int first = (m.sync_starts[b] + k) * kFine;
            for (int i = 0; i < kFine; ++i) out.push_back(cfloat(std::polar(1.0, -2 * kPi * std::fmod(f * (first + i), 1.0))));
        }
    }
    return out;
}

}  // namespace

int dsp_slot_search(const dsp_slot_mode *mode, const float *iq, int count, double low, double high, int first_start, int last_start,
                    double least_score, dsp_slot_candidate *found, int most) {
    const dsp_slot_mode &m = *mode;
    // Spectra of one symbol each, a quarter symbol apart, with bins a quarter tone apart.
    const int per_tone = 4, size = per_tone * m.symbol_samples, hop = m.symbol_samples / 4;
    dsp_fft *fft = dsp_fft_create(size);
    if (!fft || most < 1) {
        dsp_fft_destroy(fft);
        return 0;
    }
    const int low_bin = static_cast<int>(std::ceil(low * size)), high_bin = static_cast<int>(std::floor(high * size));
    const int bins = high_bin - low_bin + 1, width = bins + per_tone * m.tones;
    const int first = static_cast<int>(std::floor(static_cast<double>(first_start) / hop));
    const int last = static_cast<int>(std::ceil(static_cast<double>(last_start) / hop));
    if (bins < 1 || last < first) {
        dsp_fft_destroy(fft);
        return 0;
    }
    const int starts = last - first + 1, frames = starts + 4 * (m.symbols - 1);
    // Power in all the tones above each bin, for each frame, and the spectra themselves.
    std::vector<cfloat> spectrum(static_cast<std::size_t>(frames) * width, cfloat(0, 0));
    std::vector<float> all(static_cast<std::size_t>(frames) * bins, 0.0f);
    std::vector<char> held(frames, 0);
    std::vector<float> in(2 * size, 0.0f), out(2 * size), power(width);
    for (int f = 0; f < frames; ++f) {
        const long s = static_cast<long>(first + f) * hop;
        if (s < 0 || s + m.symbol_samples > count) continue;
        std::copy(iq + 2 * s, iq + 2 * (s + m.symbol_samples), in.begin());
        dsp_fft_forward(fft, in.data(), out.data());
        cfloat *row = &spectrum[static_cast<std::size_t>(f) * width];
        double sum = 0;
        for (int b = 0; b < width; ++b) {
            const int k = ((low_bin + b) % size + size) % size;
            row[b] = cfloat(out[2 * k], out[2 * k + 1]);
            power[b] = std::norm(row[b]);
            sum += power[b];
        }
        held[f] = sum > 0;
        float *line = &all[static_cast<std::size_t>(f) * bins];
        for (int t = 0; t < m.tones; ++t)
            for (int b = 0; b < bins; ++b) line[b] += power[b + per_tone * t];
    }
    dsp_fft_destroy(fft);
    // A tone's phase moves on by this much over a symbol, for each bin and each symbol of a piece.
    const int piece = m.sync_length <= 4 ? m.sync_length : (m.sync_length + 1) / 2;
    std::vector<cfloat> turn(static_cast<std::size_t>(piece) * bins);
    for (int k = 0; k < piece; ++k)
        for (int b = 0; b < bins; ++b)
            turn[static_cast<std::size_t>(k) * bins + b] = cfloat(std::polar(1.0, -2 * kPi * std::fmod(static_cast<double>(low_bin + b) / per_tone * k, 1.0)));
    std::vector<float> score(static_cast<std::size_t>(starts) * bins, 0.0f);
    std::vector<float> joined(static_cast<std::size_t>(m.sync_blocks) * bins), own(joined.size()), total(joined.size());
    std::vector<float> re(bins), im(bins);
    std::vector<int> heard(m.sync_blocks), pieces(m.sync_blocks);
    for (int s = 0; s < starts; ++s) {
        std::fill(joined.begin(), joined.end(), 0.0f);
        std::fill(own.begin(), own.end(), 0.0f);
        std::fill(total.begin(), total.end(), 0.0f);
        for (int block = 0; block < m.sync_blocks; ++block) {
            heard[block] = pieces[block] = 0;
            float *j = &joined[static_cast<std::size_t>(block) * bins], *o = &own[static_cast<std::size_t>(block) * bins];
            float *t = &total[static_cast<std::size_t>(block) * bins];
            int in_piece = 0;
            for (int k = 0; k < m.sync_length; ++k) {
                const int f = s + 4 * (m.sync_starts[block] + k), place = k % piece;
                if (place == 0) {
                    std::fill(re.begin(), re.end(), 0.0f);
                    std::fill(im.begin(), im.end(), 0.0f);
                    in_piece = 0;
                }
                if (held[f]) {
                    ++heard[block];
                    ++in_piece;
                    const cfloat *row = &spectrum[static_cast<std::size_t>(f) * width] + per_tone * sync_tone(m, block, k);
                    const cfloat *w = &turn[static_cast<std::size_t>(place) * bins];
                    const float *sum = &all[static_cast<std::size_t>(f) * bins];
                    for (int b = 0; b < bins; ++b) {
                        const float x = row[b].real(), y = row[b].imag();
                        re[b] += x * w[b].real() - y * w[b].imag();
                        im[b] += x * w[b].imag() + y * w[b].real();
                        o[b] += x * x + y * y;
                        t[b] += sum[b];
                    }
                }
                if ((place == piece - 1 || k == m.sync_length - 1) && in_piece > 0) {
                    ++pieces[block];
                    const float scale = 1.0f / static_cast<float>(in_piece);
                    for (int b = 0; b < bins; ++b) j[b] += (re[b] * re[b] + im[b] * im[b]) * scale;
                }
            }
        }
        float *line = &score[static_cast<std::size_t>(s) * bins];
        // All blocks, or all but the first, or all but the last: the ends may be missing or covered.
        for (int variant = 0; variant < 3; ++variant) {
            const int from = variant == 1 ? 1 : 0, to = m.sync_blocks - (variant == 2 ? 1 : 0);
            int n = 0, parts = 0;
            for (int block = from; block < to; ++block) {
                n += heard[block];
                parts += pieces[block];
            }
            if (n < (m.sync_blocks - 1) * m.sync_length * 2 / 3) continue;
            const float others = 1.0f / static_cast<float>(n * (m.tones - 1)), even = static_cast<float>(parts);
            const float scale = 1 / std::sqrt(even);
            for (int b = 0; b < bins; ++b) {
                float c = 0, o = 0, t = 0;
                for (int block = from; block < to; ++block) {
                    const std::size_t at = static_cast<std::size_t>(block) * bins + b;
                    c += joined[at];
                    o += own[at];
                    t += total[at];
                }
                const float noise = (t - o) * others;
                if (noise > 0) line[b] = std::max(line[b], (c / noise - even) * scale);
            }
        }
    }
    // Local peaks, best first.
    std::vector<int> order;
    for (int s = 0; s < starts; ++s) {
        for (int b = 0; b < bins; ++b) {
            const float x = score[static_cast<std::size_t>(s) * bins + b];
            if (x < least_score) continue;
            bool peak = true;
            for (int ds = -1; ds <= 1 && peak; ++ds)
                for (int db = -2; db <= 2; ++db) {
                    const int s2 = s + ds, b2 = b + db;
                    if ((ds == 0 && db == 0) || s2 < 0 || s2 >= starts || b2 < 0 || b2 >= bins) continue;
                    const float y = score[static_cast<std::size_t>(s2) * bins + b2];
                    if (y > x || (y == x && (ds < 0 || (ds == 0 && db < 0)))) {
                        peak = false;
                        break;
                    }
                }
            if (peak) order.push_back(s * bins + b);
        }
    }
    const int kept = std::min<int>(most, static_cast<int>(order.size()));
    std::partial_sort(order.begin(), order.begin() + kept, order.end(), [&](int a, int b) { return score[a] > score[b]; });
    for (int i = 0; i < kept; ++i) {
        const int s = order[i] / bins, b = order[i] % bins;
        found[i].start = static_cast<double>(first + s) * hop;
        found[i].frequency = static_cast<double>(low_bin + b) / size;
        found[i].score = score[order[i]];
    }
    return kept;
}

double dsp_slot_refine(const dsp_slot_mode *mode, const float *iq, int count, dsp_slot_candidate *candidate, float *spectra) {
    const dsp_slot_mode &m = *mode;
    const int factor = m.symbol_samples / kFine;
    const Cut cut = cut_out(m, iq, count, candidate->start, candidate->frequency);
    const std::vector<cfloat> wave = sync_waves(m, cut.lowest);
    const int total = static_cast<int>(cut.x.size());
    // Pieces of up to 4 symbols are added with their phase, and the pieces by power.
    const int piece = m.sync_length <= 4 ? m.sync_length : (m.sync_length + 1) / 2;
    const int step = 4;
    double best = -1, best_shift = 0;
    int best_time = 0;
    auto measure = [&](int time, double shift) {
        double sum = 0;
        std::size_t at = 0;
        const cdouble turn = std::polar(1.0, -2 * kPi * shift * step);
        for (int b = 0; b < m.sync_blocks; ++b) {
            cdouble part = 0, w = 1;
            int in_piece = 0;
            for (int k = 0; k < m.sync_length; ++k) {
                const int s = cut.lead + time + (m.sync_starts[b] + k) * kFine;
                for (int i = 0; i < kFine; i += step) {
                    cfloat a(0, 0);
                    for (int j = 0; j < step; ++j)
                        if (s + i + j >= 0 && s + i + j < total) a += cut.x[s + i + j] * wave[at + i + j];
                    part += cdouble(a) * w;
                    w *= turn;
                }
                at += kFine;
                if (++in_piece == piece || k == m.sync_length - 1) {
                    sum += std::norm(part);
                    part = 0;
                    in_piece = 0;
                }
            }
        }
        return sum;
    };
    auto look = [&](int t0, int t1, int dt, double f0, double f1, double df) {
        for (int t = t0; t <= t1; t += dt)
            for (double f = f0; f <= f1 + 1e-9; f += df) {
                const double x = measure(t, f / kFine);
                if (x > best) {
                    best = x;
                    best_time = t;
                    best_shift = f;
                }
            }
    };
    look(-6, 6, 2, -0.25, 0.25, 0.125);
    const int t = best_time;
    const double f = best_shift;
    look(t - 1, t + 1, 1, f - 0.09375, f + 0.09375, 0.03125);
    // Every tone of every symbol.
    const double lowest = cut.lowest + best_shift / kFine;
    int right = 0;
    std::vector<cfloat> turn(total);
    for (int i = 0; i < total; ++i) turn[i] = cut.x[i] * cfloat(std::polar(1.0, -2 * kPi * std::fmod(lowest * (i - cut.lead - best_time), 1.0)));
    std::vector<cfloat> tone(static_cast<std::size_t>(m.tones) * kFine);
    for (int k = 0; k < m.tones; ++k)
        for (int i = 0; i < kFine; ++i) tone[k * kFine + i] = cfloat(std::polar(1.0, -2 * kPi * k * i / kFine));
    for (int s = 0; s < m.symbols; ++s) {
        const int at = cut.lead + best_time + s * kFine;
        for (int k = 0; k < m.tones; ++k) {
            cfloat a(0, 0);
            for (int i = 0; i < kFine; ++i)
                if (at + i >= 0 && at + i < total) a += turn[at + i] * tone[k * kFine + i];
            spectra[2 * (s * m.tones + k)] = a.real();
            spectra[2 * (s * m.tones + k) + 1] = a.imag();
        }
    }
    for (int b = 0; b < m.sync_blocks; ++b)
        for (int k = 0; k < m.sync_length; ++k) {
            const cfloat *row = reinterpret_cast<const cfloat *>(spectra) + (m.sync_starts[b] + k) * m.tones;
            int top = 0;
            for (int i = 1; i < m.tones; ++i)
                if (std::norm(row[i]) > std::norm(row[top])) top = i;
            right += top == sync_tone(m, b, k) && std::norm(row[top]) > 0;
        }
    candidate->start = std::lround(candidate->start) + static_cast<double>(best_time) * factor;
    candidate->frequency += best_shift / m.symbol_samples;
    return static_cast<double>(right) / (m.sync_blocks * m.sync_length);
}

namespace {

/// log I0(x) for x >= 0, within 0.01 (Abramowitz and Stegun 9.8.1 and 9.8.2, shortened).
double log_bessel(double x) {
    if (x < 3.75) {
        const double t = (x / 3.75) * (x / 3.75);
        return std::log(1 + t * (3.5156229 + t * (3.0899424 + t * (1.2067492 + t * (0.2659732 + t * 0.0360768)))));
    }
    return x - 0.5 * std::log(2 * kPi * x) + std::log(1 + 0.125 / x + 0.0703 / (x * x));
}

/// What the tones of each symbol say about the bits, given the noise, the
/// signal's strength as it fades, and what is known of the bits already.
class Demapper {
public:
    Demapper(const dsp_slot_mode &mode, const float *spectra) : m(mode), x(reinterpret_cast<const cfloat *>(spectra)) {
        for (int s = 0; s < m.symbols; ++s)
            if (!is_sync(m, s)) data.push_back(s);
        // Noise power in one tone, from the sync symbols' other tones.
        double others = 0;
        int count = 0;
        std::vector<double> own(m.symbols, 0.0);
        std::vector<char> heard(m.symbols, 0);
        for (int s = 0; s < m.symbols; ++s) {
            double sum = 0;
            for (int t = 0; t < m.tones; ++t) sum += std::norm(x[s * m.tones + t]);
            own[s] = sum;
            heard[s] = sum > 0;
        }
        for (int b = 0; b < m.sync_blocks; ++b)
            for (int k = 0; k < m.sync_length; ++k) {
                const int s = m.sync_starts[b] + k;
                if (!heard[s]) continue;
                const double sent = std::norm(x[s * m.tones + sync_tone(m, b, k)]);
                others += own[s] - sent;
                count += m.tones - 1;
            }
        noise = count > 0 ? others / count : 0;
        if (noise <= 0) {
            noise = 0;
            return;
        }
        // Signal power around each symbol: all tones less the noise.
        double mean = 0;
        int n = 0;
        for (int s = 0; s < m.symbols; ++s)
            if (heard[s]) {
                own[s] -= m.tones * noise;
                mean += own[s];
                ++n;
            }
        mean = std::max(mean / std::max(n, 1), 0.3 * noise);
        strength.assign(m.symbols, 0.0);
        const int reach = 5;
        for (int s = 0; s < m.symbols; ++s) {
            double sum = 0, weight = 0;
            for (int j = std::max(0, s - reach); j <= std::min(m.symbols - 1, s + reach); ++j) {
                if (!heard[j]) continue;
                sum += own[j];
                weight += 1;
            }
            // Pulled towards the mean over the transmission, the more the weaker the signal is.
            const double pull = 4 * (1 + noise / mean);
            const double p = (sum + pull * mean) / (weight + pull);
            strength[s] = heard[s] ? std::sqrt(std::max(p, 0.1 * mean)) : 0;
        }
    }

    bool usable() const { return noise > 0; }
    int bits() const { return static_cast<int>(data.size()) * m.bits_per_symbol; }

    /// Odds of a 0 for each bit from the signal alone; `prior` is what else is
    /// known, null for nothing.
    void read(int joined, const double *prior, double *llr) {
        const int values = 1 << m.bits_per_symbol, n = static_cast<int>(data.size());
        int out = 0;
        for (int d = 0; d < n;) {
            // Only symbols next to each other keep their phase.
            int run = 1;
            while (run < joined && d + run < n && data[d + run] == data[d] + run) ++run;
            const int bits = run * m.bits_per_symbol, combinations = 1 << bits;
            level.resize(combinations);
            double gain = 0;
            for (int i = 0; i < run; ++i) gain += strength[data[d + i]];
            gain *= 2 / (run * noise);
            double top = -1e300;
            for (int v = 0; v < combinations; ++v) {
                cfloat sum(0, 0);
                for (int i = 0; i < run; ++i)
                    sum += x[data[d + i] * m.tones + m.tone_map[(v >> (m.bits_per_symbol * (run - 1 - i))) & (values - 1)]];
                double l = log_bessel(gain * std::abs(sum));
                if (prior)
                    for (int b = 0; b < bits; ++b)
                        if ((v >> (bits - 1 - b)) & 1) l -= prior[out + b];
                level[v] = l;
                top = std::max(top, l);
            }
            for (double &l : level) l = l - top < -40 ? 0 : std::exp(l - top);
            for (int b = 0; b < bits; ++b) {
                double zero = 1e-15, one = 1e-15;
                for (int v = 0; v < combinations; ++v) ((v >> (bits - 1 - b)) & 1 ? one : zero) += level[v];
                llr[out + b] = std::log(zero / one) - (prior ? prior[out + b] : 0);
            }
            out += bits;
            d += run;
        }
    }

private:
    const dsp_slot_mode &m;
    const cfloat *x;
    std::vector<int> data;
    std::vector<double> strength, level;
    double noise = 0;
};

}  // namespace

int dsp_slot_read(const dsp_slot_mode *mode, const dsp_code *code, const float *spectra, int joined, int rounds, int depth,
                  unsigned char *codeword) {
    Demapper demapper(*mode, spectra);
    if (!demapper.usable() || demapper.bits() != code->bits) return 0;
    std::vector<double> llr(code->bits), prior(code->bits), total(code->bits), sum(code->bits, 0.0);
    demapper.read(joined, nullptr, llr.data());
    std::vector<double> first = llr;
    for (int round = 0; round < rounds; ++round) {
        if (propagate(*code, llr.data(), round == 0 ? 30 : 12, codeword, total.data())) return code->crc_right(codeword) ? 1 : 0;
        for (int b = 0; b < code->bits; ++b) sum[b] += total[b];
        if (round + 1 == rounds) break;
        // What the code says about each bit helps to tell the tones of its
        // neighbors, and the other way round.
        for (int b = 0; b < code->bits; ++b) prior[b] = std::max(-6.0, std::min(6.0, 0.7 * (total[b] - llr[b])));
        demapper.read(joined, prior.data(), llr.data());
    }
    if (depth < 1) return 0;
    search_codewords(*code, first.data(), depth, codeword);
    if (code->crc_right(codeword)) return 2;
    if (rounds < 2) return 0;
    search_codewords(*code, llr.data(), depth, codeword);
    return code->crc_right(codeword) ? 2 : 0;
}

dsp_slot_fit dsp_slot_measure(const dsp_slot_mode *mode, const float *spectra, const int *tones) {
    const dsp_slot_mode &m = *mode;
    const cfloat *x = reinterpret_cast<const cfloat *>(spectra);
    dsp_slot_fit fit = {0, 0, 0, 0, 0, 0};
    std::vector<int> value(m.tones, 0);
    for (int v = 0; v < (1 << m.bits_per_symbol); ++v) value[m.tone_map[v]] = v;
    double own = 0, others = 0;
    int right = 0, n = 0, heard = 0;
    for (int s = 0; s < m.symbols; ++s) {
        double sum = 0, top = 0;
        int strongest = 0;
        for (int k = 0; k < m.tones; ++k) {
            const double p = std::norm(x[s * m.tones + k]);
            sum += p;
            if (p > top) {
                top = p;
                strongest = k;
            }
        }
        if (sum <= 0) continue;
        ++heard;
        const double sent = std::norm(x[s * m.tones + tones[s]]);
        own += sent;
        others += sum - sent;
        if (is_sync(m, s)) continue;
        ++n;
        right += sent >= top;
        for (int d = value[strongest] ^ value[tones[s]]; d; d >>= 1) fit.wrong_bits += d & 1;
        fit.bits += m.bits_per_symbol;
        fit.share += sent / sum;
    }
    if (heard > 0) fit.power = own / heard;
    if (others > 0) fit.ratio = own * (m.tones - 1) / others;
    if (n > 0) {
        fit.right = static_cast<double>(right) / n;
        fit.share /= n;
    }
    return fit;
}

double dsp_slot_noise(const float *iq, int count, int size, double low, double high) {
    dsp_fft *fft = dsp_fft_create(size);
    if (!fft) return 0;
    std::vector<float> out(2 * size), power;
    double sum = 0;
    int frames = 0;
    // Up to about 60 spectra are plenty.
    const int hop = std::max(size, count / 60);
    const int a = static_cast<int>(std::ceil(low * size)), b = static_cast<int>(std::floor(high * size));
    for (int s = 0; s + size <= count && b >= a; s += hop) {
        dsp_fft_forward(fft, iq + 2 * s, out.data());
        power.clear();
        for (int k = a; k <= b; ++k) {
            const int i = (k % size + size) % size;
            power.push_back(out[2 * i] * out[2 * i] + out[2 * i + 1] * out[2 * i + 1]);
        }
        std::nth_element(power.begin(), power.begin() + power.size() / 2, power.end());
        const double middle = power[power.size() / 2];
        if (middle <= 0) continue;
        sum += middle;
        ++frames;
    }
    dsp_fft_destroy(fft);
    return frames ? sum / frames / size / std::log(2.0) : 0;
}

namespace {

/// Calls `use(sample, phase, envelope)` along one transmission.
template <typename Use>
void along(const dsp_slot_mode &m, const int *tones, double start, double frequency, int count, Use use) {
    const double size = m.symbol_samples;
    const int ends = m.smoothing > 0 ? 1 : 0;
    // Smoothed modes ramp up over a symbol before the first and after the last.
    const int first = static_cast<int>(std::ceil(start - ends * size)), last = static_cast<int>(std::ceil(start + (m.symbols + ends) * size));
    const double c = kPi * std::sqrt(2 / std::log(2.0)) * m.smoothing;
    // The smoothed step between two tones, over three symbols.
    std::vector<double> pulse;
    if (ends) {
        pulse.resize(3 * m.symbol_samples + 1);
        for (std::size_t i = 0; i < pulse.size(); ++i) {
            const double t = i / size - 1.5;
            pulse[i] = 0.5 * (std::erf(c * (t + 0.5)) - std::erf(c * (t - 0.5)));
        }
    }
    auto tone = [&](int s) { return s < 0 || s >= m.symbols ? (ends ? tones[std::max(0, std::min(m.symbols - 1, s))] : 0) : tones[s]; };
    double phase = 0;
    for (int i = first; i < last; ++i) {
        const double t = (i - start) / size;
        const int s = static_cast<int>(std::floor(t));
        double deviation = 0;
        if (ends) {
            for (int j = s - 1; j <= s + 1; ++j) {
                const int at = static_cast<int>(std::lround((t - j + 1) * size));
                if (at >= 0 && at < static_cast<int>(pulse.size())) deviation += tone(j) * pulse[at];
            }
        } else {
            deviation = tone(s);
        }
        double envelope = 1;
        if (t < 0) envelope = 0.5 * (1 + std::cos(kPi * t));
        if (t > m.symbols) envelope = 0.5 * (1 + std::cos(kPi * (t - m.symbols)));
        if (i >= 0 && i < count) use(i, phase, envelope);
        phase += 2 * kPi * (frequency + deviation / size);
        if (phase > 1e4) phase -= 2 * kPi * std::floor(phase / (2 * kPi));
    }
}

}  // namespace

void dsp_slot_modulate(const dsp_slot_mode *mode, const int *tones, double start, double frequency, double amplitude, double phase,
                       float *iq, int count) {
    along(*mode, tones, start, frequency, count, [&](int i, double p, double e) {
        iq[2 * i] += static_cast<float>(amplitude * e * std::cos(p + phase));
        iq[2 * i + 1] += static_cast<float>(amplitude * e * std::sin(p + phase));
    });
}

void dsp_slot_subtract(const dsp_slot_mode *mode, const int *tones, double start, double frequency, double window, float *iq, int count) {
    std::vector<cfloat> wave;
    int first = -1;
    along(*mode, tones, start, frequency, count, [&](int i, double p, double e) {
        if (first < 0) first = i;
        wave.push_back(cfloat(static_cast<float>(e * std::cos(p)), static_cast<float>(e * std::sin(p))));
    });
    const int n = static_cast<int>(wave.size());
    if (n < 2) return;
    // The signal's own strength and phase: a running mean, twice, of what is
    // received turned back by what was sent.
    const int half = std::max(1, static_cast<int>(window * mode->symbol_samples / 4));
    std::vector<cdouble> gain(n), sum(n + 1);
    for (int i = 0; i < n; ++i) gain[i] = cdouble(cfloat(iq[2 * (first + i)], iq[2 * (first + i) + 1]) * std::conj(wave[i]));
    for (int round = 0; round < 2; ++round) {
        sum[0] = 0;
        for (int i = 0; i < n; ++i) sum[i + 1] = sum[i] + gain[i];
        for (int i = 0; i < n; ++i) {
            const int a = std::max(0, i - half), b = std::min(n, i + half + 1);
            gain[i] = (sum[b] - sum[a]) / static_cast<double>(b - a);
        }
    }
    for (int i = 0; i < n; ++i) {
        const cfloat s = cfloat(gain[i]) * wave[i];
        iq[2 * (first + i)] -= s.real();
        iq[2 * (first + i) + 1] -= s.imag();
    }
}
