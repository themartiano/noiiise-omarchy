/*
 * Port of Noiiise/Audio/NoiseDSP.swift (iOS app). Comments there explain the
 * reasoning; the short version is kept here next to each step.
 *
 * A fractional-slope filter expressed as eight parallel fixed poles: the same
 * steady response as logarithmic pole/zero shelves, without coefficient-change
 * transients. Each ear filters its own source above 300 Hz and shares one
 * source below it, as in a real room. A fourth-order Linkwitz-Riley high-pass
 * removes infrasound. Every brightness is normalized to the same K-weighted
 * (ITU-R BS.1770) loudness, so brighter is never also louder.
 */
#include "noiiise.h"

#include <math.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

#define NZ_DEFAULT_SEED 0x8A5CD789635D2DFFull

static double clamp01(double value, double fallback) {
    if (!isfinite(value)) return fallback;
    return value < 0 ? 0 : (value > 1 ? 1 : value);
}

double nz_brightness_clamp(double brightness) { return clamp01(brightness, NZ_BRIGHTNESS_DEFAULT); }

double nz_spectrum_exponent(double brightness) { return 2.2 * (1 - nz_brightness_clamp(brightness)); }

double nz_volume_clamp(double volume) {
    if (!isfinite(volume)) return NZ_VOLUME_DEFAULT;
    return volume < NZ_VOLUME_MINIMUM ? NZ_VOLUME_MINIMUM : (volume > 1 ? 1 : volume);
}

/* Hearing is logarithmic: equal control distances make equal loudness steps. */
double nz_volume_amplitude(double volume) {
    return pow(10, -NZ_VOLUME_RANGE_DB * (1 - nz_volume_clamp(volume)) / (1 - NZ_VOLUME_MINIMUM) / 20);
}

static double volume_gain(double volume) { return nz_volume_amplitude(volume) * NZ_MAXIMUM_VOLUME_GAIN; }

double nz_shape_peak(double sample) {
    const double knee = 0.8, headroom = 0.12;
    double magnitude = fabs(sample);
    if (!(magnitude > knee)) return sample;
    double excess = magnitude - knee;
    double shaped = knee + headroom * excess / (headroom + excess);
    return sample < 0 ? -shaped : shaped;
}

/* ITU-R BS.1770 K-weighting power at `frequency`. */
static double loudness_weight(double frequency) {
    double f2 = frequency * frequency;
    const double high_pass = 38.13547, high_pass_q = 0.5003270;
    double hp_denominator = pow(high_pass * high_pass - f2, 2) + pow(frequency * high_pass / high_pass_q, 2);
    double high_pass_power = f2 * f2 / hp_denominator;
    const double shelf = 1681.974450955533, shelf_q = 0.7071752369554196;
    double a = pow(10, 3.999843853973347 / 40);
    double w = frequency / shelf, alpha = sqrt(a) / shelf_q * w;
    double numerator = pow(1 - a * w * w, 2) + alpha * alpha;
    double denominator = pow(a - w * w, 2) + alpha * alpha;
    return high_pass_power * a * a * numerator / denominator;
}

static uint64_t derive(uint64_t value) {
    uint64_t next = value + 0x9E3779B97F4A7C15ull;
    next = (next ^ (next >> 30)) * 0xBF58476D1CE4E5B9ull;
    next = (next ^ (next >> 27)) * 0x94D049BB133111EBull;
    next ^= next >> 31;
    return next == 0 ? 0x2545F4914F6CDD1Dull : next;
}

static double power_response(const double b[3], const double a[3], double cosine) {
    double cosine2 = 2 * cosine * cosine - 1;
    double pb = b[0] * b[0] + b[1] * b[1] + b[2] * b[2] + 2 * (b[0] * b[1] + b[1] * b[2]) * cosine + 2 * b[0] * b[2] * cosine2;
    double pa = a[0] * a[0] + a[1] * a[1] + a[2] * a[2] + 2 * (a[0] * a[1] + a[1] * a[2]) * cosine + 2 * a[0] * a[2] * cosine2;
    return pb / pa;
}

