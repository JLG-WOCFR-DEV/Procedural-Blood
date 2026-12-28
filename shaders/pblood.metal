// Procedural-Blood: generators + optical chain (Metal Shading Language).
//
// The `FrameU` and `CellInst` structs are NOT declared here: Blood generates them from
// `core/contract.blood` (`@derive(abi.Metal)`) and prepends that header before compiling.
//
// Determinism: every kernel is a pure function of (FrameU, cells, LUT, blue noise, its inputs).
// There are no atomics, no clocks and no cross-thread reductions, so a frame renders bit-identically
// on the same GPU/driver no matter when or in which order it is requested.
//
// G-buffer contract (see `pblood.contract.Plane`):
//   g0 rgba16f  absorbance tint rgb (premultiplied) + density a
//   g1 rgba16f  normal xyz + optical path difference w
//   g2 rgba16f  depth x, signed CoC px y, emission z, layer w
//   g3 rg16f    velocity px/frame

constant float PI = 3.14159265358979;
constant float GOLDEN = 2.39996322972865; // golden angle in radians (137.5 deg)

// ---------------------------------------------------------------------------------------------
// Hashing and noise (integer hashes: identical on every run)
// ---------------------------------------------------------------------------------------------

inline uint pcg(uint v) {
    uint state = v * 747796405u + 2891336453u;
    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}
inline uint hash2u(int2 p, uint seed) { return pcg(uint(p.x) * 0x8da6b343u ^ pcg(uint(p.y) * 0xd8163841u ^ seed)); }
inline uint hash3u(int3 p, uint seed) { return pcg(uint(p.x) * 0x8da6b343u ^ pcg(uint(p.y) * 0xd8163841u ^ pcg(uint(p.z) * 0xcb1ab31fu ^ seed))); }
inline float u01(uint h) { return float(h & 0x00ffffffu) * (1.0 / 16777216.0); }
inline float h2(int2 p, uint seed) { return u01(hash2u(p, seed)); }
inline float2 h22(int2 p, uint seed) { uint a = hash2u(p, seed); return float2(u01(a), u01(pcg(a))); }
inline float h3(int3 p, uint seed) { return u01(hash3u(p, seed)); }

inline float vnoise3(float3 x, uint seed) {
    float3 i = floor(x);
    float3 f = x - i;
    float3 u = f * f * (3.0 - 2.0 * f);
    int3 b = int3(i);
    float n000 = h3(b, seed), n100 = h3(b + int3(1, 0, 0), seed);
    float n010 = h3(b + int3(0, 1, 0), seed), n110 = h3(b + int3(1, 1, 0), seed);
    float n001 = h3(b + int3(0, 0, 1), seed), n101 = h3(b + int3(1, 0, 1), seed);
    float n011 = h3(b + int3(0, 1, 1), seed), n111 = h3(b + int3(1, 1, 1), seed);
    return mix(mix(mix(n000, n100, u.x), mix(n010, n110, u.x), u.y),
               mix(mix(n001, n101, u.x), mix(n011, n111, u.x), u.y), u.z) * 2.0 - 1.0;
}

inline float fbm3(float3 x, uint seed, int oct) {
    float a = 0.5, s = 0.0;
    for (int i = 0; i < oct; i++) {
        s += a * vnoise3(x, seed + uint(i) * 131u);
        x = x * 2.03 + float3(17.1, 9.7, 3.3);
        a *= 0.5;
    }
    return s;
}

inline float smin(float a, float b, float k) {
    float h = clamp(0.5 + 0.5 * (b - a) / max(k, 1e-5), 0.0, 1.0);
    return mix(b, a, h) - k * h * (1.0 - h);
}

inline float2 rot(float2 p, float a) { float c = cos(a), s = sin(a); return float2(c * p.x - s * p.y, s * p.x + c * p.y); }

// Screen pixel -> field coordinates (units of screen height, camera applied).
inline float2 field_of(float2 px, constant FrameU &u) {
    float2 q = (px - 0.5 * float2(u.width, u.height)) / u.height;
    q = rot(q, u.cam_roll) / max(u.cam_zoom, 1e-3);
    return q + float2(u.cam_x, u.cam_y);
}

// Field units per pixel (for converting CoC px to field-space blur widths).
inline float px_field(constant FrameU &u) { return 1.0 / (u.height * max(u.cam_zoom, 1e-3)); }

