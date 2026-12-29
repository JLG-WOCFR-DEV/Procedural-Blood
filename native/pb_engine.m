// Procedural-Blood native Metal engine v4 (macOS / Apple Silicon).
//
// `generated/contract.h` holds the C side of `core/contract.blood` (run `pblood header` after
// editing it): no field offset is written by hand here.
//
// Supports all 6 organic generators:
//   0: gen_cells    (Class A, 16x16 tiled translucent cells + hero mitosis)
//   1: gen_laminar  (Class B, curl-noise advection + ping-pong HDR feedback + LRU checkpoints)
//   2: gen_voronoi  (Class A, 3D volumetric trabecular Voronoi F2-F1 + GGX grazing light)
//   3: gen_vogel    (Class A, O(1) Fibonacci-lattice Vogel phyllotaxis -> double-spiral vortex)
//   4: gen_fern     (Class A, 16x16 tiled clothoid/L-system fern crozier + backlit trichomes)
//   5: gen_venation (Class B, Space Colonization vascular skeleton + Physarum/DLA feedback + LRU checkpoints)
//
// Transitions: shot B renders into a second G-buffer, `gbuffer_blend` merges it into the first in
// place, and the optical chain then runs once on the result. The second G-buffer exists only while
// transitions are being rendered.
//
// Class B deterministic scrubbing:
//   Maintains two lazy-allocated ping-pong pairs (capped at 1920x1080; two, so that both sides of a
//   transition can be simulations) and
//   an 8-slot LRU checkpoint cache saved every PB_CKPT_STRIDE (30) frames. Any random or reverse
//   frame request restores the nearest checkpoint <= local_frame and deterministically replays
//   the remaining <= 29 steps inside the same single MTLCommandBuffer.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#include <stdint.h>
#include <string.h>
#include <mach/mach.h>

#include "generated/contract.h"

extern uint64_t blood_mac_set_external_texture(uint64_t host, uint64_t slot, uint64_t kind, uint64_t object, uint64_t flags);

// The MSL contract this file was built against; `create` refuses a different one.
static const char kBuiltHeader[] = {
#embed "../shaders/generated/contract.h"
    , 0
};

static const char kShaderSource[] = {
#embed "../shaders/pblood.metal"
    , 0
};

enum { PB_PASS_SIM, PB_PASS_GEN, PB_PASS_BLEND, PB_PASS_OPTICS, PB_PASS_DOF, PB_PASS_HAL, PB_PASS_FINISH, PB_PASS_COUNT };
enum {
    PB_GEN_CELLS = 0,
    PB_GEN_LAMINAR = 1,
    PB_GEN_VORONOI = 2,
    PB_GEN_VOGEL = 3,
    PB_GEN_FERN = 4,
    PB_GEN_VENATION = 5,
    PB_GEN_COUNT = 6,
    PB_DISPLAY_RING = 3,
    PB_READBACK_SLOTS = 2,
    PB_MAX_ENGINES = 4,
    PB_MAX_CELLS = 64 * 2, // two layers during a transition
    PB_MAX_SEGS = 512 * 2,
    PB_MAX_PARTS = 160,
    PB_MAX_FIELDS = 4 * 2,
    PB_MAX_OVERLAYS = 16,
    PB_MAX_TEXTS = 32,
    PB_MAX_LUTS = 8,
    PB_SIM_SLOTS = 2,
    PB_B_IDLE_FRAMES = 120,
    PB_CKPT_SLOTS = 8,
    PB_CKPT_STRIDE = 30
};

typedef struct {
    id<MTLComputePipelineState> gen[PB_GEN_COUNT];
    id<MTLComputePipelineState> sim_laminar_step;
    id<MTLComputePipelineState> sim_venation_step;
    id<MTLComputePipelineState> sim_copy;
    id<MTLComputePipelineState> gbuffer_blend;
    id<MTLComputePipelineState> opd_down, opd_blur, optics;
    id<MTLComputePipelineState> dof_pre, dof_blur, dof_comp;
    id<MTLComputePipelineState> hal_down, hal_down8, hal_blur;
    id<MTLComputePipelineState> finish;
} PbPipelines;

typedef struct {
    uint64_t key;
    uint32_t frame;
    uint64_t lru_tick;
    bool valid;
} PbCkptMeta;

// One frame as Blood hands it over: `u` for shot A and the optics, `ub` for shot B.
typedef struct {
    FrameU u, ub;
    const CellInst *cells; size_t cell_n;
    const SegInst *segs; size_t seg_n;
    const CellInst *parts; size_t part_n;
    const FieldInst *fields; size_t field_n;
    const OverlayInst *overlays; size_t overlay_n;
} PbFrame;

// A live Class B simulation: `a` holds the state of (`key`, `frame`).
typedef struct {
    uint64_t key, tick;
    uint32_t frame;
    bool valid;
} PbSimMeta;

@interface PbEngine : NSObject {
@public
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    id<MTLCounterSampleBuffer> counters;
    PbPipelines p;
    id<MTLTexture> g[4];
    id<MTLTexture> opd_a, opd_b;
    id<MTLTexture> scene;
    id<MTLTexture> dof_in, dof_near, dof_far, dofc;
    id<MTLTexture> hal_a, hal_b, hal_8a, hal_8b;
    id<MTLTexture> exportt;
    id<MTLTexture> disp[PB_DISPLAY_RING];
    id<MTLTexture> lut[PB_MAX_LUTS], blue, text[PB_MAX_TEXTS];
    id<MTLTexture> gb[4], g3m, mask; // second G-buffer, merged velocity, A -> B mask
    uint32_t b_idle;
    id<MTLBuffer> cells[PB_READBACK_SLOTS];
    id<MTLBuffer> segs[PB_READBACK_SLOTS];
    id<MTLBuffer> parts[PB_READBACK_SLOTS];
    id<MTLBuffer> readback[PB_READBACK_SLOTS];
    id<MTLCommandBuffer> pending_cb[PB_READBACK_SLOTS];
    // Lazy-allocated Class B simulation state + deterministic LRU checkpoint cache
    uint32_t sim_w, sim_h;
    id<MTLTexture> sim_a[PB_SIM_SLOTS], sim_b[PB_SIM_SLOTS];
    PbSimMeta sim[PB_SIM_SLOTS];
    id<MTLTexture> ckpt_tex[PB_CKPT_SLOTS];
    PbCkptMeta ckpt_meta[PB_CKPT_SLOTS];
    uint64_t sim_lru_clock;

    uint32_t width, height, ring;
    uint32_t last_disp;
    double pass_ms[PB_PASS_COUNT];
    uint32_t pass_mask[PB_READBACK_SLOTS]; // passes that ran in the frame using this counter slot
    double total_gpu_ms;
    double cpu_encode_ms;
    char last_error[512];
    uint64_t frames;
}
@end
@implementation PbEngine
@end

static PbEngine *g_engines[PB_MAX_ENGINES];

static PbEngine *engine_of(uint64_t h) {
    if (h == 0 || h > PB_MAX_ENGINES) return nil;
    return g_engines[h - 1];
}

static void copy_err(uint8_t *err, size_t cap, NSString *msg, uint64_t *len_out) {
    const char *s = msg.UTF8String ? msg.UTF8String : "unknown error";
    size_t n = strlen(s);
    if (n > cap) n = cap;
    if (err && n) memcpy(err, s, n);
    *len_out = n;
}