static void update_filter(nz_dsp *dsp) {
    double coordinate = dsp->position * NZ_FILTER_STEPS;
    int lower = (int)coordinate;
    if (lower > NZ_FILTER_STEPS - 1) lower = NZ_FILTER_STEPS - 1;
    double fraction = coordinate - lower;
    const nz_filter *a = &dsp->filters[lower], *b = &dsp->filters[lower + 1];
    for (int i = 0; i < NZ_POLES; i++) dsp->weights[i] = a->weights[i] + (b->weights[i] - a->weights[i]) * fraction;
    dsp->normalization = a->normalization + (b->normalization - a->normalization) * fraction;
}

typedef struct response_point {
    double cosine, weight, loudness, kept;
} response_point;

void nz_dsp_init(nz_dsp *dsp, double sample_rate, uint64_t seed, double brightness) {
    *dsp = (nz_dsp){0};
    double rate = isfinite(sample_rate) ? fmax(8000, fmin(192000, sample_rate)) : 48000;
    dsp->sample_rate = rate;
    uint64_t left = seed == 0 ? NZ_DEFAULT_SEED : seed;
    uint64_t right = derive(left), shared = derive(right);
    dsp->random[0] = left;
    dsp->random[1] = right;
    dsp->random[2] = shared;

    double warped = tan(M_PI * NZ_SHARED_BELOW_HZ / rate);
    dsp->crossover = (warped - 1) / (warped + 1);
    dsp->dc_pole = exp(-2 * M_PI * 8 / rate);

    double corner = 2 * M_PI * NZ_INFRASOUND_BELOW_HZ / rate;
    double alpha = sin(corner) / sqrt(2), a0 = 1 + alpha;
    dsp->hp_b0 = (1 + cos(corner)) / 2 / a0;
    dsp->hp_b1 = -(1 + cos(corner)) / a0;
    dsp->hp_b2 = (1 + cos(corner)) / 2 / a0;
    dsp->hp_a1 = -2 * cos(corner) / a0;
    dsp->hp_a2 = (1 - alpha) / a0;
    const double hp_b[3] = {dsp->hp_b0, dsp->hp_b1, dsp->hp_b2};
    const double hp_a[3] = {1, dsp->hp_a1, dsp->hp_a2};

    dsp->smoothing = 1 - exp(-1 / (0.030 * rate));
    dsp->gain_smoothing = 1 - exp(-1 / (0.020 * rate));
    dsp->fade_in_step = 1 / (NZ_FADE_IN_SECONDS * rate);
    dsp->fade_out_step = 1 / (NZ_FADE_OUT_SECONDS * rate);
    dsp->mono_step = 1 / (NZ_MONO_FADE_SECONDS * rate);

    double upper = fmin(16000, rate * 0.4);
    double spacing = pow(upper / 20, 1.0 / 8);
    double frequencies[NZ_POLES];
    for (int i = 0; i < NZ_POLES; i++) {
        frequencies[i] = 20 * pow(spacing, (double)i);
        dsp->poles[i] = exp(-2 * M_PI * frequencies[i] / rate);
    }

    /* Expected power on a logarithmic grid; fixed terms cached once. */
    response_point points[256];
    double step = log(rate * 0.5) / 256;
    for (int i = 0; i < 256; i++) {
        double lo = exp(i * step), hi = exp((i + 1) * step);
        double frequency = sqrt(lo * hi);
        double cosine = cos(2 * M_PI * frequency / rate);
        double denominator = 1.0;
        for (int p = 0; p < NZ_POLES; p++) denominator *= 1 + dsp->poles[p] * dsp->poles[p] - 2 * dsp->poles[p] * cosine;
        double dc_power = (2 - 2 * cosine) / (1 + dsp->dc_pole * dsp->dc_pole - 2 * dsp->dc_pole * cosine);
        double weight = (hi - lo) / (rate * 0.5) * dc_power / denominator / 3;
        double once = power_response(hp_b, hp_a, cosine);
        points[i] = (response_point){cosine, weight, weight * loudness_weight(frequency), once * once};
    }

    /* Expand each setting into parallel fixed-pole residues, normalized to
     * the deepest setting's loudness before the infrasound high-pass. */
    static const int steps = NZ_FILTER_STEPS;
    double reference_loudness = 0;
    for (int index = 0; index <= steps; index++) {
        double position = (double)index / steps;
        double shift = pow(spacing, nz_spectrum_exponent(position) / 2);
        double zeros[NZ_POLES];
        for (int i = 0; i < NZ_POLES; i++) zeros[i] = exp(-2 * M_PI * frequencies[i] * shift / rate);
        double variance = 0, loudness = 0, unfiltered_loudness = 0;
        for (int p = 0; p < 256; p++) {
            double numerator = 1.0;
            for (int i = 0; i < NZ_POLES; i++) numerator *= 1 + zeros[i] * zeros[i] - 2 * zeros[i] * points[p].cosine;
            variance += points[p].weight * numerator;
            unfiltered_loudness += points[p].loudness * numerator;
            loudness += points[p].loudness * numerator * points[p].kept;
        }
        variance = fmax(variance, 1e-12);
        loudness = fmax(loudness, 1e-12);
        unfiltered_loudness = fmax(unfiltered_loudness, 1e-12);
        if (index == 0) reference_loudness = 0.15 * 0.15 * unfiltered_loudness / variance;
        double normalization = sqrt(reference_loudness / loudness);
        nz_filter *filter = &dsp->filters[index];
        for (int i = 0; i < NZ_POLES; i++) {
            double residue = 1.0;
            for (int j = 0; j < NZ_POLES; j++) {
                residue *= dsp->poles[i] - zeros[j];
                if (i != j) residue /= dsp->poles[i] - dsp->poles[j];
            }
            filter->weights[i] = residue * normalization;
        }
        filter->normalization = normalization;
    }

    double start = nz_brightness_clamp(brightness);
    dsp->position = start;
    dsp->target_position = start;
    update_filter(dsp);
}

