// open-SIGINT-station: C++ DSP core.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#include "dsp_fsk.h"

#include <algorithm>
#include <cmath>
#include <complex>
#include <vector>

namespace {
constexpr double pi = 3.14159265358979323846;
using complexd = std::complex<double>;

/// Running sum of the frequency, for its mean between any two moments.
struct Mean {
    std::vector<double> sum;

    Mean(const float *hertz, int count, double limit) : sum(static_cast<size_t>(count) + 1) {
        for (int n = 0; n < count; ++n) {
            const double v = std::min(limit, std::max(-limit, static_cast<double>(hertz[n])));
            sum[static_cast<size_t>(n) + 1] = sum[static_cast<size_t>(n)] + v;
        }
    }

    double until(double t) const {
        const double last = static_cast<double>(sum.size() - 1);
        t = std::min(last, std::max(0.0, t));
        const size_t n = std::min(sum.size() - 2, static_cast<size_t>(t));
        return sum[n] + (t - static_cast<double>(n)) * (sum[n + 1] - sum[n]);
    }

    double over(double from, double length) const { return (until(from + length) - until(from)) / length; }
};

/// How the tone goes over from one bit to the next: the transmitters smooth
/// it with a Gaussian filter half as wide as the bit rate.
constexpr double spread = 0.265;

/// Share of the change done `x` bits after the border.
double change(double x) { return 0.5 * std::erfc(-x / (spread * std::sqrt(2.0))); }

/// Mean tone over a bit, -1 to 1, by its neighbors.
double mean_tone(bool before, bool now, bool after) {
    const double leak = spread / std::sqrt(2 * pi);
    return (now ? 1 : -1) * (1 - 2 * leak) + leak * ((before ? 1 : -1) + (after ? 1 : -1));
}

/// Mean tone of every bit of a word.
std::vector<double> shape(const unsigned char *bits, int count) {
    std::vector<double> out(static_cast<size_t>(count));
    for (int k = 0; k < count; ++k) {
        out[static_cast<size_t>(k)] = mean_tone(bits[std::max(0, k - 1)], bits[k], bits[std::min(count - 1, k + 1)]);
    }
    return out;
}

/// How well the frequency from `start` on follows the tones.
dsp_fsk_hit match(const Mean &mean, double start, double step, const std::vector<double> &tones) {
    const int bits = static_cast<int>(tones.size());
    double v = 0, vv = 0, s = 0, ss = 0, sv = 0, from = mean.until(start);
    for (int k = 0; k < bits; ++k) {
        const double to = mean.until(start + (k + 1) * step), x = (to - from) / step, b = tones[static_cast<size_t>(k)];
        from = to;
        v += x;
        vv += x * x;
        s += b;
        ss += b * b;
        sv += b * x;
    }
    const double var_v = vv - v * v / bits, var_s = ss - s * s / bits, cov = sv - s * v / bits;
    dsp_fsk_hit hit = {start, 0, 0, 0};
    if (!(var_v > 0) || !(var_s > 0)) return hit;
    hit.deviation = cov / var_s;
    hit.center = (v - hit.deviation * s) / bits;
    hit.score = std::abs(cov) / std::sqrt(var_v * var_s);
    return hit;
}

/// The bits by the phase of the signal: each is judged with the two before
/// and after it, by which of the possible waves fits the five best. The bit
/// before and the one after those five shape the wave too.
void judge(const float *iq, int count, double rate, double step, int bits, const dsp_fsk_hit &hit, float *soft) {
    constexpr int span = 5, side = span / 2, waves = 1 << (span + 2), grid = 64, kinds = 8;
    // For each kind of bit (before, now, after): how far the tone has turned the phase by each moment.
    double turned[kinds][grid + 2];
    for (int kind = 0; kind < kinds; ++kind) {
        const double before = kind & 1 ? 1 : -1, now = kind & 2 ? 1 : -1, after = kind & 4 ? 1 : -1;
        turned[kind][0] = 0;
        for (int j = 0; j <= grid; ++j) {
            const double u = (j + 0.5) / grid;
            const double tone = now + (before - now) * (1 - change(u)) + (after - now) * change(u - 1);
            turned[kind][j + 1] = turned[kind][j] + tone / grid;
        }
    }
    const double center = 2 * pi * hit.center / rate, turn = 2 * pi * hit.deviation * step / rate;
    std::vector<complexd> part(static_cast<size_t>(kinds * (bits + 2 * side)));
    for (int k = 0; k < bits + 2 * side; ++k) {
        const double from = hit.start + (k - side) * step;
        const int first = std::max(0, static_cast<int>(std::ceil(from - 0.5)));
        const int last = std::min(count, static_cast<int>(std::ceil(from + step - 0.5)));
        for (int n = first; n < last; ++n) {
            const complexd x(iq[2 * n], iq[2 * n + 1]), mixed = x * std::polar(1.0, -center * (n - from));
            const double at = std::min(static_cast<double>(grid), std::max(0.0, (n - from) / step * grid));
            const int j = static_cast<int>(at);
            for (int kind = 0; kind < kinds; ++kind) {
                const double angle = turned[kind][j] + (at - j) * (turned[kind][j + 1] - turned[kind][j]);
                part[static_cast<size_t>(kinds * k + kind)] += mixed * std::polar(1.0, -turn * angle);
            }
        }
    }
    struct Wave {
        int kind[span];
        complexd phase[span];
    };
    std::vector<Wave> all(waves);
    for (int w = 0; w < waves; ++w) {
        double angle = 0;
        for (int j = 0; j < span; ++j) {
            all[static_cast<size_t>(w)].kind[j] = (w >> j) & 7;
            all[static_cast<size_t>(w)].phase[j] = std::polar(1.0, -angle);
            angle += center * step + turn * turned[(w >> j) & 7][grid];
        }
    }
    for (int k = 0; k < bits; ++k) {
        double best[2] = {0, 0};
        for (int w = 0; w < waves; ++w) {
            const Wave &wave = all[static_cast<size_t>(w)];
            double re = 0, im = 0;
            for (int j = 0; j < span; ++j) {
                const complexd &p = part[static_cast<size_t>(kinds * (k + j) + wave.kind[j])], &q = wave.phase[j];
                re += p.real() * q.real() - p.imag() * q.imag();
                im += p.real() * q.imag() + p.imag() * q.real();
            }
            double &most = best[(w >> (side + 1)) & 1];
            most = std::max(most, re * re + im * im);
        }
        soft[k] = static_cast<float>(std::sqrt(best[1]) - std::sqrt(best[0]));
    }
}

/// How well the samples fit known bits, by the signal's phase: pieces of 8
/// bits are added up with it, and those without.
class Fit {
public:
    Fit(const float *iq, int count, double rate, const unsigned char *bits, int many)
        : iq_(iq), count_(count), rate_(rate), tones_(static_cast<size_t>(many)), turned_(static_cast<size_t>(many) + 1) {
        for (int k = 0; k < many; ++k) {
            const auto one = [&](int i) { return bits[std::min(many - 1, std::max(0, i))] ? 1.0 : -1.0; };
            tones_[static_cast<size_t>(k)] = {one(k - 1), one(k), one(k + 1)};
            const double mean = mean_tone(one(k - 1) > 0, one(k) > 0, one(k + 1) > 0);
            turned_[static_cast<size_t>(k) + 1] = turned_[static_cast<size_t>(k)] + mean;
        }
    }

