// The part of RATTLED that runs on the graphics processor. Everything else is Rattle.
#include <metal_stdlib>
using namespace metal;

struct Frame {
    float4x4 vp, ivp, shadow;
    float4 cam;      // position, time
    float4 sun;      // direction to the sun, strength
    float4 player;   // position, hurt
    float4 res;      // size of the scene, and one pixel
    float4 grid;     // origin x and z of the light grid, cell size, cells per side
    float4 fx;       // white flash, slow motion, death, exposure
    float4 right, up, fwd;
    float4 waves[8]; // x, z, radius, strength
    float4 look[12]; // how the stage looks: see LOOKS in world.rt
    float4 bent;     // the hero's x and z, the curve of the closed world, how far the ground is broken
    float4 hole;     // x, z, strength of the hole in the sky, and how far the sky is torn
    float4 surge;    // the way of the wall of water, how far its front is, its height
    float4 sea;      // the sea's level, how thin the fog is, how far the ground is drawn, the hole's height
    float4 water;    // origin of the moving water's cells, the size of a cell, cells per side
    float4 air;      // how far the things in the air have been blown, and lightning
    float4 more;     // the camera's distance from the hero compared to the usual one, -, -, -
    float4 site[256], plate[256];
};
struct Vertex { packed_float3 p, n; packed_float4 d; };
struct Instance { float4 a, b, c; };  // position, yaw | scale, phase, flash, dissolve | pitch, roll, seed, kind
struct Light { float4 at, color; };
struct Beam { float4 a, b, color; };  // start, width | end, softness | colour, alpha
struct Part { float4 a, b, c; };      // position, size | velocity, kind | colour, alpha