static id<MTLTexture> make_tex(id<MTLDevice> dev, MTLPixelFormat fmt, uint32_t w, uint32_t h, MTLTextureUsage usage, MTLStorageMode mode) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt width:w height:h mipmapped:NO];
    d.usage = usage;
    d.storageMode = mode;
    return [dev newTextureWithDescriptor:d];
}

static id<MTLComputePipelineState> make_pipe(id<MTLDevice> d, id<MTLLibrary> lib, NSString *name, NSError **err) {
    id<MTLFunction> f = [lib newFunctionWithName:name];
    if (!f) {
        *err = [NSError errorWithDomain:@"pblood" code:2 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"missing kernel %@", name]}];
        return nil;
    }
    return [d newComputePipelineStateWithFunction:f error:err];
}

static bool build_pipelines(id<MTLDevice> dev, const uint8_t *header, size_t header_len,
                            const uint8_t *source, size_t source_len, uint64_t strict,
                            PbPipelines *out, NSError **err) {
    NSString *hdr = [[NSString alloc] initWithBytes:header length:header_len encoding:NSUTF8StringEncoding];
    NSString *body = source_len > 0
        ? [[NSString alloc] initWithBytes:source length:source_len encoding:NSUTF8StringEncoding]
        : [NSString stringWithUTF8String:kShaderSource];
    if (!hdr || !body) {
        *err = [NSError errorWithDomain:@"pblood" code:1 userInfo:@{NSLocalizedDescriptionKey: @"shader source is not UTF-8"}];
        return false;
    }
    NSString *full = [hdr stringByAppendingString:body];
    MTLCompileOptions *opt = [[MTLCompileOptions alloc] init];
    opt.mathMode = strict ? MTLMathModeSafe : MTLMathModeFast;
    id<MTLLibrary> lib = [dev newLibraryWithSource:full options:opt error:err];
    if (!lib) return false;

    PbPipelines tmp = {0};
    if (!(tmp.gen[PB_GEN_CELLS] = make_pipe(dev, lib, @"gen_cells", err))) return false;
    if (!(tmp.gen[PB_GEN_LAMINAR] = make_pipe(dev, lib, @"gen_laminar", err))) return false;
    if (!(tmp.gen[PB_GEN_VORONOI] = make_pipe(dev, lib, @"gen_voronoi", err))) return false;
    if (!(tmp.gen[PB_GEN_VOGEL] = make_pipe(dev, lib, @"gen_vogel", err))) return false;
    if (!(tmp.gen[PB_GEN_FERN] = make_pipe(dev, lib, @"gen_fern", err))) return false;
    if (!(tmp.gen[PB_GEN_VENATION] = make_pipe(dev, lib, @"gen_venation", err))) return false;
    if (!(tmp.sim_laminar_step = make_pipe(dev, lib, @"sim_laminar_step", err))) return false;
    if (!(tmp.sim_venation_step = make_pipe(dev, lib, @"sim_venation_step", err))) return false;
    if (!(tmp.sim_copy = make_pipe(dev, lib, @"sim_copy", err))) return false;
    if (!(tmp.gbuffer_blend = make_pipe(dev, lib, @"gbuffer_blend", err))) return false;
    if (!(tmp.opd_down = make_pipe(dev, lib, @"opd_down", err))) return false;
    if (!(tmp.opd_blur = make_pipe(dev, lib, @"opd_blur", err))) return false;
    if (!(tmp.optics = make_pipe(dev, lib, @"optics", err))) return false;
    if (!(tmp.dof_pre = make_pipe(dev, lib, @"dof_pre", err))) return false;
    if (!(tmp.dof_blur = make_pipe(dev, lib, @"dof_blur", err))) return false;
    if (!(tmp.dof_comp = make_pipe(dev, lib, @"dof_comp", err))) return false;
    if (!(tmp.hal_down = make_pipe(dev, lib, @"hal_down", err))) return false;
    if (!(tmp.hal_down8 = make_pipe(dev, lib, @"hal_down8", err))) return false;
    if (!(tmp.hal_blur = make_pipe(dev, lib, @"hal_blur", err))) return false;
    if (!(tmp.finish = make_pipe(dev, lib, @"finish", err))) return false;
    *out = tmp;
    return true;
}

static void init_counters(PbEngine *e) {
    if (![e->device supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary]) return;
    id<MTLCounterSet> tsSet = nil;
    for (id<MTLCounterSet> cs in e->device.counterSets) {
        if ([cs.name isEqualToString:MTLCommonCounterSetTimestamp]) { tsSet = cs; break; }
    }
    if (!tsSet) return;
    MTLCounterSampleBufferDescriptor *desc = [[MTLCounterSampleBufferDescriptor alloc] init];
    desc.counterSet = tsSet;
    desc.storageMode = MTLStorageModeShared;
    desc.sampleCount = PB_PASS_COUNT * 2 * PB_READBACK_SLOTS;
    NSError *ce = nil;
    e->counters = [e->device newCounterSampleBufferWithDescriptor:desc error:&ce];
}

static bool alloc_targets(PbEngine *e, uint32_t w, uint32_t h) {
    MTLTextureUsage rw = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLDevice> d = e->device;
    uint32_t hw = (w + 1) / 2, hh = (h + 1) / 2;
    uint32_t qw = (w + 3) / 4, qh = (h + 3) / 4;
    uint32_t ew = (w + 7) / 8, eh = (h + 7) / 8;
    if (qw < 1) qw = 1; if (qh < 1) qh = 1;
    if (ew < 1) ew = 1; if (eh < 1) eh = 1;

    e->g[0] = make_tex(d, MTLPixelFormatRGBA16Float, w, h, rw, MTLStorageModePrivate);
    e->g[1] = make_tex(d, MTLPixelFormatRGBA16Float, w, h, rw, MTLStorageModePrivate);
    e->g[2] = make_tex(d, MTLPixelFormatRGBA16Float, w, h, rw, MTLStorageModePrivate);
    e->g[3] = make_tex(d, MTLPixelFormatRG16Float, w, h, rw, MTLStorageModePrivate);

    e->opd_a = make_tex(d, MTLPixelFormatRG16Float, qw, qh, rw, MTLStorageModePrivate);
    e->opd_b = make_tex(d, MTLPixelFormatRG16Float, qw, qh, rw, MTLStorageModePrivate);
    e->scene = make_tex(d, MTLPixelFormatRGBA16Float, w, h, rw, MTLStorageModePrivate);

    e->dof_in = make_tex(d, MTLPixelFormatRGBA16Float, hw, hh, rw, MTLStorageModePrivate);
    e->dof_near = make_tex(d, MTLPixelFormatRGBA16Float, hw, hh, rw, MTLStorageModePrivate);
    e->dof_far = make_tex(d, MTLPixelFormatRGBA16Float, hw, hh, rw, MTLStorageModePrivate);
    e->dofc = make_tex(d, MTLPixelFormatRGBA16Float, w, h, rw, MTLStorageModePrivate);

    e->hal_a = make_tex(d, MTLPixelFormatRGBA16Float, qw, qh, rw, MTLStorageModePrivate);
    e->hal_b = make_tex(d, MTLPixelFormatRGBA16Float, qw, qh, rw, MTLStorageModePrivate);
    e->hal_8a = make_tex(d, MTLPixelFormatRGBA16Float, ew, eh, rw, MTLStorageModePrivate);
    e->hal_8b = make_tex(d, MTLPixelFormatRGBA16Float, ew, eh, rw, MTLStorageModePrivate);

    e->exportt = make_tex(d, MTLPixelFormatRGBA16Unorm, w, h, rw, MTLStorageModePrivate);
    for (int i = 0; i < PB_DISPLAY_RING; i++) {
        e->disp[i] = make_tex(d, MTLPixelFormatRGBA16Float, w, h, rw, MTLStorageModePrivate);
    }
    for (int i = 0; i < PB_READBACK_SLOTS; i++) {
        e->cells[i] = [d newBufferWithLength:PB_MAX_CELLS * sizeof(CellInst) options:MTLResourceStorageModeShared];
        e->segs[i] = [d newBufferWithLength:PB_MAX_SEGS * sizeof(SegInst) options:MTLResourceStorageModeShared];
        e->parts[i] = [d newBufferWithLength:PB_MAX_PARTS * sizeof(CellInst) options:MTLResourceStorageModeShared];
        e->readback[i] = [d newBufferWithLength:(NSUInteger)w * h * 8u options:MTLResourceStorageModeShared];
    }
    e->width = w;
    e->height = h;
    bool ok = e->g[0] && e->g[1] && e->g[2] && e->g[3]
        && e->opd_a && e->opd_b && e->scene
        && e->dof_in && e->dof_near && e->dof_far && e->dofc
        && e->hal_a && e->hal_b && e->hal_8a && e->hal_8b && e->exportt;
    for (int i = 0; i < PB_DISPLAY_RING; i++) ok = ok && e->disp[i];
    for (int i = 0; i < PB_READBACK_SLOTS; i++) ok = ok && e->cells[i] && e->segs[i] && e->parts[i] && e->readback[i];
    return ok;
}

