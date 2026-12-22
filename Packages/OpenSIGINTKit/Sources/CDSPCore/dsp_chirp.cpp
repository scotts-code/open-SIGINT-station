// open-SIGINT-station: C++ DSP core, finding slow frequency sweeps (chirps).
// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission: see LICENSE-EXCEPTION.md at the repository root.
//
// The method is described in include/dsp_chirp.h. No C++ exception crosses
// the C boundary.

#include "dsp_chirp.h"
#include "dsp_core.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <deque>
#include <memory>
#include <new>
#include <vector>

namespace {

/// Frames handled at once. The stacks add whole rows of this many frames,
/// which the compiler turns into vector instructions.
constexpr int kChunk = 64;
/// Bins in one block of the search.
constexpr int kBlockBins = 64;
/// Step between search rates. Halfway between two rates (2.2% off), a sweep
/// slides less than one and a half bins over a block.
constexpr double kRateStep = 1.045;
/// Chunks a stack's mean and spread are measured over before it reports.
constexpr int kWarmChunks = 8;
/// Weight of a chunk in the running mean and spread after that.
constexpr double kStatsWeight = 0.025;
/// A subband's z counts at most this much, so a burst of interference in
/// one or two subbands can't make a track.
constexpr float kMaximumZ = 6;
/// Taken off each subband's z: what a subband must exceed to extend a track.
constexpr float kPenalty = 1.2f;
constexpr float kStrictPenalty = 2.75f;
/// Fewest subbands in a track.
constexpr int kMinimumSubbands = 4;
/// Peaks closer in time than this are one sweep (paths of different length
/// from one sounder arrive within a few ms).
constexpr double kPeakSpacing = 0.040;
constexpr double kLn2 = 0.69314718055994530942;

/// ln(x) for x >= 1, within 0.0001: exponent bits plus a polynomial.
inline float fast_log(float x) {
    uint32_t bits;
    std::memcpy(&bits, &x, 4);
    const float e = static_cast<float>(static_cast<int32_t>(bits >> 23) - 127);
    bits = (bits & 0x007fffffu) | 0x3f800000u;
    float m;
    std::memcpy(&m, &bits, 4);
    const float t = m - 1.0f;
    const float p = t * (0.99949556f + t * (-0.49190896f + t * (0.28947478f + t * (-0.13606275f + t * 0.03215845f))));
    return p + e * 0.69314718f;
}

/// Sums along one slanted line over a run of bins, for every start time.
///
/// Entry x of `sums` is the sweep that enters the first bin at frame
/// (chunk start) - depth + x. After a chunk is added its first `chunk`
/// entries are complete.
struct Stack {
    int first_bin = 0;
    int bins = 0;
    int depth = 0;
    int boxcar = 1;
    std::vector<int> delays;
    std::vector<float> sums;
    std::vector<float> carry;
    double mean = 0;
    double variance = 0;
    int warm = 0;

    void setup(int first, int count, double frames_per_bin, int chunk) {
        first_bin = first;
        bins = count;
        delays.resize(static_cast<size_t>(count));
        for (int k = 0; k < count; k++) delays[static_cast<size_t>(k)] = static_cast<int>(std::lround(k * frames_per_bin));
        depth = delays.back();
        boxcar = std::max(1, static_cast<int>(std::lround(frames_per_bin)));
        sums.assign(static_cast<size_t>(depth + chunk), 0.0f);
        carry.assign(static_cast<size_t>(boxcar - 1), 0.0f);
    }

