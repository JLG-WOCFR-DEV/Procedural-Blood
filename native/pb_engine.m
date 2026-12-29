// Procedural-Blood native Metal engine v2 (macOS / Apple Silicon).
//
// Blood owns every decision (clock, shots, optics, LUT, blue noise, hero cells, export);
// this file owns GPU resources, compiles shaders with the Blood-generated contract header,
// and executes the single-command-buffer pass graph with MTLCounterSampleBuffer GPU timings:
//
//   Pass 0 (gen):      gen_cells (16x16 tiled) | voro_field + gen_voronoi -> G-buffer (g0..g3)
//   Pass 1 (optics):   opd_down + opd_blur (1/4) -> optics (bright/phase/dark/DIC) -> scene
//   Pass 2 (dof):      dof_pre (1/2) -> dof_blur (1/2 near/far) -> dof_comp (+ g3 motion blur)
//   Pass 3 (halation): hal_down (1/4) + hal_blur + hal_down8 (1/8) + hal_blur
//   Pass 4 (finish):   chrom_ab, halation, ACES, 3D LUT, vignette, grain, debug views -> disp/export
//
// Supports:
//   - Explicit strict (MTLMathModeSafe) vs fast (MTLMathModeFast) shader compilation
//   - Atomic shader hot-reload (keeps previous valid pipelines on compile error)
//   - Double-buffered async export readback (GPU renders slot N+1 while CPU pipes slot N to FFmpeg)

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdint.h>
#include <string.h>
#include <mach/mach.h>

// pkg/ui (shell_mac.m): binds an id<MTLTexture> to external image slot `slot` of window `host`.
extern uint64_t blood_mac_set_external_texture(uint64_t host, uint64_t slot, uint64_t kind, uint64_t object, uint64_t flags);

static const char kShaderSource[] = {
#embed "../shaders/pblood.metal"
    , 0
};

enum { PB_PASS_GEN, PB_PASS_OPTICS, PB_PASS_DOF, PB_PASS_HAL, PB_PASS_FINISH, PB_PASS_COUNT };
enum {
    PB_DISPLAY_RING = 3,
    PB_READBACK_SLOTS = 2,
    PB_MAX_ENGINES = 4,
    PB_MAX_CELLS = 64,
    PB_UNIFORM_BYTES = 176,
    PB_CELL_BYTES = 32
};

typedef struct {
    id<MTLComputePipelineState> gen[2];
    id<MTLComputePipelineState> voro_field;
    id<MTLComputePipelineState> opd_down, opd_blur, optics;
    id<MTLComputePipelineState> dof_pre, dof_blur, dof_comp;
    id<MTLComputePipelineState> hal_down, hal_down8, hal_blur;
    id<MTLComputePipelineState> finish;
} PbPipelines;

@interface PbEngine : NSObject {
@public
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    id<MTLCounterSampleBuffer> counters;
    PbPipelines p;
    id<MTLTexture> g[4];
    id<MTLTexture> field;
    id<MTLTexture> opd_a, opd_b;
    id<MTLTexture> scene;
    id<MTLTexture> dof_in, dof_near, dof_far, dofc;
    id<MTLTexture> hal_a, hal_b, hal_8a, hal_8b;
    id<MTLTexture> exportt;
    id<MTLTexture> disp[PB_DISPLAY_RING];
    id<MTLTexture> lut, blue;
    id<MTLBuffer> cells[PB_READBACK_SLOTS];
    id<MTLBuffer> readback[PB_READBACK_SLOTS];
    id<MTLCommandBuffer> pending_cb[PB_READBACK_SLOTS];
    uint32_t width, height, ring;
    uint32_t last_disp;
    double pass_ms[PB_PASS_COUNT];
    double total_gpu_ms;
    double cpu_encode_ms;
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
    if (!(tmp.gen[0] = make_pipe(dev, lib, @"gen_cells", err))) return false;
    if (!(tmp.gen[1] = make_pipe(dev, lib, @"gen_voronoi", err))) return false;
    if (!(tmp.voro_field = make_pipe(dev, lib, @"voro_field", err))) return false;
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
    e->field = make_tex(d, MTLPixelFormatRG32Float, w, h, rw, MTLStorageModePrivate);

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
        e->cells[i] = [d newBufferWithLength:PB_MAX_CELLS * PB_CELL_BYTES options:MTLResourceStorageModeShared];
        e->readback[i] = [d newBufferWithLength:(NSUInteger)w * h * 8u options:MTLResourceStorageModeShared];
    }
    e->width = w;
    e->height = h;
    bool ok = e->field && e->g[0] && e->g[1] && e->g[2] && e->g[3]
        && e->opd_a && e->opd_b && e->scene
        && e->dof_in && e->dof_near && e->dof_far && e->dofc
        && e->hal_a && e->hal_b && e->hal_8a && e->hal_8b && e->exportt;
    for (int i = 0; i < PB_DISPLAY_RING; i++) ok = ok && e->disp[i];
    for (int i = 0; i < PB_READBACK_SLOTS; i++) ok = ok && e->cells[i] && e->readback[i];
    return ok;
}

