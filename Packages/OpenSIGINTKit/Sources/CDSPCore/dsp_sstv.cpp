// open-SIGINT-station: C++ DSP core.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#include "dsp_sstv.h"

#include <algorithm>
#include <cmath>
#include <complex>
#include <new>
#include <vector>

namespace {

const double kPi = 3.14159265358979323846;

/// log I0(x), within 0.01 (Abramowitz and Stegun 9.8.1 and 9.8.2, shortened).
double log_bessel(double x) {
    if (x < 3.75) {
        const double t = (x / 3.75) * (x / 3.75);
        return std::log(1 + t * (3.5156229 + t * (3.0899424 + t * (1.2067492 + t * (0.2659732 + t * 0.0360768)))));
    }
    return x - 0.5 * std::log(2 * kPi * x) + std::log(1 + 0.125 / x + 0.0703 / (x * x));
}

float at(const float *values, int count, double x) {
    if (x < 0 || x >= count - 1) return 0;
    const int i = static_cast<int>(x);
    const float part = static_cast<float>(x - i);
    return values[i] + part * (values[i + 1] - values[i]);
}

/// Turns a phasor sample by sample, put right now and then.
struct Turner {
    double c, s, cw, sw;
    int k = 0;
    Turner(double phase, double radians) : c(std::cos(phase)), s(std::sin(phase)), cw(std::cos(radians)), sw(std::sin(radians)) {}
    void next() {
        const double t = c * cw - s * sw;
        s = c * sw + s * cw;
        c = t;
        if ((++k & 1023) == 0) {
            const double g = 1 / std::sqrt(c * c + s * s);
            c *= g;
            s *= g;
        }
    }
};

}  // namespace

void dsp_sstv_resample(const float *iq, int count, double phase, double radians, double cutoff, double half,
                       double first, double step, float *out, int out_count) {
    if (count <= 0 || out_count <= 0) return;
    std::vector<float> turned(2 * static_cast<size_t>(count));
    Turner turn(-phase, -radians);
    for (int k = 0; k < count; ++k, turn.next()) {
        const float x = iq[2 * k], y = iq[2 * k + 1];
        // A broken sample (not a number, or absurdly large) counts as zero.
        if (!(std::fabs(x) < 1e9f && std::fabs(y) < 1e9f)) continue;
        turned[2 * k] = static_cast<float>(x * turn.c - y * turn.s);
        turned[2 * k + 1] = static_cast<float>(x * turn.s + y * turn.c);
    }
    const int fine = 64;
    std::vector<float> table(static_cast<size_t>(half * fine) + 3, 0.0f);
    for (size_t i = 0; i < table.size(); ++i) {
        const double x = static_cast<double>(i) / fine;
        if (x >= half) break;
        const double s = x == 0 ? 2 * cutoff : std::sin(2 * kPi * cutoff * x) / (kPi * x);
        table[i] = static_cast<float>(s * (0.42 + 0.5 * std::cos(kPi * x / half) + 0.08 * std::cos(2 * kPi * x / half)));
    }
    if (step == 1 && first == std::floor(first)) {
        // The same weights for every sample: one weight at a time over all of them.
        std::fill(out, out + 2 * static_cast<size_t>(out_count), 0.0f);
        const int reach = static_cast<int>(half), base = static_cast<int>(first);
        for (int block = 0; block < out_count; block += 1024) {
            const int end = std::min(out_count, block + 1024);
            for (int d = -reach; d <= reach; ++d) {
                const float h = table[static_cast<size_t>(std::abs(d)) * fine];
                const int from = std::max(block, -(base + d)), to = std::min(end, count - base - d);
                const float *in = turned.data() + 2 * static_cast<long>(base + d);
                for (int i = 2 * from; i < 2 * to; ++i) out[i] += h * in[i];
            }
        }
        return;
    }
    for (int n = 0; n < out_count; ++n) {
        const double t = first + n * step;
        const int lo = std::max(0, static_cast<int>(std::ceil(t - half)));
        const int hi = std::min(count - 1, static_cast<int>(std::floor(t + half)));
        float a = 0, b = 0;
        for (int j = lo; j <= hi; ++j) {
            const float x = static_cast<float>(std::fabs(j - t) * fine);
            const int i = static_cast<int>(x);
            const float h = table[i] + (x - i) * (table[i + 1] - table[i]);
            a += h * turned[2 * j];
            b += h * turned[2 * j + 1];
        }
        out[2 * n] = a;
        out[2 * n + 1] = b;
    }
}