    /// Adds a chunk of cells (row-major by bin, `chunk` frames per row) and
    /// writes the newly complete, smoothed sums to `out`.
    void add(const float *cells, int chunk, float *out, std::vector<float> &scratch) {
        float *base = sums.data() + depth;
        for (int k = 0; k < bins; k++) {
            float *to = base - delays[static_cast<size_t>(k)];
            const float *from = cells + static_cast<size_t>(first_bin + k) * static_cast<size_t>(chunk);
            for (int i = 0; i < chunk; i++) to[i] += from[i];
        }
        if (boxcar == 1) {
            std::copy(sums.begin(), sums.begin() + chunk, out);
        } else {
            // A slow sweep stays in a bin for several frames: average them.
            const size_t back = carry.size();
            scratch.resize(back + static_cast<size_t>(chunk));
            std::copy(carry.begin(), carry.end(), scratch.begin());
            std::copy(sums.begin(), sums.begin() + chunk, scratch.begin() + static_cast<std::ptrdiff_t>(back));
            double running = 0;
            for (size_t i = 0; i < back; i++) running += scratch[i];
            const double scale = 1.0 / boxcar;
            for (int i = 0; i < chunk; i++) {
                running += scratch[back + static_cast<size_t>(i)];
                out[i] = static_cast<float>(running * scale);
                running -= scratch[static_cast<size_t>(i)];
            }
            std::copy(scratch.end() - static_cast<std::ptrdiff_t>(back), scratch.end(), carry.begin());
        }
        std::memmove(sums.data(), sums.data() + chunk, static_cast<size_t>(depth) * sizeof(float));
        std::fill(sums.end() - chunk, sums.end(), 0.0f);
    }

    /// Turns sums into z in place. False while the spread is still being
    /// measured. Values far out count as four deviations in the running
    /// figures, so a sweep doesn't hide itself.
    bool normalize(float *values, int count) {
        const bool ready = warm >= kWarmChunks;
        const double sd = std::sqrt(std::max(variance, 1e-12));
        const float center = static_cast<float>(mean);
        const float limit = ready ? static_cast<float>(4 * sd) : 1e30f;
        // Eight running sums, so the compiler can use vector instructions.
        float sums8[8] = {}, squares8[8] = {};
        int at = 0;
        for (; at + 8 <= count; at += 8) {
            for (int j = 0; j < 8; j++) {
                const float d = std::min(std::max(values[at + j] - center, -limit), limit);
                sums8[j] += d;
                squares8[j] += d * d;
            }
        }
        for (; at < count; at++) {
            const float d = std::min(std::max(values[at] - center, -limit), limit);
            sums8[0] += d;
            squares8[0] += d * d;
        }
        double sum = 0, squares = 0;
        for (int j = 0; j < 8; j++) {
            sum += sums8[j];
            squares += squares8[j];
        }
        const double shift = sum / count;
        if (ready) {
            const float inv = static_cast<float>(1 / sd);
            for (int i = 0; i < count; i++) values[i] = (values[i] - center) * inv;
            mean += kStatsWeight * shift;
            variance += kStatsWeight * (squares / count - variance);
        } else {
            // Welford over whole chunks: exact mean and variance so far.
            const double before = warm, after = warm + 1;
            const double about_new = squares / count - shift * shift;
            variance = (variance * before + about_new + shift * shift * before / after) / after;
            mean += shift / after;
            warm++;
        }
        return ready;
    }
};

/// The run of neighboring subbands with the largest sum of (z - penalty),
/// kept up to date as subbands come in (Kadane's algorithm).
struct Run {
    float now = 0, now_z = 0, now_excess = 0;
    float best = 0, best_z = 0, best_excess = 0;
    int32_t now_first = 0, now_count = 0;
    int32_t first = 0, last = 0, count = 0;

    void add(int subband, float z, float excess, float penalty) {
        if (now <= 0) {
            now = now_z = now_excess = 0;
            now_first = subband;
            now_count = 0;
        }
        now += z - penalty;
        now_z += z;
        now_excess += excess;
        now_count++;
        if (now > best) {
            best = now;
            best_z = now_z;
            best_excess = now_excess;
            first = now_first;
            last = subband;
            count = now_count;
        }
    }

    float score() const { return count >= kMinimumSubbands ? best_z / std::sqrt(static_cast<float>(count)) : 0; }
};

/// What has been heard so far for one start time.
///
/// A low penalty keeps weak sweeps whole but lets a strong one's ends run on
/// into noise. The best penalty is half the sweep's own mean z, so a second
/// run with a high penalty is used when it explains the sweep as well.
struct Candidate {
    Run loose, strict;
    int32_t seen_first = -1, seen_last = -1;

    void add(int subband, float z, float excess) {
        if (seen_first < 0) seen_first = subband;
        seen_last = subband;
        z = std::min(z, kMaximumZ);
        loose.add(subband, z, excess, kPenalty);
        strict.add(subband, z, excess, kStrictPenalty);
    }