void nz_dsp_set_targets(nz_dsp *dsp, double brightness, double volume, bool playing) {
    dsp->target_gain = volume_gain(volume);
    dsp->audible = playing;
    /* From silence only the fade shapes the start, at the chosen volume. */
    if (dsp->presence == 0) dsp->gain = dsp->target_gain;
    dsp->target_position = nz_brightness_clamp(brightness);
}

void nz_dsp_set_mono(nz_dsp *dsp, bool mono) { dsp->mono_target = mono ? 1 : 0; }

void nz_dsp_silence(nz_dsp *dsp) { dsp->presence = 0; }

bool nz_dsp_is_silent(const nz_dsp *dsp) { return !dsp->audible && dsp->presence == 0; }

static inline uint64_t xorshift(uint64_t *state) {
    uint64_t s = *state;
    s ^= s >> 12;
    s ^= s << 25;
    s ^= s >> 27;
    *state = s;
    return s * 2685821657736338717ull;
}

static inline double sum8(const double a[NZ_POLES], const double b[NZ_POLES]) {
    /* Pairwise, as SIMD8.sum() reduces. */
    double p0 = a[0] * b[0] + a[4] * b[4], p1 = a[1] * b[1] + a[5] * b[5];
    double p2 = a[2] * b[2] + a[6] * b[6], p3 = a[3] * b[3] + a[7] * b[7];
    return (p0 + p2) + (p1 + p3);
}

