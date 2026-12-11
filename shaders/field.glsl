// The Noiiise field: clouds of sand with depth, ported from the iOS app's
// NoiseField.metal. Shared by the Omarchy plugin (Qt RHI, compiled to .qsb)
// and the website (WebGL 2). scripts/build-shaders.py wraps this file in each
// target's header; nothing here is target specific.
//
// The colors are the app's own, whatever the theme: the noise is brown, pink
// or white sand, not the desktop's palette. Only the UI around it follows
// the theme.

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

// The clouds' noise repeats every cloudPeriod cells (far wider than any
// screen), so where the clouds have drifted to can be wrapped into that
// period: hours in, the shader still works with small, exact numbers.
// Must match CLOUD_PERIOD in Playback.js and cloudPeriod in the app.
const float cloudPeriod = 1024.0;

float cloudNoise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = p - i;
    vec2 u = f * f * (3.0 - 2.0 * f);
    float a = fieldHash(mod(i, cloudPeriod));
    float b = fieldHash(mod(i + vec2(1.0, 0.0), cloudPeriod));
    float c = fieldHash(mod(i + vec2(0.0, 1.0), cloudPeriod));
    float d = fieldHash(mod(i + vec2(1.0, 1.0), cloudPeriod));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// Four octaves, each turned and scaled from the last. Where the clouds are
// (the seed and their drift) comes as one offset per octave, worked out on
// the CPU in double precision and wrapped (Playback.cloudOffsets):
// octaves01 holds octaves 0 and 1, octaves23 octaves 2 and 3. `persistence`
// is how much each finer octave keeps: higher shows more detail.
float cloudFBM(vec2 p, vec4 octaves01, vec4 octaves23, float persistence) {
    const mat2 turn = mat2(0.8, 0.6, -0.6, 0.8);
    float w1 = persistence, w2 = w1 * persistence, w3 = w2 * persistence;
    float value = cloudNoise(p + octaves01.xy);
    p = turn * p * 2.03 + 5.7;
    value += w1 * cloudNoise(p + octaves01.zw);
    p = turn * p * 2.03 + 5.7;
    value += w2 * cloudNoise(p + octaves23.xy);
    p = turn * p * 2.03 + 5.7;
    value += w3 * cloudNoise(p + octaves23.zw);
    return value / (1.0 + w1 + w2 + w3);
}

float lumaOf(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }

// `screen` in pixels, y down. Returns the cloud color and its depth (0 a far
// gap, 1 a dense bank close to the glass).
//
// touch: xy pointer in pixels, z how long it has gathered (0...1).
// wave:  xy origin in pixels, z age in seconds, w strength (0 = none).
// warpA, warpB, flow: per-octave offsets of the three cloud layers, and
// mistOffset that of the haze (Playback.cloudOffsets).
vec4 cloudColor(vec2 screen, vec2 resolution, float b, float loud, float life,
                vec4 warpA01, vec4 warpA23, vec4 warpB01, vec4 warpB23,
                vec4 flow01, vec4 flow23, vec2 mistOffset, vec4 touch, vec4 wave) {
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
    // Louder noise comes closer: the same clouds, larger.
    float scale = mix(2.8, 3.25, b) + 0.31 - loud * 0.42;
    vec2 p = centered * scale;

    // Two layers drifting against each other warp a third that flows.
    vec2 warp = vec2(cloudFBM(p, warpA01, warpA23, 0.41), cloudFBM(p, warpB01, warpB23, 0.41));
    vec2 q = p * 1.55 + warp * (1.86 + loud * 0.36);
    // The clouds themselves keep a little more fine detail than the warp
    // that shapes them, so their edges and relief read finer.
    const float detail = 0.47;
    float cloud = cloudFBM(q, flow01, flow23, detail);
    const float e = 0.11;
    vec2 slope = vec2(cloudFBM(q + vec2(e, 0.0), flow01, flow23, detail) - cloud,
                      cloudFBM(q + vec2(0.0, e), flow01, flow23, detail) - cloud) / e;
    float depth = smoothstep(0.20, 0.75, cloud);
    cloud += crest * 0.10 + touch.z * 0.05 * exp(-touchDistance * touchDistance / (2.0 * 50.0 * 50.0));

    vec3 normal = normalize(vec3(-slope * 0.22, 1.0));
    vec3 light = normalize(vec3(-0.42, -0.5, 0.72));
    float relief = dot(normal, light) - light.z;
    float sheen = pow(clamp(dot(reflect(-light, normal), vec3(0.0, 0.0, 1.0)), 0.0, 1.0), 14.0);
    float cover = (0.6 - loud) * (loud < 0.6 ? 0.17 : 0.09);
    float haze = smoothstep(0.20 + cover, 0.75 + cover, cloud);
    float patchiness = smoothstep(0.34 + cover, 0.74 + cover, warp.x * 0.45 + cloud * 0.65);
    float mist = cloudNoise(p * 0.8 + warp + mistOffset);

    // A continuous chromatic curve of the same coordinate that controls the
    // spectral exponent. No color modes, palette weights, or blend regions.
    float warmth = sin(b * PI);
    vec3 shadow = mix(vec3(0.062, 0.0475, 0.0395), vec3(0.038, 0.048, 0.059), b)
                + warmth * vec3(0.0115, -0.0155, 0.001);
    vec3 middle = mix(vec3(0.31, 0.2425, 0.1975), vec3(0.24, 0.28, 0.315), b)
                + warmth * vec3(0.0475, -0.04, 0.0085);
    vec3 highlight = mix(vec3(0.58, 0.40, 0.28), vec3(0.47, 0.53, 0.575), b)
                   + warmth * vec3(0.0425, -0.10, 0.005);

    vec3 color = mix(shadow, middle, clamp(haze * 1.15 + mist * 0.16, 0.0, 1.0));
    color = mix(color, highlight, patchiness * patchiness * (0.40 + loud * 0.24) * mix(0.55, 1.0, life));
    // Volume is light: dim embers at the quiet end, a bright field at the top.
    color *= (0.875 + mist * 0.28) * (0.5 + loud * (0.9 - 0.12 * loud));
    // Depth: lit slopes rise, far slopes fall back, and dense crests catch a
    // little sheen. Flat regions keep their exact base color.
    color *= 1.0 + relief * (0.6 + loud * 0.57) * mix(0.6, 1.0, life);
    color += highlight * sheen * haze * (0.05 + loud * 0.14) * life;
    // A released pointer's ring lights the crest it raises.
    color += highlight * crest * 0.35 * depth;
    // Broad tonal drift: the same palette leans warmer or cooler across the
    // field, like light through uneven haze. Warm/cool only, never toward
    // green: amber and rose at the deep end, steel and lavender at the bright end.
    float tone = smoothstep(-0.22, 0.22, warp.y - warp.x) * 2.0 - 1.0;
    vec3 warm = mix(vec3(1.05, 0.98, 0.89), vec3(1.03, 1.0, 0.96), b);
    vec3 cool = mix(vec3(1.0, 0.94, 0.99), vec3(0.96, 0.98, 1.06), b);
    color *= mix(vec3(1.0), tone > 0.0 ? warm : cool, abs(tone));
    color = max(mix(vec3(lumaOf(color)), color, 0.86 + loud * 0.40 + haze * 0.07), 0.0);
    // Paused, the field lies still and spent: ashen, dim and flat. Playing
    // brings its color, light and depth back.
    float spent = 1.0 - life;
    vec3 ash = lumaOf(color) * vec3(0.97, 0.985, 1.03);
    color = mix(color, ash, spent * 0.72);
    color = mix(color, vec3(0.105, 0.10, 0.098), spent * 0.16) * (1.0 - spent * 0.3);

    vec2 uv = screen / max(resolution, vec2(1.0));
    float vignette = 1.0 - 0.25 * smoothstep(0.18, 0.8, length((uv - 0.5) * vec2(0.9, 1.0)));
    return vec4(color * vignette, depth);
}

// Adds the grain to a cloud color. `screen` in pixels; `grainSize` in pixels.
// pulse: xy center in pixels, z strength (-1...1): light breathing out on play.
vec3 grainColor(vec3 color, vec2 screen, vec2 resolution, float loud, float life,
                float grainPhase, float grainSize, float seed, vec4 pulse) {
    vec2 seedOffset = vec2(seed, seed * 0.6180339);
    float grain = animatedGrain(screen / max(grainSize, 0.5) - 0.5 + seedOffset, grainPhase);
    float coarse = animatedGrain(screen / max(grainSize, 0.5) * 0.58 - 0.5 + seedOffset, grainPhase + 0.37);

    // Film-like weighting: strongest in the midtones, velvety in deep shadow,
    // with a faint warm/cool chroma.
    float luma = lumaOf(color);
    float response = 0.45 + 2.6 * luma * clamp(1.1 - luma, 0.0, 1.0);
    // A desktop screen is seen from further away than a phone: quieter sand.
    response *= (0.52 + 0.8 * loud) * mix(0.78, 1.0, life) * 0.6;
    color *= 1.0 + (grain * 0.30 + coarse * 0.12) * response;
    color += (grain * 0.075 + coarse * 0.04) * response;
    color += (grain - coarse) * response * 0.03 * vec3(1.0, -0.35, -0.9);

    // Starting playback breathes light out from the pointer; pausing dims softly.
    vec2 fromPulse = (screen - pulse.xy) / max(1.0, min(resolution.x, resolution.y));
    color *= 1.0 + pulse.z * (0.05 + 0.13 * exp(-dot(fromPulse, fromPulse) * 3.0));
    return clamp(color, 0.0, 1.0);
}