    const Run &run() const { return strict.score() >= 0.9f * loose.score() ? strict : loose; }
};

/// All the subbands of one known rate.
struct RateBank {
    std::vector<Stack> stacks;
    /// Frames from the band's lower edge to each subband's.
    std::vector<int64_t> offsets;
    /// Candidates by start frame, in a ring.
    std::vector<Candidate> ring;
    size_t mask = 0;
    int64_t final_before = 0;
    // The peak being held until no higher one can follow.
    bool holding = false;
    int64_t peak_frame = 0;
    Candidate peak;
    float peak_level = 0;

    Candidate &at(int64_t frame) { return ring[static_cast<size_t>(frame) & mask]; }
};

struct SearchBank {
    double rate = 0;
    double frames_per_bin = 0;
    std::vector<Stack> stacks;  // one per block
};

}  // namespace

struct dsp_chirp {
    dsp_chirp_config config{};
    std::vector<double> rates;
    int n = 0, hop = 0;
    double bin_hz = 0, frame_seconds = 0;
    int first_bin = 0;  // in FFT-shifted order
    int bins = 0;
    int subband_bins = 0, subbands = 0, blocks = 0;

    dsp_fft *fft = nullptr;
    std::vector<float> window, windowed, spectrum;
    std::vector<float> pending;
    std::vector<float> reference;
    std::vector<float> power;  // kChunk rows of `bins`, frame-major
    std::vector<float> cells;  // `bins` rows of kChunk frames
    std::vector<float> paired; // `bins` rows of kChunk / 2 frames
    int row = 0;
    int64_t frames = 0;  // frames in finished chunks
    bool started = false;

    std::vector<RateBank> banks;
    std::vector<SearchBank> search;
    std::vector<float> scratch, line;
    std::deque<dsp_chirp_track> tracks;
    std::deque<dsp_chirp_hit> hits;

    ~dsp_chirp() { if (fft) dsp_fft_destroy(fft); }

    bool setup(const dsp_chirp_config &c) {
        config = c;
        if (!(c.sample_rate > 0) || !dsp_fft_size_supported(c.fft_size) || !(c.usable_half_width_hz > 0) || !(c.subband_hz > 0) ||
            c.rate_count < 0 || (c.rate_count > 0 && !c.rates)) return false;
        for (int i = 0; i < c.rate_count; i++) {
            if (!(c.rates[i] > 0) || !std::isfinite(c.rates[i])) return false;
            rates.push_back(c.rates[i]);
        }
        config.rates = nullptr;
        n = c.fft_size;
        hop = n / 2;
        bin_hz = c.sample_rate / n;
        frame_seconds = hop / c.sample_rate;
        const int half = std::min(n / 2 - 1, static_cast<int>(c.usable_half_width_hz / bin_hz));
        subband_bins = std::max(8, static_cast<int>(std::lround(c.subband_hz / bin_hz)));
        subbands = 2 * half / subband_bins;
        if (subbands < kMinimumSubbands) return false;
        bins = subbands * subband_bins;
        first_bin = n / 2 - bins / 2;
        blocks = bins / kBlockBins;

        fft = dsp_fft_create(n);
        if (!fft) return false;
        window.resize(static_cast<size_t>(n));
        dsp_window_fill(DSP_WINDOW_HANN, n, window.data());
        windowed.resize(2 * static_cast<size_t>(n));
        spectrum.resize(2 * static_cast<size_t>(n));
        const size_t size = static_cast<size_t>(bins) * kChunk;
        power.resize(size);
        cells.resize(size);
        reference.assign(static_cast<size_t>(bins), 0.0f);
        line.resize(kChunk);

        for (double rate : rates) {
            const double frames_per_bin = bin_hz / (rate * frame_seconds);
            RateBank bank;
            bank.stacks.resize(static_cast<size_t>(subbands));
            for (int b = 0; b < subbands; b++) {
                bank.stacks[static_cast<size_t>(b)].setup(b * subband_bins, subband_bins, frames_per_bin, kChunk);
                bank.offsets.push_back(std::llround(b * subband_bins * frames_per_bin));
            }
            const int64_t reach = bank.offsets.back() + bank.stacks.back().depth + 4 * kChunk;
            if (reach > (int64_t{1} << 24)) return false;
            size_t length = 1;
            while (length < static_cast<size_t>(reach)) length <<= 1;
            bank.ring.assign(length, Candidate());
            bank.mask = length - 1;
            bank.final_before = -bank.offsets.back() - bank.stacks.back().depth;
            banks.push_back(std::move(bank));
        }
        if (c.search_max > 0 && c.search_min > 0 && c.search_max >= c.search_min) {
            paired.resize(size / 2);
            for (double rate = c.search_min; rate <= c.search_max * 1.0001; rate *= kRateStep) {
                SearchBank bank;
                bank.rate = rate;
                bank.frames_per_bin = bin_hz / (rate * 2 * frame_seconds);
                bank.stacks.resize(static_cast<size_t>(blocks));
                for (int b = 0; b < blocks; b++) {
                    bank.stacks[static_cast<size_t>(b)].setup(b * kBlockBins, kBlockBins, bank.frames_per_bin, kChunk / 2);
                }
                search.push_back(std::move(bank));
            }
        }
        return true;
    }