constexpr sampler wrap(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
constexpr sampler edge(filter::linear, address::clamp_to_edge);
constexpr sampler shade_s(filter::linear, address::clamp_to_edge, compare_func::less_equal);

#define SUN f.look[0].rgb
constant float HIP = 0.52;

// A long hill in front of the place where the game begins: `hill` in math.rt.
float hill(float2 p) {
    float2 q = float2(p.x / 210.0, (p.y - 66.0 - 5.0 * sin(p.x * 0.031)) / 38.0);
    q = max(1.0 - q * q, 0.0);
    q *= q;
    return q.x * q.y * (17.5 + 2.6 * sin(p.x * 0.057 + 0.8));
}
float ground_h(float2 p) {
    return hill(p) + sin(p.x * 0.043) * cos(p.y * 0.037 + 1.3) * 1.1 + sin(p.x * 0.017 + p.y * 0.021) * 1.4
        + sin(p.x * 0.11 + 0.7) * sin(p.y * 0.093) * 0.28;
}
float3 ground_n(float2 p) {
    float e = 0.2, h = ground_h(p);
    return normalize(float3(h - ground_h(p + float2(e, 0)), e, h - ground_h(p + float2(0, e))));
}

// ---------------------------------------------------------------- the ground when it breaks, and the world when it closes

float2 near_way(float2 a, float2 b) { float2 d = a - b; return d - floor(d / 256.0 + 0.5) * 256.0; }
struct Plate { int k, other; float2 d, across, out; float edge; };   // other: the next plate, and across: the way from its site
Plate plate_at(float2 q, constant Frame& f, constant uchar2* tiles) {
    int2 t = int2(floor(q * 2.0)) & 511;
    uchar2 ab = tiles[t.y * 512 + t.x];
    float2 a = near_way(q, f.site[ab.x].xy), b = near_way(q, f.site[ab.y].xy);
    float apart = length(a - b) + 1e-3, e = (dot(b, b) - dot(a, a)) / (2.0 * apart);
    Plate p;
    if (e < 0.0) { p.k = ab.y; p.d = b; p.other = ab.x; p.across = a; p.out = (b - a) / apart; p.edge = -e; }
    else { p.k = ab.x; p.d = a; p.other = ab.y; p.across = b; p.out = (a - b) / apart; p.edge = e; }
    return p;
}
float lift_at(float2 q, constant Frame& f, constant uchar2* tiles) {
    if (f.bent.w <= 0.0) return 0.0;
    Plate p = plate_at(q, f, tiles);
    float4 n = f.plate[p.k];
    return n.x + dot(n.yz, p.d);
}
float ground_at(float2 q, constant Frame& f, constant uchar2* tiles) { return ground_h(q) + lift_at(q, f, tiles); }
// The world rolls up into a ball around the hero.
float3 bend(float3 p, constant Frame& f) {
    float curve = f.bent.z;
    if (curve < 1e-6) return p;
    float2 v = p.xz - f.bent.xy;
    float d = length(v);
    if (d < 1e-3) return p;
    float r = 1.0 / curve, a = min(d * curve, 3.14159), out = (r - p.y) * sin(a) / d;
    return float3(f.bent.x + v.x * out, r - (r - p.y) * cos(a), f.bent.y + v.y * out);
}
float4 clip_of(float3 p, constant Frame& f) { return f.vp * float4(bend(p, f), 1.0); }
// The way to the eye, as someone sees it who stands at `p` with the ground below them.
float3 to_eye(float3 p, constant Frame& f) {
    float curve = f.bent.z;
    if (curve < 1e-6) return f.cam.xyz - p;
    float3 w = f.cam.xyz - bend(p, f);
    float2 v = p.xz - f.bent.xy;
    float d = length(v) + 1e-4;
    v /= d;
    float a = min(d * curve, 3.14159), c = cos(a), s = sin(a), along = dot(w.xz, v);
    return float3(w.xz - v * along + v * (along * c + w.y * s), w.y * c - along * s).xzy;
}
float hash1(uint n) { n = (n << 13) ^ n; n = n * (n * n * 15731 + 789221) + 1376312589; return float(n & 0x7fffffff) / float(0x7fffffff); }
float ign(float2 p) { return fract(52.9829189 * fract(dot(p, float2(0.06711056, 0.00583715)))); }

// ---------------------------------------------------------------- sky and light

// The sun's disc hangs lower than the light comes from. Else every shadow would cross the screen.
float3 disc_at(constant Frame& f) { return normalize(f.sun.xyz - float3(0.0, 0.165, 0.0)); }

// Under the broken ground it gets darker with the depth, or the gaps would look like holes in the picture.
float depth_dark(float3 d, constant Frame& f) {
    return d.y < 0.0 ? mix(1.0, 0.10, f.bent.w * smoothstep(0.02, 0.28, -d.y)) : 1.0;
}
float3 sky_base(float3 d, constant Frame& f) {
    float s = max(dot(d, disc_at(f)), 0.0);
    // Under the broken ground there is sky again.
    float up = max(d.y, -d.y * f.bent.w);
    float side = 0.5 + 0.5 * dot(normalize(d.xz + 1e-4), normalize(f.sun.xz));
    float3 zenith = f.look[2].rgb;
    float3 low = mix(f.look[3].rgb, f.look[4].rgb, pow(side, 3.0));
    float3 c = mix(low, zenith, 1.0 - exp(-up * 4.2));
    c += SUN * (0.55 * pow(s, 8.0) + 1.3 * pow(s, 64.0)) * (0.15 + 0.85 * f.look[1].w);
    c += float3(0.30, 0.42, 0.55) * f.air.w * (0.4 + 0.6 * up);
    return c * depth_dark(d, f);
}

// Another sky behind ours: clouds of light, and far more stars.
float3 beyond(float3 d, constant Frame& f, texture2d<float> noise) {
    float t = f.cam.w;
    float2 q = float2(atan2(d.x, d.z) * 1.3, d.y * 1.9);
    float2 w = noise.sample(wrap, q * 0.16 + t * 0.0025, level(0)).rg - 0.5;
    float a = noise.sample(wrap, q * 0.22 + w * 0.55, level(0)).r, b = noise.sample(wrap, q * 0.41 - w * 0.70 + 0.4, level(0)).g;
    float3 c = float3(0.05, 0.010, 0.13) + float3(1.5, 0.24, 1.05) * pow(a, 3.2) * 2.2 + float3(0.10, 0.75, 1.5) * pow(b, 3.6) * 2.4;
    c += float3(1.6, 0.85, 0.45) * pow(saturate(a * b * 2.4), 4.0) * 1.3;
    float star = noise.sample(wrap, q * 1.5, level(0)).a, fine = noise.sample(wrap, q * 3.1 + 0.3, level(0)).a;
    return c * 0.40 + smoothstep(0.975, 1.0, star) * 3.0 + smoothstep(0.985, 1.0, fine) * 1.2;
}

// Where the sky is torn open: 1 inside. `rim` is bright along the edge.
float torn(float3 d, constant Frame& f, texture2d<float> noise, thread float& rim) {
    rim = 0.0;
    float open = f.hole.w;
    if (open <= 0.001 || d.y < -0.05) return 0.0;
    float2 to = normalize(f.hole.xy - f.cam.xz + 1e-3);
    float ang = atan2(d.x * to.y - d.z * to.x, dot(d.xz, to));
    float high = atan2(f.sea.w - f.cam.y, length(f.hole.xy - f.cam.xz));
    float2 q = float2(ang, asin(clamp(d.y, -1.0, 1.0)) - high);
    q = float2(q.x * 0.94 + q.y * 0.34, q.y * 0.94 - q.x * 0.34);
    // Zigzags of glass, large and small.
    float jag = (abs(fract(q.x * 2.3 + 0.1) - 0.5) - 0.25) * 0.20 + (abs(fract(q.x * 6.1) - 0.5) - 0.25) * 0.075 + (noise.sample(wrap, float2(q.x * 0.9, 0.2), level(0)).r - 0.5) * 0.10;
    float wide = open * (0.30 * pow(saturate(1.0 - abs(q.x) / (0.25 + 1.75 * open)), 0.75));
    float edge = wide * (0.75 + 0.6 * noise.sample(wrap, float2(q.x * 1.9, 0.6), level(0)).g) - abs(q.y - jag);
    // Thin cracks run out of the tear.
    float web = noise.sample(wrap, q * 0.55 + 0.13, level(0)).b;
    float crack = smoothstep(0.030, 0.0, web) * smoothstep(0.55 * open, 0.0, abs(q.y - jag) - wide) * smoothstep(1.9, 0.8, abs(q.x)) * open;
    rim = (exp(-abs(edge) * 46.0) * 1.6 + exp(-abs(edge) * 9.0) * 0.30) * step(0.002, wide) + crack * 1.2;
    return smoothstep(0.0, 0.008, edge) * step(0.002, wide);
}

float3 plain_sky(float3 d, constant Frame& f, texture2d<float> noise) {
    float3 c = sky_base(d, f);
    float s = max(dot(d, disc_at(f)), 0.0);
    float t = f.cam.w;
    // Stars, away from the sun.
    float2 q = d.xz / (abs(d.y) + 0.35);
    float star = noise.sample(wrap, q * 0.9, level(0)).a;
    c += smoothstep(0.985, 1.0, star) * 0.5 * f.look[2].w * smoothstep(0.12, 0.5, d.y) * (1.0 - s);
    // The sun, cut by bands of cloud.
    float disc = smoothstep(0.99655, 0.99700, s) * f.look[1].w;
    c += SUN * disc * float3(26.0, 30.0, 34.0) * (0.55 + 0.45 * smoothstep(-0.02, 0.12, d.y));
    // When the ground breaks, there are clouds below as well.
    float y = d.y > 0.0 ? d.y : -d.y * f.bent.w;
    if (y > 0.0) {
        float2 u = d.xz / (y + 0.10) + (d.y < 0.0 ? 3.7 : 0.0);
        float n1 = noise.sample(wrap, u * 0.055 + float2(t * 0.0016, 0), level(0)).r;
        float n2 = noise.sample(wrap, u * 0.17 - float2(t * 0.0022, t * 0.001), level(0)).g;
        float low = 0.44 + (0.92 - f.look[3].w) * 1.15 - (d.y < 0.0 ? 0.25 : 0.0);
        float thick = n1 * 0.68 + n2 * 0.40;
        float cl = smoothstep(low, low + 0.34, thick);
        float lit = pow(s, 5.0);
        float3 dark = f.look[11].rgb * (1.35 - 0.8 * smoothstep(low + 0.1, low + 0.5, thick));
        float rim = smoothstep(0.75, 0.15, cl) * cl * 4.0;
        float3 cc = mix(dark, SUN * float3(0.55, 0.31, 0.33), lit * 0.6) + SUN * rim * (0.10 + 2.4 * lit) * (0.15 + 0.85 * f.look[1].w);
        cc += float3(0.55, 0.75, 1.0) * f.air.w * (0.3 + 2.2 * pow(n2, 3.0));
        c = mix(c, cc * depth_dark(d, f), cl * smoothstep(0.0, 0.10, y) * 0.92);
    }
    // Far mountains, which go when the world does.
    float land = saturate(1.0 - 1.6 * f.hole.w) * saturate(1.0 - 1.6 * f.bent.w) * saturate(1.0 - f.bent.z * 900.0);
    if (land > 0.0) {
        float ang = atan2(d.x, d.z);
        float ridge = 0.030 + 0.075 * noise.sample(wrap, float2(ang * 0.42, 0.31), level(1)).r
            + 0.022 * noise.sample(wrap, float2(ang * 1.7, 0.77), level(0)).g;
        float far = 0.012 + 0.05 * noise.sample(wrap, float2(ang * 0.25 + 0.4, 0.11), level(1)).r;
        ridge = mix(-0.02, ridge, land); far = mix(-0.02, far, land);
        float3 haze = sky_base(normalize(float3(d.x, 0.03, d.z)), f);
        // The edges are one pixel soft, so that they show no steps.
        float soft = 1.5 * f.up.w / f.res.y;
        c = mix(c, mix(haze * 0.36, haze * 0.58, 1.0 - smoothstep(0.0, max(ridge, 1e-4), d.y)), smoothstep(ridge + soft, ridge - soft, d.y));
        c = mix(c, mix(haze * 0.26, haze * 0.62, 1.0 - smoothstep(0.0, max(far, 1e-4), d.y)), smoothstep(far + soft, far - soft, d.y));
    }
    // The deep between the plates is dark, or it would look like holes in the picture. This comes last, because
    // the mountains reach below the horizon until they are gone.
    if (d.y < 0.0) c *= mix(1.0, 0.13, smoothstep(0.0, 0.004, f.bent.w) * smoothstep(0.0, 0.17, -d.y));
    return c;
}

float3 sky(float3 d, constant Frame& f, texture2d<float> noise) {
    float rim;
    float in = torn(d, f, noise, rim);
    float3 c = in < 1.0 ? plain_sky(d, f, noise) : float3(0.0);
    if (in > 0.0) c = mix(c, beyond(d, f, noise), in);
    c += float3(0.85, 0.50, 1.6) * rim * 2.0;
    // Mist lies along the horizon, in the colour of the fog.
    if (f.hole.w > 0.0) c = mix(c, sky_base(normalize(float3(d.x, 0.035, d.z)), f) * 0.62, exp(-max(d.y, 0.0) * 17.0) * 0.92 * f.hole.w);
    return c;
}

// The black hole. Light that passes it is bent in small steps, so its disc shows above and below it at once.
float3 with_hole(float3 d, constant Frame& f, texture2d<float> noise, float jitter) {
    float3 to = float3(f.hole.x, f.sea.w, f.hole.y) - f.cam.xyz;
    float size = 0.155 * f.sea.w * f.hole.z;
    float along = dot(to, d);
    float3 miss = to - d * along;
    float reach = size * 11.0;
    if (f.hole.z <= 0.01 || along < 0.0 || dot(miss, miss) > reach * reach) return sky(d, f, noise);
    // The disc is always seen a little from above, so that its far half shows, bent over the top.
    float3 t = normalize(to), base = normalize(float3(0, 1, 0) - t * t.y);
    float3 up = normalize(base - t * 0.24 + cross(base, t) * 0.32);
    float3 side = normalize(cross(up, float3(0, 0, 1))), front = cross(side, up);
    float3 p = (-miss - d * sqrt(max(reach * reach - dot(miss, miss), 0.0))) / size, v = d;
    float3 h3 = cross(p, v);
    float h2 = dot(h3, h3);
    float3 sum = 0.0;
    float through = 1.0;
    float before = dot(p, up);
    p += v * jitter * 0.25;
    for (int k = 0; k < 46; k++) {
        float r2 = dot(p, p), r = sqrt(r2);
        if (r < 1.0) { through = 0.0; break; }
        if (r > 11.2 && dot(p, v) > 0.0) break;
        float step = clamp(0.16 * r, 0.10, 1.1);
        v += -1.5 * h2 * p / (r2 * r2 * r) * step;
        float3 old = p;
        p += v * step;
        float now = dot(p, up);
        if (now * before < 0.0) {
            // The disc: gas that glows more the nearer it is.
            float3 q = mix(old, p, before / (before - now));
            float2 e = float2(dot(q, side), dot(q, front));
            float a = length(e);
            if (a > 2.2 && a < 7.6) {
                float turn = atan2(e.y, e.x) + f.cam.w * 1.9 / pow(a, 1.5) * 3.0;
                float2 uv = float2(turn * 0.31831, a * 0.17);
                float n = noise.sample(wrap, uv * float2(0.5, 1.7), level(0)).r * 0.6 + noise.sample(wrap, uv * float2(1.0, 6.5), level(0)).g * 0.6;
                float heat = pow(2.2 / a, 1.7);
                // The side that comes nearer is brighter.
                float way = 1.0 + 0.62 * dot(normalize(v), normalize(cross(up, q))) * -1.0;
                float dense = smoothstep(2.2, 2.7, a) * smoothstep(7.6, 4.6, a) * smoothstep(0.25, 0.85, n);
                float3 hue = mix(float3(1.6, 0.42, 0.16), float3(1.4, 1.15, 1.25), smoothstep(0.35, 0.95, heat * way));
                sum += through * hue * dense * heat * way * way * way * 7.5;
                through *= 1.0 - 0.72 * dense;
            }
        }
        before = now;
    }
    // Light that is bent below the horizon would show the ground. The sky looks better there.
    float3 back = through > 0.0 ? sky(normalize(float3(v.x, abs(v.y), v.z)), f, noise) : float3(0.0);
    return sum + back * through;
}

float3 fog(float3 c, float3 p, constant Frame& f) {
    float3 v = bend(p, f) - f.cam.xyz;
    float dist = length(v);
    float3 d = v / dist;
    dist *= f.sea.y;
    float h = max(p.y, 0.0);
    float amount = 1.0 - exp(-pow(dist * 0.0085, 1.6) * exp(-h * 0.035) - dist * 0.0022);
    float3 fc = sky_base(normalize(float3(d.x, 0.035, d.z)), f) * 0.62;
    // No light gets into the mist between the islands, so far walls down there do not shine through the gaps.
    if (f.bent.w > 0.0) fc *= mix(1.0, depth_dark(d, f), smoothstep(0.0, 6.0, ground_h(p.xz) - p.y));
    return mix(c, fc, amount);
}

float sun_shadow(float3 p, float3 n, constant Frame& f, depth2d<float> map, float2 px) {
    float4 s = f.shadow * float4(p + n * 0.05, 1.0);
    float2 uv = s.xy * float2(0.5, -0.5) + 0.5;
    if (any(uv < 0.004) || any(uv > 0.996)) return 1.0;
    float a = ign(px) * 6.2831;
    float2x2 r = float2x2(cos(a), sin(a), -sin(a), cos(a));
    float sum = 0.0;
    constexpr float2 taps[6] = { {0.0, 0.0}, {0.9, 0.3}, {-0.5, 0.85}, {-0.8, -0.5}, {0.35, -0.95}, {0.1, 0.5} };
    for (int i = 0; i < 6; i++) sum += map.sample_compare(shade_s, uv + r * taps[i] * 0.00042, s.z - 0.0009);
    float2 e = smoothstep(0.0, 0.06, min(uv, 1.0 - uv));
    return mix(1.0, sum / 6.0, e.x * e.y);
}

float3 ggx(float3 n, float3 v, float3 l, float3 f0, float rough) {
    float3 h = normalize(v + l);
    float a = rough * rough, a2 = a * a;
    float nh = saturate(dot(n, h)), nl = saturate(dot(n, l)), nv = saturate(dot(n, v)) + 1e-3;
    float d = a2 / (3.14159 * pow(nh * nh * (a2 - 1.0) + 1.0, 2.0) + 1e-6);
    float k = (rough + 1.0) * (rough + 1.0) / 8.0;
    float g = 1.0 / ((nl * (1.0 - k) + k) * (nv * (1.0 - k) + k) * 4.0);
    float3 fr = f0 + (1.0 - f0) * pow(1.0 - saturate(dot(v, h)), 5.0);
    return min(d * g * fr * nl, 40.0);
}

struct Surface { float3 p, n, albedo, glow; float rough, metal, through, occlusion; };

float3 shade(Surface s, constant Frame& f, constant Light* lights, constant uchar* cells,
             texture2d<float> noise, depth2d<float> map, float2 px) {
    float3 v = normalize(to_eye(s.p, f));
    float3 f0 = mix(float3(0.04), s.albedo, s.metal);
    float3 diffuse = s.albedo * (1.0 - s.metal) / 3.14159;
    float nl = saturate(dot(s.n, f.sun.xyz));
    float shadow = nl + s.through > 0.0 ? sun_shadow(s.p, s.n, f, map, px) : 0.0;
    float3 sun = SUN * f.sun.w;
    float3 c = (diffuse * nl + ggx(s.n, v, f.sun.xyz, f0, s.rough)) * sun * shadow;
    // Light that comes through thin things, such as grass and cloth.
    c += s.albedo * s.through * sun * shadow * (0.10 + 0.9 * pow(saturate(dot(-v, f.sun.xyz)), 3.0));
    // Light from the sky.
    float3 low = sky_base(normalize(float3(s.n.x, 0.12, s.n.z)), f), top = f.look[10].rgb + float3(0.35, 0.45, 0.60) * f.air.w;
    float3 ambient = mix(low * 0.42, top, saturate(s.n.y * 0.5 + 0.5)) + 0.012;
    c += s.albedo * ambient * s.occlusion;
    float3 r = reflect(-v, s.n);
    float fres = pow(1.0 - saturate(dot(s.n, v)), 5.0);
    float3 refl = sky_base(normalize(float3(r.x, abs(r.y), r.z)), f);
    c += refl * (f0 + (max(float3(1.0 - s.rough), f0) - f0) * fres) * (1.0 - s.rough * 0.75) * s.occlusion;
    // Lights of weapons and explosions, looked up by cell.
    float2 g = (s.p.xz - f.grid.xy) / f.grid.z;
    int side = int(f.grid.w);
    if (all(g >= 0.0) && all(g < f.grid.w)) {
        constant uchar* cell = cells + (int(g.y) * side + int(g.x)) * 16;
        for (int i = 0; i < 16; i++) {
            if (cell[i] == 255) break;
            constant Light& l = lights[cell[i]];
            float3 d = l.at.xyz - s.p;
            float q = dot(d, d);
            if (q >= l.at.w * l.at.w) continue;
            float fall = 1.0 - q / (l.at.w * l.at.w);
            float3 dir = d * rsqrt(q + 1e-4);
            float power = fall * fall / (1.0 + q * 0.35);
            c += (diffuse * (saturate(dot(s.n, dir)) + s.through * 0.4) + ggx(s.n, v, dir, f0, max(s.rough, 0.22)) * 0.6) * l.color.rgb * power;
        }
    }
    c += s.glow;
    return fog(c, s.p, f);
}

// ---------------------------------------------------------------- creatures, hero, rocks

struct Solid {
    float4 clip [[position]];
    float3 p, n, local;
    float4 d;
    float4 inst [[flat]];   // flash and marks, dissolve, seed, kind
};

float3x3 turn(float yaw, float pitch, float roll) {
    float cy = cos(yaw), sy = sin(yaw), cp = cos(pitch), sp = sin(pitch), cr = cos(roll), sr = sin(roll);
    float3x3 a = float3x3(float3(cy, 0, -sy), float3(0, 1, 0), float3(sy, 0, cy));
    float3x3 b = float3x3(float3(1, 0, 0), float3(0, cp, sp), float3(0, -sp, cp));
    float3x3 c = float3x3(float3(cr, sr, 0), float3(-sr, cr, 0), float3(0, 0, 1));
    return a * b * c;
}

// Moves a creature's limbs. The legs turn around their hips.
void pose(thread float3& p, thread float3& n, float4 d, float phase, constant float4& hips, float dead) {
    int limb = int(d.x + 0.5);
    float t = d.y;
    if (limb >= 1 && limb <= 8) {
        int k = limb - 1;
        float z = hips[k / 2 & 3];
        float ph = phase + float((k + k / 2) & 1) * 3.14159;
        if (hips.w > 0.5) {
            // Legs under the body swing to the front and the back.
            float a = -sin(ph) * 0.50 * (1.0 - dead) + dead * (k < 2 ? -0.9 : 0.9) * t;
            float c = cos(a), s = sin(a);
            float3 q = p - float3(0, HIP, z);
            q = float3(q.x, q.y * c - q.z * s, q.y * s + q.z * c);
            n = float3(n.x, n.y * c - n.z * s, n.y * s + n.z * c);
            float lift = max(0.0, cos(ph)) * (1.0 - dead);
            q.y += lift * 0.17 * t * t;
            q.z += lift * 0.08 * sin(t * 3.14159);
            p = q + float3(0, HIP, z);
            return;
        }
        float a = sin(ph) * 0.42 * (1.0 - dead);
        if (k & 1) a = -a;
        float3 q = p - float3(0, HIP, z);
        float c = cos(a), s = sin(a);
        q = float3(q.x * c + q.z * s, q.y, -q.x * s + q.z * c);
        n = float3(n.x * c + n.z * s, n.y, -n.x * s + n.z * c);
        q.y += max(0.0, cos(ph)) * 0.24 * t * (1.0 - dead);
        // A dead creature folds its legs.
        float side = (k & 1) ? 1.0 : -1.0;
        q.x -= dead * side * t * 0.55;
        q.y += dead * t * t * 0.30;
        p = q + float3(0, HIP, z);
    } else {
        p.y += sin(phase * 2.0 + p.z * 1.5) * 0.028 * (1.0 - dead);
        if (limb == 10) { p.x += sin(phase * 0.7 + t * 3.0) * 0.24 * t * t; p.y += sin(phase * 0.5) * 0.08 * t; }
        if (limb == 11 || limb == 12) p.x += (limb == 11 ? -1.0 : 1.0) * t * (0.05 + 0.05 * sin(phase * 1.3));
    }
}

vertex Solid creature_v(uint id [[vertex_id]], uint inst [[instance_id]], constant Frame& f [[buffer(0)]],
                        constant Vertex* vs [[buffer(1)]], constant Instance* is [[buffer(2)]], constant float4& hips [[buffer(3)]]) {
    Vertex v = vs[id];
    Instance i = is[inst];
    float3 p = float3(v.p), n = float3(v.n);
    pose(p, n, float4(v.d), i.b.y, hips, saturate(i.b.w * 4.0));
    Solid o;
    o.local = p;
    float3x3 r = turn(i.a.w, i.c.x, i.c.y);
    p = r * (p - float3(0, HIP, 0)) + float3(0, HIP, 0);
    o.p = p * i.b.x + i.a.xyz;
    o.n = r * n;
    o.d = float4(v.d);
    o.inst = float4(i.b.z, i.b.w, i.c.z, i.c.w);
    o.clip = clip_of(o.p, f);
    return o;
}

struct ShadowOut { float4 clip [[position]]; };
vertex ShadowOut creature_shadow_v(uint id [[vertex_id]], uint inst [[instance_id]], constant Frame& f [[buffer(0)]],
                        constant Vertex* vs [[buffer(1)]], constant Instance* is [[buffer(2)]], constant float4& hips [[buffer(3)]]) {
    Vertex v = vs[id];
    Instance i = is[inst];
    float3 p = float3(v.p), n = float3(v.n);
    pose(p, n, float4(v.d), i.b.y, hips, saturate(i.b.w * 4.0));
    p = turn(i.a.w, i.c.x, i.c.y) * (p - float3(0, HIP, 0)) + float3(0, HIP, 0);
    ShadowOut o;
    o.clip = f.shadow * float4(p * i.b.x * (1.0 - saturate(i.b.w * 1.2)) + i.a.xyz, 1.0);
    return o;
}

float3 bumped(float3 n, float3 q, float k, texture2d<float> noise, thread float& cav) {
    // Two projections are enough for things this small.
    float2 a = q.xz * 1.1, b = q.xy * 1.1 + 0.37;
    float3 na = noise.sample(wrap, a).rgb, nb = noise.sample(wrap, b).rgb;
    float w = saturate(abs(n.y) * 1.6 - 0.2);
    float3 m = mix(nb, na, w);
    cav = m.b;
    float e = 0.012;
    float ha = mix(noise.sample(wrap, b + float2(e, 0)).g, noise.sample(wrap, a + float2(e, 0)).g, w) - m.g;
    float hb = mix(noise.sample(wrap, b + float2(0, e)).g, noise.sample(wrap, a + float2(0, e)).g, w) - m.g;
    return normalize(n - k * (float3(1, 0, 0) * ha + mix(float3(0, 1, 0), float3(0, 0, 1), w) * hb));
}

// The fur of a rat. One number from 0 to 1 decides it, so that a rat keeps its colour from the horizon to the hero.
float3 fur_of(float kind, float seed) {
    constexpr float3 furs[8] = { {0.52, 0.42, 0.30}, {0.58, 0.40, 0.21}, {0.36, 0.35, 0.36}, {0.56, 0.23, 0.065}, {0.24, 0.27, 0.33}, {0.27, 0.155, 0.085}, {0.62, 0.57, 0.50}, {0.085, 0.075, 0.075} };
    if (kind > 2.5) return float3(0.36, 0.32, 0.29);
    float pick = fract(seed * 7.13 + kind * 0.31) * 8.0;
    // The dark ones are rare.
    int k = pick > 7.6 ? 7 : min(int(pick * 0.93), 6);
    return furs[k] * (0.82 + 0.36 * fract(seed * 37.7));
}
// White rats with a dark head and a dark line along the back.
bool hooded(float kind, float seed) { float pick = fract(seed * 7.13 + kind * 0.31) * 8.0; return kind < 2.5 && pick <= 7.6 && int(pick * 0.93) >= 6; }
constant float3 BARE = float3(0.56, 0.27, 0.22);

float4 creature_color(Solid i, bool front, constant Frame& f, constant Light* lights, constant uchar* cells,
                      texture2d<float> noise, depth2d<float> map) {
    float kind = i.inst.w, seed = i.inst.z, dissolve = i.inst.y;
    float dist = distance(i.p, f.cam.xyz);
    Surface s;
    s.p = i.p;
    float3 n = normalize(i.n), smooth_n = n;
    float cav = 0.5;
    // The material goes from bare skin over fur to horn.
    float horn = saturate(i.d.w), bare = saturate(-i.d.w), hair = (1.0 - horn) * (1.0 - bare);
    if (dist < 60.0) n = bumped(n, i.local * (1.0 + bare) + seed, mix(1.2, 2.0, bare), noise, cav);
    int limb = int(i.d.x + 0.5);
    float hidden = limb == 0 ? saturate(i.d.y) : 0.0;
    float3 tone = fur_of(kind, seed);
    if (hooded(kind, seed)) {
        float edge = 0.05 * sin(i.local.x * 31.0 + seed * 9.0) + 0.05 * sin(i.local.y * 27.0);
        float dark = limb == 0 ? max(smoothstep(0.24, 0.30, i.local.z + edge), smoothstep(0.075, 0.045, abs(i.local.x) + edge * 0.3) * smoothstep(0.3, 0.6, smooth_n.y)) : 0.0;
        tone = mix(tone, float3(0.105, 0.080, 0.070), dark);
    }
    // The belly is paler than the back, and the back is a little darker along its middle.
    float under = smoothstep(0.05, -0.65, smooth_n.y);
    tone = mix(tone, tone * 0.55 + 0.26, under * 0.75) * (1.0 - 0.22 * smoothstep(0.55, 1.0, smooth_n.y));
    // Hairs run from the head to the tail. They show from close by only, or else they would flicker.
    float close = smoothstep(26.0, 7.0, dist);
    if (hair > 0.0 && close > 0.0) {
        float along = i.local.z * 0.55 + seed;
        float2 side = float2(along, i.local.y * 2.6 + i.local.z * 0.5), top = float2(along, i.local.x * 2.6);
        float w = saturate(abs(smooth_n.y) * 1.8 - 0.4);
        float4 q = mix(noise.sample(wrap, side), noise.sample(wrap, top), w);
        float4 fine = mix(noise.sample(wrap, side * float2(2.0, 3.6)), noise.sample(wrap, top * float2(2.0, 3.6)), w);
        float lock = q.g * 0.45 + fine.g * 0.55;
        tone *= mix(1.0, 0.45 + 1.10 * smoothstep(0.25, 0.75, lock), close * hair);
        n = normalize(n + close * hair * (lock - 0.5) * 0.9 * normalize(float3(0.3, 1.0, 0.2) + smooth_n));
    }
    s.n = n;
    float3 skin = BARE * (0.75 + 0.45 * fract(seed * 19.3));
    // The tail has rings of scales.
    if (limb == 10) skin *= 1.3 * (0.80 + 0.20 * mix(1.0, sin(i.d.y * 190.0), smoothstep(16.0, 6.0, dist)));
    tone = mix(tone, skin, bare);
    tone = mix(tone, mix(float3(0.42, 0.30, 0.17), float3(0.80, 0.70, 0.50), horn), smoothstep(0.10, 0.60, horn));
    s.albedo = tone * (0.72 + 0.5 * cav) * (1.0 - 0.6 * hidden);
    s.rough = 0.42 + 0.40 * hair;
    s.metal = 0.0;
    s.through = 0.10 * hair + 0.45 * bare;
    s.occlusion = saturate(0.35 + i.local.y * 0.85) * (1.0 - 0.6 * hidden);
    s.glow = 0.0;
    if (i.d.z > 1.5) {
        // Black eyes that throw the light back, as those of animals do at night.
        s.albedo = 0.012; s.rough = 0.12; s.occlusion = 1.0;
        s.glow = float3(1.0, 0.10, 0.04) * (kind > 2.5 ? 6.0 : 1.0) * pow(saturate(dot(smooth_n, normalize(f.cam.xyz - i.p))), 14.0);
    }
    float rim = 1.0 - saturate(dot(normalize(i.n), normalize(f.cam.xyz - i.p)));
    // Fire, lightning, wounds and frost come as the digits of a number in base 8. `Enemy::marks` makes it.
    int marks = int(i.inst.x);
    if (marks > 0) {
        float4 m = float4(marks & 7, (marks >> 3) & 7, (marks >> 6) & 7, (marks >> 9) & 7) / 7.0;
        float t = f.cam.w;
        if (m.w > 0.0) {
            // Frost covers it from the top, and puts its own fire out.
            float ice = m.w * saturate(0.55 + 0.45 * s.n.y + 0.5 * (noise.sample(wrap, i.local.xz * 0.9 + seed).g - 0.4));
            s.albedo = mix(s.albedo, float3(0.40, 0.56, 0.68), ice * 0.85);
            s.rough = mix(s.rough, 0.14, ice);
            s.glow *= 1.0 - 0.9 * m.w;
            s.glow += float3(0.10, 0.34, 0.60) * m.w * (0.05 + rim * rim * 0.9);
        }
        if (m.z > 0.0) {
            // Wet wounds, which run down.
            float wound = smoothstep(0.50, 0.62, noise.sample(wrap, float2(i.local.x + i.local.z, i.local.y * 0.35) * 0.9 + seed * 5.0).g) * m.z;
            s.albedo = mix(s.albedo, float3(0.30, 0.004, 0.008), wound);
            s.rough = mix(s.rough, 0.10, wound);
            s.glow = s.glow * (1.0 - wound) + float3(0.16, 0.002, 0.004) * wound;
        }
        if (m.x > 0.0) {
            // The shell turns to coal. Its edge and its top are on fire, and embers glow in the finest cracks.
            float2 q = float2(i.local.x + i.local.z * 0.7, i.local.y * 0.55 - t * 0.55) * 1.5 + seed;
            float lick = noise.sample(wrap, q).g * 0.6 + noise.sample(wrap, q * 2.7 + 0.4).g * 0.4;
            float high = saturate(0.25 + 0.75 * normalize(i.n).y);
            float flame = smoothstep(0.50, 0.78, lick + 0.10 * high) * high;
            float embers = smoothstep(0.10, 0.0, cav) * (0.6 + 0.4 * sin(t * 7.0 + seed * 60.0));
            s.albedo *= 1.0 - 0.85 * m.x;
            s.glow += float3(1.0, 0.19, 0.02) * m.x * (0.045 + flame * 0.9 + embers * 0.7 + rim * rim * (0.2 + 0.6 * lick));
        }
        if (m.y > 0.0) {
            // Thin arcs jump over it, in a new place many times a second.
            float beat = floor(t * 22.0 + seed * 7.0);
            float q = noise.sample(wrap, i.local.xz * 0.55 + i.local.y * 0.45 + float2(hash1(uint(beat)), hash1(uint(beat) + 91u))).g;
            s.glow += float3(0.45, 0.62, 1.5) * m.y * (smoothstep(0.022, 0.0, abs(q - 0.5)) * 7.0 + 0.35 * rim * rim);
        }
    }
    // Being hit turns it white.
    s.glow += float3(0.35, 0.95, 1.5) * fract(i.inst.x) * (0.18 + 1.5 * rim * rim);
    // The tips of the hairs catch the light from behind.
    s.glow += s.albedo * hair * rim * rim * (SUN * f.sun.w * (0.05 + 0.40 * pow(saturate(dot(normalize(i.p - f.cam.xyz), f.sun.xyz)), 2.0)) + (f.look[10].rgb + f.look[3].rgb) * 0.5);
    if (dissolve > 0.0) {
        float q = noise.sample(wrap, i.local.xz * 0.9 + i.local.y * 0.6 + seed).g;
        float k = q - (dissolve * 1.25 - 0.22);
        if (k < 0.0) discard_fragment();
        s.glow += float3(1.0, 0.36, 0.07) * smoothstep(0.10, 0.0, k) * 9.0;
        s.albedo *= 0.4;
    }
    return float4(shade(s, f, lights, cells, noise, map, i.clip.xy), length(to_eye(i.p, f)));
}

#define LIT constant Frame& f [[buffer(0)]], constant Light* lights [[buffer(4)]], constant uchar* cells [[buffer(5)]], \
            constant uchar2* tiles [[buffer(6)]], texture2d<float> noise [[texture(0)]], depth2d<float> map [[texture(1)]]

[[early_fragment_tests]]
fragment float4 creature_f(Solid i [[stage_in]], LIT) {
    i.inst.y = 0.0;
    return creature_color(i, true, f, lights, cells, noise, map);
}
fragment float4 dying_f(Solid i [[stage_in]], LIT) { return creature_color(i, true, f, lights, cells, noise, map); }

float3 hero_local(float3 p, float4 d, float t, float4 lean) {
    if (d.x > 19.5 && d.x < 20.5) {
        // The robe trails behind and flutters.
        float k = (1.0 - d.y) * (1.0 - d.y);
        p.z -= k * lean.x * 0.55;
        p.x += k * (sin(t * 3.1 + p.y * 5.0 + p.z * 4.0) * 0.045 - lean.y * 0.3);
        p.z += k * sin(t * 4.3 + p.x * 6.0 + p.y * 4.0) * 0.045;
        p.y += k * k * sin(t * 2.6 + atan2(p.z, p.x) * 3.0) * 0.07;
    } else if (d.x > 20.5) {
        float3 c = float3(0, 1.66, -0.33);
        float2 q = p.xy - c.xy;
        float a = t * 0.35;
        p.xy = c.xy + float2(q.x * cos(a) - q.y * sin(a), q.x * sin(a) + q.y * cos(a)) * (1.0 + 0.04 * sin(t * 2.0));
    }
    return p;
}
vertex Solid hero_v(uint id [[vertex_id]], uint inst [[instance_id]], constant Frame& f [[buffer(0)]], constant Vertex* vs [[buffer(1)]], constant Instance* is [[buffer(2)]]) {
    Vertex v = vs[id];
    Instance i = is[inst];
    float3 p = hero_local(float3(v.p), float4(v.d), f.cam.w, i.c);
    float3x3 r = turn(i.a.w, i.b.y, i.b.z);
    Solid o;
    o.local = p;
    o.p = r * p * i.b.x + i.a.xyz;
    o.n = r * float3(v.n);
    o.d = float4(v.d);
    o.inst = float4(0, i.b.w, 0, 0);
    o.clip = clip_of(o.p, f);
    return o;
}
vertex ShadowOut hero_shadow_v(uint id [[vertex_id]], constant Frame& f [[buffer(0)]], constant Vertex* vs [[buffer(1)]], constant Instance* is [[buffer(2)]]) {
    Vertex v = vs[id];
    Instance i = is[0];
    float3 p = hero_local(float3(v.p), float4(v.d), f.cam.w, i.c);
    ShadowOut o;
    o.clip = f.shadow * float4(turn(i.a.w, i.b.y, i.b.z) * p * i.b.x + i.a.xyz, 1.0);
    return o;
}
// A column of letters that nobody can read. `q.x` is 0 in its middle, and each letter is 1 high.
float letters(float2 q) {
    float c = floor(q.y);
    float2 u = float2(abs(q.x), fract(q.y));
    float h = hash1(uint(c + 40.0) * 97u), g = hash1(uint(c + 40.0) * 131u);
    float mark = smoothstep(0.10, 0.03, u.x) * step(0.15, u.y) * step(u.y, 0.85);
    mark = max(mark, smoothstep(0.10, 0.03, abs(u.y - mix(0.3, 0.7, h) - (g - 0.5) * u.x)) * step(u.x, 0.62));
    return max(mark, smoothstep(0.10, 0.03, abs(u.x + abs(u.y - 0.5) * 1.3 - 0.60)) * step(0.45, g));
}

fragment float4 hero_f(Solid i [[stage_in]], bool front [[front_facing]], LIT) {
    Surface s;
    s.p = i.p;
    s.n = normalize(i.n);
    float3 v = normalize(f.cam.xyz - i.p);
    if (dot(s.n, v) < 0.0 && i.d.x > 19.5) s.n = -s.n;
    // The materials have the same numbers as in mesh.rt.
    int what = int(i.d.w + 0.5 + 8.0) - 8;
    bool robe = i.d.x > 19.5 && i.d.x < 20.5;
    float2 cloth = float2(atan2(i.local.x, i.local.z + 0.1) * 0.35, i.local.y);
    float3 rough = noise.sample(wrap, cloth * 2.3).rgb;
    float2 yarn = sin(cloth * float2(900.0, 900.0));
    float weave = 0.90 + 0.10 * yarn.x * yarn.y * smoothstep(4.0, 1.5, distance(i.p, f.cam.xyz));
    float3 blue = float3(0.22, 0.75, 1.0);
    float trim = 0.0, k = i.d.y;
    s.metal = 0.0; s.through = 0.0; s.occlusion = 1.0; s.rough = 0.75;
    if (what == 0) {
        s.albedo = float3(0.60, 0.58, 0.63) * weave * (0.75 + 0.4 * rough.g);
        s.through = 0.10;
        if (robe) {
            s.albedo = mix(s.albedo, float3(0.13, 0.14, 0.22), smoothstep(0.50, 0.05, k) * 0.8);
            trim = smoothstep(0.010, 0.0, abs(k - 0.045)) + 0.6 * smoothstep(0.006, 0.0, abs(k - 0.075));
            s.occlusion = 0.45;
        }
    } else if (what == 1) {
        // The cloak is dark, with a woven band along its foot.
        s.albedo = float3(0.045, 0.060, 0.135) * weave * (0.55 + 0.9 * rough.g);
        s.through = 0.22;
        float band = smoothstep(0.006, 0.0, abs(k - 0.075)) + smoothstep(0.006, 0.0, abs(k - 0.165));
        float2 q = float2(atan2(i.local.x, i.local.z) * 9.0, (k - 0.12) * 28.0);
        float knot = smoothstep(0.16, 0.06, abs(abs(fract(q.x) - 0.5) + abs(q.y) * 0.45 - 0.34)) * step(abs(k - 0.12), 0.040);
        trim = band * 0.9 + knot * 0.7;
    } else if (what == 2) {
        s.albedo = float3(0.13, 0.035, 0.040) * weave; s.occlusion = 0.35;
    } else if (what == 3) {
        s.albedo = float3(0.075, 0.095, 0.19) * weave;
        trim = letters(float2(i.local.x * 16.0, i.local.y * 11.0)) * 0.75;
    } else if (what == 4) {
        // Dark steel, with scratches.
        float wear = smoothstep(0.55, 0.80, rough.r);
        s.albedo = mix(float3(0.20, 0.23, 0.31), float3(0.52, 0.55, 0.62), wear * 0.6); s.metal = 0.95; s.rough = 0.30 + 0.18 * rough.g;
    } else if (what == 5) {
        s.albedo = mix(float3(0.90, 0.62, 0.27), float3(0.45, 0.24, 0.08), smoothstep(0.55, 0.85, rough.g)); s.metal = 1.0; s.rough = 0.20 + 0.18 * rough.r;
    } else if (what == 6) {
        s.albedo = float3(0.085, 0.050, 0.035) * (0.6 + 0.8 * noise.sample(wrap, float2(i.local.x * 6.0, i.local.y * 0.7)).g); s.rough = 0.42;
    } else if (what == 7) {
        s.albedo = float3(0.16, 0.17, 0.21); s.metal = 0.9; s.rough = 0.34; s.occlusion = 0.35;
    } else {
        s.albedo = float3(0.004); s.rough = 1.0; s.occlusion = 0.1;
    }
    s.glow = blue * (i.d.z * 2.6 + trim * 1.5);
    float edge = pow(1.0 - saturate(dot(s.n, v)), 3.0);
    s.glow += float3(0.10, 0.42, 0.75) * edge * (what == 2 || what < 0 ? 0.0 : 0.9) + s.albedo * float3(0.08, 0.15, 0.22);
    s.glow = mix(s.glow, float3(3.0, 0.2, 0.1), f.player.w * 0.35);
    if (i.inst.y > 0.0) {
        float k = noise.sample(wrap, i.local.xy * 0.8).g - (i.inst.y * 1.25 - 0.22);
        if (k < 0.0) discard_fragment();
        s.glow += float3(0.3, 0.8, 1.0) * smoothstep(0.08, 0.0, k) * 10.0;
    }
    return float4(shade(s, f, lights, cells, noise, map, i.clip.xy), length(to_eye(i.p, f)));
}

// The hero's outline, where something hides them.
fragment float4 hero_hidden_f(Solid i [[stage_in]], constant Frame& f [[buffer(0)]]) {
    float rim = 1.0 - abs(dot(normalize(i.n), normalize(f.cam.xyz - i.p)));
    return float4(float3(0.10, 0.50, 0.85) * (0.10 + rim * rim * 0.9) * (1.0 - i.inst.y), 0.0);
}

vertex Solid rock_v(uint id [[vertex_id]], uint inst [[instance_id]], constant Frame& f [[buffer(0)]],
                    constant Vertex* vs [[buffer(1)]], constant Instance* is [[buffer(2)]]) {
    Vertex v = vs[id];
    Instance i = is[inst];
    float3x3 r = turn(i.a.w, i.c.x, i.c.y);
    Solid o;
    o.local = float3(v.p) * i.b.x;
    o.p = r * o.local + i.a.xyz;
    o.n = r * float3(v.n);
    o.d = float4(v.d);
    o.inst = float4(i.b.x, i.b.w, i.c.z, i.c.w);
    o.clip = clip_of(o.p, f);
    return o;
}
vertex ShadowOut rock_shadow_v(uint id [[vertex_id]], uint inst [[instance_id]], constant Frame& f [[buffer(0)]],
                    constant Vertex* vs [[buffer(1)]], constant Instance* is [[buffer(2)]]) {
    Vertex v = vs[id];
    Instance i = is[inst];
    ShadowOut o;
    o.clip = f.shadow * float4(turn(i.a.w, i.c.x, i.c.y) * float3(v.p) * i.b.x + i.a.xyz, 1.0);
    return o;
}
// Whether a stone or a bone must let the hero be seen behind it. The hole has a grainy edge, so that it comes and goes softly.
bool in_the_way(float4 clip, float3 p, constant Frame& f) {
    float3 to = f.player.xyz + float3(0.0, 1.2, 0.0) - f.cam.xyz;
    float along = dot(p - f.cam.xyz, to) / dot(to, to);
    // What stands beside the hero or behind them stays whole.
    if (along > 0.95) return false;
    float aside = length(p - f.cam.xyz - to * along) / (max(along, 0.05) * 3.6);
    float grain = fract(52.9829189 * fract(dot(clip.xy, float2(0.06711056, 0.00583715))));
    return smoothstep(0.75, 1.15, aside) + smoothstep(0.80, 0.95, along) <= grain;
}
fragment float4 rock_f(Solid i [[stage_in]], LIT) {
    if (in_the_way(i.clip, i.p, f)) discard_fragment();
    Surface s;
    s.p = i.p;
    float cav;
    float bone = i.inst.w;
    s.n = bumped(normalize(i.n), i.local * (bone > 0.5 ? 0.35 : 0.60) + i.inst.z * 7.0, bone > 0.5 ? 2.0 : 5.0, noise, cav);
    float n = noise.sample(wrap, i.local.xz * 0.05 + i.local.y * 0.07).r;
    s.albedo = mix(float3(0.075, 0.066, 0.070), float3(0.15, 0.115, 0.095), n) * (0.55 + 0.6 * saturate(cav * 2.0));
    s.rough = 0.62; s.metal = 0.0; s.through = 0.0;
    if (bone > 0.5) {
        // Old bone: bleached above, stained below, with fine cracks along it.
        float stain = noise.sample(wrap, i.local.zy * 0.11 + 0.3).g;
        float crack = smoothstep(0.10, 0.0, noise.sample(wrap, float2(i.local.x + i.local.z, i.local.y) * 0.16).b);
        s.albedo = mix(float3(0.50, 0.43, 0.33), float3(0.20, 0.13, 0.085), saturate(stain * 1.5 - 0.35 - 0.35 * i.n.y));
        s.albedo *= (0.72 + 0.28 * saturate(cav * 2.0)) * (1.0 - 0.35 * crack);
        s.albedo = mix(s.albedo, float3(0.62, 0.54, 0.42), 0.5 * saturate(i.d.w));
        s.rough = 0.55;
    } else {
        // Layers in the stone, bright worn edges, and ash that lies on top.
        float bend = i.local.y * 5.0 + 2.2 * n + 0.5 * i.local.x;
        s.albedo *= 0.80 + 0.35 * smoothstep(0.25, 0.75, noise.sample(wrap, float2(0.37, bend * 0.13)).g);
        s.albedo = mix(s.albedo, float3(0.25, 0.21, 0.185), i.d.y * smoothstep(0.35, 0.65, noise.sample(wrap, i.local.xy * 0.4 + i.local.z * 0.3).g) * 0.75);
        s.albedo = mix(s.albedo, float3(0.115, 0.105, 0.112), smoothstep(0.45, 0.85, s.n.y + 0.35 * (n - 0.5)) * 0.8);
        s.rough = 0.55 + 0.25 * saturate(s.n.y);
    }
    float low = saturate((i.p.y - ground_at(i.p.xz, f, tiles)) * 0.8);
    s.occlusion = (0.35 + 0.65 * low) * (bone > 0.5 ? 1.0 - 0.92 * saturate(-i.d.w) : 1.0);
    s.albedo *= bone > 0.5 ? 1.0 - 0.85 * saturate(-i.d.w) : 1.0;
    // Old writing glows on the standing stones.
    s.glow = 0.0;
    if (bone < -0.5) {
        float across = abs(i.local.z) * 0.80 > abs(i.local.x) * 0.58 ? i.local.x : 9.0;
        float line = letters(float2(across * 3.6, i.local.y * 1.7 + floor(i.inst.z * 20.0))) * smoothstep(3.6, 3.2, i.local.y / i.inst.x);
        // The letters are cut into the stone.
        s.albedo *= 1.0 - 0.6 * line;
        s.glow = float3(0.10, 0.55, 1.0) * line * 1.8 * smoothstep(0.4, 1.4, i.p.y - ground_at(i.p.xz, f, tiles)) * (0.6 + 0.4 * sin(f.cam.w * 1.3 + i.inst.z * 9.0));
    }
    if (i.inst.y > 0.0) {
        // Stone that fell from the sky, still hot inside.
        float vein = smoothstep(0.16, 0.0, noise.sample(wrap, i.local.xz * 0.16 + i.local.y * 0.21 + i.inst.z).b);
        s.glow += float3(1.0, 0.24, 0.035) * i.inst.y * (vein * 9.0 + 0.9 * n);
        s.albedo *= 1.0 - 0.6 * saturate(i.inst.y);
    }
    return float4(shade(s, f, lights, cells, noise, map, i.clip.xy), length(to_eye(i.p, f)));
}

vertex Solid gem_v(uint id [[vertex_id]], uint inst [[instance_id]], constant Frame& f [[buffer(0)]],
                   constant Vertex* vs [[buffer(1)]], constant Instance* is [[buffer(2)]]) {
    Vertex v = vs[id];
    Instance i = is[inst];
    float3x3 r = turn(f.cam.w * 2.0 + i.a.w, 0, 0);
    Solid o;
    o.local = float3(v.p);
    o.p = r * o.local * i.b.x + i.a.xyz;
    o.n = r * float3(v.n);
    o.d = float4(v.d);
    o.inst = float4(0, 0, 0, i.c.w);
    o.clip = clip_of(o.p, f);
    return o;
}
fragment float4 gem_f(Solid i [[stage_in]], constant Frame& f [[buffer(0)]]) {
    float3 v = normalize(f.cam.xyz - i.p);
    float3 c = i.inst.w > 1.5 ? float3(0.95, 0.12, 0.75) : i.inst.w > 0.5 ? float3(0.12, 0.90, 0.25) : float3(0.05, 0.48, 1.0);
    float3 n = normalize(i.n);
    float fr = pow(1.0 - saturate(dot(n, v)), 2.0);
    float glint = pow(saturate(dot(reflect(-v, n), f.sun.xyz)), 24.0);
    // The light inside bends at each face, so that every face shows another part of it.
    float3 in = refract(-v, n, 0.62);
    float core = exp(-3.0 * length(i.local.xz + in.xz * 0.12)) * (0.6 + 0.8 * abs(in.y + 0.4 * n.x));
    float face = saturate(0.3 + 0.9 * dot(n, normalize(float3(0.4, 0.8, -0.3))));
    float veil = 0.75 + 0.5 * sin(dot(i.local, float3(31.0, 17.0, 23.0)) + in.x * 9.0);
    return float4(fog(c * c * (0.05 + 0.40 * face * face) + c * (0.75 * core * veil + 0.9 * fr) + mix(c, float3(1.0), 0.6) * glint * 5.0, i.p, f), length(to_eye(i.p, f)));
}

// ---------------------------------------------------------------- ground and grass

// n: how the top of a plate leans, or the way out of its side. deep: how far below the top.
struct GroundOut { float4 clip [[position]]; float3 p, n; float deep; float wall [[flat]]; };
// A square of 256 by 256 cells, whose cells grow with their distance from the hero.
float2 net(uint id, uint inst, float middle, constant Frame& f) {
    uint2 c = uint2(inst % 256, inst / 256);
    constexpr uint2 corner[6] = { {0, 0}, {0, 1}, {1, 0}, {1, 0}, {0, 1}, {1, 1} };
    float2 u = float2(c + corner[id]) / 128.0 - 1.0;
    return sign(u) * (abs(u) * middle + pow(abs(u), 4.0) * f.sea.z) + floor(f.player.xz);
}
vertex GroundOut ground_v(uint id [[vertex_id]], uint inst [[instance_id]], constant Frame& f [[buffer(0)]], constant uchar2* tiles [[buffer(6)]]) {
    float2 xz = net(id, inst, 60.0 * f.more.x, f);
    GroundOut o;
    o.p = float3(xz.x, ground_h(xz), xz.y);
    o.n = 0.0; o.deep = 0.0; o.wall = 0.0;
    o.clip = clip_of(o.p, f);
    return o;
}

// The broken ground. Each plate is a body of its own: rings of points on its top, then down its sides to its root.
struct Slab { float2 at; float k, away; };   // where its site is, which plate it is, and how far it is from the eye
struct Rings { int around, top, body, none; };
// From here on, a plate is too small in the picture for its rough edges.
constant float PLAIN_SLAB = 420.0;
constant int AROUND = 64;

// A point of the outline, seen from the plate's site.
float2 rim_point(int j, Slab s, constant Frame& f, constant float2* outline, texture2d<float> noise) {
    int k = int(s.k);
    float2 e = outline[k * AROUND + (j & (AROUND - 1))], mid = f.site[k].zw, q = s.at + e;
    float ragged = (noise.sample(wrap, q * 0.11, level(0)).g - 0.5) * 1.3 * min(f.plate[k].w, 1.0);
    return e + normalize(e - mid + 1e-4) * ragged;
}
float2 rim_at(int j, Slab s, constant Frame& f, constant float2* outline, texture2d<float> noise) {
    if (s.away > PLAIN_SLAB) return outline[int(s.k) * AROUND + (j & (AROUND - 1))];
    float2 e = rim_point(j, s, f, outline, noise);
    // Far plates have only every fourth point. Before that the others move onto the lines between those.
    float coarse = smoothstep(90.0, 135.0, s.away);
    int part = j & 3;
    if (coarse <= 0.0 || part == 0) return e;
    float2 a = rim_point(j - part, s, f, outline, noise), b = rim_point(j - part + 4, s, f, outline, noise);
    return mix(e, mix(a, b, float(part) * 0.25), coarse);
}
// A point of the side. `down` is 0 at the edge and 1 at the tip of the root.
float3 side_at(float2 e, float down, Slab s, constant Frame& f, texture2d<float> noise) {
    int k = int(s.k);
    float4 now = f.plate[k];
    float2 mid = f.site[k].zw;
    float thick = (0.75 + 0.75 * hash1(uint(k) + 40)) * (3.0 + 1.1 * length(e - mid));
    thick = mix(thick, 12.0 + 7.0 * hash1(uint(k) + 40), down);
    float deep = thick * down;
    float narrow = pow(max(1.0 - pow(down, 2.2), 0.0), 0.75);
    if (s.away > PLAIN_SLAB) {
        float2 d = mid + (e - mid) * narrow * (1.0 - 0.33 * smoothstep(-0.3, 5.0, deep) * min(now.w, 1.0));
        return float3(s.at.x + d.x, ground_h(s.at + d) + now.x + dot(now.yz, d) - deep, s.at.y + d.y);
    }
    float2 q = s.at + e;
    float2 lump = noise.sample(wrap, q * 0.052 + deep * 0.031, level(0)).rg;
    float ledge = noise.sample(wrap, float2(0.31 + dot(q, float2(0.0017, 0.0013)), deep * 0.045), level(0)).g;
    float crag = noise.sample(wrap, q * 0.15 + float2(deep, -deep) * 0.05, level(0)).b;
    float rough = smoothstep(-0.3, 5.0, deep) * min(now.w, 1.0);
    narrow *= 1.0 - rough * (0.30 * lump.r + 0.20 * ledge + 0.16 * crag);
    float2 d = mid + (e - mid) * narrow;
    return float3(s.at.x + d.x, ground_h(s.at + d) + now.x + dot(now.yz, d) - deep * (1.0 + 0.5 * rough * (lump.g - 0.5)), s.at.y + d.y);
}
GroundOut slab_point(uint id, Slab s, constant Rings& r, constant Frame& f, constant float2* outline, texture2d<float> noise) {
    int step = AROUND / r.around, j = int(id) % r.around * step, ring = int(id) / r.around;
    // The ring at the edge is there twice, first for the top and then for the side.
    bool wall = ring > r.top;
    if (wall) ring -= 1;
    int k = int(s.k);
    float4 now = f.plate[k];
    float2 mid = f.site[k].zw, e = rim_at(j, s, f, outline, noise);
    GroundOut o;
    o.wall = wall ? 1.0 : 0.0;
    if (!wall) {
        float2 d = mid + (e - mid) * sqrt(float(ring) / float(r.top));
        o.p = float3(s.at.x + d.x, ground_h(s.at + d) + now.x + dot(now.yz, d), s.at.y + d.y);
        o.n = float3(now.y, 0.0, now.z);
        o.deep = 0.0;
        return o;
    }
    float down = pow(float(ring - r.top) / float(r.body), 1.25);
    o.p = side_at(e, down, s, f, noise);
    float a = max(down - 0.05, 0.0), b = min(max(down, 0.02) + 0.05, 0.97);
    float2 before = rim_at(j - step, s, f, outline, noise), after = rim_at(j + step, s, f, outline, noise);
    float3 along = side_at(after, min(down, 0.95), s, f, noise) - side_at(before, min(down, 0.95), s, f, noise);
    float3 below = side_at(e, b, s, f, noise) - side_at(e, min(a, b - 0.05), s, f, noise);
    float3 n = cross(along, below);
    if (dot(n.xz, e - mid) < 0.0) n = -n;
    o.n = normalize(n + float3(0.0, -1e-4, 0.0));
    o.deep = ground_h(o.p.xz) + now.x + dot(now.yz, o.p.xz - s.at) - o.p.y;
    return o;
}
vertex GroundOut slab_v(uint id [[vertex_id]], uint inst [[instance_id]], constant Frame& f [[buffer(0)]], constant Rings& r [[buffer(1)]],
                        constant Slab* slabs [[buffer(2)]], constant float2* outline [[buffer(3)]], texture2d<float> noise [[texture(0)]]) {
    GroundOut o = slab_point(id, slabs[inst], r, f, outline, noise);
    o.clip = clip_of(o.p, f);
    return o;
}
vertex ShadowOut slab_shadow_v(uint id [[vertex_id]], uint inst [[instance_id]], constant Frame& f [[buffer(0)]], constant Rings& r [[buffer(1)]],
                        constant Slab* slabs [[buffer(2)]], constant float2* outline [[buffer(3)]], texture2d<float> noise [[texture(0)]]) {
    ShadowOut o;
    o.clip = f.shadow * float4(slab_point(id, slabs[inst], r, f, outline, noise).p, 1.0);
    return o;
}

float puddle(float2 q, texture2d<float> noise) {
    return smoothstep(0.575, 0.66, noise.sample(wrap, q * 0.011 + 0.2).r * 0.8 + noise.sample(wrap, q * 0.045).g * 0.24);
}

float3 plate_side(GroundOut i, float dist, constant Frame& f, constant Light* lights, constant uchar* cells, texture2d<float> noise, depth2d<float> map) {
    float3 n = normalize(i.n), p = i.p;
    // The pattern is laid on from two sides, so that it is not drawn out anywhere.
    float2 side = abs(n.xz);
    float across = smoothstep(-0.25, 0.25, side.x - side.y);
    float4 big = mix(noise.sample(wrap, p.xy * 0.085), noise.sample(wrap, p.zy * 0.085 + 0.3), across);
    float4 small = mix(noise.sample(wrap, p.xy * 0.36), noise.sample(wrap, p.zy * 0.36 + 0.3), across);
    float layer = noise.sample(wrap, float2(0.31 + (big.r - 0.5) * 0.02, i.deep * 0.045 + (big.g - 0.5) * 0.05)).g;
    float fade = smoothstep(150.0, 30.0, dist);
    Surface w;
    w.p = p;
    w.n = normalize(n + (float3(big.r, big.g, small.r) - 0.5) * 1.1 + (float3(small.g, small.r, big.g) - 0.5) * 1.6 * fade);
    float earth = smoothstep(2.6, 0.4, i.deep + (big.g - 0.5) * 2.0);
    float3 rock = mix(float3(0.120, 0.088, 0.072), float3(0.27, 0.20, 0.155), smoothstep(0.3, 0.7, layer));
    float split = smoothstep(0.10, 0.0, mix(noise.sample(wrap, p.xy * 0.11).b, noise.sample(wrap, p.zy * 0.11).b, across));
    w.albedo = mix(rock * 1.5, float3(0.130, 0.080, 0.052), earth) * (0.35 + 1.30 * small.g) * (1.0 - 0.7 * split) * f.look[5].rgb;
    // Roots and grass hang over the edge.
    w.albedo = mix(w.albedo, f.look[7].rgb * float3(0.17, 0.13, 0.05), smoothstep(0.55, 0.15, i.deep + small.g * 0.5) * 0.8);
    w.rough = 0.88; w.metal = 0.0; w.through = 0.0; w.occlusion = 0.35 + 0.65 * exp(-i.deep * 0.13);
    w.glow = f.look[6].rgb * f.look[6].w * 0.9 * smoothstep(0.60, 0.78, layer) * smoothstep(0.5, 0.75, small.g) * exp(-i.deep * 0.10) * (1.0 - earth);
    return shade(w, f, lights, cells, noise, map, i.clip.xy);
}

fragment float4 ground_f(GroundOut i [[stage_in]], LIT) {
    float2 q = i.p.xz;
    float3 eye = to_eye(i.p, f);
    float dist = length(eye);
    if (i.wall > 0.5) return float4(plate_side(i, dist, f, lights, cells, noise, map), dist);
    float4 a = noise.sample(wrap, q * 0.021), b = noise.sample(wrap, q * 0.13), c = noise.sample(wrap, q * 0.62);
    float2 e = float2(0.006, 0.0);
    float hx = (b.g - noise.sample(wrap, q * 0.13 + e.xy).g) * 1.3 + (c.g - noise.sample(wrap, q * 0.62 + e.xy).g) * 1.1;
    float hz = (b.g - noise.sample(wrap, q * 0.13 + e.yx).g) * 1.3 + (c.g - noise.sample(wrap, q * 0.62 + e.yx).g) * 1.1;
    float fade = smoothstep(110.0 * f.more.x, 20.0 * f.more.x, dist);
    float wet = saturate(puddle(q, noise) * f.look[5].w);
    Surface s;
    s.p = i.p;
    float3 n = ground_n(q) - float3(i.n.x, 0.0, i.n.z);
    s.n = normalize(n + float3(hx, 0, hz) * 3.4 * fade * (1.0 - wet));
    float plate = noise.sample(wrap, q * 0.055).b;
    float split = smoothstep(0.060, 0.0, plate) * fade;
    s.albedo = mix(float3(0.095, 0.070, 0.058), float3(0.19, 0.135, 0.10), a.r) * (0.55 + 0.7 * b.r) * (0.75 + 0.5 * c.r) * f.look[5].rgb;
    s.albedo *= 1.0 - split * 0.75;
    s.albedo = mix(s.albedo, float3(0.018, 0.015, 0.017), wet);
    s.rough = mix(0.80 - 0.18 * b.g, 0.045, wet);
    s.metal = 0.0; s.through = 0.0; s.occlusion = 0.62 + 0.38 * b.g;
    if (wet > 0.0) {
        float t = f.cam.w;
        float2 w = noise.sample(wrap, q * 0.21 + t * 0.012).rg + noise.sample(wrap, q * 0.17 - t * 0.010).gr - 1.0;
        s.n = normalize(mix(s.n, float3(w.x * 0.035, 1.0, w.y * 0.035), wet));
    }
    // Embers in the cracks.
    float much = f.look[6].w, less = 0.075 * max(much - 1.0, 0.0);
    float hot = smoothstep(0.52 - less, 0.72 - less, noise.sample(wrap, q * 0.013 + 0.6).r) * (1.0 - wet) * min(much, 1.8);
    // The large cracks can be seen from far away, and the small ones only from near.
    float river = much > 1.5 ? smoothstep(0.045 + 0.010 * much, 0.0, noise.sample(wrap, q * 0.0095 + 0.2).b) * smoothstep(1.5, 4.0, much) : 0.0;
    s.glow = f.look[6].rgb * (split * hot * (1.6 + 1.1 * sin(f.cam.w * 1.4 + a.g * 30.0)) * 1.5 + river * (1.6 + 2.4 * c.g) * (0.7 + 0.3 * sin(f.cam.w * 1.1 + a.r * 20.0)));
    s.albedo *= 1.0 - 0.8 * river;
    if (f.look[11].w > 0.0) {
        // Light runs through the ground of the closed world, away from the hero.
        float2 off = q - f.player.xz;
        float ring = pow(0.5 + 0.5 * sin(length(off) * 0.085 - f.cam.w * 2.1), 14.0);
        float net = smoothstep(0.045, 0.0, noise.sample(wrap, q * 0.0125 + 0.7).b);
        s.glow += f.look[6].rgb * f.look[11].w * (net * (0.30 + 2.6 * ring) + split * (0.10 + 0.8 * ring));
    }
    for (int k = 0; k < 8; k++) {
        float4 w = f.waves[k];
        if (w.w <= 0.0) continue;
        float r = distance(q, w.xy) - w.z;
        s.glow += float3(0.25, 0.8, 1.3) * w.w * (exp(-r * r * 3.0) * 1.4 + exp(-abs(r + 1.0) * 0.8) * step(r, 0.0) * 0.30) * (0.35 + 1.3 * c.g);
    }
    float3 col = shade(s, f, lights, cells, noise, map, i.clip.xy);
    if (wet > 0.0) {
        // Water shows the whole sky, with the sun and the clouds.
        float3 v = -normalize(to_eye(i.p, f));
        float3 r = reflect(v, s.n); r.y = abs(r.y) + 0.01;
        float fr = 0.03 + 0.97 * pow(1.0 - saturate(-dot(v, s.n)), 5.0);
        float sh = sun_shadow(i.p, s.n, f, map, i.clip.xy);
        col += min(sky(normalize(r), f, noise), 14.0) * fr * wet * (0.35 + 0.65 * sh) * exp(-dist * 0.012 * f.sea.y);
    }
    return float4(col, dist);
}

struct GrassOut { float4 clip [[position]]; float3 p, n; float t; float seed [[flat]]; };
vertex GrassOut grass_v(uint id [[vertex_id]], uint inst [[instance_id]], constant Frame& f [[buffer(0)]],
                        constant float4& ring [[buffer(1)]], constant uchar2* tiles [[buffer(6)]], texture2d<float> noise [[texture(0)]]) {
    // ring: spacing, blades per side, width, 1 if the middle is left out
    uint side = uint(ring.y);
    int2 g = int2(inst % side, inst / side) - int(side / 2) + int2(floor(f.player.xz / ring.x));
    uint h = uint(g.x * 73856093) ^ uint(g.y * 19349663);
    float r1 = hash1(h), r2 = hash1(h + 17), r3 = hash1(h + 91);
    float2 xz = (float2(g) + float2(r1, r2)) * ring.x;
    float2 off = xz - f.player.xz;
    float reach = ring.x * ring.y * 0.5;
    float far = length(off) / reach;
    float field = noise.sample(wrap, xz * 0.016 + 0.13, level(0)).r * 0.75 + noise.sample(wrap, xz * 0.07, level(0)).g * 0.35;
    float grow = smoothstep(0.44, 0.64, field) * (1.0 - puddle(xz, noise)) * smoothstep(1.0, 0.78, far);
    if (ring.w > 0.5) grow *= smoothstep(0.22, 0.32, far);
    grow *= step(r3, 0.25 + grow);
    GrassOut o;
    o.seed = r3;
    float floor_y = ground_h(xz);
    if (f.bent.w > 0.0) {
        Plate pl = plate_at(xz, f, tiles);
        float4 now = f.plate[pl.k];
        floor_y += now.x + dot(now.yz, pl.d);
        grow *= step(now.w + 0.65 * saturate(now.w), pl.edge);
    }
    grow *= f.look[7].w;
    float4 centre = clip_of(float3(xz.x, floor_y + 0.3, xz.y), f);
    if (grow < 0.05 || centre.w < 0.5 || abs(centre.x) > centre.w * 1.08 || abs(centre.y) > centre.w * 1.15) {
        o.clip = float4(0, 0, 0, 0) / 0.0; o.p = 0; o.n = 0; o.t = 0; return o;
    }
    float height = (0.34 + 0.58 * r1 * r1) * grow * (ring.w > 0.5 ? 1.12 : 1.0);
    float t = float(id / 2) / 3.0;
    float s = (id & 1) ? 1.0 : -1.0;
    if (id == 6) s = 0.0;
    float ang = r2 * 6.2831;
    float2 face = float2(cos(ang), sin(ang));
    float time = f.cam.w;
    float gust = noise.sample(wrap, xz * 0.012 - float2(time * 0.045, time * 0.02), level(0)).r;
    float2 bend = float2(0.55, 0.25) * (gust * 1.5 - 0.35) + face.yx * float2(-1, 1) * 0.35 * r3 + 0.05 * sin(time * 5.0 + r1 * 20.0);
    // The hero and the shock waves push it aside.
    bend += off / (dot(off, off) * 1.2 + 0.35) * 0.9;
    for (int k = 0; k < 8; k++) {
        float4 w = f.waves[k];
        if (w.w <= 0.0) continue;
        float2 d = xz - w.xy;
        float l = length(d), q = l - w.z;
        bend += d / (l + 0.1) * exp(-q * q * 0.35) * w.w * 2.2;
    }
    float3 p = float3(xz.x, floor_y, xz.y);
    p.xz += face * s * ring.z * (1.0 - t * 0.85) + bend * height * t * t;
    p.y += height * t * (1.0 - 0.28 * min(dot(bend, bend), 2.0) * t);
    o.p = p;
    o.n = normalize(float3(-face.y, 0.55, face.x));
    o.t = t;
    o.clip = clip_of(p, f);
    return o;
}
fragment float4 grass_f(GrassOut i [[stage_in]], bool front [[front_facing]], LIT) {
    Surface s;
    s.p = i.p;
    s.n = normalize(i.n);
    s.albedo = mix(float3(0.10, 0.065, 0.030), float3(0.36, 0.22, 0.085), i.t) * (0.65 + 0.7 * i.seed) * f.look[7].rgb;
    s.rough = 0.75; s.metal = 0.0; s.through = 0.32 * i.t; s.occlusion = 0.25 + 0.75 * i.t;
    s.glow = 0.0;
    for (int k = 0; k < 8; k++) {
        float4 w = f.waves[k];
        if (w.w <= 0.0) continue;
        float r = distance(i.p.xz, w.xy) - w.z;
        s.glow += float3(0.2, 0.7, 1.2) * w.w * exp(-r * r * 1.5) * i.t;
    }
    return float4(shade(s, f, lights, cells, noise, map, i.clip.xy), length(to_eye(i.p, f)));
}

// ---------------------------------------------------------------- sky, beams and particles

struct Full { float4 clip [[position]]; float2 uv; };
vertex Full full_v(uint id [[vertex_id]]) {
    float2 u = float2((id << 1) & 2, id & 2);
    Full o;
    o.uv = u;
    o.clip = float4(u * float2(2, -2) + float2(-1, 1), 0.0, 1.0);
    return o;
}
fragment float4 sky_f(Full i [[stage_in]], constant Frame& f [[buffer(0)]], texture2d<float> noise [[texture(0)]]) {
    float2 n = i.uv * float2(2, -2) + float2(-1, 1);
    float3 d = normalize(f.fwd.xyz + n.x * f.right.xyz * f.right.w + n.y * f.up.xyz * f.up.w);
    return float4(with_hole(d, f, noise, ign(i.clip.xy)), 4000.0);
}

// `lift` is for what lies on the ground: how far its plate has carried it.
struct Sprite { float4 clip [[position]]; float2 uv; float4 color [[flat]]; float kind [[flat]]; float depth; float3 p; float lift; };
vertex Sprite beam_v(uint id [[vertex_id]], uint inst [[instance_id]], constant Frame& f [[buffer(0)]], constant Beam* bs [[buffer(2)]]) {
    Beam b = bs[inst];
    float t = float(id >> 1), s = (id & 1) ? 1.0 : -1.0;
    b.a.xyz = bend(b.a.xyz, f); b.b.xyz = bend(b.b.xyz, f);
    float3 along = b.b.xyz - b.a.xyz;
    float3 p = b.a.xyz + along * t;
    float3 side = normalize(cross(along, f.cam.xyz - p) + 1e-5);
    p += side * s * b.a.w + normalize(along + 1e-5) * (t * 2.0 - 1.0) * b.a.w * (b.b.w > 0.5 ? 0.0 : 0.5);
    Sprite o;
    o.p = p;
    o.uv = float2(s, t * 2.0 - 1.0);
    o.color = b.color;
    o.kind = b.b.w;
    o.clip = f.vp * float4(p, 1.0);
    o.depth = o.clip.w;
    return o;
}
fragment float4 beam_f(Sprite i [[stage_in]], constant Frame& f [[buffer(0)]]) {
    float x = abs(i.uv.x);
    float core = exp(-x * x * 46.0) * 1.7, halo = pow(saturate(1.0 - x), 3.0) * 0.42;
    float3 c = mix(i.color.rgb, float3(1.0), saturate(core * 0.36)) * (core + halo);
    return float4(c * i.color.a * exp(-i.depth * 0.006 * f.sea.y), 0.0);
}

vertex Sprite part_v(uint id [[vertex_id]], uint inst [[instance_id]], constant Frame& f [[buffer(0)]], constant Part* ps [[buffer(2)]], constant uchar2* tiles [[buffer(6)]]) {
    Part q = ps[inst];
    float2 c = float2((id & 1) ? 1.0 : -1.0, (id >> 1) ? 1.0 : -1.0);
    float kind = q.b.w;
    float3 p = kind > 2.5 ? q.a.xyz : bend(q.a.xyz, f), flat = 0.0;
    Sprite o;
    o.lift = 0.0;
    if (kind > 2.5) {
        // Flat on the plate that its middle lies on. With each corner on a plate of its own it would hang in the gap like a curtain.
        float2 off = c * q.a.w;
        float lift = 0.0;
        if (f.bent.w > 0.0) {
            Plate on = plate_at(p.xz, f, tiles);
            float4 now = f.plate[on.k];
            lift = now.x + dot(now.yz, on.d + off);
        }
        p.xz += off;
        p.y = ground_h(p.xz) + lift + 0.10;
        o.lift = lift;
        flat = p;
        p = bend(p, f);
    } else if (kind > 0.5 && kind < 1.5) {
        // Smoke, which turns.
        float a = q.b.x;
        float2 r = float2(c.x * cos(a) - c.y * sin(a), c.x * sin(a) + c.y * cos(a));
        // The eye inside a cloud would only see a grey picture, which costs as much as the rest of the scene.
        float near = smoothstep(0.7, 2.0, dot(p - f.cam.xyz, f.fwd.xyz) / q.a.w);
        q.c.a *= near;
        if (near <= 0.0) { o.clip = float4(0.0) / 0.0; o.p = 0.0; o.uv = 0.0; o.color = 0.0; o.kind = 1.0; o.depth = 1.0; return o; }
        p += (f.right.xyz * r.x + f.up.xyz * r.y) * q.a.w;
    } else if (kind < 0.5) {
        // A spark, stretched along its way.
        float3 v = q.b.xyz * 0.028;
        float3 view = normalize(p - f.cam.xyz);
        float3 along = v - view * dot(v, view);
        float l = length(along);
        float3 u = l > 1e-4 ? along / l : f.up.xyz;
        float3 s = cross(u, view);
        p += s * c.x * q.a.w + u * c.y * (q.a.w + l);
    } else {
        p += (f.right.xyz * c.x + f.up.xyz * c.y) * q.a.w;
    }
    o.p = kind > 2.5 ? flat : p;
    o.uv = c;
    o.color = q.c;
    o.kind = kind;
    o.clip = f.vp * float4(p, 1.0);
    o.depth = o.clip.w;
    return o;
}
fragment float4 part_f(Sprite i [[stage_in]], constant Frame& f [[buffer(0)]], constant uchar2* tiles [[buffer(6)]], texture2d<float> noise [[texture(0)]]) {
    float r = length(i.uv);
    if (i.kind > 2.5) {
        // A ring of heat on the ground.
        float g = smoothstep(1.0, 0.0, r);
        float n = noise.sample(wrap, i.p.xz * 0.16).g;
        // It ends where its plate ends.
        if (f.bent.w > 0.0) g *= smoothstep(0.9, 0.3, abs(lift_at(i.p.xz, f, tiles) - i.lift));
        return float4(i.color.rgb * i.color.a * g * g * (0.4 + 1.2 * n) * exp(-i.depth * 0.004 * f.sea.y), 0.0);
    }
    if (i.kind > 0.5 && i.kind < 1.5) {
        float n = noise.sample(wrap, i.uv * 0.16 + i.color.a * 0.13 + i.p.xz * 0.01).r;
        float a = smoothstep(1.0, 0.15, r + (n - 0.5) * 0.9) * i.color.a * smoothstep(1.0, 5.0, i.depth);
        float s = pow(saturate(dot(normalize(i.p - f.cam.xyz), f.sun.xyz)), 4.0);
        float3 lit = i.color.rgb * (0.16 + 0.5 * n) + SUN * s * 0.55 * (1.0 - a);
        return float4(lit * a, a);
    }
    float g = saturate(1.0 - r);
    float3 c = i.color.rgb * (i.kind < 0.5 ? g * g * 3.0 : g * g * g * 1.6 + exp(-r * r * 28.0) * 2.0);
    return float4(c * i.color.a * exp(-i.depth * 0.007 * f.sea.y), 0.0);
}

// What floats or falls around the camera: embers, ash, rain, dust or seeds of light.
vertex Sprite ember_v(uint id [[vertex_id]], uint inst [[instance_id]], constant Frame& f [[buffer(0)]]) {
    float wide = f.more.x;
    float3 box = float3(70.0, 22.0, 70.0) * wide;
    float t = f.cam.w;
    float3 s = float3(hash1(inst * 3 + 1), hash1(inst * 3 + 2), hash1(inst * 3 + 3));
    float still = 1.0 - saturate(f.look[8].w * 2.0);
    float3 p = s * box + f.air.xyz * (0.75 + 0.5 * s.y) + still * float3(sin(t * 0.9 + s.x * 40.0), sin(t * 0.7 + s.z * 30.0) * 0.5, cos(t * 0.8 + s.y * 50.0));
    float3 low = f.player.xyz - float3(35.0, 1.0, 38.0) * wide;
    p = low + fract((p - low) / box) * box;
    float2 c = float2((id & 1) ? 1.0 : -1.0, (id >> 1) ? 1.0 : -1.0);
    float life = mix(1.0, 0.5 + 0.5 * sin(t * (2.0 + 3.0 * s.y) + s.x * 90.0), still);
    float size = (0.018 + 0.030 * s.z) * f.look[9].w * mix(1.0, wide, 0.7);
    // A drop's line that is thinner than a pixel would break into dots, so it is drawn wider and fainter.
    float pixel = max(clip_of(p, f).w, 0.1) * 2.0 * f.up.w / f.res.y;
    float full = mix(max(size, 2.6 * pixel), size, still);
    life *= pow(size / full, 0.7);
    size = full;
    float3 along = f.look[9].xyz * f.look[8].w * 0.040 * mix(1.0, wide, 0.5);
    float3 view = normalize(p - f.cam.xyz);
    along -= view * dot(along, view);
    float l = length(along);
    float3 u = l > 1e-3 ? along / l : f.up.xyz, side = l > 1e-3 ? cross(u, view) : f.right.xyz;
    Sprite o;
    o.p = p + side * c.x * size + u * c.y * (size + l);
    o.uv = c;
    o.color = float4(f.look[8].rgb, life * mix(2.4, 0.42, saturate(f.look[8].w)));
    o.kind = 2.0;
    o.clip = clip_of(o.p, f);
    o.depth = o.clip.w;
    return o;
}

// ---------------------------------------------------------------- the far swarm

struct Speck { float x, z; uint way, more; };
struct Far { float3 p; float2 way; float kind, chance, step, size, high; };
Far far_of(Speck s, float age, constant Frame& f, constant uchar2* tiles) {
    Far o;
    o.way = float2(float(int(s.way << 16) >> 16), float(int(s.way) >> 16)) / 200.0;
    float2 q = float2(s.x, s.z) + o.way * age;
    o.high = max(float(s.more & 2047) * 0.1 + float(int(s.more << 15) >> 26) * 2.0 * age, 0.0);
    uint low = s.more >> 23;
    o.kind = float(low & 3); o.chance = float(low >> 2) / 127.0;
    o.step = (float((s.more >> 17) & 63) / 64.0) * 6.2831 + age * (2.0 + min(length(o.way), 10.0) * 2.1);
    o.size = o.kind < 0.5 ? 0.95 + 0.35 * o.chance : o.kind < 1.5 ? 1.10 : o.kind < 2.5 ? 2.2 : 5.6;
    float y = ground_h(q);
    if (f.bent.w > 0.0) {
        // They jump over the cracks.
        Plate pl = plate_at(q, f, tiles);
        float4 now = f.plate[pl.k];
        float here = now.x + dot(now.yz, pl.d);
        if (pl.edge < now.w) {
            // On the way over, the height goes from one plate to the other. Half of the way is on each side.
            float4 next = f.plate[pl.other];
            here = mix(here, next.x + dot(next.yz, pl.across), 0.5 - 0.5 * pl.edge / now.w);
        }
        y += here + 1.6 * sqrt(max(now.w - pl.edge, 0.0));
    }
    o.p = float3(q.x, y + o.high, q.y);
    return o;
}
// Whoever stands in the crowd looks at the hero, and whoever runs looks where it goes.
float2 facing(Far a, constant Frame& f) {
    float2 to = f.player.xz - a.p.xz;
    float2 d = a.way + 0.9 * to / (length(to) + 0.01);
    float l = length(d);
    return l > 0.01 ? d / l : float2(0.0, 1.0);
}
struct FarOut { float4 clip [[position]]; float3 p, n; float3 tone [[flat]]; float glow; float low; };
vertex FarOut far_v(uint id [[vertex_id]], uint inst [[instance_id]], constant Frame& f [[buffer(0)]], constant Vertex* vs [[buffer(1)]],
                    constant Speck* ss [[buffer(2)]], constant float4& age [[buffer(3)]], constant uchar2* tiles [[buffer(6)]]) {
    Vertex v = vs[id];
    Far a = far_of(ss[inst], age.x, f, tiles);
    float3 p = float3(v.p), n = float3(v.n);
    int limb = int(v.d.x + 0.5);
    if (limb > 0) { p.z += sin(a.step + float(limb) * 2.4) * 0.26 * v.d.y; p.y += max(0.0, cos(a.step + float(limb) * 2.4)) * 0.16 * v.d.y; }
    else p.y += sin(a.step * 2.0) * 0.03;
    // Each kind has its own proportions.
    p *= a.kind < 0.5 ? float3(1.0) : a.kind < 1.5 ? float3(0.78, 0.95, 1.10) : a.kind < 2.5 ? float3(1.30, 1.18, 1.0) : float3(1.24, 1.20, 1.02);
    float2 d = facing(a, f);
    if (a.high > 0.9) {
        // Whoever is carried off turns over and over, about an axis of its own.
        float q = f.cam.w * (1.8 + 4.5 * a.chance) + a.chance * 50.0, c = cos(q), s = sin(q), w = a.chance * 331.0 + q * 0.23;
        d = float2(sin(w), cos(w));
        p.y -= 0.5; p.yz = float2(p.y * c - p.z * s, p.y * s + p.z * c); n.yz = float2(n.y * c - n.z * s, n.y * s + n.z * c); p.y += 0.5;
    }
    FarOut o;
    o.n = float3(n.x * d.y + n.z * d.x, n.y, n.z * d.y - n.x * d.x);
    o.p = a.p + float3(p.x * d.y + p.z * d.x, p.y, p.z * d.y - p.x * d.x) * a.size;
    o.tone = v.d.w < -0.5 ? BARE : fur_of(a.kind, a.chance);
    if (v.d.w > -0.5 && hooded(a.kind, a.chance) && v.p[2] > 0.30) o.tone = float3(0.105, 0.080, 0.070);
    o.glow = v.d.z;
    o.low = saturate(0.25 + p.y * 1.1);
    o.clip = clip_of(o.p, f);
    return o;
}
float3 far_light(float3 p, float3 n, float3 tone, float open, constant Frame& f) {
    float3 v = normalize(to_eye(p, f));
    float nl = saturate(dot(n, f.sun.xyz)), rim = 1.0 - saturate(dot(n, v));
    float3 sun = SUN * f.sun.w;
    // They stand so close that they shade each other from a low sun.
    sun *= 0.35 + 0.65 * saturate(f.sun.y * 1.4);
    float3 c = tone * sun * nl * 0.38 + sun * 0.06 * pow(saturate(dot(n, normalize(v + f.sun.xyz))), 24.0);
    c += tone * (f.look[10].rgb * (0.6 + 0.4 * n.y) + f.look[3].rgb * 0.35) * 1.2;
    c += sky_base(normalize(float3(-v.x, 0.12, -v.z)), f) * rim * rim * rim * 0.16;
    return c * open;
}
[[early_fragment_tests]]
fragment float4 far_f(FarOut i [[stage_in]], constant Frame& f [[buffer(0)]]) {
    float3 c = far_light(i.p, normalize(i.n), i.tone, i.low, f) + float3(1.0, 0.12, 0.05) * i.glow * 0.5;
    return float4(fog(c, i.p, f), length(to_eye(i.p, f)));
}

// Far away a creature is one point of a few pixels. It still has a back, a belly and a nose that shows where it runs.
// `along` is half of its body as it lies in the picture, in parts of the point's side, and `few` is how much of a pixel it fills.
struct DotOut { float4 clip [[position]]; float size [[point_size]]; float3 c [[flat]]; float3 bare [[flat]]; float2 along [[flat]]; float2 up [[flat]]; float2 step [[flat]]; float wide [[flat]]; float few [[flat]]; float away [[flat]]; };
constant float3 MEAN_FUR = float3(0.40, 0.33, 0.27);
vertex DotOut dot_v(uint id [[vertex_id]], constant Frame& f [[buffer(0)]], constant Speck* ss [[buffer(2)]], constant float4& age [[buffer(3)]], constant uchar2* tiles [[buffer(6)]]) {
    Far a = far_of(ss[id], age.x, f, tiles);
    float3 p = a.p + float3(0.0, 0.36 * a.size, 0.0);
    DotOut o;
    o.clip = clip_of(p, f);
    if (o.clip.w < 1.0) { o.clip = float4(0.0) / 0.0; o.size = 1.0; o.c = 0.0; o.wide = 1.0; o.few = 0.0; return o; }
    // The list leaves out some of those that are farther than 260 m, and the others get larger. Whoever is about to be
    // left out shrinks first, so that nobody blinks. Horde::move_piece has the same formula.
    float thin = max(distance(p.xz, f.player.xz) / 260.0, 1.0);
    float rank = float((ss[id].more >> 25) * 37u & 127u) / 128.0;
    float stay = a.kind > 1.5 ? 1.0 : saturate((1.0 / thin - rank) * 8.0 * thin);
    float pixels = f.res.y / (2.0 * f.up.w * o.clip.w);
    float size = 1.62 * a.size * sqrt(thin) * sqrt(stay) * pixels;
    o.wide = size;
    // From six pixels on it has a tail, ears and legs, and the point has to be large enough for them.
    float whole = mix(1.0, 2.15, smoothstep(5.0, 7.0, size));
    o.size = clamp(size * whole, 1.5, 96.0);
    o.few = saturate(size * size * 0.36 / 2.2);
    float2 d = facing(a, f);
    float3 body = float3(d.x, 0.0, d.y);
    if (a.high > 0.9) { float q = f.cam.w * (1.8 + 4.5 * a.chance) + a.chance * 50.0; body = float3(d.x * cos(q), sin(q), d.y * cos(q)); }
    o.along = float2(dot(body, f.right.xyz), -dot(body, f.up.xyz)) * 0.29;
    o.up = float2(f.right.y, -f.up.y);
    o.step = float2(sin(a.step), a.chance);
    // The colours of those that are smaller than two pixels would only be noise, so they come closer to each other.
    float3 tone = mix(MEAN_FUR, fur_of(a.kind, a.chance), smoothstep(1.0, 5.0, size));
    float3 n = normalize(float3(d.y * 0.4, 1.0, -d.x * 0.4));
    o.c = fog(far_light(p, n, tone, 0.88, f), p, f);
    o.bare = size > 5.0 ? fog(far_light(p, n, BARE, 0.88, f), p, f) : o.c;
    o.away = length(to_eye(p, f));
    return o;
}
struct DotColor { float4 c [[color(0)]]; uint mask [[sample_mask]]; };
fragment DotColor dot_f(DotOut i [[stage_in]], float2 at [[point_coord]]) {
    DotColor o;
    float2 q = at - 0.5;
    // The place in parts of the body's size, whatever the size of the point is.
    float side = clamp(i.wide, 1.5, 48.0);
    float parts = clamp(i.wide * mix(1.0, 2.15, smoothstep(5.0, 7.0, i.wide)), 1.5, 96.0) / side;
    q *= parts;
    // Its edge is found for each of the four samples of the pixel. Whole pixels would flicker as it moves.
    const float2 places[4] = { float2(-0.125, -0.375), float2(0.375, -0.125), float2(-0.375, 0.125), float2(0.125, 0.375) };
    uint mask = 0;
    float skin = 0.0, dark = 0.0;
    if (i.wide < 2.6) {
        int n = int(i.few * 4.0 + 0.5);
        mask = n >= 4 ? 15u : n == 3 ? 7u : n == 2 ? 9u : n == 1 ? 2u : 0u;
    } else if (i.wide > 6.0) {
        float2 a = i.along, across = normalize(float2(-a.y, a.x) + 1e-5);
        float l2 = max(dot(a, a), 1e-4), thin = 0.45 / side;
        // The tail goes behind the body and swings, and the legs run.
        float2 root = -a * 0.95, middle = -a * 2.1 - i.up * 0.03 + across * 0.05 * i.step.x, tip = -a * 3.3 + i.up * 0.30 - across * 0.09 * i.step.x;
        float2 ear = a * 0.62 + i.up * 0.135, foot = -i.up * 0.24;
        for (int k = 0; k < 4; k++) {
            float2 s = q + places[k] / side;
            float t = dot(s, a) / l2, u = clamp(t, -1.0, 1.35);
            // A round rump, a neck, and a head that gets narrow toward the nose.
            float r = u < 0.45 ? 0.145 - 0.030 * (u + 0.3) * (u + 0.3) : mix(0.130, 0.028, (u - 0.45) / 0.9);
            if (length(s - a * u) < r) { mask |= 1u << k; continue; }
            float2 e = s - ear;
            if (min(length(e - across * 0.085), length(e + across * 0.085)) < 0.055) { mask |= 1u << k; skin += 1.0; continue; }
            float2 g = middle - root, h = tip - middle;
            float m = saturate(dot(s - root, g) / dot(g, g)), n = saturate(dot(s - middle, h) / dot(h, h));
            if (length(s - root - g * m) < max(0.034, thin) || length(s - middle - h * n) < max(0.026 - 0.012 * n, thin * 0.8)) { mask |= 1u << k; skin += 1.0; continue; }
            for (int p = 0; p < 2; p++) {
                float swing = (p == 0 ? 1.0 : -1.0) * i.step.x * 0.35;
                float2 hip = a * (p == 0 ? 0.55 : -0.60), leg = foot + a * swing;
                float w = saturate(dot(s - hip, leg) / max(dot(leg, leg), 1e-4));
                if (length(s - hip - leg * w) < max(0.040 - 0.012 * w, thin)) { mask |= 1u << k; dark += 1.0; break; }
            }
        }
        float n = max(float(popcount(mask)), 1.0);
        skin /= n; dark /= n;
    } else {
        for (int k = 0; k < 4; k++) {
            float2 s = q + places[k] / side;
            float t = clamp(dot(s, i.along) / max(dot(i.along, i.along), 1e-4), -1.0, 1.0);
            // Thick behind and thin at the nose.
            float r = 0.185 - 0.045 * t - 0.05 * t * t;
            if (length(s - i.along * t) < r) mask |= 1u << k;
        }
    }
    if (mask == 0) discard_fragment();
    float shade = mix(1.0, mix(1.35, 0.50, saturate(0.5 + q.y * 2.6)), smoothstep(2.6, 7.0, i.wide) * (1.0 - skin)) * (1.0 - 0.5 * dark);
    o.c = float4(mix(i.c, i.bare, skin) * shade, i.away);
    o.mask = mask;
    return o;
}

// ---------------------------------------------------------------- the water

// A place as the great wave sees it. The same formulas as Field::front and Field::surge_at.
struct Tide { float2 way; float side, along, r, behind; };
Tide tide_at(float2 q, constant Frame& f) {
    Tide t;
    float2 d = q - f.more.yz;
    t.r = length(d) + 0.01; t.way = d / t.r;
    t.along = dot(t.way, f.surge.xy);
    t.side = t.way.x * f.surge.y - t.way.y * f.surge.x;
    float front = f.surge.z + min(f.surge.z / 70.0, 1.0) * (6.0 * sin(t.side * 5.3) + 3.0 * sin(t.side * 13.0 + 1.0));
    t.behind = (front - t.r) / max(f.surge.w / 16.0, 1.0);
    return t;
}
float surge_h(Tide t, constant Frame& f) {
    if (f.surge.w <= 0.01 || t.behind < -5.0 || t.along < 0.10) return 0.0;
    float back = max(t.behind, 0.0);
    float fan = smoothstep(0.10, 0.66, t.along) * smoothstep(3.0, 24.0, t.r) * (0.90 + 0.10 * sin(t.side * 9.0 + f.surge.z * 0.03));
    return f.surge.w * fan * smoothstep(-5.0, 6.0, t.behind) * (exp(-back / 36.0) + 0.10 * sin(t.behind * 0.16 + t.side * 3.0) * exp(-back / 120.0));
}
// The surface's height, the foam, and the flow. The cells near the hero are simulated, and the sea around them is a formula.
float4 water_at(float2 q, constant Frame& f, constant float4* cells) {
    Tide tide = tide_at(q, f);
    float wall = surge_h(tide, f);
    float4 far = float4(f.sea.x + wall, saturate(wall * 0.11), tide.way * 30.0 * saturate(wall / 5.0));
    float2 g = (q - f.water.xy) / f.water.z - 0.5;
    float n = f.water.w;
    if (n < 1.0 || any(g < 1.0) || any(g > n - 3.0)) return far;
    int2 k = int2(g);
    float2 t = g - float2(k);
    int s = int(n);
    float4 near = mix(mix(cells[k.y * s + k.x], cells[k.y * s + k.x + 1], t.x), mix(cells[(k.y + 1) * s + k.x], cells[(k.y + 1) * s + k.x + 1], t.x), t.y);
    float2 rim = min(g, n - 2.0 - g) / (n * 0.10);
    return mix(far, near, smoothstep(0.0, 1.0, min(rim.x, rim.y)));
}
// The top of the great wave hangs over its foot: how far it leans forward there.
float lean(Tide t, float high, constant Frame& f) {
    if (f.surge.w < 1.0) return 0.0;
    return f.surge.w * 0.42 * smoothstep(0.30, 0.95, high / f.surge.w) * exp(-abs(t.behind - 4.0) / 11.0);
}
struct WaterOut { float4 clip [[position]]; float3 p; float2 q; float lean; };
vertex WaterOut water_v(uint id [[vertex_id]], uint inst [[instance_id]], constant Frame& f [[buffer(0)]], constant float4* cells [[buffer(7)]], texture2d<float> noise [[texture(0)]]) {
    // The net jumps by whole cells. With any other step, its points would lie elsewhere on the great wave after each jump,
    // and the crest would tremble while the hero runs.
    float cell = 100.0 * f.more.x / 128.0;
    float2 xz = net(id, inst, 100.0 * f.more.x, f) - floor(f.player.xz) + floor(f.player.xz / cell) * cell;
    float4 w = water_at(xz, f, cells);
    float t = f.cam.w;
    float chop = noise.sample(wrap, xz * 0.013 + float2(t * 0.013, t * 0.008), level(1)).r + noise.sample(wrap, xz * 0.031 - float2(t * 0.02, 0.0), level(1)).g - 1.0;
    WaterOut o;
    Tide tide = tide_at(xz, f);
    // The crest is torn, not a straight line.
    float torn = saturate((w.x - f.sea.x) / max(f.surge.w, 4.0)) * exp(-abs(tide.behind - 5.0) / 9.0) * min(f.surge.w, 16.0) * 0.16;
    o.p = float3(xz.x, w.x + chop * (0.55 + 0.05 * f.surge.w + torn), xz.y);
    o.q = xz;
    o.lean = lean(tide, w.x - f.sea.x, f);
    o.p.xz += tide.way * o.lean; o.p.y -= o.lean * 0.12;
    o.clip = clip_of(o.p, f);
    return o;
}
// The colour of the water, and how much it hides of what is behind it, `beyond` metres from the eye.
struct Wet { float3 c; float3 hides; };
Wet water_color(WaterOut i, float beyond, constant float4* water, constant Frame& f, constant Light* lights, constant uchar* cells, texture2d<float> noise, depth2d<float> map) {
    float2 q = i.q;
    float deep = i.p.y - ground_h(q);
    if (deep < 0.015) discard_fragment();
    float4 w = water_at(q, f, water);
    float e = max(f.water.z, 0.8);
    float hx = water_at(q + float2(e, 0), f, water).x - water_at(q - float2(e, 0), f, water).x, hz = water_at(q + float2(0, e), f, water).x - water_at(q - float2(0, e), f, water).x;
    float3 n = normalize(float3(-hx, 2.0 * e, -hz));
    Tide tide = tide_at(q, f);
    // Only the front of the crest hangs over. Its back is the slope that the hero sees.
    float over = i.lean / max(f.surge.w * 0.42, 1.0) * smoothstep(9.0, 1.0, tide.behind);
    n = normalize(n + float3(tide.way.x, -0.55, tide.way.y) * over * 0.8);
    float3 eye = to_eye(i.p, f);
    float dist = length(eye);
    float3 v = eye / dist;
    // The small waves are carried by the flow. Two copies take turns, so that neither is stretched for long.
    float t = f.cam.w;
    // A wave passes through the water and doesn't take it along. At its full speed, the fine foam would only flicker.
    float2 flow = w.zw * min(1.0, 7.0 / max(length(w.zw), 0.01));
    float2 small = 0.0; float froth = 0.0;
    for (int k = 0; k < 2; k++) {
        float at = fract(t * 0.7 + float(k) * 0.5), much = 1.0 - abs(at * 2.0 - 1.0);
        float2 u = q - flow * (at - 0.5) / 0.7 + float(k) * 13.7;
        float4 a = noise.sample(wrap, u * 0.085 + t * 0.006), b = noise.sample(wrap, u * 0.31 - t * 0.011);
        small += much * (a.rg - 0.5 + 0.7 * (b.gr - 0.5));
        froth += much * (0.55 * noise.sample(wrap, u * 0.12).g + 0.60 * noise.sample(wrap, u * 0.42).r);
    }
    n = normalize(n + float3(small.x, 0.0, small.y) * 0.55 * exp(-dist * 0.006));
    if (dot(n, v) < 0.02) n = normalize(n + v * (0.02 - dot(n, v)));
    float wall = saturate((w.x - f.sea.x) / 6.0), rise = saturate((w.x - f.sea.x) / max(f.surge.w, 4.0));
    // The face of the wave draws the foam up in long streaks, to the white crest.
    float across = atan2(tide.side, tide.along) * 90.0;
    float streak = noise.sample(wrap, float2(across * 0.075, i.p.y * 0.018 - t * 0.16)).r * 0.6 + noise.sample(wrap, float2(across * 0.21, i.p.y * 0.04 - t * 0.30)).g * 0.5;
    float steep = saturate(1.2 - n.y);
    float white = wall * (0.95 * smoothstep(0.62, 0.92, rise + 0.35 * (streak - 0.5)) + 0.75 * steep * smoothstep(0.45, 0.68, streak) * smoothstep(8.0, 2.0, tide.behind) + 0.8 * smoothstep(0.22, 0.05, rise));
    // On its back the foam lies in torn sheets, which the wave pulls behind it, thick at the crest and thin farther down.
    float2 torn = q * 0.021 + 0.10 * (noise.sample(wrap, q * 0.011 + 0.3).rg - 0.5);
    float sheet = noise.sample(wrap, torn).g * 0.65 + noise.sample(wrap, float2(across * 0.045, tide.behind * 0.020)).r * 0.45;
    float down = max(tide.behind - 3.0, 0.0);
    white = max(white * smoothstep(12.0, 3.0, tide.behind), wall * smoothstep(1.0, 4.0, tide.behind) * (0.95 * exp(-down / 6.0) + 0.62 * smoothstep(0.46, 0.72, sheet) * exp(-down / 45.0)));
    float foam = saturate(max(w.y * 1.1 * (1.0 - 0.5 * wall), white) + 0.30 * smoothstep(0.35, 0.05, deep));
    foam = smoothstep(1.02 - foam, 1.30 - foam * 0.75, froth);
    Surface s;
    s.p = i.p; s.n = n;
    // Light goes through the thin crest of a wave.
    float crest = wall * saturate(0.5 + 0.9 * (1.0 - n.y));
    float3 body = mix(float3(0.030, 0.085, 0.095), mix(float3(0.006, 0.030, 0.038), float3(0.040, 0.250, 0.240), pow(rise, 1.6)), crest) * (f.look[10].rgb * 6.0 + SUN * f.sun.w * 0.12);
    s.albedo = mix(float3(0.01), float3(0.80, 0.86, 0.88), foam);
    s.rough = mix(0.10, 0.75, foam); s.metal = 0.0; s.through = 0.25 * foam; s.occlusion = 1.0;
    s.glow = body * (1.0 - foam);
    float3 c = shade(s, f, lights, cells, noise, map, i.clip.xy);
    float fr = 0.03 + 0.97 * pow(1.0 - saturate(dot(n, v)), 5.0);
    float3 r = reflect(-v, n); r.y = abs(r.y) + 0.02;
    c += min(sky(normalize(r), f, noise), 12.0) * fr * (1.0 - foam) * 0.8 * exp(-dist * 0.006 * f.sea.y);
    float shore = smoothstep(0.0, 0.10, deep), calm = saturate(1.0 - exp(-deep * 1.15) + fr * 0.6 + foam);
    // In the great wave one can see those who drift near the surface. Red light is the first to go.
    float3 clear = exp(-max(beyond - dist, 0.0) * float3(0.13, 0.050, 0.045)) * (1.0 - fr) * (1.0 - foam);
    Wet o;
    o.c = c; o.hides = mix(float3(calm), 1.0 - clear, wall) * shore;
    return o;
}
fragment float4 water_f(WaterOut i [[stage_in]], constant float4* water [[buffer(7)]], LIT) {
    Wet w = water_color(i, 1e6, water, f, lights, cells, noise, map);
    return float4(w.c * w.hides.g, w.hides.g);
}
// The same, with a look at what is already drawn: all solid things leave their distance in the alpha.
fragment float4 flood_f(WaterOut i [[stage_in]], float4 behind [[color(0)]], constant float4* water [[buffer(7)]], LIT) {
    Wet w = water_color(i, behind.a, water, f, lights, cells, noise, map);
    return float4(mix(behind.rgb, w.c, w.hides), length(to_eye(i.p, f)));
}

// ---------------------------------------------------------------- after the scene

float3 world(float2 uv, float depth, constant Frame& f) {
    float4 h = f.ivp * float4(uv * float2(2, -2) + float2(-1, 1), max(depth, 1e-5), 1.0);
    return h.xyz / h.w;
}

// Shafts of sunlight: how much of the air along each ray is out of the shadow.
fragment float4 shafts_f(Full i [[stage_in]], constant Frame& f [[buffer(0)]], depth2d<float> depth [[texture(0)]],
                         depth2d<float> map [[texture(1)]], texture2d<float> noise [[texture(2)]]) {
    float z = depth.sample(edge, i.uv);
    float3 p = world(i.uv, z, f), o = f.cam.xyz;
    float3 d = p - o;
    float len = min(length(d), 95.0);
    d = normalize(d);
    float s = max(dot(d, disc_at(f)), 0.0);
    float phase = 0.045 + 0.55 * pow(s, 6.0) + 0.9 * pow(s, 40.0);
    const int steps = 14;
    float j = ign(i.clip.xy), sum = 0.0;
    for (int k = 0; k < steps; k++) {
        float t = (float(k) + j) / float(steps);
        float3 q = o + d * len * t;
        float4 h = f.shadow * float4(q, 1.0);
        float2 uv = h.xy * float2(0.5, -0.5) + 0.5;
        float lit = (any(uv < 0.0) || any(uv > 1.0)) ? 1.0 : map.sample_compare(shade_s, uv, h.z - 0.001);
        float2 w = q.xz * 0.014 - float2(f.cam.w * 0.012, 0.0);
        float dense = exp(-max(q.y - ground_h(q.xz), 0.0) * 0.16) * (0.35 + 1.5 * noise.sample(wrap, w + q.y * 0.02, level(1)).r);
        sum += lit * dense;
    }
    return float4(SUN * f.sun.w * phase * sum / float(steps) * len * 0.0062 * saturate(1.0 - f.bent.z * 400.0) * saturate(f.look[1].w + 0.35), 1.0);
}
fragment float4 blur_f(Full i [[stage_in]], texture2d<float> src [[texture(0)]], depth2d<float> depth [[texture(1)]]) {
    float2 px = 1.0 / float2(src.get_width(), src.get_height());
    float z = depth.sample(edge, i.uv);
    float3 c = 0.0; float w = 0.0;
    for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) {
        float2 u = i.uv + float2(x, y) * px;
        float k = exp(-abs(depth.sample(edge, u) - z) / (z + 1e-4) * 12.0) + 1e-3;
        c += src.sample(edge, u).rgb * k; w += k;
    }
    return float4(c / w, 1.0);
}