inline float coc_px(float depth, constant FrameU &u) {
    return clamp((depth - u.focus) * u.aperture, -u.max_coc, u.max_coc);
}

// ---------------------------------------------------------------------------------------------
// Generator 1: translucent cells / membranes
// ---------------------------------------------------------------------------------------------

struct CellSample {
    float4 tint_a;   // tint rgb (straight) + alpha
    float opd;       // optical path contribution
    float3 normal;   // view-space normal of the thickness dome
    float emission;
};

// Membrane wobble: a 4-term angular Fourier series with hashed amplitudes/phases (periodic in the
// angle, so no seam), animated in time. ~10x cheaper than angular fbm and just as organic.
inline float wobble_of(float ang, uint h, float t) {
    float w = 0.0;
    float amp = 0.55;
    for (int k = 2; k <= 5; k++) {
        uint hk = pcg(h + uint(k) * 0x9e3779b9u);
        float ph = u01(hk) * 6.2831;
        float sp = (u01(pcg(hk)) - 0.5) * 0.9;
        w += amp * sin(float(k) * ang + ph + t * sp);
        amp *= 0.62;
    }
    return w * 0.5;
}

// Shades one cell given its signed distance field. `w` is the defocus-aware edge width.
inline CellSample shade_cell(float d, float2 dp, float R, float nuc_d, float nuc_r, float w, float grain_mask, float coc) {
    CellSample s;
    float inside = clamp(0.5 - d / (2.0 * w), 0.0, 1.0);
    float mw = max(R * 0.035, w * 0.5);
    float memb = exp(-(d * d) / (mw * mw + w * w)) * (mw / sqrt(mw * mw + w * w));
    float rr = clamp(length(dp) / max(R, 1e-5), 0.0, 1.0);
    float dome = sqrt(max(1.0 - rr * rr, 0.0)) * inside;
    float nuc = clamp(0.5 - nuc_d / (2.0 * max(w, nuc_r * 0.22)), 0.0, 1.0);
    float sharp = 1.0 / (1.0 + 0.35 * abs(coc));
    float gran = grain_mask * inside * sharp;
    s.tint_a.a = clamp(memb * 0.85 + inside * 0.10 + nuc * 0.30 + gran * 0.35, 0.0, 1.0);
    float3 cyto = float3(0.55, 0.85, 0.70);
    float3 nucl = float3(0.35, 0.55, 0.65);
    s.tint_a.rgb = mix(mix(cyto, float3(0.9, 1.0, 0.95), memb), nucl, nuc * 0.8);
    s.opd = dome * 0.55 + nuc * nuc * 0.32 + memb * 0.25 + gran * 0.12;
    float2 g = (rr > 1e-3 && dome > 1e-3) ? (dp / max(R, 1e-5)) / max(dome, 0.15) : float2(0.0);
    s.normal = normalize(float3(g * 0.8, 1.0));
    s.emission = gran * 0.25 + memb * 0.05;
    return s;
}