static bool ensure_sim_targets(PbEngine *e, int slot) {
    MTLTextureUsage rw = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    if (!e->sim_w) {
        // Cap the simulation grid at 1920x1080 (1:1 at 1080p, half-res at 4K -> bounded VRAM)
        uint32_t sw = e->width, sh = e->height;
        while (sw > 1920 || sh > 1080) { sw = (sw + 1) / 2; sh = (sh + 1) / 2; }
        e->sim_w = sw;
        e->sim_h = sh;
        for (int i = 0; i < PB_CKPT_SLOTS; i++) {
            e->ckpt_tex[i] = make_tex(e->device, MTLPixelFormatRGBA16Float, sw, sh, rw, MTLStorageModePrivate);
            e->ckpt_meta[i].valid = false;
        }
    }
    if (!e->sim_a[slot]) {
        e->sim_a[slot] = make_tex(e->device, MTLPixelFormatRGBA16Float, e->sim_w, e->sim_h, rw, MTLStorageModePrivate);
        e->sim_b[slot] = make_tex(e->device, MTLPixelFormatRGBA16Float, e->sim_w, e->sim_h, rw, MTLStorageModePrivate);
        e->sim[slot].valid = false;
    }
    bool ok = e->sim_a[slot] && e->sim_b[slot];
    for (int i = 0; i < PB_CKPT_SLOTS; i++) ok = ok && e->ckpt_tex[i];
    return ok;
}

// Shot B's G-buffer, the merged velocity and the mask: allocated on the first transition frame.
static bool ensure_layer_b(PbEngine *e) {
    e->b_idle = 0;
    if (e->mask) return true;
    MTLTextureUsage rw = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    for (int i = 0; i < 4; i++) {
        e->gb[i] = make_tex(e->device, i == 3 ? MTLPixelFormatRG16Float : MTLPixelFormatRGBA16Float, e->width, e->height, rw, MTLStorageModePrivate);
        if (!e->gb[i]) return false;
    }
    e->g3m = make_tex(e->device, MTLPixelFormatRG16Float, e->width, e->height, rw, MTLStorageModePrivate);
    e->mask = make_tex(e->device, MTLPixelFormatR16Float, e->width, e->height, rw, MTLStorageModePrivate);
    return e->g3m && e->mask;
}

// Releases them after a couple of seconds without a transition (in-flight frames keep their own
// references), so 4K memory between transitions stays at the single-shot level.
static void release_layer_b(PbEngine *e) {
    if (!e->mask || ++e->b_idle < PB_B_IDLE_FRAMES) return;
    for (int i = 0; i < 4; i++) e->gb[i] = nil;
    e->g3m = nil;
    e->mask = nil;
}

static void invalidate_sim_cache(PbEngine *e) {
    for (int i = 0; i < PB_SIM_SLOTS; i++) e->sim[i].valid = false;
    for (int i = 0; i < PB_CKPT_SLOTS; i++) e->ckpt_meta[i].valid = false;
}

// Hash of the fields that define a simulation's evolution (and nothing else: camera, optics and
// falloffs only affect how its state is displayed).
static uint64_t sim_key_of(const FrameU *u) {
    uint32_t v[8] = { u->fps, u->seed, u->gen_kind, 0, 0, 0, 0, u->seg_count };
    memcpy(&v[3], &u->density, 4);
    memcpy(&v[4], &u->scale, 4);
    memcpy(&v[5], &u->wobble, 4);
    memcpy(&v[6], &u->flow, 4);
    uint64_t h = 14695981039346656037ULL;
    for (int i = 0; i < 8; i++) { h ^= v[i]; h *= 1099511628211ULL; }
    return h;
}

