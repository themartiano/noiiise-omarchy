/*
 * Noiiise core: the procedural noise every Noiiise build plays.
 *
 * One continuous brightness coordinate moves the spectral slope from deep
 * (about 1/f^2.2) to broadband, at equal perceived loudness. Volume follows a
 * decibel taper. Play and pause fade on an S-curve that ends in exact silence.
 *
 * This is a C port of the iOS app's NoiseDSP.swift, kept numerically faithful,
 * so the Omarchy plugin, the website (WebAssembly) and a macOS app (Swift
 * imports C directly) all sound the same. No allocation, locks or
 * transcendental math in the render loop; filter design happens in
 * nz_dsp_init only.
 */
#ifndef NOIIISE_H
#define NOIIISE_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define NZ_FILTER_STEPS 256
#define NZ_POLES 8

/* Shared design constants. Every front end reads these instead of its own copy. */
#define NZ_VOLUME_MINIMUM 0.01
#define NZ_VOLUME_DEFAULT 0.6
#define NZ_VOLUME_RANGE_DB 40.0
#define NZ_BRIGHTNESS_DEFAULT 0.1
#define NZ_MAXIMUM_VOLUME_GAIN 2.5390625
#define NZ_FADE_IN_SECONDS 0.24
#define NZ_FADE_OUT_SECONDS 0.16
#define NZ_MONO_FADE_SECONDS 0.05
#define NZ_SHARED_BELOW_HZ 300.0
#define NZ_INFRASOUND_BELOW_HZ 20.0

typedef struct nz_filter {
    double weights[NZ_POLES];
    double normalization;
} nz_filter;

/* Plain data, safe to embed or copy. About 21 KB, most of it the filter table. */
typedef struct nz_dsp {
    double sample_rate;
    uint64_t random[3]; /* left, right, shared */
    double crossover;
    double crossover_input[3];
    double crossover_output[3];
    double poles[NZ_POLES];
    nz_filter filters[NZ_FILTER_STEPS + 1];
    double dc_pole;
    double smoothing;
    double gain_smoothing;
    double fade_in_step;
    double fade_out_step;
    double mono_step;
    double weights[NZ_POLES];
    double left_history[NZ_POLES];
    double right_history[NZ_POLES];
    double normalization;
    double position;
    double target_position;
    double gain;
    double target_gain;
    double presence;
    double mono_mix;
    double mono_target;
    bool audible;
    double previous_input[2];
    double previous_output[2];
    double hp_b0, hp_b1, hp_b2, hp_a1, hp_a2;
    double hp_state[2][2];       /* first high-pass, per ear */
    double hp_state_again[2][2]; /* second high-pass, per ear */
} nz_dsp;

/* Prepare a generator. `seed` 0 picks the fixed default stream. */
void nz_dsp_init(nz_dsp *dsp, double sample_rate, uint64_t seed, double brightness);

/* Scalar targets only; cheap enough to call every buffer. */
void nz_dsp_set_targets(nz_dsp *dsp, double brightness, double volume, bool playing);

/* Slide the right ear onto the left ear's noise (over 50 ms), or back. */
void nz_dsp_set_mono(nz_dsp *dsp, bool mono);

/* Drop straight to silence; the next frames fade in from zero. */
void nz_dsp_silence(nz_dsp *dsp);

/* One stereo frame. */
void nz_dsp_next_frame(nz_dsp *dsp, float *left, float *right);

/* `frames` interleaved stereo frames (L R L R ...), mono setting applied. */
void nz_dsp_render_interleaved(nz_dsp *dsp, float *out, int frames);

/* Separate channel buffers, as Web Audio and Core Audio want them. */
void nz_dsp_render_planar(nz_dsp *dsp, float *left, float *right, int frames);

/* True once a pause has faded all the way out. */
bool nz_dsp_is_silent(const nz_dsp *dsp);

/* Volume control position (0.01...1) to linear amplitude, a 40 dB taper. */
double nz_volume_clamp(double volume);
double nz_volume_amplitude(double volume);
double nz_brightness_clamp(double brightness);
/* Spectral exponent for a brightness: 2.2 deep, 0 broadband. */
double nz_spectrum_exponent(double brightness);
/* The peak shaper applied after volume. */
double nz_shape_peak(double sample);

#ifdef __cplusplus
}
#endif

#endif
