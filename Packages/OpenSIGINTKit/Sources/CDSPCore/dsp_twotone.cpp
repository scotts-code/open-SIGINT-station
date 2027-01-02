// open-SIGINT-station: C++ DSP core.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#include "dsp_twotone.h"

#include <algorithm>
#include <cmath>
#include <new>
#include <vector>

namespace {

const double pi = 3.14159265358979323846;

/// Mean of the powers with weights, over a stretch around each place, less the noise.
void follow(const double *p, const std::vector<double> &w, int count, double noise, int reach, int steps, std::vector<double> &sum,
            std::vector<double> &weight, double *out) {
    sum[0] = weight[0] = 0;
    for (int k = 0; k < count; ++k) {
        sum[k + 1] = sum[k] + w[k] * p[k];
        weight[k + 1] = weight[k] + w[k];
    }
    const double mean = weight[count] > 0 ? sum[count] / weight[count] : 0;
    // A tone seldom sent keeps some of its level from elsewhere.
    const double prior = 2.0 * steps;
    for (int k = 0; k < count; ++k) {
        const int a = std::max(0, k - reach), b = std::min(count, k + reach + 1);
        out[k] = std::max((sum[b] - sum[a] + prior * mean) / (weight[b] - weight[a] + prior) - noise, 1e-3 * noise);
    }
}

/// Log-likelihood of a tone of that level against noise alone. Now and then
/// the tone is simply not there, as before and after a signal.
double likelihood(double p, double level, double noise) {
    const double x = 2 * std::sqrt(p * level) / noise;
    // ln I0(x), within 0.02.
    const double bessel = x < 3 ? std::log(1 + x * x / 4 * (1 + x * x / 16 * (1 + x * x / 36))) : x - 0.5 * std::log(2 * pi * x) + 1 / (8 * x);
    return std::log(std::exp(std::min(300.0, bessel - level / noise)) + 0.02);
}

}  // namespace

int dsp_twotone_tone(const float *iq, int count, double sample_rate, double hertz, double baud, double step, int steps, int places, double *power,
                     double *drift) try {
    std::vector<double> re(count + 1), im(count + 1);
    // The mixer turns by a fixed step, put right now and then.
    const double w = -2 * pi * hertz / sample_rate, dc = std::cos(w), ds = std::sin(w);
    double c = 1, s = 0;
    for (int k = 0; k < count; ++k) {
        if ((k & 1023) == 0) {
            c = std::cos(w * k);
            s = std::sin(w * k);
        }
        const double x = iq[2 * k], y = iq[2 * k + 1];
        re[k + 1] = re[k] + x * c - y * s;
        im[k + 1] = im[k] + x * s + y * c;
        const double next = c * dc - s * ds;
        s = c * ds + s * dc;
        c = next;
    }
    const auto at = [&](double t, double &x, double &y) {
        const int i = std::min(count - 1, static_cast<int>(t));
        const double f = t - i;
        x = re[i] + f * (re[i + 1] - re[i]);
        y = im[i] + f * (im[i + 1] - im[i]);
    };
    const double scale = 1 / (step * steps);
    for (int k = 0; k < places; ++k) {
        double ax, ay, mx, my, bx, by;
        at(k * step, ax, ay);
        at((k + steps / 2) * step, mx, my);
        at((k + steps) * step, bx, by);
        const double x = (bx - ax) * scale, y = (by - ay) * scale;
        power[k] = x * x + y * y;
        const double x1 = mx - ax, y1 = my - ay, x2 = bx - mx, y2 = by - my;
        drift[k] = std::atan2(x1 * y2 - y1 * x2, x1 * x2 + y1 * y2) * baud / pi;
    }
    return 0;
} catch (const std::bad_alloc &) {
    return -1;
}

int dsp_twotone_judge(const double *upper, const double *lower, int places, double noise, int reach, int steps, int rounds, double limit, double *evidence,
                      double *upper_level, double *lower_level) try {
    std::vector<double> weight(places), other(places), sum(places + 1), total(places + 1);
    // Start from the plain comparison; each round sharpens the levels.
    double a = 0, b = 0;
    for (int k = 0; k < places; ++k) {
        a += upper[k];
        b += lower[k];
    }
    for (int k = 0; k < places; ++k) weight[k] = upper[k] * std::max(b, 1e-30) > lower[k] * std::max(a, 1e-30) ? 1 : 0;
    for (int round = 0; round < rounds; ++round) {
        for (int k = 0; k < places; ++k) other[k] = 1 - weight[k];
        follow(upper, weight, places, noise, reach, steps, sum, total, upper_level);
        follow(lower, other, places, noise, reach, steps, sum, total, lower_level);
        for (int k = 0; k < places; ++k) {
            // Strong signals are held to a modest ratio: then a bit cut at its
            // middle still tells more than one cut near its edge.
            const double floor = std::max(noise, 0.04 * (upper_level[k] + lower_level[k]));
            const double l = likelihood(lower[k], lower_level[k], floor) - likelihood(upper[k], upper_level[k], floor);
            evidence[k] = std::min(limit, std::max(-limit, l));
            weight[k] = 1 / (1 + std::exp(evidence[k]));
        }
    }
    return 0;
} catch (const std::bad_alloc &) {
    return -1;
}

int dsp_twotone_changes(dsp_fft *fft, const double *values, int count, int reach, int size, double *power) try {
    const int used = std::min(count - reach, size);
    std::vector<float> x(2 * static_cast<size_t>(size));
    double mean = 0;
    for (int i = 0; i < used; ++i) {
        const double d = values[i + reach] - values[i];
        mean += d * d;
    }
    mean /= std::max(1, used);
    for (int i = 0; i < used; ++i) {
        const double d = values[i + reach] - values[i];
        x[2 * i] = static_cast<float>(d * d - mean);
    }
    dsp_fft_forward(fft, x.data(), x.data());
    for (int k = 0; k < size / 2; ++k) power[k] = static_cast<double>(x[2 * k]) * x[2 * k] + static_cast<double>(x[2 * k + 1]) * x[2 * k + 1];
    return 0;
} catch (const std::bad_alloc &) {
    return -1;
}

void dsp_twotone_turns(const float *iq, int count, double *turns) {
    turns[0] = 0;
    for (int i = 1; i < count; ++i) {
        const double a = iq[2 * i - 2], b = iq[2 * i - 1], c = iq[2 * i], d = iq[2 * i + 1];
        turns[i] = turns[i - 1] + std::atan2(a * d - b * c, a * c + b * d) / (2 * pi);
    }
    if (count > 0) turns[count] = turns[count - 1];
}