void dsp_sstv_discriminate(const float *iq, int count, double limit, float last[2], float *out) {
    float a = last[0], b = last[1];
    for (int k = 0; k < count; ++k) {
        const float x = iq[2 * k], y = iq[2 * k + 1];
        const float re = x * a + y * b, im = y * a - x * b;
        const double angle = re == 0 && im == 0 ? 0 : std::atan2(im, re) / limit;
        out[2 * k] = static_cast<float>(std::max(-1.5, std::min(1.5, angle)));
        out[2 * k + 1] = 0;
        a = x;
        b = y;
    }
    last[0] = a;
    last[1] = b;
}

void dsp_sstv_tone(const float *iq, int count, double radians, int window, int hop, int steps, float *tone, float *total) {
    std::fill(tone, tone + steps, 0.0f);
    if (total) std::fill(total, total + steps, 0.0f);
    if (count < window || window < 1) return;
    // Sums over whole hops, then over the hops of a window.
    std::vector<double> sum_re(static_cast<size_t>(count) + 1), sum_im(sum_re.size()), sum(sum_re.size());
    Turner turn(0, -radians);
    for (int k = 0; k < count; ++k, turn.next()) {
        const double x = iq[2 * k], y = iq[2 * k + 1];
        sum_re[k + 1] = sum_re[k] + x * turn.c - y * turn.s;
        sum_im[k + 1] = sum_im[k] + x * turn.s + y * turn.c;
        sum[k + 1] = sum[k] + x * x + y * y;
    }
    for (int s = 0; s < steps; ++s) {
        const long from = static_cast<long>(s) * hop, to = from + window;
        if (to > count) break;
        const double a = (sum_re[to] - sum_re[from]) / window, b = (sum_im[to] - sum_im[from]) / window;
        tone[s] = static_cast<float>(a * a + b * b);
        if (total) total[s] = static_cast<float>((sum[to] - sum[from]) / window);
    }
}

float dsp_sstv_power(const float *iq, int count) {
    double sum = 0;
    for (int i = 0; i < 2 * count; ++i) sum += iq[i] * iq[i];
    return count > 0 ? static_cast<float>(sum / count) : 0;
}

int dsp_sstv_spectra(dsp_fft *fft, int size, const float *iq, int count, int window, int hop, int lowest, int bins, float *power) {
    if (!fft || window > size || hop < 1) return 0;
    try {
        std::vector<float> in(2 * static_cast<size_t>(size), 0.0f), out(in.size()), taper(window);
        double gain = 0;
        for (int i = 0; i < window; ++i) {
            taper[i] = static_cast<float>(0.54 - 0.46 * std::cos(2 * kPi * (i + 0.5) / window));
            gain += taper[i];
        }
        const float scale = static_cast<float>(1 / (gain * gain));
        int row = 0;
        for (int start = 0; start + window <= count; start += hop, ++row) {
            for (int i = 0; i < window; ++i) {
                in[2 * i] = iq[2 * (start + i)] * taper[i];
                in[2 * i + 1] = iq[2 * (start + i) + 1] * taper[i];
            }
            dsp_fft_forward(fft, in.data(), out.data());
            float *to = power + static_cast<size_t>(row) * bins;
            for (int b = 0; b < bins; ++b) {
                const int i = 2 * (((b + lowest) % size + size) % size);
                to[b] = (out[i] * out[i] + out[i + 1] * out[i + 1]) * scale;
            }
        }
        return row;
    } catch (const std::bad_alloc &) {
        return 0;
    }
}

