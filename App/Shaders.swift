/// Metal source, compiled at launch so the app builds without the Xcode Metal toolchain.
/// Coordinates are "board units": one cell is 1×1, x grows right, y grows down.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float4 view;      // origin.xy, size.xy of the visible area in board units
    float4 misc;      // time
    float4 cells;     // hovered cell.xy, selected cell.zw (negative when none)
    float4 selColor;  // selected ball color.rgb, selection strength
    float4 reject;    // rejected cell.xy, seconds since rejection
};

struct Instance {
    float4 geom;      // center.xy, radius.xy
    float4 color;     // rgb, seed
    float4 params;    // glow, alpha, kind, unused
};

struct VOut {
    float4 pos [[position]];
    float2 uv;
    float2 board;
    uint iid [[flat]];
};

constant float2 kQuad[6] = { float2(-1,-1), float2(1,-1), float2(-1,1), float2(-1,1), float2(1,-1), float2(1,1) };

static float2 toNDC(float2 b, constant Uniforms& u) {
    float2 t = (b - u.view.xy) / u.view.zw;
    return float2(t.x * 2 - 1, 1 - t.y * 2);
}

static float hash31(float3 p) {
    p = fract(p * 0.3183099 + 0.1);
    p *= 17.0;
    return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

static float noise3(float3 x) {
    float3 i = floor(x), f = fract(x);
    f = f * f * (3 - 2 * f);
    return mix(mix(mix(hash31(i + float3(0,0,0)), hash31(i + float3(1,0,0)), f.x),
                   mix(hash31(i + float3(0,1,0)), hash31(i + float3(1,1,0)), f.x), f.y),
               mix(mix(hash31(i + float3(0,0,1)), hash31(i + float3(1,0,1)), f.x),
                   mix(hash31(i + float3(0,1,1)), hash31(i + float3(1,1,1)), f.x), f.y), f.z);
}

static float fbm(float3 p) {
    float a = 0.5, s = 0;
    for (int i = 0; i < 4; i++) { s += a * noise3(p); p = p * 2.03 + float3(1.7, 9.2, 3.1); a *= 0.5; }
    return s;
}

static float sdRoundBox(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

static float3 spectrum(float t) {
    return 0.5 + 0.5 * cos(6.28318 * (t + float3(0.0, 0.33, 0.67)));
}

// MARK: Board

vertex VOut boardVertex(uint vid [[vertex_id]], constant Uniforms& u [[buffer(1)]]) {
    float2 c = kQuad[vid];
    VOut o;
    o.pos = float4(c, 0, 1);
    o.uv = c;
    o.board = u.view.xy + float2(c.x * 0.5 + 0.5, 0.5 - c.y * 0.5) * u.view.zw;
    o.iid = 0;
    return o;
}

fragment float4 boardFragment(VOut in [[stage_in]], constant Uniforms& u [[buffer(1)]], constant float* glow [[buffer(2)]]) {
    float2 p = in.board;
    float time = u.misc.x;
    float aa = fwidth(p.x);
    float2 c = p - 4.5;

    float dPanel = sdRoundBox(c, float2(4.5 + 0.3), 0.6);
    float panel = 1 - smoothstep(-aa, aa, dPanel);
    float outerShadow = (1 - smoothstep(-0.1, 0.55, dPanel)) * 0.5;

    // Deep glass panel with a slow aurora inside.
    float n = fbm(float3(p * 0.21, time * 0.05));
    float3 base = mix(float3(0.010, 0.009, 0.026), float3(0.030, 0.018, 0.060), n);
    base += 0.012 * spectrum(n * 0.9 + time * 0.02) * smoothstep(0.4, 0.8, n);
    base += float3(0.010, 0.010, 0.016) * (1 - smoothstep(-5.0, 2.0, c.y));
    float3 col = base;

    if (all(p >= 0.0) && all(p < 9.0)) {
        float2 cell = floor(p);
        float2 q = p - cell - 0.5;
        float d = sdRoundBox(q, float2(0.44), 0.18);
        float inside = 1 - smoothstep(-aa, aa, d);
        float edge = smoothstep(-0.16, 0.0, d);
        float2 dir = normalize(q + 1e-4);
        float lit = dot(dir, float2(0.6, 0.8));
        float center = 1 - smoothstep(0.0, 0.6, length(q));

        // Recessed cell: shadow on the upper left wall, light on the lower right lip.
        float3 cellCol = base * 0.45 + float3(0.006, 0.006, 0.012);
        cellCol *= 1 - 0.7 * edge * saturate(-lit);
        cellCol += 0.05 * edge * saturate(lit) * float3(0.55, 0.65, 1.0);

        int idx = int(cell.y) * 9 + int(cell.x);
        cellCol += glow[idx] * float3(0.10, 0.30, 0.42) * (0.35 + 0.65 * center);
        if (all(cell == u.cells.xy)) cellCol += float3(0.035, 0.04, 0.06) * (1 - 0.5 * edge);
        if (all(cell == u.cells.zw)) cellCol += u.selColor.rgb * 0.28 * u.selColor.w * (0.3 + 0.7 * center);
        if (all(cell == u.reject.xy)) cellCol += float3(0.55, 0.04, 0.06) * exp(-u.reject.z * 5.0) * (0.4 + 0.6 * center);

        float outline = 1 - smoothstep(0.0, aa * 1.5, abs(d));
        cellCol += outline * float3(0.02, 0.022, 0.035);
        col = mix(base * 0.85, cellCol, inside);
    }

    // Spectral rim that slowly travels around the panel.
    float angle = atan2(c.y, c.x) / 6.28318;
    float rim = 1 - smoothstep(0.0, aa * 1.8, abs(dPanel + aa * 1.2));
    float3 rimColor = spectrum(angle + time * 0.04);
    col += rim * rimColor * rimColor * 0.7;
    float innerGlow = smoothstep(-0.4, 0.0, dPanel) * panel;
    col += innerGlow * rimColor * rimColor * 0.05;

    return float4(col * panel, panel + outerShadow * (1 - panel));
}

// MARK: Sprites

vertex VOut spriteVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                         constant Instance* inst [[buffer(0)]], constant Uniforms& u [[buffer(1)]]) {
    Instance I = inst[iid];
    float2 c = kQuad[vid] * 1.05;
    float2 b = I.geom.xy + c * I.geom.zw;
    VOut o;
    o.pos = float4(toNDC(b, u), 0, 1);
    o.uv = c;
    o.board = b;
    o.iid = iid;
    return o;
}

fragment float4 shadowFragment(VOut in [[stage_in]], constant Instance* inst [[buffer(0)]]) {
    float r = length(in.uv);
    float a = pow(1 - smoothstep(0.15, 1.0, r), 1.6) * inst[in.iid].params.y;
    return float4(0, 0, 0, a);
}

fragment float4 ballFragment(VOut in [[stage_in]], constant Instance* inst [[buffer(0)]], constant Uniforms& u [[buffer(1)]]) {
    Instance I = inst[in.iid];
    float2 uv = in.uv;
    float rr = length(uv);
    float aa = fwidth(rr);
    float mask = 1 - smoothstep(1 - aa, 1, rr);
    if (mask <= 0) discard_fragment();

    float3 n = float3(uv.x, -uv.y, sqrt(max(1 - rr * rr, 0.0)));
    float t = u.misc.x;
    float seed = I.color.w;
    float3 base = I.color.rgb;
    float3 L = normalize(float3(-0.55, 0.65, 0.75));
    float3 V = float3(0, 0, 1);

    // Interior, seen through the glass: magnified toward the rim like a lens, slowly turning.
    float3 inner = normalize(float3(n.xy * 0.72, n.z));
    float ang = t * 0.3 + seed * 6.28;
    float cs = cos(ang), sn = sin(ang);
    float3 rp = float3(inner.x * cs - inner.z * sn, inner.y, inner.x * sn + inner.z * cs);

    // Soft ribbons of slightly lighter and deeper tint; low contrast so they read as depth, not stains.
    float3 q = rp * 1.2 + seed * 5.0;
    float warp = noise3(q + float3(0, t * 0.15, 0)) * 2.0 + noise3(q * 2.0 - t * 0.1) * 0.5;
    float ribbon = 0.5 + 0.5 * sin(dot(rp, normalize(float3(0.6, 1.0, 0.3))) * 4.0 + warp * 2.6 + t * 0.4);
    float3 deep = pow(base, float3(1.3)) * 0.75;
    float3 light = pow(base, float3(0.75));
    float3 albedo = mix(deep, light, smoothstep(0.1, 0.9, ribbon));

    // Body: lit from the upper left, darker toward the silhouette where the glass is thickest to the eye.
    float ndl = dot(n, L);
    float wrap = saturate((ndl + 0.45) / 1.45);
    float body = 0.55 + 0.45 * smoothstep(0.0, 0.75, n.z);
    float3 col = albedo * (0.22 + 0.85 * wrap) * body;

    // Light that passes through gathers in a soft glow on the lower right, inside the ball.
    float2 g = uv - float2(0.26, 0.34);
    float glowIn = exp(-dot(g, g) * 4.5);
    col += min(base * 1.7 + 0.04, float3(1.3)) * glowIn * 0.55;

    // Thin-film sheen and a cool sky reflection along the upper rim.
    float ndv = n.z;
    float rim = pow(1 - ndv, 3.0);
    float film = 1.1 + 0.6 * noise3(n * 2.5 + t * 0.25 + seed * 7.0);
    float3 irid = spectrum(film * (1.0 + 1.3 * (1 - ndv)) + t * 0.03);
    col += rim * smoothstep(-0.2, 0.8, n.y) * 0.45 * mix(float3(0.80, 0.86, 1.0), irid, 0.35);
    col += rim * irid * 0.08;
    col += (irid - 0.4) * 0.05 * ribbon * inner.z;  // faint color play inside the ribbons

    // Highlights: a soft reflection of a round area light that bends with the sphere, and a crisp core.
    float3 R = reflect(-V, n);
    float hl = dot(R, normalize(float3(-0.42, 0.62, 0.66)));
    col += smoothstep(0.82, 0.985, hl) * 0.55 * float3(0.96, 0.98, 1.0);
    col += pow(saturate(hl), 1200.0) * 2.2;
    float3 H2 = normalize(normalize(float3(0.55, -0.6, 0.6)) + V);
    col += pow(saturate(dot(n, H2)), 60.0) * 0.12 * float3(0.75, 0.85, 1.0);

    col += light * I.params.x * 0.6;

    float a = mask * I.params.y;
    return float4(col * a, a);
}

// Additive light: 0 spark, 1 shock ring, 2 soft halo.
fragment float4 glowFragment(VOut in [[stage_in]], constant Instance* inst [[buffer(0)]]) {
    Instance I = inst[in.iid];
    float r = length(in.uv);
    float kind = I.params.z;
    float a;
    if (kind < 0.5) a = exp(-r * r * 9.0) + 0.6 * exp(-r * r * 40.0);
    else if (kind < 1.5) a = exp(-pow((r - 0.85) * 9.0, 2.0));
    else a = exp(-r * r * 3.5) * (1 - smoothstep(0.85, 1.0, r));
    a *= I.params.y;
    return float4(I.color.rgb * a, 0);
}
"""