void nz_dsp_next_frame(nz_dsp *dsp, float *out_left, float *out_right) {
    const double unit = 2.0 / 9007199254740992.0;
    double sources[3];
    for (int lane = 0; lane < 3; lane++) sources[lane] = (double)(xorshift(&dsp->random[lane]) >> 11) * unit - 1;
    double passed[3];
    for (int lane = 0; lane < 3; lane++) {
        passed[lane] = dsp->crossover * sources[lane] + dsp->crossover_input[lane] - dsp->crossover * dsp->crossover_output[lane];
        dsp->crossover_input[lane] = sources[lane];
        dsp->crossover_output[lane] = passed[lane];
    }
    /* Each ear: the high part of its own source, the low part of the shared one. */
    double shared = (sources[2] + passed[2]) * 0.5;
    double input_left = (sources[0] - passed[0]) * 0.5 + shared;
    double input_right = (sources[1] - passed[1]) * 0.5 + shared;

    if (dsp->position != dsp->target_position) {
        dsp->position += (dsp->target_position - dsp->position) * dsp->smoothing;
        if (fabs(dsp->position - dsp->target_position) < 1e-9) dsp->position = dsp->target_position;
        update_filter(dsp);
    }
    double sample_left = input_left * dsp->normalization + sum8(dsp->weights, dsp->left_history);
    double sample_right = input_right * dsp->normalization + sum8(dsp->weights, dsp->right_history);
    for (int i = 0; i < NZ_POLES; i++) {
        dsp->left_history[i] = input_left + dsp->poles[i] * dsp->left_history[i];
        dsp->right_history[i] = input_right + dsp->poles[i] * dsp->right_history[i];
    }
    dsp->gain += dsp->gain_smoothing * (dsp->target_gain - dsp->gain);
    /* A finite fade: it reaches exact silence, never a denormal tail. */
    dsp->presence = dsp->audible ? fmin(1, dsp->presence + dsp->fade_in_step) : fmax(0, dsp->presence - dsp->fade_out_step);
    double fade = dsp->presence * dsp->presence * (3 - 2 * dsp->presence);

    double sample[2] = {sample_left, sample_right};
    double result[2];
    for (int ear = 0; ear < 2; ear++) {
        double filtered = sample[ear] - dsp->previous_input[ear] + dsp->dc_pole * dsp->previous_output[ear];
        dsp->previous_input[ear] = sample[ear];
        dsp->previous_output[ear] = filtered;
        double once = dsp->hp_b0 * filtered + dsp->hp_state[ear][0];
        dsp->hp_state[ear][0] = dsp->hp_b1 * filtered - dsp->hp_a1 * once + dsp->hp_state[ear][1];
        dsp->hp_state[ear][1] = dsp->hp_b2 * filtered - dsp->hp_a2 * once;
        double audible = dsp->hp_b0 * once + dsp->hp_state_again[ear][0];
        dsp->hp_state_again[ear][0] = dsp->hp_b1 * once - dsp->hp_a1 * audible + dsp->hp_state_again[ear][1];
        dsp->hp_state_again[ear][1] = dsp->hp_b2 * once - dsp->hp_a2 * audible;
        result[ear] = audible;
    }
    /* Shape peaks after the volume, so the shaper only bends what would clip. */
    double scale = dsp->gain * fade;
    *out_left = (float)nz_shape_peak(result[0] * scale);
    *out_right = (float)nz_shape_peak(result[1] * scale);
}

static inline void narrow(nz_dsp *dsp, float *left, float *right) {
    if (dsp->mono_mix != dsp->mono_target) {
        dsp->mono_mix = dsp->mono_target > dsp->mono_mix ? fmin(dsp->mono_target, dsp->mono_mix + dsp->mono_step)
                                                         : fmax(dsp->mono_target, dsp->mono_mix - dsp->mono_step);
    }
    if (dsp->mono_mix <= 0) return;
    if (dsp->mono_mix >= 1) { *right = *left; return; }
    *right = *right + (*left - *right) * (float)dsp->mono_mix;
}

void nz_dsp_render_interleaved(nz_dsp *dsp, float *out, int frames) {
    for (int frame = 0; frame < frames; frame++) {
        float left, right;
        nz_dsp_next_frame(dsp, &left, &right);
        narrow(dsp, &left, &right);
        out[2 * frame] = left;
        out[2 * frame + 1] = right;
    }
}

void nz_dsp_render_planar(nz_dsp *dsp, float *left, float *right, int frames) {
    for (int frame = 0; frame < frames; frame++) {
        nz_dsp_next_frame(dsp, &left[frame], &right[frame]);
        narrow(dsp, &left[frame], &right[frame]);
    }
}