    /// Lays the bits over the samples.
    void place(double start, double step) {
        start_ = start;
        step_ = step;
        first_ = std::max(0, static_cast<int>(std::ceil(start)));
        const int last = std::min(count_, static_cast<int>(std::floor(start + step * static_cast<double>(tones_.size()))));
        phase_.clear();
        for (int n = first_; n < last; ++n) {
            const double at = (n - start) / step;
            const size_t k = std::min(tones_.size() - 1, static_cast<size_t>(at));
            phase_.push_back(turned_[k] + partly(tones_[k], at - static_cast<double>(k)));
        }
    }

    /// 0 to 1: the share of the power that fits.
    double value(double center, double deviation) const {
        const double turn = 2 * pi * deviation * step_ / rate_, drift = 2 * pi * center / rate_;
        const int piece = std::max(1, static_cast<int>(8 * step_));
        double sum = 0, power = 0;
        for (size_t from = 0; from + static_cast<size_t>(piece) <= phase_.size(); from += static_cast<size_t>(piece)) {
            complexd total = 0;
            for (size_t i = from; i < from + static_cast<size_t>(piece); ++i) {
                const size_t n = static_cast<size_t>(first_) + i;
                const complexd x(iq_[2 * n], iq_[2 * n + 1]);
                total += x * std::polar(1.0, -(turn * phase_[i] + drift * static_cast<double>(i)));
                power += std::norm(x);
            }
            sum += std::norm(total) / piece;
        }
        return power > 0 ? sum / power : 0;
    }

