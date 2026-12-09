/*
 * The C core against the iOS app's NoiseDSP.swift.
 *
 * tests/fixtures/swift-reference.f32 holds stereo frames the Swift generator
 * produced for the scenario below (seed 12345, 48 kHz): frames 0-4800, around
 * the change at 48000 (deep to bright, louder), around the pause at 96000, and
 * the silent tail. The C port must reproduce them.
 */
#include "noiiise.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>

static nz_dsp dsp;
static int failures = 0;

#define CHECK(cond, ...) do { if (!(cond)) { failures++; fprintf(stderr, "FAIL: " __VA_ARGS__); fputc('\n', stderr); } } while (0)

static const int windows[][2] = {{0, 4800}, {45600, 50400}, {93600, 98400}, {143000, 144000}};

static void test_swift_parity(const char *fixture) {
    FILE *file = fopen(fixture, "rb");
    CHECK(file != NULL, "cannot open %s", fixture);
    if (!file) return;
    static float reference[2 * 4800 * 4];
    size_t count = fread(reference, sizeof(float), sizeof reference / sizeof(float), file);
    fclose(file);
    size_t expected = 0;
    for (int w = 0; w < 4; w++) expected += 2 * (size_t)(windows[w][1] - windows[w][0]);
    CHECK(count == expected, "%s holds %zu samples, not %zu", fixture, count, expected);

    nz_dsp_init(&dsp, 48000, 12345, 0.1);
    nz_dsp_set_targets(&dsp, 0.1, 0.6, true);
    size_t index = 0;
    double max_difference = 0;
    for (int frame = 0; frame < 144000; frame++) {
        if (frame == 48000) nz_dsp_set_targets(&dsp, 0.8, 1.0, true);
        if (frame == 96000) nz_dsp_set_targets(&dsp, 0.4, 0.3, false);
        float left, right;
        nz_dsp_next_frame(&dsp, &left, &right);
        for (int w = 0; w < 4; w++) {
            if (frame >= windows[w][0] && frame < windows[w][1] && index + 1 < count) {
                max_difference = fmax(max_difference, fabs(left - reference[index]));
                max_difference = fmax(max_difference, fabs(right - reference[index + 1]));
                index += 2;
            }
        }
    }
    CHECK(index == count, "compared %zu of %zu reference samples", index, count);
    CHECK(max_difference < 1e-7, "differs from Swift by %g", max_difference);
    CHECK(nz_dsp_is_silent(&dsp), "pause did not reach exact silence");
    printf("swift parity: %zu samples, max difference %.3g\n", index, max_difference);
}

/* Every brightness plays at about the same loudness: brightening is not louder. */
static void test_equal_loudness(void) {
    double rms[5];
    for (int step = 0; step < 5; step++) {
        double brightness = step / 4.0;
        nz_dsp_init(&dsp, 48000, 99, brightness);
        nz_dsp_set_targets(&dsp, brightness, 0.6, true);
        double sum = 0;
        for (int frame = 0; frame < 96000; frame++) {
            float left, right;
            nz_dsp_next_frame(&dsp, &left, &right);
            if (frame >= 24000) sum += left * left + right * right;
        }
        rms[step] = sqrt(sum / (2 * 72000));
    }
    /* Signal RMS falls as brightness rises (K-weighting favors the highs), never rises. */
    for (int step = 1; step < 5; step++) CHECK(rms[step] <= rms[step - 1] * 1.05, "brightness %d louder in RMS", step);
    printf("rms deep→bright: %.4f %.4f %.4f %.4f %.4f\n", rms[0], rms[1], rms[2], rms[3], rms[4]);
}

static void test_volume_taper(void) {
    CHECK(fabs(nz_volume_amplitude(1) - 1) < 1e-12, "full volume is not unity");
    CHECK(fabs(20 * log10(nz_volume_amplitude(NZ_VOLUME_MINIMUM)) + 40) < 1e-9, "minimum is not -40 dB");
    CHECK(nz_volume_clamp(0) == NZ_VOLUME_MINIMUM, "volume does not stop at its minimum");
    CHECK(nz_volume_clamp(NAN) == NZ_VOLUME_DEFAULT, "NaN volume not defaulted");
    CHECK(nz_brightness_clamp(2) == 1 && nz_brightness_clamp(-1) == 0, "brightness not clamped");
}

static void test_peaks_and_mono(void) {
    nz_dsp_init(&dsp, 48000, 7, 0);
    nz_dsp_set_targets(&dsp, 0, 1, true);
    nz_dsp_set_mono(&dsp, true);
    static float buffer[2 * 48000];
    nz_dsp_render_interleaved(&dsp, buffer, 48000);
    float peak = 0;
    int differing = 0;
    for (int i = 0; i < 2 * 48000; i++) peak = fmaxf(peak, fabsf(buffer[i]));
    for (int frame = 4800; frame < 48000; frame++) differing += buffer[2 * frame] != buffer[2 * frame + 1];
    CHECK(peak < 0.92f, "peak %.3f escapes the shaper", peak);
    CHECK(differing == 0, "mono still differs in %d frames", differing);
}

int main(int argc, char **argv) {
    test_swift_parity(argc > 1 ? argv[1] : "tests/fixtures/swift-reference.f32");
    test_equal_loudness();
    test_volume_taper();
    test_peaks_and_mono();
    if (failures) {
        fprintf(stderr, "%d failure(s)\n", failures);
        return 1;
    }
    puts("dsp: ok");
    return 0;
}