fragment float4 down_f(Full i [[stage_in]], texture2d<float> src [[texture(0)]], texture2d<float> shafts [[texture(1)]], constant float4& k [[buffer(1)]]) {
    float2 p = 1.0 / float2(src.get_width(), src.get_height());
    float3 c = src.sample(edge, i.uv).rgb * 4.0;
    c += src.sample(edge, i.uv + p * float2(-1, -1)).rgb + src.sample(edge, i.uv + p * float2(1, -1)).rgb;
    c += src.sample(edge, i.uv + p * float2(-1, 1)).rgb + src.sample(edge, i.uv + p * float2(1, 1)).rgb;
    c /= 8.0;
    if (k.x > 0.5) {
        c += shafts.sample(edge, i.uv).rgb;
        float l = max(c.r, max(c.g, c.b));
        c *= smoothstep(0.55, 2.2, l);
        c = min(c, 30.0);
    }
    return float4(c, 1.0);
}
fragment float4 up_f(Full i [[stage_in]], texture2d<float> src [[texture(0)]]) {
    float2 p = 1.0 / float2(src.get_width(), src.get_height());
    float3 c = 0.0;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++)
        c += src.sample(edge, i.uv + p * float2(x, y)).rgb * float((2 - abs(x)) * (2 - abs(y)));
    return float4(c / 16.0, 1.0);
}