    /// Steps the hit's middle and deviation to a better fit, halving the steps.
    double polish(dsp_fsk_hit &hit, double by, double wider, int rounds) const {
        double best = value(hit.center, hit.deviation);
        for (int round = 0; round < rounds; ++round, by /= 2, wider /= 2) {
            for (const double sign : {-1.0, 1.0}) {
                const double there = value(hit.center + sign * by, hit.deviation);
                if (there > best) {
                    best = there;
                    hit.center += sign * by;
                    break;
                }
            }
            for (const double sign : {-1.0, 1.0}) {
                const double there = value(hit.center, hit.deviation * (1 + sign * wider));
                if (there > best) {
                    best = there;
                    hit.deviation *= 1 + sign * wider;
                    break;
                }
            }
        }
        return best;
    }

private:
    struct Tones {
        double before, now, after;
    };

    /// The tone added up over the first part of a bit: straight lines between a few points.
    static double partly(const Tones &t, double u) {
        constexpr int grid = 32;
        struct Table {
            double into[grid + 2] = {}, out[grid + 2] = {};
            Table() {
                for (int j = 0; j <= grid; ++j) {
                    into[j + 1] = into[j] + (1 - change((j + 0.5) / grid)) / grid;
                    out[j + 1] = out[j] + change((j + 0.5) / grid - 1) / grid;
                }
            }
        };
        static const Table table;
        const double at = std::min(static_cast<double>(grid), std::max(0.0, u * grid));
        const int j = static_cast<int>(at);
        const double into = table.into[j] + (at - j) * (table.into[j + 1] - table.into[j]);
        const double out = table.out[j] + (at - j) * (table.out[j + 1] - table.out[j]);
        return t.now * u + (t.before - t.now) * into + (t.after - t.now) * out;
    }

    const float *iq_;
    int count_;
    double rate_, start_ = 0, step_ = 1;
    int first_ = 0;
    std::vector<Tones> tones_;
    std::vector<double> turned_, phase_;
};

/// Corrects a hit's clock, middle and deviation by the sync word. Returns how well it fits.
double tune(Fit &fit, double rate, double step, double least_deviation, double most_deviation, dsp_fsk_hit &hit) {
    const double sign = hit.deviation < 0 ? -1 : 1, baud = rate / step;
    fit.place(hit.start, step);
    dsp_fsk_hit best = hit;
    double top = -1;
    for (double deviation = least_deviation; deviation < most_deviation * 1.05; deviation *= 1.1) {
        for (int j = -4; j <= 4; ++j) {
            const double center = hit.center + j * 0.04 * baud, here = fit.value(center, sign * deviation);
            if (here > top) {
                top = here;
                best.center = center;
                best.deviation = sign * deviation;
            }
        }
    }
    hit = best;
    for (const double by : {0.2, 0.1, 0.05}) {
        for (const double way : {-1.0, 1.0}) {
            fit.place(hit.start + way * by * step, step);
            const double here = fit.value(hit.center, hit.deviation);
            if (here > top) {
                top = here;
                hit.start += way * by * step;
                break;
            }
        }
    }
    fit.place(hit.start, step);
    return fit.polish(hit, 0.02 * baud, 0.05, 2);
}

/// Corrects the clock by the bits.
void refine(const Mean &mean, int bits, const float *soft, double &step, dsp_fsk_hit &hit) {
    // How far the bits lie from where they should be, piece by piece.
    const int piece = 128, pieces = std::max(1, bits / piece);
    double w = 0, wx = 0, wy = 0, wxx = 0, wxy = 0;
    for (int p = 0; p < pieces; ++p) {
        constexpr int reach = 5;
        double fit[2 * reach + 1];
        const int from = p * bits / pieces, to = (p + 1) * bits / pieces;
        for (int j = -reach; j <= reach; ++j) {
            double sum = 0;
            for (int k = from; k < to; ++k) {
                sum += (soft[k] > 0 ? 1 : -1) * (mean.over(hit.start + (k + 0.08 * j) * step, step) - hit.center);
            }
            fit[j + reach] = sum * (hit.deviation < 0 ? -1 : 1);
        }
        const int top = static_cast<int>(std::max_element(fit, fit + 2 * reach + 1) - fit);
        if (top == 0 || top == 2 * reach || !(fit[top] > 0)) continue;
        const double bend = fit[top - 1] - 2 * fit[top] + fit[top + 1];
        const double at = 0.08 * (top - reach + (bend < 0 ? 0.5 * (fit[top - 1] - fit[top + 1]) / bend : 0));
        const double x = 0.5 * (from + to);
        w += 1;
        wx += x;
        wy += at;
        wxx += x * x;
        wxy += x * at;
    }
    const double width = w * wxx - wx * wx;
    if (w >= 3 && width > 0) {
        // No transmitter's clock is off by more than 200 ppm.
        const double slope = std::min(2e-4, std::max(-2e-4, (w * wxy - wx * wy) / width));
        hit.start += (wy - slope * wx) / w * step;
        step *= 1 + slope;
    }
}
}