    /// Frequency offset of the lower edge of usable bin k.
    double edge_hz(int k) const { return (first_bin + k - n / 2 - 0.5) * bin_hz; }

    void add_frame(const float *iq) {
        float *out = power.data() + static_cast<size_t>(row) * static_cast<size_t>(bins);
        for (int i = 0; i < n; i++) {
            windowed[2 * static_cast<size_t>(i)] = iq[2 * i] * window[static_cast<size_t>(i)];
            windowed[2 * static_cast<size_t>(i) + 1] = iq[2 * i + 1] * window[static_cast<size_t>(i)];
        }
        dsp_fft_forward(fft, windowed.data(), spectrum.data());
        // Usable bins, lowest frequency first: negative ones, then positive.
        const int negative = n / 2 - first_bin;
        const float *a = spectrum.data() + 2 * static_cast<size_t>(n / 2 + first_bin);
        for (int k = 0; k < negative; k++) out[k] = a[2 * k] * a[2 * k] + a[2 * k + 1] * a[2 * k + 1];
        const float *b = spectrum.data();
        for (int k = negative; k < bins; k++) {
            const int j = k - negative;
            out[k] = b[2 * j] * b[2 * j] + b[2 * j + 1] * b[2 * j + 1];
        }
        if (++row == kChunk) {
            finish_chunk();
            row = 0;
        }
    }

    void whiten() {
        if (!started) {
            // First guess of each bin's median: the geometric mean, which for
            // noise is 0.561 of the mean where the median is 0.693.
            std::vector<double> logs(static_cast<size_t>(bins), 0.0);
            for (int f = 0; f < kChunk; f++) {
                const float *p = power.data() + static_cast<size_t>(f) * static_cast<size_t>(bins);
                for (int k = 0; k < bins; k++) logs[static_cast<size_t>(k)] += std::log(std::max(p[k], 1e-30f));
            }
            for (int k = 0; k < bins; k++) {
                reference[static_cast<size_t>(k)] = static_cast<float>(std::exp(logs[static_cast<size_t>(k)] / kChunk) * kLn2 / 0.5614594836);
            }
            started = true;
        }
        // The running median moves by this fraction towards each new value.
        const float step = frames < 4 * kChunk ? 0.03f : 0.01f;
        const float up = 1 + step, down = 1 - step;
        const float scale = static_cast<float>(kLn2);
        for (int f = 0; f < kChunk; f++) {
            float *p = power.data() + static_cast<size_t>(f) * static_cast<size_t>(bins);
            if (*std::max_element(p, p + bins) <= 0) continue;  // samples the receiver dropped
            float *r = reference.data();
            for (int k = 0; k < bins; k++) {
                const float x = p[k], ref = r[k];
                r[k] = std::max(ref * (x > ref ? up : down), 1e-30f);
                p[k] = fast_log(1.0f + std::min(scale * x / ref, 1e12f));
            }
            for (int b = 0; b < subbands; b++) {
                float *q = p + static_cast<size_t>(b) * static_cast<size_t>(subband_bins);
                float sum = 0;
                for (int k = 0; k < subband_bins; k++) sum += q[k];
                const float mean = sum / static_cast<float>(subband_bins);
                for (int k = 0; k < subband_bins; k++) q[k] -= mean;
            }
        }
        // Turn frames into rows by bin, in tiles that stay in cache.
        constexpr int tile = 16;
        for (int k0 = 0; k0 < bins; k0 += tile) {
            const int k1 = std::min(bins, k0 + tile);
            for (int f = 0; f < kChunk; f++) {
                const float *p = power.data() + static_cast<size_t>(f) * static_cast<size_t>(bins);
                for (int k = k0; k < k1; k++) cells[static_cast<size_t>(k) * kChunk + static_cast<size_t>(f)] = p[k];
            }
        }
    }