// A grid of jittered cells for one depth layer. Returns the composited contribution of the 3x3
// neighbourhood (cells in one layer do not overlap much, so "over" in id order is fine).
inline CellSample cell_layer(float2 p, float depth, float scale, uint seed, constant FrameU &u, float2 drift) {
    CellSample acc;
    acc.tint_a = float4(0.0);
    acc.opd = 0.0;
    acc.normal = float3(0.0, 0.0, 1.0);
    acc.emission = 0.0;
    float coc = coc_px(depth, u);
    float w = sqrt(pow(px_field(u) * 1.2, 2.0) + pow(abs(coc) * px_field(u), 2.0));
    float2 q = p * scale + drift;
    float2 base = floor(q);
    float best_a = 0.0;
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            int2 id = int2(base) + int2(i, j);
            float exist = h2(id, seed ^ 0x51u);
            if (exist > u.density) continue;
            float2 jit = h22(id, seed);
            float2 c = float2(id) + 0.5 + (jit - 0.5) * 0.7;
            float phase = h2(id, seed ^ 0x77u) * 6.2831;
            // slow quasi-Brownian wander of each cell (incommensurate sines: cheap and smooth)
            c += 0.10 * float2(sin(u.t * 0.23 + phase) + 0.5 * sin(u.t * 0.53 + phase * 1.7),
                               cos(u.t * 0.19 + phase * 1.3) + 0.5 * sin(u.t * 0.41 + phase * 0.6));
            float R = 0.30 + 0.16 * h2(id, seed ^ 0x99u);
            float2 dp = q - c;
            float L = length(dp);
            if (L > R * (1.0 + 0.25 * u.wobble) + 0.12 + w * scale * 3.0) continue;
            float ang = atan2(dp.y, dp.x);
            float wob = wobble_of(ang, hash2u(id, seed ^ 0x313u), u.t * 1.4);
            float Rw = R * (1.0 + u.wobble * 0.22 * wob);
            float d = (L - Rw) / scale;
            float2 noff = 0.18 * R * float2(cos(phase), sin(phase));
            float nuc_r = R * (0.30 + 0.06 * sin(u.t * 0.3 + phase));
            float nuc_d = (length(dp - noff) - nuc_r) / scale;
            // internal stippling: fine granules as a hashed dot lattice inside the cell
            float2 gq = dp * (34.0 / R) + float2(sin(u.t * 0.7 + phase), cos(u.t * 0.6 + phase)) * 0.6;
            float2 gid = floor(gq);
            float2 gj = h22(int2(gid) + id * 97, seed ^ 0xabcu) * 0.6 + 0.2;
            float gd = length(gq - gid - gj);
            float gm = smoothstep(0.32, 0.12, gd) * step(0.45, h2(int2(gid) + id * 53, seed ^ 0xdefu));
            CellSample s = shade_cell(d, dp / scale, Rw / scale, nuc_d, nuc_r / scale, w, gm, coc);
            float a = s.tint_a.a;
            acc.tint_a.rgb = mix(acc.tint_a.rgb, s.tint_a.rgb, a);
            acc.tint_a.a = acc.tint_a.a + a * (1.0 - acc.tint_a.a);
            acc.opd += s.opd;
            acc.emission += s.emission * a;
            if (a > best_a) { best_a = a; acc.normal = s.normal; }
        }
    }
    return acc;
}

// One hero cell from the Blood morphogenesis list (supports mitosis via `split`).
inline CellSample hero_cell(float2 p, CellInst c, constant FrameU &u) {
    CellSample s;
    s.tint_a = float4(0.0);
    s.opd = 0.0;
    s.normal = float3(0.0, 0.0, 1.0);
    s.emission = 0.0;
    float coc = coc_px(c.depth, u);
    float w = sqrt(pow(px_field(u) * 1.2, 2.0) + pow(abs(coc) * px_field(u), 2.0));
    float2 dp = p - float2(c.x, c.y);
    float R = c.radius;
    if (length(dp) > R * 2.4 + w * 4.0) return s;
    float2 ax = float2(cos(c.axis), sin(c.axis));
    float sep = c.split * R * 0.85;
    float rl = R * (1.0 - 0.22 * c.split);
    float ang = atan2(dp.y, dp.x);
    float wob = wobble_of(ang, uint(c.phase * 1000.0) ^ u.seed, u.t * 1.2);
    float d1 = length(dp - ax * sep) - rl;
    float d2 = length(dp + ax * sep) - rl;
    float k = R * 0.6 * (1.0 - c.split * 0.85);
    float d = smin(d1, d2, k) + R * u.wobble * 0.08 * wob;
    float nuc_r = R * 0.32 * c.nucleus * (1.0 - 0.25 * smoothstep(0.3, 0.7, c.split));
    float nsep = sep * smoothstep(0.25, 0.6, c.split);
    float nuc_d = min(length(dp - ax * nsep) - nuc_r, length(dp + ax * nsep) - nuc_r);
    float2 gq = dp * (40.0 / R) + float2(sin(u.t * 0.8 + c.phase), cos(u.t * 0.7)) * 0.7;
    float2 gid = floor(gq);
    float2 gj = h22(int2(gid), u.seed ^ 0x5151u) * 0.6 + 0.2;
    float gm = smoothstep(0.30, 0.10, length(gq - gid - gj)) * step(0.4, h2(int2(gid), u.seed ^ 0x6161u));
    float2 dl = dp - ax * sign(dot(dp, ax)) * sep;
    return shade_cell(d, dl, rl, nuc_d, nuc_r, w, gm, coc);
}