static void blit_tex(id<MTLCommandBuffer> cb, id<MTLTexture> src, id<MTLTexture> dst) {
    id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
    [b copyFromTexture:src sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
            sourceSize:MTLSizeMake(src.width, src.height, 1)
             toTexture:dst destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
    [b endEncoding];
}

static void dispatch2d(id<MTLComputeCommandEncoder> enc, id<MTLComputePipelineState> ps, uint32_t w, uint32_t h);

static void save_ckpt(PbEngine *e, id<MTLComputeCommandEncoder> enc, int slot, uint64_t key, uint32_t frame) {
    int victim = -1;
    uint64_t best_tick = UINT64_MAX;
    for (int i = 0; i < PB_CKPT_SLOTS; i++) {
        if (e->ckpt_meta[i].valid && e->ckpt_meta[i].key == key && e->ckpt_meta[i].frame == frame) {
            e->ckpt_meta[i].lru_tick = ++e->sim_lru_clock;
            return;
        }
    }
    for (int i = 0; i < PB_CKPT_SLOTS; i++) {
        if (!e->ckpt_meta[i].valid) { victim = i; break; }
        if (e->ckpt_meta[i].lru_tick < best_tick) { best_tick = e->ckpt_meta[i].lru_tick; victim = i; }
    }
    if (victim < 0) victim = 0;
    [enc setComputePipelineState:e->p.sim_copy];
    [enc setTexture:e->sim_a[slot] atIndex:0];
    [enc setTexture:e->ckpt_tex[victim] atIndex:1];
    dispatch2d(enc, e->p.sim_copy, e->sim_w, e->sim_h);
    e->ckpt_meta[victim].key = key;
    e->ckpt_meta[victim].frame = frame;
    e->ckpt_meta[victim].lru_tick = ++e->sim_lru_clock;
    e->ckpt_meta[victim].valid = true;
}

uint64_t pb_engine_create(uint64_t w, uint64_t h, const uint8_t *header, size_t header_len,
                          const uint8_t *source, size_t source_len, uint64_t strict,
                          uint8_t *err, size_t err_cap, uint64_t *err_len) {
    *err_len = 0;
    if (w == 0 || h == 0 || w > 8192 || h > 8192) { copy_err(err, err_cap, @"invalid size", err_len); return 0; }
    if (header_len != strlen(kBuiltHeader) || memcmp(header, kBuiltHeader, header_len) != 0) {
        copy_err(err, err_cap, @"stale generated contract: run `pblood header`, then rebuild", err_len);
        return 0;
    }
    @autoreleasepool {
        int slot = -1;
        for (int i = 0; i < PB_MAX_ENGINES; i++) if (!g_engines[i]) { slot = i; break; }
        if (slot < 0) { copy_err(err, err_cap, @"too many engines", err_len); return 0; }
        PbEngine *e = [[PbEngine alloc] init];
        e->device = MTLCreateSystemDefaultDevice();
        if (!e->device) { copy_err(err, err_cap, @"no Metal device", err_len); return 0; }
        e->queue = [e->device newCommandQueue];
        NSError *ne = nil;
        if (!build_pipelines(e->device, header, header_len, source, source_len, strict, &e->p, &ne)) {
            copy_err(err, err_cap, ne.localizedDescription ?: @"compile failed", err_len);
            return 0;
        }
        init_counters(e);
        if (!alloc_targets(e, (uint32_t)w, (uint32_t)h)) { copy_err(err, err_cap, @"out of GPU memory", err_len); return 0; }
        g_engines[slot] = e;
        return (uint64_t)slot + 1;
    }
}

uint64_t pb_engine_reload(uint64_t h, const uint8_t *header, size_t header_len,
                          const uint8_t *source, size_t source_len, uint64_t strict,
                          uint8_t *err, size_t err_cap, uint64_t *err_len) {
    *err_len = 0;
    PbEngine *e = engine_of(h);
    if (!e) { copy_err(err, err_cap, @"invalid engine", err_len); return 0; }
    @autoreleasepool {
        NSError *ne = nil;
        PbPipelines next = {0};
        if (!build_pipelines(e->device, header, header_len, source, source_len, strict, &next, &ne)) {
            copy_err(err, err_cap, ne.localizedDescription ?: @"reload failed", err_len);
            return 0;
        }
        e->p = next;
        invalidate_sim_cache(e);
        return 1;
    }
}

void pb_engine_destroy(uint64_t h) {
    if (h == 0 || h > PB_MAX_ENGINES) return;
    PbEngine *e = g_engines[h - 1];
    if (e) {
        for (int i = 0; i < PB_READBACK_SLOTS; i++) {
            if (e->pending_cb[i]) {
                [e->pending_cb[i] waitUntilCompleted];
                e->pending_cb[i] = nil;
            }
        }
    }
    g_engines[h - 1] = nil;
}

uint64_t pb_engine_set_lut(uint64_t h, uint64_t slot, const float *rgb, size_t count, uint64_t n) {
    PbEngine *e = engine_of(h);
    if (!e || slot >= PB_MAX_LUTS || n < 2 || n > 128 || count != n * n * n * 3) return 0;
    @autoreleasepool {
        MTLTextureDescriptor *d = [[MTLTextureDescriptor alloc] init];
        d.textureType = MTLTextureType3D;
        d.pixelFormat = MTLPixelFormatRGBA16Float;
        d.width = n; d.height = n; d.depth = n;
        d.usage = MTLTextureUsageShaderRead;
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> t = [e->device newTextureWithDescriptor:d];
        if (!t) return 0;
        size_t px = (size_t)(n * n * n);
        __fp16 *half4 = malloc(px * 8);
        if (!half4) return 0;
        for (size_t i = 0; i < px; i++) {
            half4[i * 4 + 0] = (__fp16)rgb[i * 3 + 0];
            half4[i * 4 + 1] = (__fp16)rgb[i * 3 + 1];
            half4[i * 4 + 2] = (__fp16)rgb[i * 3 + 2];
            half4[i * 4 + 3] = (__fp16)1.0f;
        }
        [t replaceRegion:MTLRegionMake3D(0, 0, 0, n, n, n) mipmapLevel:0 slice:0 withBytes:half4 bytesPerRow:n * 8 bytesPerImage:n * n * 8];
        free(half4);
        e->lut[slot] = t;
        return 1;
    }
}

uint64_t pb_engine_set_blue_noise(uint64_t h, const float *v, size_t count, uint64_t n) {
    PbEngine *e = engine_of(h);
    if (!e || n < 2 || n > 1024 || count != n * n) return 0;
    @autoreleasepool {
        id<MTLTexture> t = make_tex(e->device, MTLPixelFormatR16Float, (uint32_t)n, (uint32_t)n, MTLTextureUsageShaderRead, MTLStorageModeShared);
        if (!t) return 0;
        __fp16 *px = malloc(count * 2);
        if (!px) return 0;
        for (size_t i = 0; i < count; i++) px[i] = (__fp16)v[i];
        [t replaceRegion:MTLRegionMake2D(0, 0, n, n) mipmapLevel:0 withBytes:px bytesPerRow:n * 2];
        free(px);
        e->blue = t;
        return 1;
    }
}

// Rasterises one line of text to a mipmapped coverage texture (the mips serve the title's rack
// focus). `tracking` is in em. Returns the padded pixel size through `w_out` / `h_out`.
uint64_t pb_engine_set_text(uint64_t h, uint64_t slot, const uint8_t *utf8, size_t len, float px, uint64_t weight,
                            float tracking, float *w_out, float *h_out) {
    PbEngine *e = engine_of(h);
    if (!e || slot >= PB_MAX_TEXTS || !utf8 || !len || !(px >= 4.0f) || px > 2048.0f) return 0;
    @autoreleasepool {
        NSString *str = [[NSString alloc] initWithBytes:utf8 length:len encoding:NSUTF8StringEncoding];
        if (!str) return 0;
        // CSS-like weight -> CoreText trait in [-1, 1]
        CGFloat trait = weight <= 200 ? -0.6 : weight <= 300 ? -0.4 : weight <= 450 ? 0.0 : weight <= 600 ? 0.3 : 0.4;
        NSDictionary *attrs = @{
            (id)kCTFontFamilyNameAttribute: @"Helvetica Neue",
            (id)kCTFontTraitsAttribute: @{ (id)kCTFontWeightTrait: @(trait) },
        };
        CTFontDescriptorRef desc = CTFontDescriptorCreateWithAttributes((CFDictionaryRef)attrs);
        CTFontRef font = CTFontCreateWithFontDescriptor(desc, px, NULL);
        CFRelease(desc);
        if (!font) return 0;
        NSAttributedString *as = [[NSAttributedString alloc] initWithString:str attributes:@{
            (id)kCTFontAttributeName: (__bridge id)font,
            (id)kCTKernAttributeName: @(px * tracking),
            (id)kCTForegroundColorFromContextAttributeName: @YES,
        }];
        CTLineRef line = CTLineCreateWithAttributedString((CFAttributedStringRef)as);
        CFRelease(font);
        CGFloat ascent = 0, descent = 0, leading = 0;
        double adv = CTLineGetTypographicBounds(line, &ascent, &descent, &leading) - px * tracking;
        // room for the widest blur, and a multiple of 32 so mips stay aligned with the base level
        NSUInteger pad = (NSUInteger)ceilf(px * 0.5f);
        NSUInteger W = (((NSUInteger)ceil(adv) + 2 * pad) + 31) & ~(NSUInteger)31;
        NSUInteger H = (((NSUInteger)ceil(ascent + descent) + 2 * pad) + 31) & ~(NSUInteger)31;
        if (W > 16384 || H > 16384) { CFRelease(line); return 0; }
        NSMutableData *bits = [NSMutableData dataWithLength:W * H];
        CGColorSpaceRef gray = CGColorSpaceCreateWithName(kCGColorSpaceLinearGray);
        CGContextRef cg = CGBitmapContextCreate(bits.mutableBytes, W, H, 8, W, gray, (CGBitmapInfo)kCGImageAlphaNone);
        CGColorSpaceRelease(gray);
        if (!cg) { CFRelease(line); return 0; }
        CGContextSetGrayFillColor(cg, 1.0, 1.0);
        CGContextSetShouldSmoothFonts(cg, false);
        CGContextSetTextPosition(cg, (W - adv) * 0.5, (H - (ascent + descent)) * 0.5 + descent);
        CTLineDraw(line, cg);
        CGContextRelease(cg);
        CFRelease(line);
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm width:W height:H mipmapped:YES];
        d.usage = MTLTextureUsageShaderRead;
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> t = [e->device newTextureWithDescriptor:d];
        if (!t) return 0;
        [t replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:bits.bytes bytesPerRow:W];
        if (t.mipmapLevelCount > 1) {
            id<MTLCommandBuffer> cb = [e->queue commandBuffer];
            id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
            [b generateMipmapsForTexture:t];
            [b endEncoding];
            [cb commit];
        }
        e->text[slot] = t;
        *w_out = (float)W;
        *h_out = (float)H;
        return 1;
    }
}