    void finish_chunk() {
        const int64_t start = frames;
        whiten();
        for (size_t i = 0; i < banks.size(); i++) stack_rate(static_cast<int>(i), start);
        if (!search.empty()) search_chunk(start);
        frames += kChunk;
    }

    void stack_rate(int index, int64_t start) {
        RateBank &bank = banks[static_cast<size_t>(index)];
        for (int b = 0; b < subbands; b++) {
            Stack &stack = bank.stacks[static_cast<size_t>(b)];
            stack.add(cells.data(), kChunk, line.data(), scratch);
            // Entry i is the sweep entering this subband at `first` + i;
            // entries before the first sample are only partly summed.
            const int64_t first = start - stack.depth;
            const int skip = static_cast<int>(std::min<int64_t>(kChunk, std::max<int64_t>(0, -first + stack.boxcar - 1)));
            if (skip == kChunk) continue;
            const double sd = std::sqrt(std::max(stack.variance, 1e-12));
            if (!stack.normalize(line.data() + skip, kChunk - skip)) continue;
            const float per_cell = static_cast<float>(sd / stack.bins);
            const int64_t offset = first - bank.offsets[static_cast<size_t>(b)];
            for (int i = skip; i < kChunk; i++) {
                bank.at(offset + i).add(b, line[static_cast<size_t>(i)], line[static_cast<size_t>(i)] * per_cell);
            }
        }
        finalize(index, start + kChunk - bank.stacks.back().depth - bank.offsets.back());
    }

    /// Start frames before `end` can't gain more subbands: look for peaks.
    void finalize(int index, int64_t end) {
        RateBank &bank = banks[static_cast<size_t>(index)];
        const int64_t spacing = std::max<int64_t>(2, std::llround(kPeakSpacing / frame_seconds));
        for (int64_t frame = bank.final_before; frame < end; frame++) {
            Candidate &c = bank.at(frame);
            // The score decides whether there is a sweep. Its z are capped, so
            // a strong sweep scores the same over several frames: the summed
            // level, which isn't capped, finds the middle one.
            const Run &run = c.run();
            if (run.score() >= config.track_threshold && (!bank.holding || run.best_excess > bank.peak_level)) {
                bank.holding = true;
                bank.peak_level = run.best_excess;
                bank.peak = c;
                bank.peak_frame = frame;
            }
            c = Candidate();
            if (bank.holding && frame - bank.peak_frame >= spacing) release(index);
        }
        bank.final_before = std::max(bank.final_before, end);
    }

    void release(int index) {
        RateBank &bank = banks[static_cast<size_t>(index)];
        const Candidate &c = bank.peak;
        const Run &run = c.run();
        dsp_chirp_track t{};
        t.rate_index = index;
        // Bin 0's center is crossed in the middle of the frame, and a boxcar
        // of w frames ends (w - 1) / 2 after its middle.
        const double frame = static_cast<double>(bank.peak_frame) - 0.5 * (bank.stacks[0].boxcar - 1);
        t.first_hz = edge_hz(0) + 0.5 * bin_hz;
        t.crossing_sample = frame * hop + 0.5 * n;
        t.low_hz = edge_hz(run.first * subband_bins);
        t.high_hz = edge_hz((run.last + 1) * subband_bins);
        t.low_cut = run.first <= c.seen_first;
        t.high_cut = run.last >= c.seen_last;
        t.score = run.score();
        t.cell_excess = run.best_excess / static_cast<float>(run.count);
        tracks.push_back(t);
        bank.holding = false;
        bank.peak_level = 0;
    }