float3 film(float3 x) {
    // A fit of ACES, by Stephen Hill.
    x = float3(dot(x, float3(0.59719, 0.35458, 0.04823)), dot(x, float3(0.07600, 0.90834, 0.01566)), dot(x, float3(0.02840, 0.13383, 0.83777)));
    x = (x * (x + 0.0245786) - 0.000090537) / (x * (0.983729 * x + 0.4329510) + 0.238081);
    return saturate(float3(dot(x, float3(1.60475, -0.53108, -0.07367)), dot(x, float3(-0.10208, 1.10813, -0.00605)), dot(x, float3(-0.00327, -0.07276, 1.07602))));
}

fragment float4 final_f(Full i [[stage_in]], constant Frame& f [[buffer(0)]], texture2d<float> scene [[texture(0)]],
                        texture2d<float> bloom [[texture(1)]], texture2d<float> shafts [[texture(2)]], texture2d<float> noise [[texture(3)]]) {
    float2 uv = i.uv, c = uv - 0.5;
    // Shock waves bend the picture.
    for (int k = 0; k < 8; k++) {
        float4 w = f.waves[k];
        if (w.w <= 0.0) continue;
        float4 h = f.vp * float4(w.x, ground_h(w.xy) + 0.5, w.y, 1.0);
        if (h.w < 1.0) continue;
        float2 s = h.xy / h.w * float2(0.5, -0.5) + 0.5;
        float2 d = (uv - s) * float2(f.res.x / f.res.y, 1.9);
        float l = length(d), r = w.z * 1.15 / h.w * 1.0;
        float q = (l - r) * 14.0;
        uv -= d / (l + 1e-3) * exp(-q * q) * w.w * 0.020;
    }
    float ca = dot(c, c) * 0.006 + f.player.w * 0.006 + f.fx.x * 0.004;
    float3 col = float3(scene.sample(edge, uv + c * ca).r, scene.sample(edge, uv).g, scene.sample(edge, uv - c * ca).b);
    col += shafts.sample(edge, uv).rgb;
    col += bloom.sample(edge, uv).rgb * 0.085;
    col += float3(0.35, 0.75, 1.2) * f.fx.x * 0.5;
    col *= f.fx.w;
    // Slow motion cools the picture. Death drains it.
    float l = dot(col, float3(0.2126, 0.7152, 0.0722));
    col = mix(col, l * float3(0.75, 0.95, 1.35), f.fx.y * 0.45);
    col = mix(col, l * float3(1.1, 0.55, 0.5), f.fx.z * 0.75);
    float2 v = c * float2(1.05, 1.15);
    col *= 1.0 - 0.95 * pow(dot(v, v) * 1.75, 1.5);
    col = film(col * 1.25);
    col = mix(col, float3(0.75, 0.03, 0.02), f.player.w * smoothstep(0.28, 0.75, length(c)) * 0.7);
    col = pow(col, float3(1.0 / 2.2));
    col = mix(col, col * col * (3.0 - 2.0 * col), 0.28);
    col += (ign(i.clip.xy + fract(f.cam.w) * 511.0) - 0.5) * 0.020;
    return float4(col, 1.0);
}