static void dispatch2d(id<MTLComputeCommandEncoder> enc, id<MTLComputePipelineState> ps, uint32_t w, uint32_t h) {
    NSUInteger tw = ps.threadExecutionWidth;
    NSUInteger th = ps.maxTotalThreadsPerThreadgroup / tw;
    if (th > 16) th = 16;
    [enc dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(tw, th, 1)];
}

static void dispatch_tiled16(id<MTLComputeCommandEncoder> enc, uint32_t w, uint32_t h) {
    [enc dispatchThreadgroups:MTLSizeMake((w + 15) / 16, (h + 15) / 16, 1)
        threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
}

static double now_ms(void) {
    return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6;
}

// Opens the encoder of `pass`, sampling the GPU clock at its start and end. A pass is exactly one
// encoder: a sample pair split over two encoders makes the whole command buffer fail.
static id<MTLComputeCommandEncoder> begin_pass(PbEngine *e, id<MTLCommandBuffer> cb, int pass, uint32_t cslot) {
    e->pass_mask[cslot] |= 1u << pass;
    if (!e->counters) return [cb computeCommandEncoder];
    NSUInteger base = (NSUInteger)cslot * PB_PASS_COUNT * 2;
    MTLComputePassDescriptor *pd = [MTLComputePassDescriptor computePassDescriptor];
    pd.sampleBufferAttachments[0].sampleBuffer = e->counters;
    pd.sampleBufferAttachments[0].startOfEncoderSampleIndex = base + (NSUInteger)(pass * 2);
    pd.sampleBufferAttachments[0].endOfEncoderSampleIndex = base + (NSUInteger)(pass * 2 + 1);
    return [cb computeCommandEncoderWithDescriptor:pd];
}

static void update_timings(PbEngine *e, id<MTLCommandBuffer> cb, uint32_t cslot) {
    double total = (cb.GPUEndTime - cb.GPUStartTime) * 1000.0;
    e->total_gpu_ms = total > 0.0 ? total : 0.0;
    for (int i = 0; i < PB_PASS_COUNT; i++) e->pass_ms[i] = 0.0;
    if (!e->counters) return;
    NSUInteger base = (NSUInteger)cslot * PB_PASS_COUNT * 2;
    NSData *raw = [e->counters resolveCounterRange:NSMakeRange(base, PB_PASS_COUNT * 2)];
    if (!raw || raw.length < PB_PASS_COUNT * 2 * sizeof(MTLCounterResultTimestamp)) return;
    const MTLCounterResultTimestamp *ts = (const MTLCounterResultTimestamp *)raw.bytes;
    // Apple GPU timestamps are nanoseconds: report each pass as measured, never rescaled
    for (int i = 0; i < PB_PASS_COUNT; i++) {
        uint64_t a = ts[i * 2].timestamp, b = ts[i * 2 + 1].timestamp;
        if (!(e->pass_mask[cslot] & (1u << i)) || a == MTLCounterErrorValue || b == MTLCounterErrorValue || b < a) continue;
        e->pass_ms[i] = (double)(b - a) / 1e6;
    }
}

// Which simulation slot serves `key`: the one already running it, else the least recently used.
static int sim_slot_for(PbEngine *e, uint64_t key) {
    int lru = 0;
    for (int i = 0; i < PB_SIM_SLOTS; i++) {
        if (e->sim[i].valid && e->sim[i].key == key) return i;
        if (!e->sim[i].valid) lru = i;
        else if (e->sim[lru].valid && e->sim[i].tick < e->sim[lru].tick) lru = i;
    }
    return lru;
}

// Advances a deterministic Class B simulation and returns the texture holding the bit-exact state
// of `u->local_frame`, replaying at most PB_CKPT_STRIDE - 1 steps from the nearest checkpoint.
// Only a `timed` replay is reported as the SIM pass (one per frame: A's, else B's).
static id<MTLTexture> advance_class_b(PbEngine *e, id<MTLCommandBuffer> cb, const FrameU *u, uint32_t cslot, bool timed) {
    uint64_t key = sim_key_of(u);
    int slot = sim_slot_for(e, key);
    if (!ensure_sim_targets(e, slot)) return nil;
    PbSimMeta *m = &e->sim[slot];
    uint32_t target = u->local_frame, fps = u->fps ? u->fps : 60;
    bool live = m->valid && m->key == key;
    m->tick = ++e->sim_lru_clock;
    if (live && m->frame == target) return e->sim_a[slot];

    bool resume = live && m->frame < target;
    uint32_t start = resume ? m->frame + 1 : 0;

    // A checkpoint closer to `target` wins (and is required when scrubbing backward)
    int best = -1;
    for (int i = 0; i < PB_CKPT_SLOTS; i++) {
        PbCkptMeta *c = &e->ckpt_meta[i];
        if (c->valid && c->key == key && c->frame <= target && (best < 0 || c->frame > e->ckpt_meta[best].frame)) best = i;
    }
    if (best >= 0 && (!resume || e->ckpt_meta[best].frame > m->frame)) {
        blit_tex(cb, e->ckpt_tex[best], e->sim_a[slot]);
        e->ckpt_meta[best].lru_tick = ++e->sim_lru_clock;
        start = e->ckpt_meta[best].frame + 1;
    }

    id<MTLComputePipelineState> ps = u->gen_kind == PB_GEN_LAMINAR ? e->p.sim_laminar_step : e->p.sim_venation_step;
    FrameU su = *u;
    su.sim_width = (float)e->sim_w;
    su.sim_height = (float)e->sim_h;
    // One serial encoder for the whole replay: each dispatch sees the previous one's writes
    id<MTLComputeCommandEncoder> enc = nil;
    if (start <= target) enc = timed ? begin_pass(e, cb, PB_PASS_SIM, cslot) : [cb computeCommandEncoder];
    for (uint32_t s = start; s <= target; s++) {
        su.t = (float)s / (float)fps;
        su.dt = 1.0f / (float)fps;
        su.frame = s;
        su.local_frame = s;
        uint32_t is_init = s == 0u;
        [enc setComputePipelineState:ps];
        [enc setBytes:&su length:sizeof su atIndex:0];
        [enc setBuffer:e->segs[cslot] offset:u->seg_first * sizeof(SegInst) atIndex:1];
        [enc setBytes:&is_init length:4 atIndex:2];
        [enc setTexture:e->sim_a[slot] atIndex:0];
        [enc setTexture:e->sim_b[slot] atIndex:1];
        if (u->gen_kind == PB_GEN_VENATION) dispatch_tiled16(enc, e->sim_w, e->sim_h);
        else dispatch2d(enc, ps, e->sim_w, e->sim_h);
        id<MTLTexture> tmp = e->sim_a[slot];
        e->sim_a[slot] = e->sim_b[slot];
        e->sim_b[slot] = tmp;
        if (s % PB_CKPT_STRIDE == 0u) save_ckpt(e, enc, slot, key, s);
    }
    [enc endEncoding];
    m->key = key;
    m->frame = target;
    m->valid = true;
    return e->sim_a[slot];
}

// Encodes one shot's generator into the G-buffer `g`.
static void encode_generator(PbEngine *e, id<MTLComputeCommandEncoder> enc, const FrameU *u, uint32_t cslot,
                             const FieldInst *fields, id<MTLTexture> sim, id<MTLTexture> __strong *g) {
    id<MTLComputePipelineState> ps = e->p.gen[u->gen_kind];
    [enc setComputePipelineState:ps];
    [enc setBytes:u length:sizeof *u atIndex:0];
    [enc setBuffer:e->cells[cslot] offset:u->cell_first * sizeof(CellInst) atIndex:1];
    [enc setBuffer:e->segs[cslot] offset:u->seg_first * sizeof(SegInst) atIndex:2];
    [enc setBytes:fields + u->field_first length:(PB_MAX_FIELDS / 2) * sizeof(FieldInst) atIndex:3];
    for (int i = 0; i < 4; i++) [enc setTexture:g[i] atIndex:i];
    if (sim) [enc setTexture:sim atIndex:4];
    if (u->gen_kind == PB_GEN_CELLS || u->gen_kind == PB_GEN_FERN || u->gen_kind == PB_GEN_VENATION) dispatch_tiled16(enc, e->width, e->height);
    else dispatch2d(enc, ps, e->width, e->height);
}

static bool frame_ok(const PbFrame *f) {
    if (f->cell_n > PB_MAX_CELLS || f->seg_n > PB_MAX_SEGS || f->part_n > PB_MAX_PARTS) return false;
    if (f->field_n > PB_MAX_FIELDS || f->overlay_n > PB_MAX_OVERLAYS) return false;
    const FrameU *us[2] = { &f->u, &f->ub };
    for (int i = 0; i < 2; i++) {
        const FrameU *u = us[i];
        if (u->gen_kind >= PB_GEN_COUNT || u->lut_a >= PB_MAX_LUTS || u->lut_b >= PB_MAX_LUTS) return false;
        if ((size_t)u->cell_first + u->cell_count > f->cell_n || (size_t)u->seg_first + u->seg_count > f->seg_n) return false;
        if (u->field_count > PB_MAX_FIELDS / 2 || (size_t)u->field_first + u->field_count > f->field_n) return false;
    }
    return f->u.part_count == f->part_n && f->u.overlay_count == f->overlay_n;
}

// True when `cb` completed. Otherwise records why, and forgets every simulation state and
// checkpoint: they may have been written by the failed work.
static bool finished_ok(PbEngine *e, id<MTLCommandBuffer> cb) {
    if (cb.status == MTLCommandBufferStatusCompleted) return true;
    snprintf(e->last_error, sizeof e->last_error, "GPU command buffer failed: %s", cb.error.localizedDescription.UTF8String ?: "unknown error");
    for (int i = 0; i < PB_SIM_SLOTS; i++) e->sim[i].valid = false;
    for (int i = 0; i < PB_CKPT_SLOTS; i++) e->ckpt_meta[i].valid = false;
    return false;
}

static id<MTLCommandBuffer> encode_frame(PbEngine *e, const PbFrame *f, int blit_slot) {
    if (!frame_ok(f) || !e->blue || !e->lut[f->u.lut_a] || !e->lut[f->u.lut_b]) return nil;
    uint32_t cslot = (blit_slot >= 0) ? (uint32_t)(blit_slot % PB_READBACK_SLOTS) : 0u;
    if (f->cell_n) memcpy(e->cells[cslot].contents, f->cells, f->cell_n * sizeof(CellInst));
    if (f->seg_n) memcpy(e->segs[cslot].contents, f->segs, f->seg_n * sizeof(SegInst));
    if (f->part_n) memcpy(e->parts[cslot].contents, f->parts, f->part_n * sizeof(CellInst));
    // one extra layer of zeroes, so binding from `field_first` never reads past the array
    FieldInst fields[PB_MAX_FIELDS + PB_MAX_FIELDS / 2] = {0};
    if (f->field_n) memcpy(fields, f->fields, f->field_n * sizeof(FieldInst));

    FrameU u = f->u, ub = f->ub;
    bool blending = u.trans_kind != 0u;
    if (blending) { if (!ensure_layer_b(e)) return nil; } else release_layer_b(e);

    uint32_t W = e->width, H = e->height;
    uint32_t hw = (uint32_t)e->dof_in.width, hh = (uint32_t)e->dof_in.height;
    uint32_t qw = (uint32_t)e->hal_a.width, qh = (uint32_t)e->hal_a.height;
    uint32_t ew = (uint32_t)e->hal_8a.width, eh = (uint32_t)e->hal_8a.height;

    e->pass_mask[cslot] = 0;
    id<MTLCommandBuffer> cb = [e->queue commandBuffer];

    // Shot A: simulation replay if any, then generator -> g[0..3]
    id<MTLTexture> sim = nil;
    if (u.gen_kind == PB_GEN_LAMINAR || u.gen_kind == PB_GEN_VENATION) {
        if (!(sim = advance_class_b(e, cb, &u, cslot, true))) return nil;
        u.sim_width = (float)e->sim_w;
        u.sim_height = (float)e->sim_h;
    }
    {
        id<MTLComputeCommandEncoder> enc = begin_pass(e, cb, PB_PASS_GEN, cslot);
        encode_generator(e, enc, &u, cslot, fields, sim, e->g);
        [enc endEncoding];
    }

    // Shot B into the second G-buffer, then an in-place merge of B into A
    if (blending) {
        sim = nil;
        if (ub.gen_kind == PB_GEN_LAMINAR || ub.gen_kind == PB_GEN_VENATION) {
            bool a_simulates = (e->pass_mask[cslot] & (1u << PB_PASS_SIM)) != 0;
            if (!(sim = advance_class_b(e, cb, &ub, cslot, !a_simulates))) return nil;
            ub.sim_width = (float)e->sim_w;
            ub.sim_height = (float)e->sim_h;
        }
        id<MTLComputeCommandEncoder> enc = begin_pass(e, cb, PB_PASS_BLEND, cslot);
        encode_generator(e, enc, &ub, cslot, fields, sim, e->gb);
        [enc setComputePipelineState:e->p.gbuffer_blend];
        [enc setBytes:&u length:sizeof u atIndex:0];
        [enc setBuffer:e->parts[cslot] offset:0 atIndex:1];
        for (int i = 0; i < 4; i++) {
            [enc setTexture:e->g[i] atIndex:i];
            [enc setTexture:e->gb[i] atIndex:4 + i];
        }
        [enc setTexture:e->g3m atIndex:8];
        [enc setTexture:e->mask atIndex:9];
        dispatch_tiled16(enc, W, H);
        [enc endEncoding];
    }
    id<MTLTexture> velocity = blending ? e->g3m : e->g[3];

    // Pass 1: Optics v2 (quarter-res smooth OPD/density pyramid + Bright/Phase/Dark/DIC)
    {
        id<MTLComputeCommandEncoder> enc = begin_pass(e, cb, PB_PASS_OPTICS, cslot);
        [enc setComputePipelineState:e->p.opd_down];
        [enc setBytes:&u length:sizeof u atIndex:0];
        [enc setTexture:e->g[0] atIndex:0];
        [enc setTexture:e->g[1] atIndex:1];
        [enc setTexture:e->opd_a atIndex:2];
        dispatch2d(enc, e->p.opd_down, qw, qh);

        [enc setComputePipelineState:e->p.opd_blur];
        int32_t dx[2] = {1, 0}, dy[2] = {0, 1};
        for (int it = 0; it < 2; it++) {
            [enc setBytes:dx length:8 atIndex:1];
            [enc setTexture:e->opd_a atIndex:0];
            [enc setTexture:e->opd_b atIndex:1];
            dispatch2d(enc, e->p.opd_blur, qw, qh);
            [enc setBytes:dy length:8 atIndex:1];
            [enc setTexture:e->opd_b atIndex:0];
            [enc setTexture:e->opd_a atIndex:1];
            dispatch2d(enc, e->p.opd_blur, qw, qh);
        }

        [enc setComputePipelineState:e->p.optics];
        [enc setBytes:&u length:sizeof u atIndex:0];
        [enc setTexture:e->g[0] atIndex:0];
        [enc setTexture:e->g[1] atIndex:1];
        [enc setTexture:e->g[2] atIndex:2];
        [enc setTexture:e->opd_a atIndex:3];
        [enc setTexture:e->scene atIndex:4];
        [enc setTexture:blending ? e->mask : e->opd_a atIndex:5];
        dispatch2d(enc, e->p.optics, W, H);
        [enc endEncoding];
    }

    // Pass 2: Half-res Bi-Field DoF (near/far + cat-eye bokeh) + g3 Vector Motion Blur composite
    {
        id<MTLComputeCommandEncoder> enc = begin_pass(e, cb, PB_PASS_DOF, cslot);
        [enc setComputePipelineState:e->p.dof_pre];
        [enc setBytes:&u length:sizeof u atIndex:0];
        [enc setTexture:e->scene atIndex:0];
        [enc setTexture:e->dof_in atIndex:1];
        dispatch2d(enc, e->p.dof_pre, hw, hh);

        [enc setComputePipelineState:e->p.dof_blur];
        [enc setBytes:&u length:sizeof u atIndex:0];
        [enc setTexture:e->dof_in atIndex:0];
        [enc setTexture:e->dof_near atIndex:1];
        [enc setTexture:e->dof_far atIndex:2];
        dispatch2d(enc, e->p.dof_blur, hw, hh);

        [enc setComputePipelineState:e->p.dof_comp];
        [enc setBytes:&u length:sizeof u atIndex:0];
        [enc setTexture:e->scene atIndex:0];
        [enc setTexture:e->dof_near atIndex:1];
        [enc setTexture:e->dof_far atIndex:2];
        [enc setTexture:velocity atIndex:3];
        [enc setTexture:e->dofc atIndex:4];
        dispatch2d(enc, e->p.dof_comp, W, H);
        [enc endEncoding];
    }

    // Pass 3: Multi-octave Halation (1/4 inner glow + 1/8 wide warm film veil)
    {
        id<MTLComputeCommandEncoder> enc = begin_pass(e, cb, PB_PASS_HAL, cslot);
        [enc setComputePipelineState:e->p.hal_down];
        [enc setBytes:&u length:sizeof u atIndex:0];
        [enc setTexture:e->dofc atIndex:0];
        [enc setTexture:e->hal_a atIndex:1];
        dispatch2d(enc, e->p.hal_down, qw, qh);

        int32_t dx[2] = {1, 0}, dy[2] = {0, 1};
        [enc setComputePipelineState:e->p.hal_blur];
        [enc setBytes:dx length:8 atIndex:1];
        [enc setTexture:e->hal_a atIndex:0];
        [enc setTexture:e->hal_b atIndex:1];
        dispatch2d(enc, e->p.hal_blur, qw, qh);
        [enc setBytes:dy length:8 atIndex:1];
        [enc setTexture:e->hal_b atIndex:0];
        [enc setTexture:e->hal_a atIndex:1];
        dispatch2d(enc, e->p.hal_blur, qw, qh);

        [enc setComputePipelineState:e->p.hal_down8];
        [enc setBytes:&u length:sizeof u atIndex:0];
        [enc setTexture:e->hal_a atIndex:0];
        [enc setTexture:e->hal_8a atIndex:1];
        dispatch2d(enc, e->p.hal_down8, ew, eh);

        [enc setComputePipelineState:e->p.hal_blur];
        for (int it = 0; it < 2; it++) {
            [enc setBytes:dx length:8 atIndex:1];
            [enc setTexture:e->hal_8a atIndex:0];
            [enc setTexture:e->hal_8b atIndex:1];
            dispatch2d(enc, e->p.hal_blur, ew, eh);
            [enc setBytes:dy length:8 atIndex:1];
            [enc setTexture:e->hal_8b atIndex:0];
            [enc setTexture:e->hal_8a atIndex:1];
            dispatch2d(enc, e->p.hal_blur, ew, eh);
        }
        [enc endEncoding];
    }

    // Pass 4: Finish (chrom_ab, 2-octave halation, ACES, LUT, vignette, blue noise, debug views)
    e->ring = (e->ring + 1) % PB_DISPLAY_RING;
    {
        id<MTLComputeCommandEncoder> enc = begin_pass(e, cb, PB_PASS_FINISH, cslot);
        [enc setComputePipelineState:e->p.finish];
        [enc setBytes:&u length:sizeof u atIndex:0];
        [enc setTexture:e->dofc atIndex:0];
        [enc setTexture:e->hal_a atIndex:1];
        [enc setTexture:e->hal_8a atIndex:2];
        [enc setTexture:e->lut[u.lut_a] atIndex:3];
        [enc setTexture:e->blue atIndex:4];
        [enc setTexture:e->g[0] atIndex:5];
        [enc setTexture:e->g[1] atIndex:6];
        [enc setTexture:e->g[2] atIndex:7];
        [enc setTexture:velocity atIndex:8];
        [enc setTexture:e->disp[e->ring] atIndex:9];
        [enc setTexture:e->exportt atIndex:10];
        [enc setTexture:e->lut[u.lut_b] atIndex:11];
        OverlayInst no_overlay = {0};
        if (f->overlay_n) [enc setBytes:f->overlays length:f->overlay_n * sizeof(OverlayInst) atIndex:1];
        else [enc setBytes:&no_overlay length:sizeof no_overlay atIndex:1];
        for (size_t i = 0; i < f->overlay_n; i++) {
            // each element's texture sits at its own index: the shader never sees film slots
            if (f->overlays[i].kind == 0u && f->overlays[i].slot < PB_MAX_TEXTS) [enc setTexture:e->text[f->overlays[i].slot] atIndex:12 + i];
        }
        dispatch2d(enc, e->p.finish, W, H);
        [enc endEncoding];
    }

    if (blit_slot >= 0) {
        id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
        [b copyFromTexture:e->exportt sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                sourceSize:MTLSizeMake(W, H, 1) toBuffer:e->readback[cslot] destinationOffset:0
       destinationBytesPerRow:(NSUInteger)W * 8u destinationBytesPerImage:(NSUInteger)W * H * 8u];
        [b endEncoding];
    }
    return cb;
}

uint64_t pb_engine_render(uint64_t h, const FrameU *u, const FrameU *ub,
                          const CellInst *cells, size_t cell_n, const SegInst *segs, size_t seg_n,
                          const CellInst *parts, size_t part_n, const FieldInst *fields, size_t field_n,
                          const OverlayInst *overlays, size_t overlay_n) {
    PbEngine *e = engine_of(h);
    if (!e || !u || !ub) return 0;
    @autoreleasepool {
        PbFrame f = { *u, *ub, cells, cell_n, segs, seg_n, parts, part_n, fields, field_n, overlays, overlay_n };
        double t0 = now_ms();
        id<MTLCommandBuffer> cb = encode_frame(e, &f, -1);
        if (!cb) {
            snprintf(e->last_error, sizeof e->last_error, "frame rejected: inconsistent inputs or missing LUT, noise or texture memory");
            return 0;
        }
        [cb commit];
        e->cpu_encode_ms = now_ms() - t0;
        [cb waitUntilCompleted];
        if (!finished_ok(e, cb)) return 0;
        update_timings(e, cb, 0);
        e->last_disp = e->ring;
        e->frames++;
        return 1;
    }
}

uint64_t pb_engine_render_async(uint64_t h, const FrameU *u, const FrameU *ub,
                          const CellInst *cells, size_t cell_n, const SegInst *segs, size_t seg_n,
                          const CellInst *parts, size_t part_n, const FieldInst *fields, size_t field_n,
                          const OverlayInst *overlays, size_t overlay_n, uint64_t slot) {
    PbEngine *e = engine_of(h);
    if (!e || !u || !ub || slot >= PB_READBACK_SLOTS) return 0;
    @autoreleasepool {
        if (e->pending_cb[slot]) {
            [e->pending_cb[slot] waitUntilCompleted];
            e->pending_cb[slot] = nil;
        }
        PbFrame f = { *u, *ub, cells, cell_n, segs, seg_n, parts, part_n, fields, field_n, overlays, overlay_n };
        double t0 = now_ms();
        id<MTLCommandBuffer> cb = encode_frame(e, &f, (int)slot);
        if (!cb) {
            snprintf(e->last_error, sizeof e->last_error, "frame rejected: inconsistent inputs or missing LUT, noise or texture memory");
            return 0;
        }
        [cb commit];
        e->cpu_encode_ms = now_ms() - t0;
        e->pending_cb[slot] = cb;
        e->last_disp = e->ring;
        e->frames++;
        return 1;
    }
}

uint64_t pb_engine_readback_rgb48_wait(uint64_t h, uint64_t slot, uint8_t *dst, size_t byte_count) {
    PbEngine *e = engine_of(h);
    if (!e || slot >= PB_READBACK_SLOTS) return 0;
    size_t W = e->width, H = e->height;
    size_t expected = W * H * 6u;
    if (byte_count != expected || !e->pending_cb[slot]) return 0;
    @autoreleasepool {
        id<MTLCommandBuffer> cb = e->pending_cb[slot];
        [cb waitUntilCompleted];
        e->pending_cb[slot] = nil;
        if (!finished_ok(e, cb)) return 0;
        update_timings(e, cb, (uint32_t)slot);
        const uint16_t *src = (const uint16_t *)e->readback[slot].contents;
        uint16_t *out = (uint16_t *)dst;
        size_t px = W * H;
        for (size_t i = 0; i < px; i++) {
            out[i * 3 + 0] = src[i * 4 + 0];
            out[i * 3 + 1] = src[i * 4 + 1];
            out[i * 3 + 2] = src[i * 4 + 2];
        }
        return (uint64_t)expected;
    }
}

uint64_t pb_engine_last_error(uint64_t h, uint8_t *dst, size_t cap) {
    PbEngine *e = engine_of(h);
    if (!e) return 0;
    size_t n = MIN(strlen(e->last_error), cap);
    memcpy(dst, e->last_error, n);
    return n;
}

uint64_t pb_engine_stats(uint64_t h, float *out, size_t n) {
    PbEngine *e = engine_of(h);
    if (!e || n < PB_PASS_COUNT + 2) return 0;
    for (int i = 0; i < PB_PASS_COUNT; i++) out[i] = (float)e->pass_ms[i];
    out[PB_PASS_COUNT] = (float)e->total_gpu_ms;
    out[PB_PASS_COUNT + 1] = (float)e->cpu_encode_ms;
    return PB_PASS_COUNT + 2;
}

uint64_t pb_engine_present(uint64_t h, uint64_t host, uint64_t slot) {
    PbEngine *e = engine_of(h);
    if (!e || host == 0) return 0;
    id<MTLTexture> t = e->disp[e->last_disp];
    return blood_mac_set_external_texture(host, slot, 0, (uint64_t)(uintptr_t)(__bridge void *)t, 3);
}

uint64_t pb_engine_readback_rgb16(uint64_t h, uint16_t *dst, size_t count) {
    PbEngine *e = engine_of(h);
    size_t W = e ? e->width : 0, H = e ? e->height : 0;
    if (!e || count != W * H * 3) return 0;
    @autoreleasepool {
        id<MTLCommandBuffer> cb = [e->queue commandBuffer];
        id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
        [b copyFromTexture:e->exportt sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                sourceSize:MTLSizeMake(W, H, 1) toBuffer:e->readback[0] destinationOffset:0
       destinationBytesPerRow:W * 8 destinationBytesPerImage:W * H * 8];
        [b endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        const uint16_t *src = (const uint16_t *)e->readback[0].contents;
        size_t px = W * H;
        for (size_t i = 0; i < px; i++) {
            dst[i * 3 + 0] = src[i * 4 + 0];
            dst[i * 3 + 1] = src[i * 4 + 1];
            dst[i * 3 + 2] = src[i * 4 + 2];
        }
        return count;
    }
}

uint64_t pb_engine_width(uint64_t h) { PbEngine *e = engine_of(h); return e ? e->width : 0; }
uint64_t pb_engine_height(uint64_t h) { PbEngine *e = engine_of(h); return e ? e->height : 0; }

uint64_t pb_process_rss(void) {
    struct mach_task_basic_info info;
    mach_msg_type_number_t n = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &n) != KERN_SUCCESS) return 0;
    return info.resident_size;
}

uint64_t pb_process_footprint(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &n) != KERN_SUCCESS) return 0;
    return info.phys_footprint;
}

uint64_t pb_gpu_allocated(uint64_t h) {
    PbEngine *e = engine_of(h);
    return e ? (uint64_t)e->device.currentAllocatedSize : 0;
}