kernel void gen_cells(constant FrameU &u [[buffer(0)]],
                      constant CellInst *cells [[buffer(1)]],
                      texture2d<half, access::write> g0 [[texture(0)]],
                      texture2d<half, access::write> g1 [[texture(1)]],
                      texture2d<half, access::write> g2 [[texture(2)]],
                      texture2d<half, access::write> g3 [[texture(3)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(u.width) || gid.y >= uint(u.height)) return;
    float2 px = float2(gid) + 0.5;
    float2 p = field_of(px, u);
    const int LAYERS = 4;
    const float depths[LAYERS] = {0.92, 0.68, 0.42, 0.16};
    const float scales[LAYERS] = {9.0, 6.5, 4.6, 3.2};
    float3 tint = float3(0.0);
    float alpha = 0.0;
    float opd = 0.0;
    float emission = 0.0;
    float3 normal = float3(0.0, 0.0, 1.0);
    float dsum = 0.0, wsum = 0.0;
    float2 vel = float2(0.0);
    int hero = 0;
    int hero_n = int(min(u.cell_count, 64u));
    for (int l = 0; l < LAYERS; l++) {
        // hero cells (sorted far -> near by Blood) slot in between background layers
        while (hero < hero_n && cells[hero].depth >= depths[l]) {
            CellSample s = hero_cell(p, cells[hero], u);
            float a = s.tint_a.a;
            tint = mix(tint, s.tint_a.rgb, a);
            alpha = alpha + a * (1.0 - alpha);
            opd += s.opd;
            emission += s.emission * a;
            if (a > 0.2) normal = s.normal;
            dsum += cells[hero].depth * a * 2.0;
            wsum += a * 2.0;
            hero++;
        }
        float par = 1.0 - depths[l] * 0.6;
        float2 drift = float2(0.35, 0.12) * u.flow * u.t * par * (1.0 + 0.2 * float(l));
        uint lseed = u.seed * 7919u + uint(l) * 104729u;
        float2 lp = p * (0.85 + 0.3 * (1.0 - depths[l])) * u.scale;
        CellSample s = cell_layer(lp, depths[l], scales[l], lseed, u, drift);
        float a = s.tint_a.a;
        tint = mix(tint, s.tint_a.rgb, a);
        alpha = alpha + a * (1.0 - alpha);
        opd += s.opd * (0.6 + 0.4 * (1.0 - depths[l]));
        emission += s.emission * a;
        if (a > 0.25) normal = s.normal;
        float wl = a * (1.0 + 2.0 * (1.0 - depths[l]));
        dsum += depths[l] * wl;
        wsum += wl;
        float2 vfield = float2(0.35, 0.12) * u.flow * par * (1.0 + 0.2 * float(l)) / scales[l];
        vel += vfield * a;
    }
    while (hero < hero_n) {
        CellSample s = hero_cell(p, cells[hero], u);
        float a = s.tint_a.a;
        tint = mix(tint, s.tint_a.rgb, a);
        alpha = alpha + a * (1.0 - alpha);
        opd += s.opd;
        emission += s.emission * a;
        if (a > 0.2) normal = s.normal;
        dsum += cells[hero].depth * a * 2.0;
        wsum += a * 2.0;
        hero++;
    }
    float depth = wsum > 1e-4 ? dsum / wsum : 1.0;
    float2 vpx = vel * u.cam_zoom * u.height * u.dt;
    g0.write(half4(half3(tint * alpha), half(alpha)), gid);
    g1.write(half4(half3(normal), half(opd)), gid);
    g2.write(half4(half(depth), half(coc_px(depth, u)), half(emission), half(0.0)), gid);
    g3.write(half4(half2(vpx), 0.0h, 0.0h), gid);
}

// ---------------------------------------------------------------------------------------------
// Generator 3: Voronoi cellular mesh (F2 - F1 border distance + GGX grazing light)
// ---------------------------------------------------------------------------------------------

struct VoroHit { float border; float f1; float id; };

inline VoroHit voronoi(float2 x, uint seed, float t) {
    float2 n = floor(x);
    float2 f = x - n;
    float2 mg = float2(0.0), mr = float2(0.0);
    float md = 8.0;
    float mid = 0.0;
    for (int j = -1; j <= 1; j++)
    for (int i = -1; i <= 1; i++) {
        float2 g = float2(i, j);
        int2 id = int2(n + g);
        float2 o = h22(id, seed);
        o = 0.5 + 0.42 * sin(t * 0.35 + 6.2831 * o);
        float2 r = g + o - f;
        float d = dot(r, r);
        if (d < md) { md = d; mr = r; mg = g; mid = h2(id, seed ^ 0x33u); }
    }
    float bd = 8.0;
    for (int j = -2; j <= 2; j++)
    for (int i = -2; i <= 2; i++) {
        float2 g = mg + float2(i, j);
        int2 id = int2(n + g);
        float2 o = h22(id, seed);
        o = 0.5 + 0.42 * sin(t * 0.35 + 6.2831 * o);
        float2 r = g + o - f;
        if (dot(mr - r, mr - r) > 1e-5) bd = min(bd, dot(0.5 * (mr + r), normalize(r - mr)));
    }
    VoroHit h;
    h.border = bd;
    h.f1 = sqrt(md);
    h.id = mid;
    return h;
}

inline float voro_height(float2 q, constant FrameU &u, thread float &cell_id) {
    VoroHit a = voronoi(q, u.seed, u.t);
    VoroHit b = voronoi(q * 2.7 + 13.0, u.seed + 1u, u.t * 1.3);
    cell_id = a.id;
    float wall = smoothstep(0.0, 0.11, a.border);
    float dome = 1.0 - smoothstep(0.0, 0.75, a.f1);
    float sub = smoothstep(0.0, 0.08, b.border);
    return 0.55 * wall * (0.35 + 0.65 * dome) + 0.08 * sub * wall + 0.04 * fbm3(float3(q * 3.0, u.t * 0.1), u.seed + 5u, 2);
}

inline float ggx_spec(float3 n, float3 l, float3 v, float rough) {
    float3 h = normalize(l + v);
    float a = rough * rough;
    float a2 = a * a;
    float nh = max(dot(n, h), 0.0);
    float nl = max(dot(n, l), 0.0);
    float nv = max(dot(n, v), 1e-3);
    float dd = nh * nh * (a2 - 1.0) + 1.0;
    float D = a2 / (PI * dd * dd);
    float k = a * 0.5;
    float G = (nl / (nl * (1.0 - k) + k)) * (nv / (nv * (1.0 - k) + k));
    float F = 0.04 + 0.96 * pow(1.0 - max(dot(h, v), 0.0), 5.0);
    return D * G * F / max(4.0 * nl * nv, 1e-3) * nl;
}

// Pass 1: height field + cell id into an r32f/rg32f scratch target (one evaluation per pixel).
kernel void voro_field(constant FrameU &u [[buffer(0)]],
                       texture2d<float, access::write> hf [[texture(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(u.width) || gid.y >= uint(u.height)) return;
    float2 p = field_of(float2(gid) + 0.5, u);
    float2 drift = float2(0.06, 0.02) * u.flow * u.t;
    float sc = 5.0 * u.scale;
    float id;
    float h = voro_height(p * sc + drift * sc, u, id);
    hf.write(float4(h, id, 0.0, 0.0), gid);
}

// Pass 2: normals from the height field's neighbours, GGX grazing light, tilted focal slab.
kernel void gen_voronoi(constant FrameU &u [[buffer(0)]],
                        constant CellInst *cells [[buffer(1)]],
                        texture2d<half, access::write> g0 [[texture(0)]],
                        texture2d<half, access::write> g1 [[texture(1)]],
                        texture2d<half, access::write> g2 [[texture(2)]],
                        texture2d<half, access::write> g3 [[texture(3)]],
                        texture2d<float, access::read> hf [[texture(4)]],
                        uint2 gid [[thread_position_in_grid]]) {
    uint W = uint(u.width), H = uint(u.height);
    if (gid.x >= W || gid.y >= H) return;
    float2 p = field_of(float2(gid) + 0.5, u);
    float2 hc_id = hf.read(gid).xy;
    float hc = hc_id.x;
    float id = hc_id.y;
    float hl = hf.read(uint2(max(int(gid.x) - 1, 0), gid.y)).x;
    float hr = hf.read(uint2(min(gid.x + 1, W - 1), gid.y)).x;
    float hd = hf.read(uint2(gid.x, max(int(gid.y) - 1, 0))).x;
    float hu = hf.read(uint2(gid.x, min(gid.y + 1, H - 1))).x;
    float sc = 5.0 * u.scale;
    float e = 2.0 * px_field(u) * sc; // central difference spans two pixels
    float k = 0.9 / sc * 6.0;
    float3 n = normalize(float3(-(hr - hl) / e * k, (hu - hd) / e * k, 1.0));
    float az = 0.6 + 0.15 * sin(u.t * 0.2);
    float3 L = normalize(float3(cos(az), sin(az), 0.22)); // grazing light
    float3 V = float3(0.0, 0.0, 1.0);
    float diff = max(dot(n, L), 0.0);
    float spec = ggx_spec(n, L, V, 0.32 + 0.2 * id);
    float rim = pow(1.0 - n.z, 2.0) * 0.6;
    float emission = diff * 0.55 + spec * 1.8 + rim;
    // tilted focal slab: depth varies across the frame so rack focus sweeps through it
    float depth = clamp(0.5 + 0.9 * (p.y - u.cam_y) + 0.18 * (p.x - u.cam_x) - hc * 0.12, 0.0, 1.0);
    float groove = 1.0 - smoothstep(0.0, 0.25, hc);
    float alpha = clamp(0.25 + groove * 0.6, 0.0, 1.0);
    float3 tint = mix(float3(0.6, 0.85, 0.75), float3(0.3, 0.5, 0.45), groove);
    float2 vpx = float2(0.06, 0.02) * u.flow * u.cam_zoom * u.height * u.dt;
    g0.write(half4(half3(tint * alpha), half(alpha)), gid);
    g1.write(half4(half3(n), half(hc * 1.6)), gid);
    g2.write(half4(half(depth), half(coc_px(depth, u)), half(emission), half(1.0)), gid);
    g3.write(half4(half2(vpx), 0.0h, 0.0h), gid);
}

// ---------------------------------------------------------------------------------------------
// Optical chain 1: microscope illumination (brightfield / phase contrast / dark field)
// ---------------------------------------------------------------------------------------------

constexpr sampler lin_clamp(coord::normalized, address::clamp_to_edge, filter::linear);

kernel void optics(constant FrameU &u [[buffer(0)]],
                   texture2d<half, access::sample> g0 [[texture(0)]],
                   texture2d<half, access::sample> g1 [[texture(1)]],
                   texture2d<half, access::sample> g2 [[texture(2)]],
                   texture2d<half, access::write> scene [[texture(3)]],
                   uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(u.width) || gid.y >= uint(u.height)) return;
    float2 inv = float2(u.inv_width, u.inv_height);
    float2 uv = (float2(gid) + 0.5) * inv;
    float4 d0 = float4(g0.sample(lin_clamp, uv));
    float4 d1 = float4(g1.sample(lin_clamp, uv));
    float4 d2 = float4(g2.sample(lin_clamp, uv));
    float phi = d1.w;
    // low-pass of the optical path at the phase-ring radius (two golden-angle rings)
    float r = u.halo_radius * u.height / 1080.0;
    float acc = 0.0;
    float aacc = 0.0;
    for (int i = 0; i < 16; i++) {
        float a = float(i) * GOLDEN;
        float rr = r * (0.45 + 0.55 * float(i & 1));
        float2 o = float2(cos(a), sin(a)) * rr * inv;
        acc += float(g1.sample(lin_clamp, uv + o).w);
        aacc += float(g0.sample(lin_clamp, uv + o).w);
    }
    float phi_lp = acc / 16.0;
    float a_lp = aacc / 16.0;
    // gradient of the optical path (dark field / DIC style scattering)
    float px1 = float(g1.sample(lin_clamp, uv + float2(inv.x, 0.0)).w);
    float px0 = float(g1.sample(lin_clamp, uv - float2(inv.x, 0.0)).w);
    float py1 = float(g1.sample(lin_clamp, uv + float2(0.0, inv.y)).w);
    float py0 = float(g1.sample(lin_clamp, uv - float2(0.0, inv.y)).w);
    float2 grad = float2(px1 - px0, py1 - py0) * 0.5 * (u.height / 1080.0);
    float3 lamp = float3(1.0, 0.98, 0.94);
    float3 trans = exp(-u.absorb * (d0.rgb + d0.a * 0.15) * 2.2);
    float3 c;
    float surface = d2.w; // 1 for lit surface generators (voronoi mesh), 0 for transmissive cells
    if (u.mode == 0u) {
        c = lamp * trans * mix(1.0, 0.25, surface) + d2.z * mix(0.35, 0.9, surface);
    } else if (u.mode == 1u) {
        // positive Zernike phase contrast: dense objects darken, bright halo around them
        float pc = 1.0 - u.phase_gain * (phi - phi_lp) * 1.6 - u.phase_gain * 0.25 * phi;
        float halo = max(phi_lp - phi, 0.0) * u.phase_gain * 1.5;
        c = lamp * 0.34 * max(pc + halo, 0.03) * mix(float3(1.0), trans, 0.45);
        c = mix(c, c * 0.5 + lamp * d2.z * 0.55, surface);
    } else {
        // dark field: only scattered light (edges, granules) reaches the objective
        float scat = length(grad) * 22.0;
        float hp = max(d0.a - a_lp, 0.0) * 1.4;
        float e = scat * scat * 0.6 + hp * hp + d2.z * mix(0.35, 0.7, surface);
        c = lamp * e * u.dark_gain;
    }
    scene.write(half4(half3(max(c, 0.0)), half(d2.y)), gid);
}

// ---------------------------------------------------------------------------------------------
// Optical chain 2: macro depth of field / bokeh (scatter-as-gather, golden-angle disc)
// ---------------------------------------------------------------------------------------------

kernel void dof(constant FrameU &u [[buffer(0)]],
                texture2d<half, access::sample> scene [[texture(0)]],
                texture2d<half, access::write> out [[texture(1)]],
                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(u.width) || gid.y >= uint(u.height)) return;
    float2 inv = float2(u.inv_width, u.inv_height);
    float2 uv = (float2(gid) + 0.5) * inv;
    float4 c0 = float4(scene.sample(lin_clamp, uv));
    float coc0 = abs(c0.w) * u.bokeh;
    if (u.bokeh <= 0.001) { out.write(half4(c0), gid); return; }
    float radius = min(max(coc0, 1.0), u.max_coc * u.bokeh);
    const int TAPS = 40;
    float3 sum = c0.rgb;
    float wsum = 1.0;
    for (int i = 1; i < TAPS; i++) {
        float fi = float(i);
        float rr = sqrt(fi / float(TAPS)) * radius;
        float a = fi * GOLDEN;
        float2 o = float2(cos(a), sin(a)) * rr;
        float4 s = float4(scene.sample(lin_clamp, uv + o * inv));
        float sc = abs(s.w) * u.bokeh;
        // a tap contributes if its own circle of confusion reaches this pixel
        float reach = smoothstep(rr - 1.0, rr + 1.0, max(sc, coc0 * 0.5));
        float lum = dot(s.rgb, float3(0.2126, 0.7152, 0.0722));
        float w = reach * (1.0 + 4.0 * lum * lum);
        sum += s.rgb * w;
        wsum += w;
    }
    out.write(half4(half3(sum / wsum), half(c0.w)), gid);
}

// ---------------------------------------------------------------------------------------------
// Optical chain 3: halation (quarter-res soft threshold + separable blur)
// ---------------------------------------------------------------------------------------------

kernel void hal_down(constant FrameU &u [[buffer(0)]],
                     texture2d<half, access::sample> src [[texture(0)]],
                     texture2d<half, access::write> dst [[texture(1)]],
                     uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 uv = (float2(gid) + 0.5) / float2(dst.get_width(), dst.get_height());
    float2 t = 1.0 / float2(src.get_width(), src.get_height());
    float3 c = float3(0.0);
    c += float3(src.sample(lin_clamp, uv + t * float2(-1.0, -1.0)).rgb);
    c += float3(src.sample(lin_clamp, uv + t * float2(1.0, -1.0)).rgb);
    c += float3(src.sample(lin_clamp, uv + t * float2(-1.0, 1.0)).rgb);
    c += float3(src.sample(lin_clamp, uv + t * float2(1.0, 1.0)).rgb);
    c *= 0.25;
    float l = dot(c, float3(0.2126, 0.7152, 0.0722));
    float knee = 0.25;
    float x = max(l - u.hal_threshold + knee, 0.0);
    float soft = min(x * x / (4.0 * knee), knee);
    float k = max(soft, l - u.hal_threshold) / max(l, 1e-4);
    dst.write(half4(half3(c * max(k, 0.0)), 1.0h), gid);
}

kernel void hal_blur(constant FrameU &u [[buffer(0)]],
                     constant int2 &dir [[buffer(1)]],
                     texture2d<half, access::sample> src [[texture(0)]],
                     texture2d<half, access::write> dst [[texture(1)]],
                     uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 size = float2(dst.get_width(), dst.get_height());
    float2 uv = (float2(gid) + 0.5) / size;
    float2 step = float2(dir) / size * (u.hal_radius * u.height / 1080.0 / 6.0);
    const float w[5] = {0.2270270, 0.1945946, 0.1216216, 0.0540540, 0.0162162};
    float3 c = float3(src.sample(lin_clamp, uv).rgb) * w[0];
    for (int i = 1; i < 5; i++) {
        c += float3(src.sample(lin_clamp, uv + step * float(i)).rgb) * w[i];
        c += float3(src.sample(lin_clamp, uv - step * float(i)).rgb) * w[i];
    }
    dst.write(half4(half3(c), 1.0h), gid);
}

// ---------------------------------------------------------------------------------------------
// Optical chain 4: finish (halation, exposure, filmic curve, 3D LUT, vignette, blue-noise grain)
// ---------------------------------------------------------------------------------------------

inline float3 filmic(float3 x) {
    // Narkowicz ACES fit, then normalised so 1.0 in maps near 0.8 out
    const float a = 2.51, b = 0.03, c = 2.43, d = 0.59, e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), 0.0, 1.0);
}
inline float3 srgb_encode(float3 l) {
    float3 lo = l * 12.92;
    float3 hi = 1.055 * pow(max(l, 0.0), 1.0 / 2.4) - 0.055;
    return select(hi, lo, l <= 0.0031308);
}
inline float3 srgb_decode(float3 e) {
    float3 lo = e / 12.92;
    float3 hi = pow(max((e + 0.055) / 1.055, 0.0), 2.4);
    return select(hi, lo, e <= 0.04045);
}