void dsp_sstv_fold(const float *values, int rows, int steps, double period, int apart, float *best, float *second, int *phase) {
    const int phases = static_cast<int>(std::ceil(period));
    std::vector<float> means(static_cast<size_t>(phases));
    for (int r = 0; r < rows; ++r) {
        const float *row = values + static_cast<size_t>(r) * steps;
        double all = 0;
        for (int s = 0; s < steps; ++s) all += row[s];
        const float mean = static_cast<float>(all / std::max(1, steps));
        std::fill(means.begin(), means.end(), 0.0f);
        int lines = 0;
        for (double from = 0.5; from + phases < steps; from += period, ++lines) {
            const float *line = row + static_cast<int>(from);
            for (int p = 0; p < phases; ++p) means[p] += line[p];
        }
        int where = 0;
        for (int p = 0; p < phases; ++p) {
            means[p] /= static_cast<float>(std::max(1, lines));
            if (means[p] > means[where]) where = p;
        }
        float next = 0;
        for (int p = 0; p < phases; ++p) {
            const int d = std::abs(p - where);
            if (std::min(d, phases - d) >= apart) next = std::max(next, means[p]);
        }
        best[r] = means[where] - mean;
        second[r] = next - mean;
        phase[r] = where;
    }
}

void dsp_sstv_waterfall(const float *iq, int count, double lowest, double spacing, int rows, int hop, int hops, float *sums) {
    for (int r = 0; r < rows; ++r) {
        float *row = sums + 2 * static_cast<size_t>(r) * hops;
        const double radians = lowest + r * spacing;
        // The turn within a hop is the same in each.
        std::vector<float> c(hop), s(hop);
        for (int i = 0; i < hop; ++i) {
            c[i] = static_cast<float>(std::cos(radians * i));
            s[i] = static_cast<float>(std::sin(radians * i));
        }
        Turner turn(0, -radians * hop);
        for (int h = 0; h < hops && (h + 1) * hop <= count; ++h, turn.next()) {
            const float *from = iq + 2 * static_cast<size_t>(h) * hop;
            float a = 0, b = 0;
            for (int i = 0; i < hop; ++i) {
                a += from[2 * i] * c[i] + from[2 * i + 1] * s[i];
                b += from[2 * i + 1] * c[i] - from[2 * i] * s[i];
            }
            row[2 * h] = static_cast<float>(a * turn.c - b * turn.s);
            row[2 * h + 1] = static_cast<float>(a * turn.s + b * turn.c);
        }
    }
}

void dsp_sstv_shares(const float *sums, int hops, const float *power, int hop, int wide, int steps, float *share) {
    double a = 0, b = 0, p = 0;
    for (int h = 0; h < hops; ++h) {
        a += sums[2 * h];
        b += sums[2 * h + 1];
        p += power[h];
        if (h >= wide) {
            a -= sums[2 * (h - wide)];
            b -= sums[2 * (h - wide) + 1];
            p -= power[h - wide];
        }
        const int s = h - wide + 1;
        if (s >= 0 && s < steps) share[s] = p > 0 ? static_cast<float>((a * a + b * b) / (p * wide * hop)) : 0;
    }
}

double dsp_sstv_align(const float *values, int count, int lines, double start, double start_step, int starts, double period,
                      double period_step, int periods, double *best_start, double *best_period) {
    double most = -1;
    for (int j = 0; j < periods; ++j) {
        const double p = period + j * period_step;
        for (int i = 0; i < starts; ++i) {
            const double s = start + i * start_step;
            double sum = 0;
            for (int n = 0; n < lines; ++n) sum += at(values, count, s + n * p);
            if (sum > most) {
                most = sum;
                *best_start = s;
                *best_period = p;
            }
        }
    }
    return most;
}