int dsp_fsk_find(const float *hertz, int count, double limit, double samples_per_bit, const unsigned char *sync, int bits,
                 double least, dsp_fsk_hit *hits, int capacity) {
    if (count < 2 || bits < 2 || !(samples_per_bit > 1) || capacity < 1) return 0;
    const Mean mean(hertz, count, limit);
    const std::vector<double> tones = shape(sync, bits);
    const int starts = static_cast<int>(count - bits * samples_per_bit);
    int found = 0;
    dsp_fsk_hit best = {0, 0, 0, 0};
    for (int n = 0; n <= starts; ++n) {
        const dsp_fsk_hit hit = match(mean, n, samples_per_bit, tones);
        if (hit.score >= least && hit.score > best.score) best = hit;
        if (best.score > 0 && (n - best.start > 1.5 * samples_per_bit || n == starts)) {
            // Between the samples.
            const double a = match(mean, best.start - 1, samples_per_bit, tones).score;
            const double b = match(mean, best.start + 1, samples_per_bit, tones).score;
            const double bend = a - 2 * best.score + b;
            if (best.start >= 1 && bend < 0) best = match(mean, best.start + 0.5 * (a - b) / bend, samples_per_bit, tones);
            hits[found++] = best;
            if (found == capacity) return found;
            best.score = 0;
        }
    }
    return found;
}

int dsp_fsk_read(const float *iq, const float *hertz, int count, double sample_rate, double limit, double samples_per_bit,
                 const unsigned char *sync, int sync_bits, double least_deviation, double most_deviation, int bits,
                 dsp_fsk_hit *hit, float *soft, float *plain) {
    if (bits < 1 || sync_bits < 8 || !(samples_per_bit > 1) || !(least_deviation > 0) || hit->start < 0
        || hit->start + bits * samples_per_bit > count) return 0;
    double step = samples_per_bit;
    Fit word(iq, count, sample_rate, sync, sync_bits);
    // Noise reaches about a tenth.
    if (tune(word, sample_rate, step, least_deviation, most_deviation, *hit) < 0.2) return 0;
    judge(iq, count, sample_rate, step, bits, *hit, soft);
    const Mean mean(hertz, count, limit);
    refine(mean, bits, soft, step, *hit);
    if (hit->start < 0) hit->start = 0;
    std::vector<unsigned char> hard(static_cast<size_t>(bits));
    for (int k = 0; k < bits; ++k) hard[static_cast<size_t>(k)] = soft[k] > 0;
    Fit all(iq, count, sample_rate, hard.data(), bits);
    all.place(hit->start, step);
    all.polish(*hit, 0.01 * sample_rate / step, 0.02, 3);
    judge(iq, count, sample_rate, step, bits, *hit, soft);
    // By the frequency alone: the middle half of each bit, and the middle between the tones from all of them.
    std::vector<double> value(static_cast<size_t>(bits));
    double sum[2] = {0, 0}, many[2] = {0, 0};
    for (int k = 0; k < bits; ++k) {
        const double v = mean.over(hit->start + (k + 0.25) * step, 0.5 * step);
        value[static_cast<size_t>(k)] = v;
        sum[hard[static_cast<size_t>(k)]] += v;
        many[hard[static_cast<size_t>(k)]] += 1;
    }
    const double middle = many[0] > 0 && many[1] > 0 ? 0.5 * (sum[0] / many[0] + sum[1] / many[1]) : hit->center;
    for (int k = 0; k < bits; ++k) plain[k] = static_cast<float>((value[static_cast<size_t>(k)] - middle) * (hit->deviation < 0 ? -1 : 1));
    return 1;
}