kernel void finish(constant FrameU &u [[buffer(0)]],
                   texture2d<half, access::sample> dofc [[texture(0)]],
                   texture2d<half, access::sample> hal [[texture(1)]],
                   texture3d<half, access::sample> lut [[texture(2)]],
                   texture2d<half, access::read> blue [[texture(3)]],
                   texture2d<half, access::write> disp [[texture(4)]],
                   texture2d<float, access::write> exportt [[texture(5)]],
                   uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(u.width) || gid.y >= uint(u.height)) return;
    float2 uv = (float2(gid) + 0.5) * float2(u.inv_width, u.inv_height);
    float3 c = float3(dofc.sample(lin_clamp, uv).rgb);
    float3 h = float3(hal.sample(lin_clamp, uv).rgb);
    float3 warm = mix(float3(1.0), float3(1.0, 0.45, 0.22), u.hal_warmth);
    c += h * u.hal_gain * warm;
    c *= exp2(u.exposure);
    float3 tm = filmic(c);
    float3 enc = srgb_encode(tm);
    enc = clamp((enc - 0.5) * u.contrast + 0.5, 0.0, 1.0);
    // 3D LUT (half-texel domain mapping)
    float n = u.lut_size;
    float3 luv = enc * ((n - 1.0) / n) + 0.5 / n;
    float3 graded = float3(lut.sample(lin_clamp, luv).rgb);
    enc = mix(enc, graded, u.lut_mix);
    // vignette (optical falloff of the objective)
    float2 vq = (uv - 0.5) * float2(u.width / u.height, 1.0);
    float vig = 1.0 - u.vignette * smoothstep(0.25, 1.05, length(vq));
    enc *= vig;
    // deterministic blue-noise grain: tile offset by the R2 low-discrepancy sequence per frame
    float ns = u.noise_size;
    float2 r2 = fract(float2(u.frame) * float2(0.7548776662, 0.5698402910)) * ns;
    float2 gq = float2(gid) / max(u.grain_size, 1.0) + r2;
    uint2 bi = uint2(fmod(gq, ns));
    float bn = float(blue.read(bi).r);
    float y = dot(enc, float3(0.2126, 0.7152, 0.0722));
    float amp = u.grain * (0.25 + 3.0 * y * (1.0 - y));
    enc = clamp(enc + (bn - 0.5) * amp, 0.0, 1.0);
    exportt.write(float4(enc, 1.0), gid);
    disp.write(half4(half3(srgb_decode(enc)), 1.0h), gid);
}
