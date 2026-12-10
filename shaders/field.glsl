// The Noiiise field: clouds of sand with depth, ported from the iOS app's
// NoiseField.metal. Shared by the Omarchy plugin (Qt RHI, compiled to .qsb)
// and the website (WebGL 2). scripts/build-shaders.py wraps this file in each
// target's header; nothing here is target specific.
//
// Color comes from the app's sand, adapted to the active theme. Every color is
// a step from the theme's background toward its "ink" (the foreground's
// lightness with the sand's hue, leaning toward the theme's warm accents at
// the deep end and its cool ones at the bright end), so the same math draws
// light sand on dark themes and dark sand on light ones.

float fieldHash(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

float fieldNoise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    float a = fieldHash(i);
    float b = fieldHash(i + vec2(1.0, 0.0));
    float c = fieldHash(i + vec2(0.0, 1.0));
    float d = fieldHash(i + vec2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// Must match GRAIN_CYCLE in field/Playback.js.
const float grainCycle = 1024.0;
const float PI = 3.14159265358979;

// Equal-power blend between two grain patterns: constant contrast, no
// synchronized stops.
float animatedGrain(vec2 position, float phase) {
    float stepIndex = mod(floor(phase), grainCycle);
    float angle = fract(phase) * PI * 0.5;
    float a = fieldNoise(position + vec2(17.0, 29.0) * stepIndex) - 0.5;
    float b = fieldNoise(position + vec2(17.0, 29.0) * mod(stepIndex + 1.0, grainCycle)) - 0.5;
    return a * cos(angle) + b * sin(angle);
}

float fieldFBM(vec2 p) {
    float value = 0.0;
    float weight = 1.0;
    float totalWeight = 0.0;
    const mat2 turn = mat2(0.8, 0.6, -0.6, 0.8);
    for (int i = 0; i < 4; ++i) {
        value += weight * fieldNoise(p);
        totalWeight += weight;
        p = turn * p * 2.03 + 5.7;
        weight *= 0.41;
    }
    return value / totalWeight;
}

float lumaOf(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }

// The app's sand curve (its highlight color): amber and rose at the deep end,
// steel and lavender at the bright end, warmest in between, never green.
const float sandLuma = 0.427;
vec3 sandHue(float b) {
    return mix(vec3(0.56, 0.40, 0.29), vec3(0.47, 0.53, 0.57), b)
        + sin(b * PI) * vec3(0.035, -0.09, 0.0);
}

// `c` rescaled to luma `target`, staying in gamut by giving up chroma.
vec3 withLuma(vec3 c, float target) {
    vec3 scaled = c * (target / max(lumaOf(c), 0.001));
    float top = max(max(scaled.r, scaled.g), scaled.b);
    if (top > 1.0) scaled = mix(scaled, vec3(target), (top - 1.0) / max(top - target, 0.001));
    return scaled;
}

// The color the sand steps toward from the background: the foreground's
// lightness carrying the sand's chroma, scaled with the theme's contrast so
// light and dark themes get the same color strength. It may sit outside the
// gamut; the field only ever goes part of the way there.
vec3 sandInk(vec3 hue, vec3 background, vec3 foreground) {
    float bg = lumaOf(background);
    float fg = lumaOf(foreground);
    // A theme whose foreground is about as light as its background still
    // gets sand: it steps away from the background, lighter on dark ones.
    if (abs(fg - bg) < 0.25) fg = bg + (bg < 0.5 ? 0.25 : -0.25);
    float contrast = abs(fg - bg);
    vec3 chroma = hue - vec3(lumaOf(hue));
    return vec3(fg) + chroma * (contrast / sandLuma) * 1.15;
}

// `screen` in pixels, y down. Returns the cloud color and its depth (0 a far
// gap, 1 a dense bank close to the glass).
//
// touch: xy pointer in pixels, z how long it has gathered (0...1).
// wave:  xy origin in pixels, z age in seconds, w strength (0 = none).
vec4 cloudColor(vec2 screen, vec2 resolution, float b, float loud, float life,
                float cloudTime, float seed, vec4 touch, vec4 wave,
                vec3 background, vec3 foreground, vec3 warm, vec3 cool) {
    float shortSide = max(1.0, min(resolution.x, resolution.y));

    // A held pointer draws the sand in toward it; a released one sends a
    // ring out that pushes the clouds as it passes, and lights its crest.
    vec2 toTouch = touch.xy - screen;
    float touchDistance = length(toTouch);
    vec2 position = screen + toTouch / max(touchDistance, 1.0)
        * touch.z * 26.0 * exp(-touchDistance * touchDistance / (2.0 * 70.0 * 70.0));
    float crest = 0.0;
    if (wave.w > 0.0) {
        vec2 fromWave = screen - wave.xy;
        float r = length(fromWave);
        float front = wave.z * 230.0;
        float x = (r - front) / (34.0 + wave.z * 30.0);
        float ring = exp(-x * x) * exp(-wave.z * 1.7) * wave.w;
        position -= fromWave / max(r, 1.0) * ring * 16.0;
        crest = ring;
    }

    vec2 centered = (position - 0.5 * resolution) / shortSide;
    vec2 seedOffset = vec2(seed, seed * 0.6180339);
    // Louder noise comes closer: the same clouds, larger.
    float scale = mix(2.8, 3.25, b) + 0.31 - loud * 0.42;
    vec2 p = centered * scale + seedOffset;

    float t = cloudTime * 0.28;
    vec2 drift = vec2(t * 0.48, -t * 0.4);
    vec2 warp = vec2(fieldFBM(p + drift + vec2(1.8, 3.2)), fieldFBM(p - drift + vec2(8.1, 5.4)));
    vec2 q = p * 1.55 + warp * (1.86 + loud * 0.36) + vec2(t * 0.09, -t * 0.23);
    float cloud = fieldFBM(q);
    const float e = 0.11;
    vec2 slope = vec2(fieldFBM(q + vec2(e, 0.0)) - cloud, fieldFBM(q + vec2(0.0, e)) - cloud) / e;
    float depth = smoothstep(0.20, 0.75, cloud);
    cloud += crest * 0.10 + touch.z * 0.05 * exp(-touchDistance * touchDistance / (2.0 * 50.0 * 50.0));

    vec3 normal = normalize(vec3(-slope * 0.22, 1.0));
    vec3 light = normalize(vec3(-0.42, -0.5, 0.72));
    float relief = dot(normal, light) - light.z;
    float sheen = pow(clamp(dot(reflect(-light, normal), vec3(0.0, 0.0, 1.0)), 0.0, 1.0), 14.0);
    float cover = (0.6 - loud) * (loud < 0.6 ? 0.17 : 0.09);
    float haze = smoothstep(0.20 + cover, 0.75 + cover, cloud);
    float patchiness = smoothstep(0.34 + cover, 0.74 + cover, warp.x * 0.45 + cloud * 0.65);
    float mist = fieldNoise(p * 0.8 + warp + vec2(3.7, t * 0.12));

    // The app's sand, its hue nudged toward the theme's own warm and cool
    // accents. Only its hue and chroma are kept: its lightness comes from the
    // theme, so the sand is light on dark themes and dark on light ones.
    vec3 hue = mix(sandHue(b), withLuma(mix(warm, cool, b), sandLuma), 0.4);
    // A broad drift leans parts of the field warmer or cooler.
    float tone = smoothstep(-0.22, 0.22, warp.y - warp.x) * 2.0 - 1.0;
    vec3 lean = withLuma(tone > 0.0 ? warm : cool, sandLuma);
    hue = mix(hue, mix(hue, lean, 0.5), abs(tone) * 0.35);
    vec3 ink = sandInk(hue, background, foreground);
    vec3 shadow = (ink - background) * 0.02;
    vec3 middle = (ink - background) * 0.28;
    vec3 highlight = (ink - background) * 0.72;

    // Everything below is a step from the background, so it works on light
    // and dark themes alike.
    vec3 step3 = mix(shadow, middle, clamp(haze * 1.15 + mist * 0.16, 0.0, 1.0));
    step3 = mix(step3, highlight, patchiness * patchiness * (0.38 + loud * 0.25) * mix(0.55, 1.0, life));
    // Volume is light: dim embers at the quiet end, a full field at the top.
    step3 *= (0.875 + mist * 0.28) * (0.5 + loud * (0.9 - 0.12 * loud));
    step3 *= 1.0 + relief * (0.75 + loud * 0.6) * mix(0.6, 1.0, life);
    step3 += highlight * sheen * haze * (0.05 + loud * 0.14) * life;
    step3 += highlight * crest * 0.35 * depth;
    // Louder sand is more saturated, as in the app.
    step3 = mix(vec3(lumaOf(step3)), step3, 0.8 + loud * 0.42 + haze * 0.07);
    // Paused, the field lies still and spent: ashen, dim and flat, but still sand.
    float spent = 1.0 - life;
    step3 = mix(step3, vec3(lumaOf(step3)), spent * 0.5) * (1.0 - spent * 0.3);

    vec2 uv = screen / max(resolution, vec2(1.0));
    float vignette = 1.0 - 0.3 * smoothstep(0.18, 0.8, length((uv - 0.5) * vec2(0.9, 1.0)));
    return vec4(background + step3 * vignette, depth);
}

// Adds the grain to a cloud color. `screen` in pixels; `grainSize` in pixels.
// pulse: xy center in pixels, z strength (-1...1): light breathing out on play.
vec3 grainColor(vec3 color, vec2 screen, vec2 resolution, float loud, float life,
                float grainPhase, float grainSize, float seed, vec4 pulse,
                vec3 background, vec3 foreground) {
    vec2 seedOffset = vec2(seed, seed * 0.6180339);
    float grain = animatedGrain(screen / max(grainSize, 0.5) - 0.5 + seedOffset, grainPhase);
    float coarse = animatedGrain(screen / max(grainSize, 0.5) * 0.58 - 0.5 + seedOffset, grainPhase + 0.37);

    vec3 ink = foreground - background;
    vec3 step3 = color - background;
    float inkLuma = lumaOf(ink);
    float level = abs(inkLuma) > 0.02 ? clamp(lumaOf(step3) / inkLuma, 0.0, 1.0) : 0.5;
    // Strongest in the midtones, velvety in deep shadow.
    float response = 0.45 + 2.6 * level * clamp(1.1 - level, 0.0, 1.0);
    // A desktop screen is seen from further away than a phone: quieter sand.
    response *= (0.52 + 0.8 * loud) * mix(0.78, 1.0, life) * 0.6;
    step3 *= 1.0 + (grain * 0.30 + coarse * 0.12) * response;
    step3 += ink * (grain * 0.075 + coarse * 0.04) * response;
    step3 += (grain - coarse) * response * 0.015 * abs(inkLuma) * vec3(1.0, -0.35, -0.9);

    vec2 fromPulse = (screen - pulse.xy) / max(1.0, min(resolution.x, resolution.y));
    step3 *= 1.0 + pulse.z * (0.08 + 0.2 * exp(-dot(fromPulse, fromPulse) * 3.0));
    return clamp(background + step3, 0.0, 1.0);
}