// ---------------------------------------------------------------- text and panels

struct Quad { float4 rect, uv, color, extra; };  // pixels | atlas | colour | kind, corner radius, amount, border
struct QuadOut { float4 clip [[position]]; float2 uv, at; float4 color [[flat]]; float4 extra [[flat]]; float2 size [[flat]]; };
vertex QuadOut quad_v(uint id [[vertex_id]], uint inst [[instance_id]], constant float4& screen [[buffer(0)]], constant Quad* qs [[buffer(2)]]) {
    Quad q = qs[inst];
    float2 c = float2(id & 1, id >> 1);
    float2 p = q.rect.xy + q.rect.zw * c;
    QuadOut o;
    o.clip = float4(p / screen.xy * float2(2, -2) + float2(-1, 1), 0, 1);
    o.uv = mix(q.uv.xy, q.uv.zw, c);
    o.at = (c - 0.5) * q.rect.zw;
    o.size = q.rect.zw * 0.5;
    o.color = q.color;
    o.extra = q.extra;
    return o;
}
fragment float4 quad_f(QuadOut i [[stage_in]], texture2d<float> font [[texture(0)]]) {
    if (i.extra.x < 0.5) {
        float a = font.sample(edge, i.uv, bias(-0.6)).r;
        if (i.extra.y > 0.5) {
            // Black stone with fire in its cracks, hotter near the bottom, or pale stone when `extra.y` is near 0.5.
            float hot = smoothstep(-1.0, 1.0, i.at.y / i.size.y), heat = i.extra.y * 2.0 - 1.0;
            float2 p = i.uv * 60.0;
            float2 cell = floor(p);
            float first = 9.0, second = 9.0;
            for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
                float2 n = cell + float2(x, y);
                float2 r = fract(sin(float2(dot(n, float2(127.1, 311.7)), dot(n, float2(269.5, 183.3)))) * 43758.5);
                float d = length(n + r - p);
                if (d < first) { second = first; first = d; } else second = min(second, d);
            }
            float gap = second - first;
            float line = smoothstep(0.07 + 0.09 * hot, 0.0, gap), near = exp(-gap * (7.0 - 3.5 * hot));
            float rim = smoothstep(1.0, 0.55, font.sample(edge, i.uv, bias(3.2)).r);
            float3 c = float3(0.16, 0.030, 0.012) + float3(1.0, 0.24, 0.03) * near * (0.45 + 0.75 * hot);
            c = mix(c, float3(1.0, 0.78, 0.40), line * (0.60 + 0.40 * hot));
            c = mix(c, float3(1.0, 0.86, 0.62), rim * 0.85);
            float3 pale = float3(0.80, 0.81, 0.86) * (1.0 - 0.42 * line) * (1.08 - 0.22 * hot);
            c = mix(pale, c, heat);
            return float4(c, 1.0) * a;
        }
        return float4(i.color.rgb, 1.0) * (a * i.color.a);
    }
    if (i.extra.x < 1.5) {
        // A panel with round corners, and a border if `extra.w` is set.
        float2 d = abs(i.at) - i.size + i.extra.y;
        float r = length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - i.extra.y;
        float in = saturate(0.5 - r);
        float line = i.extra.w > 0.0 ? saturate(1.0 - abs(r + i.extra.w) / i.extra.w) : 0.0;
        float a = i.color.a * in;
        return float4(i.color.rgb * a, a) + float4(0.35, 0.80, 1.0, 1.0) * line * in * i.extra.z;
    }
    // A soft glow.
    float g = saturate(1.0 - length(i.at / i.size));
    return float4(i.color.rgb, 0.0) * (g * g * i.color.a);
}
