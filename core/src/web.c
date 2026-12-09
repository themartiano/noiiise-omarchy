/*
 * WebAssembly entry points for the website's AudioWorklet. One generator,
 * static buffers, no allocation: the worklet calls nz_web_render for each
 * 128-frame quantum and copies the two channels out of linear memory.
 */
#include "noiiise.h"

#define WEB_EXPORT(name) __attribute__((export_name(#name)))
#define WEB_FRAMES 4096

static nz_dsp dsp;
static float left[WEB_FRAMES];
static float right[WEB_FRAMES];

WEB_EXPORT(nz_web_init)
void nz_web_init(double sample_rate, double seed, double brightness) {
    nz_dsp_init(&dsp, sample_rate, (uint64_t)seed, brightness);
}

WEB_EXPORT(nz_web_set)
void nz_web_set(double brightness, double volume, int playing, int mono) {
    nz_dsp_set_targets(&dsp, brightness, volume, playing != 0);
    nz_dsp_set_mono(&dsp, mono != 0);
}

WEB_EXPORT(nz_web_render)
int nz_web_render(int frames) {
    if (frames > WEB_FRAMES) frames = WEB_FRAMES;
    nz_dsp_render_planar(&dsp, left, right, frames);
    return frames;
}

WEB_EXPORT(nz_web_left)
float *nz_web_left(void) { return left; }

WEB_EXPORT(nz_web_right)
float *nz_web_right(void) { return right; }

WEB_EXPORT(nz_web_silent)
int nz_web_silent(void) { return nz_dsp_is_silent(&dsp); }