void dsp_sstv_turns(const float *iq, int count, double first, double step, int columns, double width, float *out) {
    for (int c = 0; c < columns; ++c) {
        // Sample k stands for the turn from k - 1 to k, at k - 0.5.
        const double middle = first + c * step + 0.5, from = middle - width / 2, to = middle + width / 2;
        const int lo = std::max(1, static_cast<int>(std::floor(from))), hi = std::min(count - 1, static_cast<int>(std::ceil(to)));
        double re = 0, im = 0;
        for (int k = lo; k <= hi; ++k) {
            const double part = std::min(k + 0.5, to) - std::max(k - 0.5, from);
            if (part <= 0) continue;
            const double x = iq[2 * k], y = iq[2 * k + 1], a = iq[2 * k - 2], b = iq[2 * k - 1];
            re += part * (x * a + y * b);
            im += part * (y * a - x * b);
        }
        out[c] = re == 0 && im == 0 ? 0 : static_cast<float>(std::atan2(im, re));
    }
}

void dsp_sstv_likelihood(const float *iq, int count, double first, double step, int columns, int window, double lowest,
                         double spacing, int levels, double amplitude, double noise, double weight, const float *floor,
                         float *out) {
    const int begin = std::max(0, static_cast<int>(first) - window), end = std::min(count, static_cast<int>(first + columns * step) + window + 1);
    if (end <= begin || noise <= 0) {
        std::fill(out, out + static_cast<size_t>(columns) * levels, 0.0f);
        return;
    }
    const int n = end - begin;
    std::vector<float> re(static_cast<size_t>(n) + 1), im(re.size());
    for (int l = 0; l < levels; ++l) {
        Turner turn(0, -(lowest + l * spacing));
        double a = 0, b = 0;
        for (int k = 0; k < n; ++k, turn.next()) {
            const double x = iq[2 * (begin + k)], y = iq[2 * (begin + k) + 1];
            a += x * turn.c - y * turn.s;
            b += x * turn.s + y * turn.c;
            re[k + 1] = static_cast<float>(a);
            im[k + 1] = static_cast<float>(b);
        }
        const double own = noise * (floor ? 1 + floor[l] : 1);
        for (int c = 0; c < columns; ++c) {
            const int from = static_cast<int>(std::lround(first + c * step - window / 2.0)) - begin;
            const int lo = std::max(0, std::min(n, from)), hi = std::max(0, std::min(n, from + window));
            const double u = re[hi] - re[lo], v = im[hi] - im[lo];
            const double x = 2 * amplitude * std::sqrt(u * u + v * v) / own;
            out[static_cast<size_t>(c) * levels + l] = static_cast<float>(weight * (log_bessel(x) - amplitude * amplitude * (hi - lo) / own));
        }
    }
    for (int c = 0; c < columns; ++c) {
        float *row = out + static_cast<size_t>(c) * levels;
        const float most = *std::max_element(row, row + levels);
        for (int l = 0; l < levels; ++l) row[l] -= most;
    }
}

int dsp_sstv_smooth(const float *likelihood, int columns, int levels, double cost, double most, float *out) {
    try {
        const float decay = static_cast<float>(std::exp(-cost)), any = static_cast<float>(std::exp(-most));
        std::vector<float> here(static_cast<size_t>(columns) * levels), ahead(here.size()), back(levels, 1.0f), next(levels);
        for (size_t i = 0; i < here.size(); ++i) here[i] = likelihood[i] < -30 ? 0 : std::exp(likelihood[i]);
        // A change of d levels weighs decay^d + any.
        auto spread = [&](const float *from, float *to) {
            float up = 0, sum = 0;
            for (int l = 0; l < levels; ++l) {
                up = up * decay + from[l];
                to[l] = up;
                sum += from[l];
            }
            float down = 0;
            for (int l = levels - 1; l >= 0; --l) {
                to[l] += down + any * sum;
                down = (down + from[l]) * decay;
            }
        };
        auto scale = [&](float *x) {
            float sum = 0;
            for (int l = 0; l < levels; ++l) sum += x[l];
            if (sum <= 0) sum = 1;
            for (int l = 0; l < levels; ++l) x[l] /= sum;
        };
        for (int c = 0; c < columns; ++c) {
            float *to = &ahead[static_cast<size_t>(c) * levels];
            if (c == 0) std::fill(to, to + levels, 1.0f);
            else spread(to - levels, to);
            for (int l = 0; l < levels; ++l) to[l] *= here[static_cast<size_t>(c) * levels + l];
            scale(to);
        }
        for (int c = columns - 1; c >= 0; --c) {
            const float *from = &ahead[static_cast<size_t>(c) * levels];
            double sum = 0, mean = 0;
            for (int l = 0; l < levels; ++l) {
                const double p = static_cast<double>(from[l]) * back[l];
                sum += p;
                mean += p * l;
            }
            out[c] = static_cast<float>(sum > 0 ? mean / sum : levels / 2.0);
            for (int l = 0; l < levels; ++l) next[l] = back[l] * here[static_cast<size_t>(c) * levels + l];
            spread(next.data(), back.data());
            scale(back.data());
        }
        return 1;
    } catch (const std::bad_alloc &) {
        return 0;
    }
}