uint64_t pb_engine_create(uint64_t w, uint64_t h, const uint8_t *header, size_t header_len,
                          const uint8_t *source, size_t source_len, uint64_t strict,
                          uint8_t *err, size_t err_cap, uint64_t *err_len) {
    *err_len = 0;
    if (w == 0 || h == 0 || w > 8192 || h > 8192) { copy_err(err, err_cap, @"invalid size", err_len); return 0; }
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

uint64_t pb_engine_set_lut(uint64_t h, const float *rgb, size_t count, uint64_t n) {
    PbEngine *e = engine_of(h);
    if (!e || n < 2 || n > 128 || count != n * n * n * 3) return 0;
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
        e->lut = t;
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

static id<MTLComputeCommandEncoder> begin_pass(PbEngine *e, id<MTLCommandBuffer> cb, int pass, uint32_t cslot) {
    if (e->counters) {
        NSUInteger base = (NSUInteger)cslot * PB_PASS_COUNT * 2;
        MTLComputePassDescriptor *pd = [MTLComputePassDescriptor computePassDescriptor];
        pd.sampleBufferAttachments[0].sampleBuffer = e->counters;
        pd.sampleBufferAttachments[0].startOfEncoderSampleIndex = base + (NSUInteger)(pass * 2);
        pd.sampleBufferAttachments[0].endOfEncoderSampleIndex = base + (NSUInteger)(pass * 2 + 1);
        return [cb computeCommandEncoderWithDescriptor:pd];
    }
    return [cb computeCommandEncoder];
}

static void update_timings(PbEngine *e, id<MTLCommandBuffer> cb, uint32_t cslot) {
    double total = (cb.GPUEndTime - cb.GPUStartTime) * 1000.0;
    if (total < 0.0) total = 0.0;
    e->total_gpu_ms = total;
    if (!e->counters) {
        for (int i = 0; i < PB_PASS_COUNT; i++) e->pass_ms[i] = 0.0;
        return;
    }
    NSUInteger base = (NSUInteger)cslot * PB_PASS_COUNT * 2;
    NSData *raw = [e->counters resolveCounterRange:NSMakeRange(base, PB_PASS_COUNT * 2)];
    if (!raw || raw.length < PB_PASS_COUNT * 2 * sizeof(MTLCounterResultTimestamp)) return;
    const MTLCounterResultTimestamp *ts = (const MTLCounterResultTimestamp *)raw.bytes;
    double raw_d[PB_PASS_COUNT];
    double sum_d = 0.0;
    bool valid = true;
    for (int i = 0; i < PB_PASS_COUNT; i++) {
        uint64_t a = ts[i * 2].timestamp;
        uint64_t b = ts[i * 2 + 1].timestamp;
        if (a == MTLCounterErrorValue || b == MTLCounterErrorValue || b < a) { valid = false; break; }
        raw_d[i] = (double)(b - a);
        sum_d += raw_d[i];
    }
    if (valid && sum_d > 0.0) {
        double scale = total / sum_d;
        for (int i = 0; i < PB_PASS_COUNT; i++) e->pass_ms[i] = raw_d[i] * scale;
    }
}

// Encodes the full 5-pass graph into one single MTLCommandBuffer.
// When `blit_slot >= 0`, appends a GPU->shared blit of `exportt` into `readback[blit_slot]`.
static id<MTLCommandBuffer> encode_frame(PbEngine *e, const uint8_t *u, const uint8_t *cells,
                                         size_t cell_count, int blit_slot) {
    uint32_t cslot = (blit_slot >= 0) ? (uint32_t)(blit_slot % PB_READBACK_SLOTS) : 0u;
    size_t u_len = PB_UNIFORM_BYTES;
    size_t cells_len = cell_count * PB_CELL_BYTES;
    if (cells_len) memcpy(e->cells[cslot].contents, cells, cells_len);

    uint32_t gen_kind = 0;
    memcpy(&gen_kind, u + 36, 4);
    uint32_t W = e->width, H = e->height;
    uint32_t hw = (uint32_t)e->dof_in.width, hh = (uint32_t)e->dof_in.height;
    uint32_t qw = (uint32_t)e->hal_a.width, qh = (uint32_t)e->hal_a.height;
    uint32_t ew = (uint32_t)e->hal_8a.width, eh = (uint32_t)e->hal_8a.height;

    id<MTLCommandBuffer> cb = [e->queue commandBuffer];

    // Pass 0: Generator -> G-buffer (g0..g3)
    {
        id<MTLComputeCommandEncoder> enc = begin_pass(e, cb, PB_PASS_GEN, cslot);
        if (gen_kind == 1) {
            [enc setComputePipelineState:e->p.voro_field];
            [enc setBytes:u length:u_len atIndex:0];
            [enc setTexture:e->field atIndex:0];
            dispatch2d(enc, e->p.voro_field, W, H);

            [enc setComputePipelineState:e->p.gen[1]];
            [enc setBytes:u length:u_len atIndex:0];
            [enc setBuffer:e->cells[cslot] offset:0 atIndex:1];
            for (int i = 0; i < 4; i++) [enc setTexture:e->g[i] atIndex:i];
            [enc setTexture:e->field atIndex:4];
            dispatch2d(enc, e->p.gen[1], W, H);
        } else {
            [enc setComputePipelineState:e->p.gen[0]];
            [enc setBytes:u length:u_len atIndex:0];
            [enc setBuffer:e->cells[cslot] offset:0 atIndex:1];
            for (int i = 0; i < 4; i++) [enc setTexture:e->g[i] atIndex:i];
            dispatch_tiled16(enc, W, H);
        }
        [enc endEncoding];
    }

    // Pass 1: Optics v2 (quarter-res smooth OPD/density pyramid + Bright/Phase/Dark/DIC)
    {
        id<MTLComputeCommandEncoder> enc = begin_pass(e, cb, PB_PASS_OPTICS, cslot);
        [enc setComputePipelineState:e->p.opd_down];
        [enc setBytes:u length:u_len atIndex:0];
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
        [enc setBytes:u length:u_len atIndex:0];
        [enc setTexture:e->g[0] atIndex:0];
        [enc setTexture:e->g[1] atIndex:1];
        [enc setTexture:e->g[2] atIndex:2];
        [enc setTexture:e->opd_a atIndex:3];
        [enc setTexture:e->scene atIndex:4];
        dispatch2d(enc, e->p.optics, W, H);
        [enc endEncoding];
    }

    // Pass 2: Half-res Bi-Field DoF (near/far + cat-eye bokeh) + g3 Vector Motion Blur composite
    {
        id<MTLComputeCommandEncoder> enc = begin_pass(e, cb, PB_PASS_DOF, cslot);
        [enc setComputePipelineState:e->p.dof_pre];
        [enc setBytes:u length:u_len atIndex:0];
        [enc setTexture:e->scene atIndex:0];
        [enc setTexture:e->dof_in atIndex:1];
        dispatch2d(enc, e->p.dof_pre, hw, hh);

        [enc setComputePipelineState:e->p.dof_blur];
        [enc setBytes:u length:u_len atIndex:0];
        [enc setTexture:e->dof_in atIndex:0];
        [enc setTexture:e->dof_near atIndex:1];
        [enc setTexture:e->dof_far atIndex:2];
        dispatch2d(enc, e->p.dof_blur, hw, hh);

        [enc setComputePipelineState:e->p.dof_comp];
        [enc setBytes:u length:u_len atIndex:0];
        [enc setTexture:e->scene atIndex:0];
        [enc setTexture:e->dof_near atIndex:1];
        [enc setTexture:e->dof_far atIndex:2];
        [enc setTexture:e->g[3] atIndex:3];
        [enc setTexture:e->dofc atIndex:4];
        dispatch2d(enc, e->p.dof_comp, W, H);
        [enc endEncoding];
    }

    // Pass 3: Multi-octave Halation (1/4 inner glow + 1/8 wide warm film veil)
    {
        id<MTLComputeCommandEncoder> enc = begin_pass(e, cb, PB_PASS_HAL, cslot);
        [enc setComputePipelineState:e->p.hal_down];
        [enc setBytes:u length:u_len atIndex:0];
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
        [enc setBytes:u length:u_len atIndex:0];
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
        [enc setBytes:u length:u_len atIndex:0];
        [enc setTexture:e->dofc atIndex:0];
        [enc setTexture:e->hal_a atIndex:1];
        [enc setTexture:e->hal_8a atIndex:2];
        [enc setTexture:e->lut atIndex:3];
        [enc setTexture:e->blue atIndex:4];
        [enc setTexture:e->g[0] atIndex:5];
        [enc setTexture:e->g[1] atIndex:6];
        [enc setTexture:e->g[2] atIndex:7];
        [enc setTexture:e->g[3] atIndex:8];
        [enc setTexture:e->disp[e->ring] atIndex:9];
        [enc setTexture:e->exportt atIndex:10];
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

uint64_t pb_engine_render(uint64_t h, const uint8_t *u, const uint8_t *cells, size_t cell_count) {
    PbEngine *e = engine_of(h);
    if (!e || !u || !e->lut || !e->blue || cell_count > PB_MAX_CELLS) return 0;
    @autoreleasepool {
        double t0 = now_ms();
        id<MTLCommandBuffer> cb = encode_frame(e, u, cells, cell_count, -1);
        [cb commit];
        e->cpu_encode_ms = now_ms() - t0;
        [cb waitUntilCompleted];
        if (cb.status != MTLCommandBufferStatusCompleted) return 0;
        update_timings(e, cb, 0);
        e->last_disp = e->ring;
        e->frames++;
        return 1;
    }
}

uint64_t pb_engine_render_async(uint64_t h, const uint8_t *u, const uint8_t *cells, size_t cell_count, uint64_t slot) {
    PbEngine *e = engine_of(h);
    if (!e || !u || !e->lut || !e->blue || cell_count > PB_MAX_CELLS || slot >= PB_READBACK_SLOTS) return 0;
    @autoreleasepool {
        if (e->pending_cb[slot]) {
            [e->pending_cb[slot] waitUntilCompleted];
            e->pending_cb[slot] = nil;
        }
        double t0 = now_ms();
        id<MTLCommandBuffer> cb = encode_frame(e, u, cells, cell_count, (int)slot);
        [cb commit];
        e->cpu_encode_ms = now_ms() - t0;
        e->pending_cb[slot] = cb;
        e->last_disp = e->ring;
        e->frames++;
        return 1;
    }
}

// Waits for async readback `slot` and packs RGBA16Unorm -> RGB48LE bytes (`w * h * 6`) for FFmpeg.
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
        if (cb.status != MTLCommandBufferStatusCompleted) return 0;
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

uint64_t pb_engine_stats(uint64_t h, float *out, size_t n) {
    PbEngine *e = engine_of(h);
    if (!e || n < 7) return 0;
    for (int i = 0; i < PB_PASS_COUNT; i++) out[i] = (float)e->pass_ms[i];
    out[5] = (float)e->total_gpu_ms;
    out[6] = (float)e->cpu_encode_ms;
    return 7;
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

uint64_t pb_probe_cells(const uint8_t *cells, size_t count) {
    (void)cells;
    return (uint64_t)count;
}