    void search_chunk(int64_t start) {
        constexpr int count = kChunk / 2;
        for (int k = 0; k < bins; k++) {
            const float *from = cells.data() + static_cast<size_t>(k) * kChunk;
            float *to = paired.data() + static_cast<size_t>(k) * count;
            for (int i = 0; i < count; i++) to[i] = 0.5f * (from[2 * i] + from[2 * i + 1]);
        }
        const int64_t pair_start = start / 2;
        for (int b = 0; b < blocks; b++) {
            dsp_chirp_hit best{};
            for (SearchBank &bank : search) {
                Stack &stack = bank.stacks[static_cast<size_t>(b)];
                stack.add(paired.data(), count, line.data(), scratch);
                const int64_t first = pair_start - stack.depth;
                const int skip = static_cast<int>(std::min<int64_t>(count, std::max<int64_t>(0, -first + stack.boxcar - 1)));
                if (skip == count) continue;
                const double sd = std::sqrt(std::max(stack.variance, 1e-12));
                if (!stack.normalize(line.data() + skip, count - skip)) continue;
                for (int i = skip; i < count; i++) {
                    const float z = line[static_cast<size_t>(i)];
                    if (z < config.hit_threshold || z <= best.z) continue;
                    best.z = z;
                    best.rate = bank.rate;
                    best.cell_excess = z * sd / stack.bins;
                    // Pair p covers frames 2p and 2p + 1.
                    const double pair = static_cast<double>(first + i) - 0.5 * (stack.boxcar - 1) +
                                        0.5 * (kBlockBins - 1) * bank.frames_per_bin;
                    best.center_sample = (2 * pair + 0.5) * hop + 0.5 * n;
                }
            }
            if (best.z > 0) {
                best.center_hz = edge_hz(b * kBlockBins) + 0.5 * kBlockBins * bin_hz;
                hits.push_back(best);
            }
        }
    }

    void process(const float *iq, size_t count) {
        const size_t frame = 2 * static_cast<size_t>(n), step = 2 * static_cast<size_t>(hop);
        size_t used = 0;
        const size_t floats = 2 * count;
        // Finish frames that began in the samples left from last time.
        if (!pending.empty()) {
            const size_t had = pending.size();
            const size_t take = std::min(floats, frame);
            pending.insert(pending.end(), iq, iq + take);
            size_t at = 0;
            while (at < had && at + frame <= pending.size()) {
                add_frame(pending.data() + at);
                at += step;
            }
            if (at < had) {  // all of the input went into `pending`
                pending.erase(pending.begin(), pending.begin() + static_cast<std::ptrdiff_t>(at));
                return;
            }
            used = at - had;
            pending.clear();
        }
        while (used + frame <= floats) {
            add_frame(iq + used);
            used += step;
        }
        if (used < floats) pending.assign(iq + used, iq + floats);
    }

    void finish() {
        // A last part chunk is dropped: at most 64 frames, about 0.1 s.
        for (size_t i = 0; i < banks.size(); i++) {
            finalize(static_cast<int>(i), frames);
            if (banks[i].holding) release(static_cast<int>(i));
        }
    }
};

dsp_chirp *dsp_chirp_create(const dsp_chirp_config *config) {
    if (!config) return nullptr;
    try {
        auto chirp = std::make_unique<dsp_chirp>();
        if (!chirp->setup(*config)) return nullptr;
        return chirp.release();
    } catch (const std::exception &) {
        return nullptr;
    }
}

void dsp_chirp_destroy(dsp_chirp *chirp) { delete chirp; }

int dsp_chirp_process(dsp_chirp *chirp, const float *iq, size_t count_complex) {
    if (!chirp || (!iq && count_complex > 0)) return -1;
    try {
        chirp->process(iq, count_complex);
        return 0;
    } catch (const std::exception &) {
        return -1;
    }
}

int dsp_chirp_finish(dsp_chirp *chirp) {
    if (!chirp) return -1;
    try {
        chirp->finish();
        return 0;
    } catch (const std::exception &) {
        return -1;
    }
}

int dsp_chirp_take_track(dsp_chirp *chirp, dsp_chirp_track *out) {
    if (!chirp || !out || chirp->tracks.empty()) return 0;
    *out = chirp->tracks.front();
    chirp->tracks.pop_front();
    return 1;
}

int dsp_chirp_take_hit(dsp_chirp *chirp, dsp_chirp_hit *out) {
    if (!chirp || !out || chirp->hits.empty()) return 0;
    *out = chirp->hits.front();
    chirp->hits.pop_front();
    return 1;
}

double dsp_chirp_block_hz(const dsp_chirp *chirp) { return chirp ? kBlockBins * chirp->bin_hz : 0; }