int dsp_sstv_headers(const float *power, int rows, int bins, int lowest, int highest, const int shifts[5], int both_ways, int code_count,
                     const unsigned char *codes, dsp_sstv_header *out, int most) {
    // The leader is looked at every 30 ms, clear of the short break in its middle.
    int leader[19], leaders = 0;
    for (int l = 0; l <= 52; l += 6) leader[leaders++] = l;
    for (int l = 62; l <= 114; l += 6) leader[leaders++] = l;
    const int start = 122, bit = 6;
    int found = 0;
    auto value = [&](int row, int bin) { return bin >= 0 && bin < bins ? power[static_cast<size_t>(row) * bins + bin] : 0.0f; };
    for (int row = 0; row + start + 9 * bit < rows; ++row) {
        for (int bin = lowest; bin <= highest; ++bin) {
            float on = 0, off = 0;
            int hits = 0;
            for (int l = 0; l < leaders; ++l) {
                const float x = value(row + leader[l], bin), y = std::max(value(row + leader[l], bin - 12), value(row + leader[l], bin + 12));
                on += x;
                off += y;
                if (x > 3 * y) ++hits;
                else if (l - hits > leaders * 2 / 5) break;
            }
            if (hits < leaders * 3 / 5 || on < 4 * off) continue;
            for (int way = 1; way >= (both_ways ? -1 : 1); way -= 2) {
                // Shifts of the tones for one, sync, zero, black and the leader itself.
                auto share = [&](int at, int tone) {
                    float all = 0;
                    for (int t = 0; t < 5; ++t) all += value(at, bin + way * shifts[t]);
                    return all > 0 ? value(at, bin + way * shifts[tone]) / all : 0.0f;
                };
                const float begin = share(row + start, 1), stop = share(row + start + 9 * bit, 1);
                if (begin < 0.45f || stop < 0.45f) continue;
                int code = 0, ones = 0;
                float sure = 0, least = 1;
                for (int k = 0; k < 8; ++k) {
                    const float one = share(row + start + (k + 1) * bit, 0), zero = share(row + start + (k + 1) * bit, 2);
                    if (one > zero) {
                        ++ones;
                        if (k < 7) code |= 1 << k;
                    }
                    sure += std::max(one, zero) / 8;
                    least = std::min(least, std::max(one, zero));
                }
                if (ones % 2 != 0 || sure < 0.6f || least < 0.3f || std::find(codes, codes + code_count, code) == codes + code_count) continue;
                // The leader's place between two bins.
                float below = 0, above = 0;
                for (int l = 0; l < leaders; ++l) {
                    below += value(row + leader[l], bin - 1);
                    above += value(row + leader[l], bin + 1);
                }
                const float curve = below - 2 * on + above;
                const float part = curve < 0 ? std::max(-0.5f, std::min(0.5f, 0.5f * (below - above) / curve)) : 0;
                const dsp_sstv_header one = {row, bin + part, way, code, begin + stop + 8 * sure + on / (on + off)};
                if (found < most) out[found++] = one;
                else if (out[most - 1].score < one.score) out[most - 1] = one;
            }
        }
    }
    return found;
}
