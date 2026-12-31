// Procedural-Blood native Metal engine v4 (macOS / Apple Silicon).
//
// `generated/contract.h` holds the C side of `core/contract.blood` (run `pblood header` after
// editing it): no field offset is written by hand here.
//
// Supports all 7 organic generators:
//   0: gen_cells    (Class A, 16x16 tiled translucent cells + hero mitosis)
//   1: gen_laminar  (Class B, curl-noise advection + ping-pong HDR feedback + checkpoints)
//   2: gen_voronoi  (Class A, 3D volumetric trabecular Voronoi F2-F1 + GGX grazing light)
//   3: gen_vogel    (Class A, O(1) Fibonacci-lattice Vogel phyllotaxis -> double-spiral vortex)
//   4: gen_fern     (Class A, 16x16 tiled clothoid/L-system fern crozier + backlit trichomes)
//   5: gen_venation (Class B, Space Colonization vascular skeleton + advected trail + checkpoints)
//   6: gen_physarum (Class B, 2^18 agents + integer-atomic deposits + checkpoints)
//
// Transitions: shot B renders into a second G-buffer, `gbuffer_blend` merges it into the first in
// place, and the optical chain then runs once on the result. The second G-buffer exists only while
// transitions are being rendered.
//
// Extra layers of a shot: each renders into the next G-buffer and `layer_merge` folds it into its
// shot before any transition. Shot B's layers need a third G-buffer, kept only while they do.
//
// Class B deterministic scrubbing:
//   Maintains lazy-allocated ping-pong pairs (1080 lines whatever the output size; two, so that both sides of a
//   transition can be simulations, more only for a frame whose layers need them) and
//   8 checkpoints, taken every PB_CKPT_STRIDE (30) frames and thinned out with the distance to the
//   playhead (`ckpt_worth`). Any random or reverse frame request restores the nearest checkpoint
//   <= local_frame and deterministically replays the rest: about a third of the shot at worst. A
//   replay longer than PB_REPLAY_CHUNK steps is committed in pieces ahead of the frame, so it never
//   holds the GPU in one long command buffer.
//   The studio adds up to PB_MARKS states spread evenly over the film (`pb_engine_sim_ahead`), so that a
//   jump anywhere starts from close by. A slot of its own, the walker, runs the simulations towards
//   them between frames; frames that pass by leave them too.

// Trails (free feedback): a generator's last picture, faded and moved, under the new one. The state
// is stepped once per film frame like a simulation, but every step draws the generator again, on a
// grid of PB_TRAIL_HEIGHT lines, from inputs Blood recomposes: `pb_engine_trail_from` tells which
// steps are missing and `pb_engine_trail_steps` runs them, ahead of the frame that shows them. Any
// generator of a frame may have one: `pb_engine_trail_begin` says which it shows, and makes room for as
// many states, two at least, with PB_TRAIL_KEPT checkpoints each. The room shrinks after a while.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import <AVFoundation/AVFoundation.h>
#import <IOKit/IOKitLib.h>
#include <stdlib.h>
#include <math.h>
#include <stdint.h>
#include <string.h>
#include <mach/mach.h>
#include <sys/sysctl.h>
#include <unistd.h>

#include "generated/contract.h"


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
// What the finish pass writes (see `OUT_DISPLAY` / `OUT_LINEAR` in the shader)
enum { PB_OUT_EXPORT, PB_OUT_DISPLAY, PB_OUT_LINEAR, PB_OUT_COUNT };
// Interactive display options (PB_OUT_DISPLAY only; ignored for export and linear outputs)
enum {
    PB_DISP_ASYNC  = 1u << 0, // pipeline display frames across the ring without blocking on the new frame
    PB_DISP_HIST   = 1u << 1, // compute histogram in the same command buffer as finish
    PB_DISP_NO_DOF = 1u << 2, // skip DoF prepass and blur during interactive preview
    PB_DISP_NO_HAL = 1u << 3, // skip multi-octave halation during interactive preview
};
enum {
    PB_GEN_CELLS = 0,
    PB_GEN_LAMINAR = 1,
    PB_GEN_VORONOI = 2,
    PB_GEN_VOGEL = 3,
    PB_GEN_FERN = 4,
    PB_GEN_VENATION = 5,
    PB_GEN_PHYSARUM = 6,
    PB_GEN_GEL = 7,
    PB_GEN_COUNT = 8,
    PB_FIELD_PATH = 4, // `FieldInst.kind` of a growth front
    PB_AGENTS = 1 << 18,
    PB_PHYS_HZ = 120, // simulation steps per second of film, whatever its frame rate
    PB_DISPLAY_RING = 3,
    PB_READBACK_SLOTS = 2,
    PB_MAX_ENGINES = 4,
    PB_MAX_LAYERS = 2 * 2, // extra layers: two for each side of a transition
    PB_MAX_GENS = 2 + PB_MAX_LAYERS,
    PB_MAX_CELLS = 64 * PB_MAX_GENS,
    PB_MAX_SEGS = 512 * PB_MAX_GENS,
    PB_MAX_PARTS = 160,
    PB_LAYER_FIELDS = 4,
    PB_MAX_FIELDS = PB_LAYER_FIELDS * PB_MAX_GENS,
    PB_MAX_OVERLAYS = 16,
    PB_MAX_TEXTS = 32,
    PB_MAX_LUTS = 8,
    PB_SIM_SLOTS = PB_MAX_GENS,
    PB_B_IDLE_FRAMES = 120,
    PB_SIM_HEIGHT = 1080,
    PB_CKPT_SLOTS = 8,
    PB_CKPT_STRIDE = 30,
    PB_MARKS = 16,
    PB_PLAN_MAX = 64, // simulations of a film that can have marks
    PB_PINS = 12, // trails, and simulations, a loop can keep ready
    PB_WALKER = PB_SIM_SLOTS, // the slot after those of the frames
    PB_TRAIL_SLOTS = PB_MAX_GENS,
    PB_TRAIL_HEIGHT = 720,
    PB_TRAIL_KEPT = 3,
    PB_TRAIL_CKPTS = PB_TRAIL_KEPT * PB_TRAIL_SLOTS,
    PB_CKPT_MOST = PB_TRAIL_CKPTS > PB_CKPT_SLOTS ? PB_TRAIL_CKPTS : PB_CKPT_SLOTS,
    PB_REPLAY_CHUNK = 30 // most simulation steps in one command buffer
};

typedef struct {
    // gen[1] for the layers that have a growth front, gen[0] for the others
    id<MTLComputePipelineState> gen[2][PB_GEN_COUNT];
    id<MTLComputePipelineState> sim_laminar_step;
    id<MTLComputePipelineState> sim_venation_step;
    id<MTLComputePipelineState> sim_copy, buffer_copy;
    id<MTLComputePipelineState> phys_init, phys_clear, phys_move, phys_diffuse;
    id<MTLComputePipelineState> gbuffer_blend, layer_merge, gen_none;
    id<MTLComputePipelineState> trail_step, trail_excess, trail_show, trail_copy;
    id<MTLComputePipelineState> opd_down, opd_blur, optics;
    id<MTLComputePipelineState> dof_pre, dof_blur, dof_comp;
    id<MTLComputePipelineState> hal_down, hal_down8, hal_blur;
    id<MTLComputePipelineState> finish[PB_OUT_COUNT], histogram, show;
} PbPipelines;

typedef struct {
    uint64_t key;
    uint32_t frame;
    uint32_t head, reach; // last and furthest frames asked of this simulation
    uint64_t asked;       // engine frame that asked for `head`
    bool valid;
    uint32_t since; // trails, as in PbSimMeta
} PbCkptMeta;

// One frame as Blood hands it over: `u` for shot A and the optics, `ub` for shot B, `layers` for
// the extra layers of A (`layers_a` of them) then of B.
typedef struct {
    FrameU u, ub;
    const FrameU *layers; size_t layer_n;
    uint64_t layers_a;
    const CellInst *cells; size_t cell_n;
    const SegInst *segs; size_t seg_n;
    const CellInst *parts; size_t part_n;
    const FieldInst *fields; size_t field_n;
    const OverlayInst *overlays; size_t overlay_n;
    const TrailU *trails; size_t trail_n;
} PbFrame;

// A live Class B simulation: `a` holds the state of (`key`, `frame`).
typedef struct {
    uint64_t key, tick;
    uint32_t frame;
    uint64_t used; // last engine frame that read it
    uint32_t since; // trails: the step it was started at (`TrailU.since`)
    bool valid;
} PbSimMeta;

// A simulation of the film, and the frames of it that the film shows. `u` is its place in the list.
typedef struct {
    uint64_t key;
    uint32_t lo, hi, u;
} PbPlan;

// Where a generator finds its instances, and the size it draws at.
typedef struct {
    __unsafe_unretained id<MTLBuffer> cells, segs;
    uint32_t w, h;
} PbSource;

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
    id shown, shown_cache; // buffers handed to the window: CVPixelBufferPool, CVMetalTextureCache
    id<MTLCommandQueue> shown_queue;
    id<MTLBuffer> bins[PB_READBACK_SLOTS]; // studio histogram, one per display slot
    uint32_t hist_cache[512];
    bool hist_valid;
    uint64_t hist_frame;
    uint32_t disp_flags; // PB_DISP_* bits (applied only when output == PB_OUT_DISPLAY)
    uint32_t disp_slot;
    id<MTLCommandBuffer> disp_cb[PB_READBACK_SLOTS];
    uint32_t disp_ring[PB_READBACK_SLOTS];
    uint64_t disp_frame[PB_READBACK_SLOTS];
    bool disp_has_hist[PB_READBACK_SLOTS];
    id<MTLTexture> lut[PB_MAX_LUTS], blue, text[PB_MAX_TEXTS];
    id<MTLTexture> gb[4], g3m, mask; // second G-buffer, merged velocity, A -> B mask
    id<MTLTexture> gc[4]; // G-buffer of shot B's extra layers
    uint32_t b_idle, c_idle;
    int output; // PB_OUT_*
    id<MTLTexture> velocity; // of the last frame, merged when it was a transition
    id<MTLBuffer> cells[PB_READBACK_SLOTS];
    id<MTLBuffer> segs[PB_READBACK_SLOTS];
    id<MTLBuffer> parts[PB_READBACK_SLOTS];
    id<MTLBuffer> readback[PB_READBACK_SLOTS];
    id<MTLCommandBuffer> pending_cb[PB_READBACK_SLOTS];
    // Lazy-allocated Class B simulation state + deterministic checkpoint cache
    uint32_t sim_w, sim_h;
    id<MTLTexture> sim_a[PB_SIM_SLOTS + 1], sim_b[PB_SIM_SLOTS + 1];
    PbSimMeta sim[PB_SIM_SLOTS + 1];
    id<MTLTexture> ckpt_tex[PB_CKPT_SLOTS];
    PbCkptMeta ckpt_meta[PB_CKPT_SLOTS];
    // Physarum only: agents of each live simulation and checkpoint, and the deposit grid
    id<MTLBuffer> agents[PB_SIM_SLOTS + 1], ckpt_agents[PB_CKPT_SLOTS], deposit;
    uint64_t sim_lru_clock, sim_frame; // counts encoded frames
    int sim_slots; // live simulations allowed: two, or what the frame needs
    // Marks: every `mark_stride` frames of the simulations in `plan`. Empty but in the studio.
    // Pins follow them in the same arrays: see `pb_engine_pin`.
    id<MTLTexture> mark_tex[PB_MARKS + PB_PINS];
    id<MTLBuffer> mark_agents[PB_MARKS + PB_PINS];
    PbCkptMeta mark_meta[PB_MARKS + PB_PINS];
    PbPlan plan[PB_PLAN_MAX];
    int plan_n;
    uint32_t mark_stride;
    // Trails, allocated by the first one. After a step, `trail_b` holds what the picture lacks of it.
    id<MTLTexture> trail_g[4], trail_a[PB_TRAIL_SLOTS], trail_b[PB_TRAIL_SLOTS], trail_ckpt[PB_TRAIL_CKPTS + PB_PINS];
    PbSimMeta trail[PB_TRAIL_SLOTS];
    PbCkptMeta trail_meta[PB_TRAIL_CKPTS + PB_PINS];
    // States the pins are for; pin i of each kind is there once its `*_meta` is valid.
    PbCkptMeta pin_trail[PB_PINS], pin_sim[PB_PINS];
    int pin_trails, pin_sims;
    uint32_t trail_w, trail_idle, trail_steps; // steps run since the last frame
    int trail_room, trail_less; // trails there is memory for, and frames that needed fewer
    uint64_t trail_clock; // counts the frames that show trails
    NSMutableArray<id<MTLCommandBuffer>> *trail_cbs; // replays not yet accounted to a frame

    uint32_t width, height, ring;
    uint32_t last_disp;
    double pass_ms[PB_PASS_COUNT];
    uint32_t pass_mask[PB_READBACK_SLOTS]; // passes that ran in the frame using this counter slot
    NSMutableArray<id<MTLCommandBuffer>> *replays[PB_READBACK_SLOTS]; // committed ahead of the frame using this slot
    uint32_t steps[PB_READBACK_SLOTS], last_steps; // simulation steps of a frame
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
    NSString *const gens[PB_GEN_COUNT] = {
        [PB_GEN_CELLS] = @"gen_cells", [PB_GEN_LAMINAR] = @"gen_laminar", [PB_GEN_VORONOI] = @"gen_voronoi", [PB_GEN_VOGEL] = @"gen_vogel",
        [PB_GEN_FERN] = @"gen_fern", [PB_GEN_VENATION] = @"gen_venation", [PB_GEN_PHYSARUM] = @"gen_physarum", [PB_GEN_GEL] = @"gen_gel",
    };
    for (int fronts = 0; fronts < 2; fronts++) {
        MTLFunctionConstantValues *fc = [[MTLFunctionConstantValues alloc] init];
        BOOL on = fronts != 0;
        [fc setConstantValue:&on type:MTLDataTypeBool atIndex:2];
        for (int i = 0; i < PB_GEN_COUNT; i++) {
            id<MTLFunction> f = [lib newFunctionWithName:gens[i] constantValues:fc error:err];
            if (!f || !(tmp.gen[fronts][i] = [dev newComputePipelineStateWithFunction:f error:err])) return false;
        }
    }
    if (!(tmp.sim_laminar_step = make_pipe(dev, lib, @"sim_laminar_step", err))) return false;
    if (!(tmp.sim_venation_step = make_pipe(dev, lib, @"sim_venation_step", err))) return false;
    if (!(tmp.phys_init = make_pipe(dev, lib, @"phys_init", err))) return false;
    if (!(tmp.phys_clear = make_pipe(dev, lib, @"phys_clear", err))) return false;
    if (!(tmp.phys_move = make_pipe(dev, lib, @"phys_move", err))) return false;
    if (!(tmp.phys_diffuse = make_pipe(dev, lib, @"phys_diffuse", err))) return false;
    if (!(tmp.buffer_copy = make_pipe(dev, lib, @"buffer_copy", err))) return false;
    if (!(tmp.sim_copy = make_pipe(dev, lib, @"sim_copy", err))) return false;
    if (!(tmp.gbuffer_blend = make_pipe(dev, lib, @"gbuffer_blend", err))) return false;
    if (!(tmp.layer_merge = make_pipe(dev, lib, @"layer_merge", err))) return false;
    if (!(tmp.gen_none = make_pipe(dev, lib, @"gen_none", err))) return false;
    if (!(tmp.trail_step = make_pipe(dev, lib, @"trail_step", err))) return false;
    if (!(tmp.trail_excess = make_pipe(dev, lib, @"trail_excess", err))) return false;
    if (!(tmp.trail_show = make_pipe(dev, lib, @"trail_show", err))) return false;
    if (!(tmp.trail_copy = make_pipe(dev, lib, @"trail_copy", err))) return false;
    if (!(tmp.opd_down = make_pipe(dev, lib, @"opd_down", err))) return false;
    if (!(tmp.opd_blur = make_pipe(dev, lib, @"opd_blur", err))) return false;
    if (!(tmp.optics = make_pipe(dev, lib, @"optics", err))) return false;
    if (!(tmp.dof_pre = make_pipe(dev, lib, @"dof_pre", err))) return false;
    if (!(tmp.dof_blur = make_pipe(dev, lib, @"dof_blur", err))) return false;
    if (!(tmp.dof_comp = make_pipe(dev, lib, @"dof_comp", err))) return false;
    if (!(tmp.hal_down = make_pipe(dev, lib, @"hal_down", err))) return false;
    if (!(tmp.hal_down8 = make_pipe(dev, lib, @"hal_down8", err))) return false;
    if (!(tmp.hal_blur = make_pipe(dev, lib, @"hal_blur", err))) return false;
    if (!(tmp.histogram = make_pipe(dev, lib, @"histogram", err))) return false;
    if (!(tmp.show = make_pipe(dev, lib, @"show", err))) return false;
    for (int i = 0; i < PB_OUT_COUNT; i++) {
        MTLFunctionConstantValues *fc = [[MTLFunctionConstantValues alloc] init];
        BOOL display = i == PB_OUT_DISPLAY, linear = i == PB_OUT_LINEAR;
        [fc setConstantValue:&display type:MTLDataTypeBool atIndex:0];
        [fc setConstantValue:&linear type:MTLDataTypeBool atIndex:1];
        id<MTLFunction> f = [lib newFunctionWithName:@"finish" constantValues:fc error:err];
        if (!f || !(tmp.finish[i] = [dev newComputePipelineStateWithFunction:f error:err])) return false;
    }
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

    for (int i = 0; i < PB_READBACK_SLOTS; i++) {
        e->cells[i] = [d newBufferWithLength:PB_MAX_CELLS * sizeof(CellInst) options:MTLResourceStorageModeShared];
        e->segs[i] = [d newBufferWithLength:PB_MAX_SEGS * sizeof(SegInst) options:MTLResourceStorageModeShared];
        e->parts[i] = [d newBufferWithLength:PB_MAX_PARTS * sizeof(CellInst) options:MTLResourceStorageModeShared];
    }
    e->width = w;
    e->height = h;
    bool ok = e->g[0] && e->g[1] && e->g[2] && e->g[3]
        && e->opd_a && e->opd_b && e->scene
        && e->dof_in && e->dof_near && e->dof_far && e->dofc
        && e->hal_a && e->hal_b && e->hal_8a && e->hal_8b;
    for (int i = 0; i < PB_READBACK_SLOTS; i++) ok = ok && e->cells[i] && e->segs[i] && e->parts[i];
    return ok;
}

// The textures and buffers of the current output only: the display ring belongs to the viewer, the
// export target and its readback buffers to exports.
static bool ensure_output(PbEngine *e, int readback_slot) {
    MTLTextureUsage rw = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    if (e->output == PB_OUT_DISPLAY) {
        for (int i = 0; i < PB_DISPLAY_RING; i++) {
            if (!e->disp[i]) e->disp[i] = make_tex(e->device, MTLPixelFormatRGBA16Float, e->width, e->height, rw, MTLStorageModePrivate);
            if (!e->disp[i]) return false;
        }
        return true;
    }
    MTLPixelFormat fmt = e->output == PB_OUT_LINEAR ? MTLPixelFormatRGBA16Float : MTLPixelFormatRGBA16Unorm;
    if (!e->exportt || e->exportt.pixelFormat != fmt) e->exportt = make_tex(e->device, fmt, e->width, e->height, rw, MTLStorageModePrivate);
    if (readback_slot >= 0 && !e->readback[readback_slot]) {
        e->readback[readback_slot] = [e->device newBufferWithLength:(NSUInteger)e->width * e->height * 8u options:MTLResourceStorageModeShared];
        if (!e->readback[readback_slot]) return false;
    }
    return e->exportt != nil;
}

static bool ensure_sim_targets(PbEngine *e, int slot) {
    MTLTextureUsage rw = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    if (!e->sim_w) {
        // The grid follows the picture's shape, never its size: a 720p proxy and a 4K master must
        // grow the same flow. A picture narrower than 16:9 looks at the middle of the 16:9 one: the
        // specimen is the same in every shape
        uint32_t sh = PB_SIM_HEIGHT;
        uint32_t sw = MAX((uint32_t)lround((double)sh * e->width / e->height / 2.0), sh * 8u / 9u) * 2u;
        sw = MAX(2u, MIN(sw, 4096u));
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

static bool ensure_agents(PbEngine *e, int slot) {
    MTLResourceOptions priv = MTLResourceStorageModePrivate;
    if (!e->deposit) e->deposit = [e->device newBufferWithLength:(NSUInteger)e->sim_w * e->sim_h * 4u options:priv];
    if (!e->agents[slot]) e->agents[slot] = [e->device newBufferWithLength:PB_AGENTS * 16u options:priv];
    bool ok = e->deposit && e->agents[slot];
    for (int i = 0; i < PB_CKPT_SLOTS; i++) {
        if (!e->ckpt_agents[i]) e->ckpt_agents[i] = [e->device newBufferWithLength:PB_AGENTS * 16u options:priv];
        ok = ok && e->ckpt_agents[i];
    }
    return ok;
}

static bool is_simulated(uint32_t gen) { return gen == PB_GEN_LAMINAR || gen == PB_GEN_VENATION || gen == PB_GEN_PHYSARUM; }

// Shot B's G-buffer, the merged velocity and the mask: allocated on the first transition frame.
static bool ensure_layer_b(PbEngine *e) {
    e->b_idle = 0;
    if (e->mask) return true;
    MTLTextureUsage rw = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    // `scene` and `dofc` are written only after the merge has consumed B: they lend their memory
    e->gb[0] = e->scene;
    e->gb[1] = e->dofc;
    for (int i = 2; i < 4; i++) {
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
    e->velocity = nil;
    e->mask = nil;
}

static bool ensure_layer_c(PbEngine *e) {
    e->c_idle = 0;
    MTLTextureUsage rw = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    for (int i = 0; i < 4; i++) {
        if (!e->gc[i]) e->gc[i] = make_tex(e->device, i == 3 ? MTLPixelFormatRG16Float : MTLPixelFormatRGBA16Float, e->width, e->height, rw, MTLStorageModePrivate);
        if (!e->gc[i]) return false;
    }
    return true;
}

static void release_layer_c(PbEngine *e) {
    if (!e->gc[0] || ++e->c_idle < PB_B_IDLE_FRAMES) return;
    for (int i = 0; i < 4; i++) e->gc[i] = nil;
}

static id<MTLTexture> make_trail(PbEngine *e) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:e->trail_w height:PB_TRAIL_HEIGHT mipmapped:NO];
    d.textureType = MTLTextureType2DArray;
    d.arrayLength = 2;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    d.storageMode = MTLStorageModePrivate;
    return [e->device newTextureWithDescriptor:d];
}

static bool ensure_trail(PbEngine *e, int slot) {
    e->trail_idle = 0;
    MTLTextureUsage rw = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    for (int i = 0; i < 4; i++) {
        if (!e->trail_g[i]) e->trail_g[i] = make_tex(e->device, i == 3 ? MTLPixelFormatRG16Float : MTLPixelFormatRGBA16Float, e->trail_w, PB_TRAIL_HEIGHT, rw, MTLStorageModePrivate);
        if (!e->trail_g[i]) return false;
    }
    if (!e->trail_a[slot]) {
        e->trail_a[slot] = make_trail(e);
        e->trail_b[slot] = make_trail(e);
        e->trail[slot].valid = false;
    }
    return e->trail_a[slot] && e->trail_b[slot];
}

static void release_trails(PbEngine *e) {
    if (!e->trail_g[0] || ++e->trail_idle < PB_B_IDLE_FRAMES) return;
    for (int i = 0; i < 4; i++) e->trail_g[i] = nil;
    for (int i = 0; i < PB_TRAIL_SLOTS; i++) { e->trail_a[i] = e->trail_b[i] = nil; e->trail[i].valid = false; }
    for (int i = 0; i < PB_TRAIL_CKPTS; i++) { e->trail_ckpt[i] = nil; e->trail_meta[i].valid = false; }
    e->trail_room = e->trail_less = 0;
}

// The state longest unused, -1 if there is none; `held` counts them.
static int oldest_trail(const PbEngine *e, int *held) {
    int oldest = -1;
    *held = 0;
    for (int i = 0; i < PB_TRAIL_SLOTS; i++) {
        if (!e->trail_a[i]) continue;
        ++*held;
        if (oldest < 0 || !e->trail[i].valid || (e->trail[oldest].valid && e->trail[i].tick < e->trail[oldest].tick)) oldest = i;
    }
    return oldest;
}

// Where a new trail goes: a place of its own while there is room, that of the oldest otherwise.
static int trail_place(const PbEngine *e) {
    int held, oldest = oldest_trail(e, &held);
    for (int i = 0; i < PB_TRAIL_SLOTS && held < MAX(e->trail_room, 2); i++) if (!e->trail_a[i]) return i;
    return oldest;
}

static void invalidate_sim_cache(PbEngine *e) {
    for (int i = 0; i < PB_TRAIL_SLOTS; i++) e->trail[i].valid = false;
    for (int i = 0; i < PB_TRAIL_CKPTS + PB_PINS; i++) e->trail_meta[i].valid = false;
    for (int i = 0; i <= PB_WALKER; i++) e->sim[i].valid = false;
    for (int i = 0; i < PB_MARKS + PB_PINS; i++) e->mark_meta[i].valid = false;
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

static void dispatch1d(id<MTLComputeCommandEncoder> enc, id<MTLComputePipelineState> ps, NSUInteger n) {
    [enc dispatchThreads:MTLSizeMake(n, 1, 1) threadsPerThreadgroup:MTLSizeMake(MIN((NSUInteger)256, ps.maxTotalThreadsPerThreadgroup), 1, 1)];
}

static void copy_buffer(PbEngine *e, id<MTLComputeCommandEncoder> enc, id<MTLBuffer> src, id<MTLBuffer> dst) {
    [enc setComputePipelineState:e->p.buffer_copy];
    [enc setBuffer:src offset:0 atIndex:0];
    [enc setBuffer:dst offset:0 atIndex:1];
    dispatch1d(enc, e->p.buffer_copy, PB_AGENTS);
}

static void swap_sim(PbEngine *e, int slot) {
    id<MTLTexture> tmp = e->sim_a[slot];
    e->sim_a[slot] = e->sim_b[slot];
    e->sim_b[slot] = tmp;
}

// One film frame of the Physarum: frame 0 inoculates the dish, the others run a fixed number of
// 1 / PB_PHYS_HZ steps. `su` already holds the simulation's size.
static void step_physarum(PbEngine *e, id<MTLComputeCommandEncoder> enc, int slot, const FrameU *su) {
    uint32_t count = PB_AGENTS;
    [enc setBytes:su length:sizeof *su atIndex:0];
    [enc setBuffer:e->agents[slot] offset:0 atIndex:1];
    [enc setBuffer:e->deposit offset:0 atIndex:3];
    if (su->local_frame == 0u) {
        [enc setBytes:&count length:4 atIndex:2];
        [enc setComputePipelineState:e->p.phys_init];
        dispatch1d(enc, e->p.phys_init, count);
        [enc setComputePipelineState:e->p.phys_clear];
        [enc setTexture:e->sim_a[slot] atIndex:0];
        dispatch2d(enc, e->p.phys_clear, e->sim_w, e->sim_h);
    }
    uint32_t steps = MAX(1u, (PB_PHYS_HZ + su->fps / 2u) / su->fps);
    for (uint32_t i = 0; i < steps; i++) {
        [enc setComputePipelineState:e->p.phys_move];
        [enc setTexture:e->sim_a[slot] atIndex:0];
        dispatch1d(enc, e->p.phys_move, count);
        [enc setComputePipelineState:e->p.phys_diffuse];
        [enc setTexture:e->sim_b[slot] atIndex:1];
        dispatch2d(enc, e->p.phys_diffuse, e->sim_w, e->sim_h);
        swap_sim(e, slot);
    }
}

// Extra simulation steps the frames served by `c` would cost without it, less for those far from
// where its simulation is being read: checkpoints end up close together near the playhead and
// sparser with distance, from the first frame on. Frames past the playhead are reached by stepping
// more often than by a jump, so they count less. So do simulations left for more recent ones: the
// studio starts a new one at every turn of a knob.
static double ckpt_worth(const PbCkptMeta *c, const PbCkptMeta *all, int n) {
    double before = -1.0, after = (double)c->reach + 1.0, f = (double)c->frame;
    for (int i = 0; i < n; i++) {
        if (!all[i].valid || all[i].key != c->key) continue;
        double g = (double)all[i].frame;
        if (g < f) before = MAX(before, g);
        if (g > f) after = MIN(after, g);
    }
    int newer = 0;
    for (int i = 0; i < n; i++) {
        bool counts = all[i].valid && all[i].asked > c->asked;
        for (int j = 0; counts && j < i; j++) counts = !(all[j].valid && all[j].key == all[i].key);
        newer += counts;
    }
    double worth = (after - f) * (f - before) / pow(fabs(f - (double)c->head) + PB_CKPT_STRIDE, 1.5) * pow(0.25, newer);
    return c->frame > c->head ? worth * 0.2 : worth;
}

// Which of the `n` places of `kept` the checkpoint `mine` takes. When all are taken, the least
// useful checkpoint of all is dropped: -1 if that is this one, or if it is there already.
static int ckpt_place(const PbCkptMeta *kept, int n, PbCkptMeta *mine) {
    PbCkptMeta all[PB_CKPT_MOST + 1];
    memcpy(all, kept, (size_t)n * sizeof *kept);
    int victim = -1;
    for (int i = 0; i < n; i++) {
        if (!all[i].valid) { if (victim < 0) victim = i; continue; }
        if (all[i].key != mine->key) continue;
        if (all[i].frame == mine->frame) return -1;
        mine->reach = MAX(mine->reach, all[i].reach);
    }
    if (victim >= 0) return victim;
    all[n] = *mine;
    double least = INFINITY;
    for (int i = 0; i <= n; i++) {
        double w = ckpt_worth(&all[i], all, n + 1);
        if (w < least) { least = w; victim = i; }
    }
    return victim == n ? -1 : victim;
}

// Offers the state of (`key`, `frame`) to the cache on the way to frame `head`.
static void save_ckpt(PbEngine *e, id<MTLComputeCommandEncoder> enc, int slot, uint64_t key, uint32_t frame, uint32_t head, bool agents) {
    PbCkptMeta mine = { .key = key, .frame = frame, .head = head, .reach = head, .asked = e->sim_frame, .valid = true };
    int victim = ckpt_place(e->ckpt_meta, PB_CKPT_SLOTS, &mine);
    if (victim < 0) return;
    [enc setComputePipelineState:e->p.sim_copy];
    [enc setTexture:e->sim_a[slot] atIndex:0];
    [enc setTexture:e->ckpt_tex[victim] atIndex:1];
    dispatch2d(enc, e->p.sim_copy, e->sim_w, e->sim_h);
    if (agents) copy_buffer(e, enc, e->agents[slot], e->ckpt_agents[victim]);
    e->ckpt_meta[victim] = mine;
}

// Marks `p` needs, `stride` frames apart: one at or before the first frame shown, then all to the last.
static uint32_t marks_of(const PbPlan *p, uint32_t stride) { return p->hi / stride - p->lo / stride + (p->lo >= stride); }

static bool mark_wanted(const PbEngine *e, uint64_t key, uint32_t frame) {
    if (!frame || !e->mark_stride || frame % e->mark_stride) return false;
    for (int i = 0; i < e->plan_n; i++) {
        const PbPlan *p = &e->plan[i];
        if (p->key == key) return frame <= p->hi && frame + e->mark_stride > p->lo;
    }
    return false;
}

// The last of `n` kept states of `key` at or before `frame`, -1 if none.
static int kept_before(const PbCkptMeta *kept, int n, uint64_t key, uint32_t frame) {
    int best = -1;
    for (int i = 0; i < n; i++) {
        if (kept[i].valid && kept[i].key == key && kept[i].frame <= frame && (best < 0 || kept[i].frame > kept[best].frame)) best = i;
    }
    return best;
}

// Copies the state in `slot` to place `place` of the marks. Without memory for it, does nothing.
static void fill_mark(PbEngine *e, id<MTLComputeCommandEncoder> enc, int slot, int place, uint64_t key, uint32_t frame, bool agents) {
    if (!e->mark_tex[place]) e->mark_tex[place] = make_tex(e->device, MTLPixelFormatRGBA16Float, e->sim_w, e->sim_h, MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite, MTLStorageModePrivate);
    if (agents && !e->mark_agents[place]) e->mark_agents[place] = [e->device newBufferWithLength:PB_AGENTS * 16u options:MTLResourceStorageModePrivate];
    if (!e->mark_tex[place] || (agents && !e->mark_agents[place])) return;
    [enc setComputePipelineState:e->p.sim_copy];
    [enc setTexture:e->sim_a[slot] atIndex:0];
    [enc setTexture:e->mark_tex[place] atIndex:1];
    dispatch2d(enc, e->p.sim_copy, e->sim_w, e->sim_h);
    if (agents) copy_buffer(e, enc, e->agents[slot], e->mark_agents[place]);
    e->mark_meta[place] = (PbCkptMeta){ .key = key, .frame = frame, .valid = true };
}

// Keeps the state of (`key`, `frame`) if the plan wants it.
static void save_mark(PbEngine *e, id<MTLComputeCommandEncoder> enc, int slot, uint64_t key, uint32_t frame, bool agents) {
    if (!mark_wanted(e, key, frame)) return;
    int at = kept_before(e->mark_meta, PB_MARKS, key, frame), place = -1;
    if (at >= 0 && e->mark_meta[at].frame == frame) return;
    for (int i = 0; i < PB_MARKS && place < 0; i++) if (!e->mark_meta[i].valid) place = i;
    if (place < 0) return;
    fill_mark(e, enc, slot, place, key, frame, agents);
}

// Keeps the state of (`key`, `frame`) if a loop starts from it.
static void pin_sim_state(PbEngine *e, id<MTLComputeCommandEncoder> enc, int slot, uint64_t key, uint32_t frame, bool agents) {
    for (int i = 0; i < e->pin_sims; i++) {
        const PbCkptMeta *want = &e->pin_sim[i];
        if (want->key == key && want->frame == frame && !e->mark_meta[PB_MARKS + i].valid) fill_mark(e, enc, slot, PB_MARKS + i, key, frame, agents);
    }
}

// The same for the state trail slot `slot` holds. One that skipped its beginning will not do.
static void pin_trail_state(PbEngine *e, id<MTLComputeCommandEncoder> enc, int slot, uint64_t key, uint32_t since, uint32_t frame) {
    if (since) return;
    for (int i = 0; i < e->pin_trails; i++) {
        const PbCkptMeta *want = &e->pin_trail[i];
        int place = PB_TRAIL_CKPTS + i;
        if (want->key != key || want->frame != frame || e->trail_meta[place].valid) continue;
        if (!e->trail_ckpt[place] && !(e->trail_ckpt[place] = make_trail(e))) continue;
        [enc setComputePipelineState:e->p.trail_copy];
        [enc setTexture:e->trail_a[slot] atIndex:0];
        [enc setTexture:e->trail_ckpt[place] atIndex:1];
        dispatch2d(enc, e->p.trail_copy, e->trail_w, PB_TRAIL_HEIGHT);
        e->trail_meta[place] = (PbCkptMeta){ .key = key, .frame = frame, .valid = true };
    }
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

static bool finish_display_slot(PbEngine *e, uint32_t slot);
static uint64_t flush_display(PbEngine *e);

uint64_t pb_engine_reload(uint64_t h, const uint8_t *header, size_t header_len,
                          const uint8_t *source, size_t source_len, uint64_t strict,
                          uint8_t *err, size_t err_cap, uint64_t *err_len) {
    *err_len = 0;
    PbEngine *e = engine_of(h);
    if (!e) { copy_err(err, err_cap, @"invalid engine", err_len); return 0; }
    @autoreleasepool {
        flush_display(e);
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
            if (e->disp_cb[i]) {
                [e->disp_cb[i] waitUntilCompleted];
                e->disp_cb[i] = nil;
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
                            uint64_t face, float tracking, float *w_out, float *h_out) {
    PbEngine *e = engine_of(h);
    if (!e || slot >= PB_MAX_TEXTS || !utf8 || !len || !(px >= 4.0f) || px > 2048.0f) return 0;
    @autoreleasepool {
        NSString *str = [[NSString alloc] initWithBytes:utf8 length:len encoding:NSUTF8StringEncoding];
        if (!str) return 0;
        // CSS-like weight -> CoreText trait in [-1, 1]
        CGFloat trait = weight <= 200 ? -0.6 : weight <= 300 ? -0.4 : weight <= 450 ? 0.0 : weight <= 600 ? 0.3 : 0.4;
        NSDictionary *attrs = @{
            (id)kCTFontFamilyNameAttribute: face == 1 ? @"Baskerville" : face == 2 ? @"Menlo" : @"Helvetica Neue",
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

static double gpu_ms(id<MTLCommandBuffer> cb) { return MAX(0.0, (cb.GPUEndTime - cb.GPUStartTime) * 1000.0); }

static void update_timings(PbEngine *e, id<MTLCommandBuffer> cb, uint32_t cslot) {
    double replay = 0.0;
    for (id<MTLCommandBuffer> r in e->replays[cslot]) replay += gpu_ms(r);
    e->total_gpu_ms = gpu_ms(cb) + replay;
    e->last_steps = e->steps[cslot];
    for (int i = 0; i < PB_PASS_COUNT; i++) e->pass_ms[i] = 0.0;
    e->pass_ms[PB_PASS_SIM] = replay;
    if (!e->counters) return;
    NSUInteger base = (NSUInteger)cslot * PB_PASS_COUNT * 2;
    NSData *raw = [e->counters resolveCounterRange:NSMakeRange(base, PB_PASS_COUNT * 2)];
    if (!raw || raw.length < PB_PASS_COUNT * 2 * sizeof(MTLCounterResultTimestamp)) return;
    const MTLCounterResultTimestamp *ts = (const MTLCounterResultTimestamp *)raw.bytes;
    // Apple GPU timestamps are nanoseconds: report each pass as measured, never rescaled
    for (int i = 0; i < PB_PASS_COUNT; i++) {
        uint64_t a = ts[i * 2].timestamp, b = ts[i * 2 + 1].timestamp;
        if (!(e->pass_mask[cslot] & (1u << i)) || a == MTLCounterErrorValue || b == MTLCounterErrorValue || b < a) continue;
        e->pass_ms[i] += (double)(b - a) / 1e6;
    }
}

// Which simulation slot serves `key`: the one already running it, else the least recently used.
// The slot that holds simulation `key` closest before `target`, else the least recently used one.
// A state already read by the frame being encoded is kept, unless it is the very one wanted.
static int sim_slot_for(PbEngine *e, uint64_t key, uint32_t target) {
    int best = -1, lru = -1;
    for (int i = 0; i < e->sim_slots; i++) {
        const PbSimMeta *m = &e->sim[i];
        bool busy = m->valid && m->used == e->sim_frame;
        if (m->valid && m->key == key) {
            if (m->frame == target) return i;
            bool nearer = best < 0 || (m->frame < target && (e->sim[best].frame > target || m->frame > e->sim[best].frame));
            if (!busy && nearer) best = i;
        }
        if (busy) continue;
        if (lru < 0 || (e->sim[lru].valid && (!m->valid || m->tick < e->sim[lru].tick))) lru = i;
    }
    return best >= 0 ? best : lru;
}

// Hands the replay encoded so far to the GPU. It is timed as a whole, so its SIM samples are void.
static void commit_replay(PbEngine *e, id<MTLCommandBuffer> __strong *cb, uint32_t cslot) {
    [*cb commit];
    [e->replays[cslot] addObject:*cb];
    e->pass_mask[cslot] &= ~(1u << PB_PASS_SIM);
    *cb = [e->queue commandBuffer];
}

// Puts a kept state into `slot`.
static void restore_sim(id<MTLCommandBuffer> cb, PbEngine *e, int slot, id<MTLTexture> tex, id<MTLBuffer> agents) {
    blit_tex(cb, tex, e->sim_a[slot]);
    if (!agents) return;
    id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
    [b copyFromBuffer:agents sourceOffset:0 toBuffer:e->agents[slot] destinationOffset:0 size:PB_AGENTS * 16u];
    [b endEncoding];
}

// Film frame `s` of the simulation `su` describes, whose vein segments start at `su->seg_first`.
static void step_sim(PbEngine *e, id<MTLComputeCommandEncoder> enc, int slot, FrameU *su, uint32_t s, id<MTLBuffer> segs) {
    uint32_t fps = su->fps ? su->fps : 60;
    su->sim_width = (float)e->sim_w;
    su->sim_height = (float)e->sim_h;
    su->t = (float)s / (float)fps;
    su->dt = 1.0f / (float)fps;
    su->frame = s;
    su->local_frame = s;
    if (su->gen_kind == PB_GEN_PHYSARUM) { step_physarum(e, enc, slot, su); return; }
    uint32_t is_init = s == 0u;
    id<MTLComputePipelineState> ps = su->gen_kind == PB_GEN_LAMINAR ? e->p.sim_laminar_step : e->p.sim_venation_step;
    [enc setComputePipelineState:ps];
    [enc setBytes:su length:sizeof *su atIndex:0];
    [enc setBuffer:segs offset:su->seg_first * sizeof(SegInst) atIndex:1];
    [enc setBytes:&is_init length:4 atIndex:2];
    [enc setTexture:e->sim_a[slot] atIndex:0];
    [enc setTexture:e->sim_b[slot] atIndex:1];
    if (su->gen_kind == PB_GEN_VENATION) dispatch_tiled16(enc, e->sim_w, e->sim_h);
    else dispatch2d(enc, ps, e->sim_w, e->sim_h);
    swap_sim(e, slot);
}

// Advances a deterministic Class B simulation and returns the texture holding the bit-exact state
// of `u->local_frame`, replaying from the nearest checkpoint or live state before it. A long replay
// commits `*cb`, with whatever it already holds, and leaves a new one there: the queue keeps the
// order, which matters since the simulations of a frame share the checkpoints.
static id<MTLTexture> advance_class_b(PbEngine *e, id<MTLCommandBuffer> __strong *cb, const FrameU *u, uint32_t cslot) {
    uint64_t key = sim_key_of(u);
    int slot = sim_slot_for(e, key, u->local_frame);
    if (slot < 0) return nil;
    bool agents = u->gen_kind == PB_GEN_PHYSARUM;
    if (!ensure_sim_targets(e, slot) || (agents && !ensure_agents(e, slot))) return nil;
    PbSimMeta *m = &e->sim[slot];
    uint32_t target = u->local_frame;
    bool live = m->valid && m->key == key;
    m->tick = ++e->sim_lru_clock;
    m->used = e->sim_frame;
    if (live && m->frame == target) return e->sim_a[slot];

    bool resume = live && m->frame < target;
    uint32_t start = resume ? m->frame + 1 : 0;

    for (int i = 0; i < PB_CKPT_SLOTS; i++) {
        PbCkptMeta *c = &e->ckpt_meta[i];
        if (!c->valid || c->key != key) continue;
        c->head = target;
        c->asked = e->sim_frame;
        c->reach = MAX(c->reach, target);
    }

    // A kept state closer to `target` wins (and is required when scrubbing backward)
    int best = kept_before(e->ckpt_meta, PB_CKPT_SLOTS, key, target), mark = kept_before(e->mark_meta, PB_MARKS + PB_PINS, key, target);
    bool marked = mark >= 0 && (best < 0 || e->mark_meta[mark].frame > e->ckpt_meta[best].frame);
    if (marked || best >= 0) {
        uint32_t at = marked ? e->mark_meta[mark].frame : e->ckpt_meta[best].frame;
        if (!resume || at > m->frame) {
            restore_sim(*cb, e, slot, marked ? e->mark_tex[mark] : e->ckpt_tex[best], !agents ? nil : marked ? e->mark_agents[mark] : e->ckpt_agents[best]);
            start = at + 1;
        }
    }

    FrameU su = *u;
    if (start <= target) e->steps[cslot] += target - start + 1u;
    // One serial encoder per command buffer: each dispatch sees the previous one's writes
    id<MTLComputeCommandEncoder> enc = nil;
    for (uint32_t s = start; s <= target; s++) {
        // counted from the end: the frame's own command buffer always gets the last piece
        if (enc && (target - s + 1u) % PB_REPLAY_CHUNK == 0u) {
            [enc endEncoding];
            enc = nil;
            commit_replay(e, cb, cslot);
        }
        // the SIM pass samples one encoder per command buffer: the first
        if (!enc) enc = e->pass_mask[cslot] & (1u << PB_PASS_SIM) ? [*cb computeCommandEncoder] : begin_pass(e, *cb, PB_PASS_SIM, cslot);
        step_sim(e, enc, slot, &su, s, e->segs[cslot]);
        if (s % PB_CKPT_STRIDE == 0u) save_ckpt(e, enc, slot, key, s, target, agents);
        save_mark(e, enc, slot, key, s, agents);
        pin_sim_state(e, enc, slot, key, s, agents);
    }
    [enc endEncoding];
    m->key = key;
    m->frame = target;
    m->valid = true;
    return e->sim_a[slot];
}

// Film graphics at buffer 1, and their texts from texture `first` on: each element's texture sits at its
// own index, the shader never sees film slots.
static void bind_overlays(PbEngine *e, id<MTLComputeCommandEncoder> enc, const PbFrame *f, NSUInteger first) {
    static const OverlayInst none = {0};
    [enc setBytes:f->overlay_n ? f->overlays : &none length:(f->overlay_n ? f->overlay_n : 1) * sizeof(OverlayInst) atIndex:1];
    for (size_t i = 0; i < f->overlay_n; i++) {
        if (f->overlays[i].kind == 0u && f->overlays[i].slot < PB_MAX_TEXTS) [enc setTexture:e->text[f->overlays[i].slot] atIndex:first + i];
    }
}

// Encodes one shot's generator into the G-buffer `g`.
static void encode_generator(PbEngine *e, id<MTLComputeCommandEncoder> enc, const FrameU *u, PbSource from,
                             const FieldInst *fields, id<MTLTexture> sim, id<MTLTexture> __strong *g) {
    bool fronts = false;
    for (uint32_t i = 0; i < u->field_count && i < PB_LAYER_FIELDS; i++) fronts |= fields[u->field_first + i].kind == PB_FIELD_PATH;
    id<MTLComputePipelineState> ps = e->p.gen[fronts][u->gen_kind];
    [enc setComputePipelineState:ps];
    [enc setBytes:u length:sizeof *u atIndex:0];
    [enc setBuffer:from.cells offset:u->cell_first * sizeof(CellInst) atIndex:1];
    [enc setBuffer:from.segs offset:u->seg_first * sizeof(SegInst) atIndex:2];
    [enc setBytes:fields + u->field_first length:PB_LAYER_FIELDS * sizeof(FieldInst) atIndex:3];
    for (int i = 0; i < 4; i++) [enc setTexture:g[i] atIndex:i];
    if (sim) [enc setTexture:sim atIndex:4];
    if (u->gen_kind == PB_GEN_CELLS || u->gen_kind == PB_GEN_VORONOI || u->gen_kind == PB_GEN_FERN || u->gen_kind == PB_GEN_VENATION) dispatch_tiled16(enc, from.w, from.h);
    else dispatch2d(enc, ps, from.w, from.h);
}

static uint64_t trail_key(const TrailU *t) { return (uint64_t)t->key_hi << 32 | t->key_lo; }

// The slot holding trail `key`, -1 if none.
static int trail_slot(const PbEngine *e, uint64_t key) {
    for (int i = 0; i < PB_TRAIL_SLOTS; i++) if (e->trail[i].valid && e->trail[i].key == key) return i;
    return -1;
}

// The checkpoint or pin of step `frame` of trail `key` started at `since`, -1 if none.
static int trail_ckpt_at(const PbEngine *e, uint64_t key, uint32_t since, uint32_t frame) {
    for (int i = 0; i < PB_TRAIL_CKPTS + PB_PINS; i++) {
        const PbCkptMeta *c = &e->trail_meta[i];
        if (c->valid && c->key == key && c->since == since && c->frame == frame) return i;
    }
    return -1;
}

// Where to keep the checkpoint `mine`, -1 for nowhere. The whole trail takes the place of one that
// skipped its beginning, never the reverse.
static int trail_ckpt_place(const PbEngine *e, PbCkptMeta *mine) {
    for (int i = 0; i < PB_TRAIL_CKPTS; i++) {
        const PbCkptMeta *c = &e->trail_meta[i];
        if (c->valid && c->key == mine->key && c->frame == mine->frame) return c->since == mine->since || !c->since ? -1 : i;
    }
    return ckpt_place(e->trail_meta, PB_TRAIL_KEPT * MAX(e->trail_room, 2), mine);
}

// Lays the trail of generator `i` over its G-buffer. False if its steps were not run.
static bool encode_trail(PbEngine *e, id<MTLComputeCommandEncoder> enc, const PbFrame *f, size_t i, const FrameU *u, id<MTLTexture> __strong *g) {
    for (size_t k = 0; k < f->trail_n; k++) {
        const TrailU *t = &f->trails[k];
        if (t->layer != i) continue;
        int slot = trail_slot(e, trail_key(t));
        if (slot < 0 || e->trail[slot].frame != t->step || e->trail[slot].since != t->since) return false;
        if (t->amount <= 0) continue;  // it goes on unseen
        [enc setComputePipelineState:e->p.trail_show];
        [enc setBytes:u length:sizeof *u atIndex:0];
        [enc setBytes:t length:sizeof *t atIndex:1];
        for (int j = 0; j < 3; j++) [enc setTexture:g[j] atIndex:j];
        [enc setTexture:e->trail_b[slot] atIndex:3];
        dispatch2d(enc, e->p.trail_show, e->width, e->height);
    }
    return true;
}

// The generator of a frame is kept out of the picture (`UNSEEN`): it is stepped, not drawn.
static bool unseen(const FrameU *u) { return (u->hidden & 4u) != 0u; }

// Shot generator `i`, 0 for A and 1 for B, with its trail, or nothing at all when it is unseen.
static bool encode_shot(PbEngine *e, id<MTLComputeCommandEncoder> enc, const PbFrame *f, size_t i, const FrameU *u, PbSource from,
                        const FieldInst *fields, id<MTLTexture> sim, id<MTLTexture> __strong *g) {
    if (!unseen(u)) {
        encode_generator(e, enc, u, from, fields, sim, g);
        return encode_trail(e, enc, f, i, u, g);
    }
    [enc setComputePipelineState:e->p.gen_none];
    [enc setBytes:u length:sizeof *u atIndex:0];
    for (int k = 0; k < 4; k++) [enc setTexture:g[k] atIndex:k];
    dispatch2d(enc, e->p.gen_none, from.w, from.h);
    return true;
}

static bool frame_ok(const PbFrame *f) {
    if (f->cell_n > PB_MAX_CELLS || f->seg_n > PB_MAX_SEGS || f->part_n > PB_MAX_PARTS) return false;
    if (f->field_n > PB_MAX_FIELDS || f->overlay_n > PB_MAX_OVERLAYS) return false;
    if (f->layer_n > PB_MAX_LAYERS || f->layers_a > f->layer_n || f->trail_n > PB_TRAIL_SLOTS) return false;
    for (size_t i = 0; i < 2 + f->layer_n; i++) {
        const FrameU *u = i == 0 ? &f->u : i == 1 ? &f->ub : &f->layers[i - 2];
        if (u->gen_kind >= PB_GEN_COUNT || u->lut_a >= PB_MAX_LUTS || u->lut_b >= PB_MAX_LUTS) return false;
        if ((size_t)u->cell_first + u->cell_count > f->cell_n || (size_t)u->seg_first + u->seg_count > f->seg_n) return false;
        if (u->field_count > PB_LAYER_FIELDS || (size_t)u->field_first + u->field_count > f->field_n) return false;
    }
    return f->u.part_count == f->part_n && f->u.overlay_count == f->overlay_n;
}

// True when `cb` and the replays committed ahead of it completed. Otherwise records why, and
// forgets every simulation state and checkpoint: they may have been written by the failed work.
static bool finished_ok(PbEngine *e, id<MTLCommandBuffer> cb, uint32_t cslot) {
    id<MTLCommandBuffer> bad = cb.status == MTLCommandBufferStatusCompleted ? nil : cb;
    for (id<MTLCommandBuffer> r in e->replays[cslot]) {
        [r waitUntilCompleted];
        if (r.status != MTLCommandBufferStatusCompleted) { bad = r; break; }
    }
    if (!bad) return true;
    snprintf(e->last_error, sizeof e->last_error, "GPU command buffer failed: %s", bad.error.localizedDescription.UTF8String ?: "unknown error");
    invalidate_sim_cache(e);
    return false;
}

// Folds layer `l`, rendered in `src`, into the G-buffer `dst` of its shot.
static void encode_merge(PbEngine *e, id<MTLComputeCommandEncoder> enc, const FrameU *u, const FrameU *l,
                         id<MTLTexture> __strong *dst, id<MTLTexture> __strong *src) {
    [enc setComputePipelineState:e->p.layer_merge];
    [enc setBytes:u length:sizeof *u atIndex:0];
    [enc setBytes:l length:sizeof *l atIndex:1];
    for (int i = 0; i < 4; i++) {
        [enc setTexture:dst[i] atIndex:i];
        [enc setTexture:src[i] atIndex:4 + i];
    }
    // rg16f cannot be read and written at once: the merged velocity takes the place of the old one
    [enc setTexture:e->g3m atIndex:8];
    dispatch2d(enc, e->p.layer_merge, e->width, e->height);
    id<MTLTexture> old = dst[3];
    dst[3] = e->g3m;
    e->g3m = old;
}

static id<MTLCommandBuffer> encode_frame(PbEngine *e, const PbFrame *f, int blit_slot, uint32_t cslot, bool with_hist) {
    if (!frame_ok(f) || !e->blue || !e->lut[f->u.lut_a] || !e->lut[f->u.lut_b]) return nil;
    if (blit_slot >= 0) cslot = (uint32_t)(blit_slot % PB_READBACK_SLOTS);
    cslot %= PB_READBACK_SLOTS;
    if (f->cell_n) memcpy(e->cells[cslot].contents, f->cells, f->cell_n * sizeof(CellInst));
    if (f->seg_n) memcpy(e->segs[cslot].contents, f->segs, f->seg_n * sizeof(SegInst));
    if (f->part_n) memcpy(e->parts[cslot].contents, f->parts, f->part_n * sizeof(CellInst));
    // one extra layer of zeroes, so binding from `field_first` never reads past the array
    FieldInst fields[PB_MAX_FIELDS + PB_LAYER_FIELDS] = {0};
    if (f->field_n) memcpy(fields, f->fields, f->field_n * sizeof(FieldInst));

    FrameU u = f->u, ub = f->ub, layers[PB_MAX_LAYERS];
    size_t layers_a = f->layers_a;
    if (f->layer_n) memcpy(layers, f->layers, f->layer_n * sizeof(FrameU));
    bool disp_mode = e->output == PB_OUT_DISPLAY;
    bool skip_dof = disp_mode && (e->disp_flags & PB_DISP_NO_DOF) != 0u;
    bool skip_hal = disp_mode && (e->disp_flags & PB_DISP_NO_HAL) != 0u;
    if (skip_dof) {
        u.bokeh = 0.0f;
        u.aperture = 0.0f;
        u.max_coc = 0.0f;
        u.focus_whip = 0.0f;
    }
    if (skip_hal) {
        u.hal_gain = 0.0f;
    }
    bool blending = u.trans_kind != 0u;
    if (!blending && f->layer_n > layers_a) return nil;
    // A shot the transition hides is not rendered. Once gone, A never comes back; B's simulations
    // keep stepping, or its first visible frame would have to catch up.
    bool see_a = (u.hidden & 1u) == 0u, see_b = (u.hidden & 2u) == 0u;
    if (blending || layers_a) { if (!ensure_layer_b(e)) return nil; } else release_layer_b(e);
    if (see_b && f->layer_n > layers_a) { if (!ensure_layer_c(e)) return nil; } else release_layer_c(e);

    if (!ensure_output(e, blit_slot)) return nil;

    uint32_t W = e->width, H = e->height;
    uint32_t hw = (uint32_t)e->dof_in.width, hh = (uint32_t)e->dof_in.height;
    uint32_t qw = (uint32_t)e->hal_a.width, qh = (uint32_t)e->hal_a.height;
    uint32_t ew = (uint32_t)e->hal_8a.width, eh = (uint32_t)e->hal_8a.height;

    e->pass_mask[cslot] = 0;
    e->steps[cslot] = e->trail_steps;
    e->replays[cslot] = e->trail_cbs ?: [NSMutableArray array];
    e->trail_steps = 0;
    e->trail_cbs = nil;
    if (!f->trail_n) release_trails(e);
    id<MTLCommandBuffer> cb = [e->queue commandBuffer];

    // Simulations first, each in its own slot: generators then share a single encoder
    // order: A, B, then the extra layers
    FrameU *gens[PB_MAX_GENS] = { &u, &ub };
    id<MTLTexture> sims[PB_MAX_GENS] = {nil};
    size_t gen_n = 2 + f->layer_n;
    for (size_t i = 0; i < f->layer_n; i++) gens[2 + i] = &layers[i];
    bool steps[PB_MAX_GENS] = {false};
    int need = 0;
    for (size_t i = 0; i < gen_n; i++) {
        bool of_a = i == 0 || (i >= 2 && i - 2 < layers_a);
        steps[i] = (of_a ? see_a : blending) && is_simulated(gens[i]->gen_kind);
        need += steps[i];
    }
    e->sim_slots = MAX(e->sim_slots, MAX(2, need));
    e->sim_frame++;
    for (size_t i = 0; i < gen_n; i++) {
        if (!steps[i]) continue;
        if (!(sims[i] = advance_class_b(e, &cb, gens[i], cslot))) {
            invalidate_sim_cache(e); // the states it describes may be in the abandoned command buffer
            return nil;
        }
        gens[i]->sim_width = (float)e->sim_w;
        gens[i]->sim_height = (float)e->sim_h;
    }

    // Shot A -> g[0..3]
    PbSource from = { e->cells[cslot], e->segs[cslot], W, H };
    bool trails = true;
    if (see_a) {
        id<MTLComputeCommandEncoder> enc = begin_pass(e, cb, PB_PASS_GEN, cslot);
        trails &= encode_shot(e, enc, f, 0, &u, from, fields, sims[0], e->g);
        [enc endEncoding];
    }

    // A's layers folded into it through the second G-buffer, then shot B and its layers into the
    // second one, and an in-place merge of B into A
    if (blending || layers_a) {
        id<MTLComputeCommandEncoder> enc = begin_pass(e, cb, PB_PASS_BLEND, cslot);
        for (size_t i = 0; see_a && i < layers_a; i++) {
            if (unseen(&layers[i])) continue;
            encode_generator(e, enc, &layers[i], from, fields, sims[2 + i], e->gb);
            trails &= encode_trail(e, enc, f, 2 + i, &layers[i], e->gb);
            encode_merge(e, enc, &u, &layers[i], e->g, e->gb);
        }
        if (blending) {
            if (see_b) {
                trails &= encode_shot(e, enc, f, 1, &ub, from, fields, sims[1], e->gb);
            }
            for (size_t i = layers_a; see_b && i < f->layer_n; i++) {
                if (unseen(&layers[i])) continue;
                encode_generator(e, enc, &layers[i], from, fields, sims[2 + i], e->gc);
                trails &= encode_trail(e, enc, f, 2 + i, &layers[i], e->gc);
                encode_merge(e, enc, &ub, &layers[i], e->gb, e->gc);
            }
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
        }
        [enc endEncoding];
    }
    if (!trails) { // simulations may have been stepped in the command buffer this drops
        invalidate_sim_cache(e);
        return nil;
    }
    id<MTLTexture> velocity = blending ? e->g3m : e->g[3];
    e->velocity = velocity;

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
    bool need_dof_comp = !skip_dof || u.motion_blur > 0.001f || u.overlay_count > 0u;
    id<MTLTexture> post_dof = need_dof_comp ? e->dofc : e->scene;
    if (need_dof_comp) {
        id<MTLComputeCommandEncoder> enc = begin_pass(e, cb, PB_PASS_DOF, cslot);
        if (!skip_dof) {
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
        }

        [enc setComputePipelineState:e->p.dof_comp];
        [enc setBytes:&u length:sizeof u atIndex:0];
        [enc setTexture:e->scene atIndex:0];
        [enc setTexture:e->dof_near atIndex:1];
        [enc setTexture:e->dof_far atIndex:2];
        [enc setTexture:velocity atIndex:3];
        [enc setTexture:e->dofc atIndex:4];
        bind_overlays(e, enc, f, 5);
        dispatch2d(enc, e->p.dof_comp, W, H);
        [enc endEncoding];
    }

    // Pass 3: Multi-octave Halation (1/4 inner glow + 1/8 wide warm film veil)
    if (!skip_hal) {
        id<MTLComputeCommandEncoder> enc = begin_pass(e, cb, PB_PASS_HAL, cslot);
        [enc setComputePipelineState:e->p.hal_down];
        [enc setBytes:&u length:sizeof u atIndex:0];
        [enc setTexture:post_dof atIndex:0];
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
        id<MTLComputePipelineState> finish = e->p.finish[e->output];
        [enc setComputePipelineState:finish];
        [enc setBytes:&u length:sizeof u atIndex:0];
        [enc setTexture:post_dof atIndex:0];
        // When halation is skipped in light preview, bind the finite blue-noise texture (hal_gain is 0)
        // so finish never samples uninitialized halation textures.
        [enc setTexture:skip_hal ? e->blue : e->hal_a atIndex:1];
        [enc setTexture:skip_hal ? e->blue : e->hal_8a atIndex:2];
        [enc setTexture:e->lut[u.lut_a] atIndex:3];
        [enc setTexture:e->blue atIndex:4];
        [enc setTexture:e->g[0] atIndex:5];
        [enc setTexture:e->g[1] atIndex:6];
        [enc setTexture:e->g[2] atIndex:7];
        [enc setTexture:velocity atIndex:8];
        if (e->output == PB_OUT_DISPLAY) [enc setTexture:e->disp[e->ring] atIndex:9];
        else [enc setTexture:e->exportt atIndex:10];
        [enc setTexture:e->lut[u.lut_b] atIndex:11];
        bind_overlays(e, enc, f, 12);
        dispatch2d(enc, finish, W, H);
        [enc endEncoding];
    }

    // Optional studio histogram folded into the same command buffer (zero second GPU roundtrip).
    if (disp_mode && with_hist) {
        size_t hbytes = 512u * sizeof(uint32_t);
        if (!e->bins[cslot]) e->bins[cslot] = [e->device newBufferWithLength:hbytes options:MTLResourceStorageModeShared];
        if (e->bins[cslot]) {
            id<MTLBlitCommandEncoder> hb = [cb blitCommandEncoder];
            [hb fillBuffer:e->bins[cslot] range:NSMakeRange(0, hbytes) value:0];
            [hb endEncoding];
            id<MTLComputeCommandEncoder> he = [cb computeCommandEncoder];
            [he setComputePipelineState:e->p.histogram];
            [he setTexture:e->disp[e->ring] atIndex:0];
            [he setBuffer:e->bins[cslot] offset:0 atIndex:0];
            dispatch2d(he, e->p.histogram, (W + 1) / 2, (H + 1) / 2);
            [he endEncoding];
        }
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

// Width and height of the grid trails are drawn on, in the picture's shape whatever its size.
uint64_t pb_engine_trail_width(uint64_t h) {
    PbEngine *e = engine_of(h);
    if (!e) return 0;
    if (!e->trail_w) e->trail_w = MAX(2u, MIN((uint32_t)lround((double)PB_TRAIL_HEIGHT * e->width / e->height / 2.0) * 2u, 4096u));
    return e->trail_w;
}
uint64_t pb_engine_trail_height(uint64_t h) { return engine_of(h) ? PB_TRAIL_HEIGHT : 0; }

// The next frame shows the trails `keys`. None of them gives its place to another, and their
// checkpoints are worth the same.
uint64_t pb_engine_trail_begin(uint64_t h, const uint64_t *keys, size_t n) {
    PbEngine *e = engine_of(h);
    if (!e || n > PB_TRAIL_SLOTS) return 0;
    e->trail_clock++;
    for (size_t k = 0; k < n; k++) {
        for (int i = 0; i < PB_TRAIL_SLOTS; i++) if (e->trail[i].valid && e->trail[i].key == keys[k]) e->trail[i].tick = e->trail_clock;
        for (int i = 0; i < PB_TRAIL_CKPTS; i++) if (e->trail_meta[i].valid && e->trail_meta[i].key == keys[k]) e->trail_meta[i].asked = e->trail_clock;
    }
    int need = MAX((int)n, 2);
    if (need >= e->trail_room) { e->trail_room = need; e->trail_less = 0; return 1; }
    if (++e->trail_less < PB_B_IDLE_FRAMES) return 1;
    e->trail_room = need;
    e->trail_less = 0;
    for (int i = PB_TRAIL_KEPT * need; i < PB_TRAIL_CKPTS; i++) { e->trail_ckpt[i] = nil; e->trail_meta[i].valid = false; }
    for (int held, i = oldest_trail(e, &held); held > need; i = oldest_trail(e, &held)) { e->trail_a[i] = e->trail_b[i] = nil; e->trail[i].valid = false; }
    return 1;
}

// First step to run before a frame can show step `target` of trail `key`, `target + 1` if none is,
// and in the high half the step that state was started at (`TrailU.since`). With a `window`, a trail
// further than that from anything kept starts over `window` steps back, or a little more so that the
// frames just before `target` can use it too; without one, only the whole trail will do.
uint64_t pb_engine_trail_from(uint64_t h, uint64_t key, uint64_t target, uint64_t window) {
    PbEngine *e = engine_of(h);
    if (!e) return 0;
    uint64_t whole = 0, from = 0, since = 0;
    for (int i = 0; i < PB_TRAIL_SLOTS + PB_TRAIL_CKPTS + PB_PINS; i++) {
        const PbSimMeta *m = i < PB_TRAIL_SLOTS ? &e->trail[i] : NULL;
        const PbCkptMeta *c = m ? NULL : &e->trail_meta[i - PB_TRAIL_SLOTS];
        if (!(m ? m->valid && m->key == key : c->valid && c->key == key)) continue;
        uint64_t frame = m ? m->frame : c->frame, start = m ? m->since : c->since;
        // showing a trail takes the step that led to it: a checkpoint of `target` itself is no use
        if (m ? frame > target : frame >= target) continue;
        if (start && (!window || target - start < window)) continue;
        if (!start) whole = MAX(whole, frame + 1u);
        else if (frame + 1u > from) { from = frame + 1u; since = start; }
    }
    // a state that skipped its beginning must spare a real replay: a film that plays and drops a few
    // frames would leave its whole trail for one
    if (whole + PB_CKPT_STRIDE >= from) { from = whole; since = 0; }
    uint64_t reach = window + PB_CKPT_STRIDE;
    if (window && target + 1u - from > reach && target > reach) from = since = target - reach;
    return from | since << 32;
}

// Runs steps of one trail on the way to step `target`, in one command buffer of their own: the
// first is what `pb_engine_trail_from` asked for, or follows the last one run. Each has a generator
// `us[i]`, on the trail's grid, whose instances and fields start at its `*_first`.
uint64_t pb_engine_trail_steps(uint64_t h, const FrameU *us, size_t n, const TrailU *trails, size_t trail_n, uint64_t target,
                               const CellInst *cells, size_t cell_n, const SegInst *segs, size_t seg_n, const FieldInst *fields, size_t field_n) {
    PbEngine *e = engine_of(h);
    if (!e || !n || n > PB_REPLAY_CHUNK || trail_n != n || field_n > PB_LAYER_FIELDS || !pb_engine_trail_width(h)) return 0;
    for (size_t i = 0; i < n; i++) {
        if (us[i].gen_kind >= PB_GEN_COUNT || is_simulated(us[i].gen_kind) || trails[i].step != trails[0].step + i || trails[i].step > target || trails[i].since != trails[0].since || trails[i].since > trails[i].step) return 0;
        if ((size_t)us[i].cell_first + us[i].cell_count > cell_n || (size_t)us[i].seg_first + us[i].seg_count > seg_n || us[i].field_first) return 0;
    }
    @autoreleasepool {
        uint64_t key = trail_key(&trails[0]);
        uint32_t first = trails[0].step, since = trails[0].since;
        int slot = trail_slot(e, key);
        if (slot < 0) slot = trail_place(e);
        if (!ensure_trail(e, slot)) { snprintf(e->last_error, sizeof e->last_error, "out of GPU memory for a trail"); return 0; }
        PbSimMeta *m = &e->trail[slot];
        id<MTLCommandBuffer> cb = [e->queue commandBuffer];
        id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
        if (first != since && !(m->valid && m->key == key && m->since == since && m->frame + 1u == first)) {
            int best = first ? trail_ckpt_at(e, key, since, first - 1u) : -1;
            if (best < 0) { [enc endEncoding]; return 0; }
            [enc setComputePipelineState:e->p.trail_copy];
            [enc setTexture:e->trail_ckpt[best] atIndex:0];
            [enc setTexture:e->trail_a[slot] atIndex:1];
            dispatch2d(enc, e->p.trail_copy, e->trail_w, PB_TRAIL_HEIGHT);
        }
        for (int i = 0; i < PB_TRAIL_CKPTS; i++) {
            PbCkptMeta *c = &e->trail_meta[i];
            if (!c->valid || c->key != key) continue;
            c->head = (uint32_t)target;
            c->asked = e->trail_clock;
            c->reach = MAX(c->reach, (uint32_t)target);
        }
        // Metal wants a buffer even where a generator has no instance
        MTLResourceOptions shared = MTLResourceStorageModeShared;
        id<MTLBuffer> cb_cells = cell_n ? [e->device newBufferWithBytes:cells length:cell_n * sizeof *cells options:shared] : e->cells[0];
        id<MTLBuffer> cb_segs = seg_n ? [e->device newBufferWithBytes:segs length:seg_n * sizeof *segs options:shared] : e->segs[0];
        FieldInst fs[PB_LAYER_FIELDS] = {0};
        if (field_n) memcpy(fs, fields, field_n * sizeof *fields);
        PbSource from = { cb_cells, cb_segs, e->trail_w, PB_TRAIL_HEIGHT };
        for (size_t i = 0; i < n; i++) {
            encode_generator(e, enc, &us[i], from, fs, nil, e->trail_g);
            [enc setComputePipelineState:e->p.trail_step];
            [enc setBytes:&us[i] length:sizeof us[i] atIndex:0];
            [enc setBytes:&trails[i] length:sizeof trails[i] atIndex:1];
            for (int j = 0; j < 3; j++) [enc setTexture:e->trail_g[j] atIndex:j];
            [enc setTexture:e->trail_a[slot] atIndex:3];
            [enc setTexture:e->trail_b[slot] atIndex:4];
            dispatch2d(enc, e->p.trail_step, e->trail_w, PB_TRAIL_HEIGHT);
            id<MTLTexture> t = e->trail_a[slot];
            e->trail_a[slot] = e->trail_b[slot];
            e->trail_b[slot] = t;
            uint32_t s = trails[i].step;
            pin_trail_state(e, enc, slot, key, since, s);
            if (s % PB_CKPT_STRIDE != 0u) continue;
            PbCkptMeta mine = { .key = key, .frame = s, .head = (uint32_t)target, .reach = (uint32_t)target, .asked = e->trail_clock, .since = since, .valid = true };
            int place = trail_ckpt_place(e, &mine);
            if (place < 0) continue;
            if (!e->trail_ckpt[place] && !(e->trail_ckpt[place] = make_trail(e))) continue;
            [enc setComputePipelineState:e->p.trail_copy];
            [enc setTexture:e->trail_a[slot] atIndex:0];
            [enc setTexture:e->trail_ckpt[place] atIndex:1];
            dispatch2d(enc, e->p.trail_copy, e->trail_w, PB_TRAIL_HEIGHT);
            e->trail_meta[place] = mine;
        }
        if (first + n - 1u == target) {
            [enc setComputePipelineState:e->p.trail_excess];
            for (int j = 0; j < 3; j++) [enc setTexture:e->trail_g[j] atIndex:j];
            [enc setTexture:e->trail_a[slot] atIndex:3];
            [enc setTexture:e->trail_b[slot] atIndex:4];
            dispatch2d(enc, e->p.trail_excess, e->trail_w, PB_TRAIL_HEIGHT);
        }
        [enc endEncoding];
        [cb commit];
        *m = (PbSimMeta){ .key = key, .tick = e->trail_clock, .frame = first + (uint32_t)n - 1u, .since = since, .valid = true };
        if (!e->trail_cbs) e->trail_cbs = [NSMutableArray array];
        [e->trail_cbs addObject:cb];
        e->trail_steps += (uint32_t)n;
        return 1;
    }
}

// Closest distance between marks at which PB_MARKS are enough for the whole plan.
static uint32_t mark_stride_for(const PbPlan *plan, int n) {
    for (uint32_t k = 1;; k++) {
        uint32_t stride = k * PB_CKPT_STRIDE, marks = 0;
        for (int i = 0; i < n; i++) marks += marks_of(&plan[i], stride);
        if (marks <= PB_MARKS || k == 1000u) return stride;
    }
}

// Gets ready for a jump: runs up to `most` steps of the simulations `us`, of which the film shows the
// frames `lo` to `hi`, towards the first mark still missing, and waits for them. The first ones of the
// list come first; a simulation may be there several times. 1 once every mark is there, 2 when some
// are missing, 0 on failure. An empty list gives the memory back.
uint64_t pb_engine_sim_ahead(uint64_t h, const FrameU *us, size_t n, const uint32_t *lo, size_t lo_n, const uint32_t *hi, size_t hi_n,
                             const SegInst *segs, size_t seg_n, uint64_t most) {
    PbEngine *e = engine_of(h);
    if (!e || lo_n != n || hi_n != n || !most) return 0;
    e->plan_n = 0;
    for (size_t i = 0; i < n; i++) {
        if (!is_simulated(us[i].gen_kind) || hi[i] < lo[i] || (size_t)us[i].seg_first + us[i].seg_count > seg_n) return 0;
        uint64_t key = sim_key_of(&us[i]);
        int k = 0;
        while (k < e->plan_n && e->plan[k].key != key) k++;
        if (k == e->plan_n) {
            if (k == PB_PLAN_MAX) continue;
            e->plan[e->plan_n++] = (PbPlan){ .key = key, .lo = lo[i], .hi = hi[i], .u = (uint32_t)i };
        }
        e->plan[k].lo = MIN(e->plan[k].lo, lo[i]);
        e->plan[k].hi = MAX(e->plan[k].hi, hi[i]);
    }
    e->mark_stride = mark_stride_for(e->plan, e->plan_n);
    for (int i = 0; i < PB_MARKS; i++) {
        PbCkptMeta *c = &e->mark_meta[i];
        c->valid = c->valid && mark_wanted(e, c->key, c->frame);
        if (!e->plan_n) { e->mark_tex[i] = nil; e->mark_agents[i] = nil; }
    }
    const PbPlan *p = NULL;
    uint32_t target = 0;
    int pin = -1;
    // a loop waits for its pins: they come first
    for (int i = 0; i < e->pin_sims && !p; i++) {
        if (e->mark_meta[PB_MARKS + i].valid) continue;
        for (int j = 0; j < e->plan_n && !p; j++) if (e->plan[j].key == e->pin_sim[i].key) { p = &e->plan[j]; target = e->pin_sim[i].frame; pin = i; }
    }
    for (int i = 0; i < e->plan_n && !p; i++) {
        for (uint32_t f = MAX(e->plan[i].lo / e->mark_stride, 1u) * e->mark_stride; f <= e->plan[i].hi && !p; f += e->mark_stride) {
            int at = kept_before(e->mark_meta, PB_MARKS, e->plan[i].key, f);
            if (at < 0 || e->mark_meta[at].frame != f) { p = &e->plan[i]; target = f; }
        }
    }
    if (!p) {
        e->sim[PB_WALKER].valid = false;
        e->sim_a[PB_WALKER] = e->sim_b[PB_WALKER] = nil;
        e->agents[PB_WALKER] = nil;
        return 1;
    }
    @autoreleasepool {
        FrameU su = us[p->u];
        bool agents = su.gen_kind == PB_GEN_PHYSARUM;
        if (!ensure_sim_targets(e, PB_WALKER) || (agents && !ensure_agents(e, PB_WALKER))) {
            snprintf(e->last_error, sizeof e->last_error, "out of GPU memory for a simulation");
            return 0;
        }
        id<MTLCommandBuffer> cb = [e->queue commandBuffer];
        // from the closest state there is: where it stopped, a mark, or a checkpoint a frame left
        PbSimMeta *m = &e->sim[PB_WALKER];
        uint32_t start = m->valid && m->key == p->key && m->frame <= target ? m->frame + 1u : 0u;
        int best = kept_before(e->ckpt_meta, PB_CKPT_SLOTS, p->key, target), mark = kept_before(e->mark_meta, PB_MARKS + PB_PINS, p->key, target);
        bool marked = mark >= 0 && (best < 0 || e->mark_meta[mark].frame >= e->ckpt_meta[best].frame);
        if (marked || best >= 0) {
            uint32_t at = marked ? e->mark_meta[mark].frame : e->ckpt_meta[best].frame;
            if (at + 1u > start) {
                restore_sim(cb, e, PB_WALKER, marked ? e->mark_tex[mark] : e->ckpt_tex[best], !agents ? nil : marked ? e->mark_agents[mark] : e->ckpt_agents[best]);
                start = at + 1u;
            }
        }
        id<MTLBuffer> veins = seg_n ? [e->device newBufferWithBytes:segs length:seg_n * sizeof *segs options:MTLResourceStorageModeShared] : e->segs[0];
        uint32_t last = (uint32_t)MIN((uint64_t)target, (uint64_t)start + most - 1u);
        id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
        for (uint32_t s = start; s <= last; s++) step_sim(e, enc, PB_WALKER, &su, s, veins);
        if (last == target && pin >= 0) {
            pin_sim_state(e, enc, PB_WALKER, p->key, target, agents);
            if (!e->mark_meta[PB_MARKS + pin].valid) most = 0;
        } else if (last == target) {
            save_mark(e, enc, PB_WALKER, p->key, target, agents);
            // no memory for this one: do without the rest
            int at = kept_before(e->mark_meta, PB_MARKS, p->key, target);
            if (at < 0 || e->mark_meta[at].frame != target) most = 0;
        }
        [enc endEncoding];
        [cb commit];
        *m = (PbSimMeta){ .key = p->key, .frame = last, .valid = true };
        [cb waitUntilCompleted];
        if (cb.status != MTLCommandBufferStatusCompleted) {
            snprintf(e->last_error, sizeof e->last_error, "GPU command buffer failed: %s", cb.error.localizedDescription.UTF8String ?: "unknown error");
            invalidate_sim_cache(e);
            return 0;
        }
        return most ? 2 : 1;
    }
}

// Puts the pins of one kind in the order of `want`: those already there stay, the others lose their
// state, and the places nothing wants any more their memory.
static void sort_pins(id<MTLTexture> __strong *tex, id<MTLBuffer> __strong *agents, PbCkptMeta *meta, const PbCkptMeta *want, int n) {
    id<MTLTexture> t[PB_PINS];
    id<MTLBuffer> b[PB_PINS];
    PbCkptMeta m[PB_PINS];
    for (int i = 0; i < PB_PINS; i++) { t[i] = tex[i]; b[i] = agents ? agents[i] : nil; m[i] = meta[i]; tex[i] = nil; if (agents) agents[i] = nil; meta[i].valid = false; }
    for (int i = 0; i < n; i++) for (int j = 0; j < PB_PINS && !meta[i].valid; j++) {
        if (!m[j].valid || m[j].key != want[i].key || m[j].frame != want[i].frame) continue;
        tex[i] = t[j]; t[j] = nil;
        if (agents) { agents[i] = b[j]; b[j] = nil; }
        meta[i] = m[j];
        m[j].valid = false;
    }
    for (int i = 0, j = 0; i < n; i++) {
        if (meta[i].valid) continue;
        while (j < PB_PINS && !t[j]) j++;
        if (j == PB_PINS) break;
        tex[i] = t[j]; t[j] = nil;
        if (agents) { agents[i] = b[j]; b[j] = nil; }
    }
}

static int add_pin(PbCkptMeta *want, int n, uint64_t key, uint32_t frame) {
    for (int i = 0; i < n; i++) if (want[i].key == key && want[i].frame == frame) return n;
    if (n < PB_PINS) want[n++] = (PbCkptMeta){ .key = key, .frame = frame };
    return n;
}

// Pins what playing goes back to at each turn of a loop: the frames of the simulations among `us`,
// and the step before that of each trail, the last one it takes to show it. A pin is taken when a
// state goes past it, stays until another call does without it, and serves as a checkpoint. Bit 0 is
// set on success; bit i + 1 when trail i is still missing; the high half counts such simulations.
uint64_t pb_engine_pin(uint64_t h, const FrameU *us, size_t n, const TrailU *trails, size_t trail_n) {
    PbEngine *e = engine_of(h);
    if (!e || trail_n > PB_PINS) return 0;
    e->pin_sims = e->pin_trails = 0;
    for (size_t i = 0; i < n; i++) if (is_simulated(us[i].gen_kind)) e->pin_sims = add_pin(e->pin_sim, e->pin_sims, sim_key_of(&us[i]), us[i].local_frame);
    for (size_t i = 0; i < trail_n; i++) if (trails[i].step) e->pin_trails = add_pin(e->pin_trail, e->pin_trails, trail_key(&trails[i]), trails[i].step - 1u);
    @autoreleasepool {
        sort_pins(&e->mark_tex[PB_MARKS], &e->mark_agents[PB_MARKS], &e->mark_meta[PB_MARKS], e->pin_sim, e->pin_sims);
        sort_pins(&e->trail_ckpt[PB_TRAIL_CKPTS], NULL, &e->trail_meta[PB_TRAIL_CKPTS], e->pin_trail, e->pin_trails);
        // a trail that stands there already will not go past it
        id<MTLCommandBuffer> cb = nil;
        id<MTLComputeCommandEncoder> enc = nil;
        for (int i = 0; i < e->pin_trails; i++) {
            int slot = e->trail_meta[PB_TRAIL_CKPTS + i].valid ? -1 : trail_slot(e, e->pin_trail[i].key);
            if (slot < 0 || e->trail[slot].frame != e->pin_trail[i].frame) continue;
            if (!enc) { cb = [e->queue commandBuffer]; enc = [cb computeCommandEncoder]; }
            pin_trail_state(e, enc, slot, e->trail[slot].key, e->trail[slot].since, e->trail[slot].frame);
        }
        [enc endEncoding];
        [cb commit];
    }
    uint64_t missing = 1;
    for (int i = 0; i < e->pin_sims; i++) if (!e->mark_meta[PB_MARKS + i].valid) missing += 1ull << 32;
    for (size_t i = 0; i < trail_n; i++) for (int k = 0; k < e->pin_trails && trails[i].step; k++) {
        if (e->pin_trail[k].key == trail_key(&trails[i]) && e->pin_trail[k].frame == trails[i].step - 1u && !e->trail_meta[PB_TRAIL_CKPTS + k].valid) missing |= 2ull << i;
    }
    return missing;
}

// Waits for the steps run since the last frame, so that no frame has to: for those run between
// frames. False if one failed; every state is then forgotten.
uint64_t pb_engine_trail_wait(uint64_t h) {
    PbEngine *e = engine_of(h);
    if (!e) return 0;
    id<MTLCommandBuffer> bad = nil;
    for (id<MTLCommandBuffer> cb in e->trail_cbs) {
        [cb waitUntilCompleted];
        if (cb.status != MTLCommandBufferStatusCompleted && !bad) bad = cb;
    }
    e->trail_cbs = nil;
    e->trail_steps = 0;
    if (!bad) return 1;
    snprintf(e->last_error, sizeof e->last_error, "GPU command buffer failed: %s", bad.error.localizedDescription.UTF8String ?: "unknown error");
    invalidate_sim_cache(e);
    return 0;
}

static bool finish_display_slot(PbEngine *e, uint32_t slot) {
    if (slot >= PB_READBACK_SLOTS || !e->disp_cb[slot]) return true;
    id<MTLCommandBuffer> cb = e->disp_cb[slot];
    e->disp_cb[slot] = nil;
    [cb waitUntilCompleted];
    if (!finished_ok(e, cb, slot)) return false;
    update_timings(e, cb, slot);
    e->last_disp = e->disp_ring[slot];
    if (e->disp_has_hist[slot] && e->bins[slot]) {
        memcpy(e->hist_cache, e->bins[slot].contents, sizeof e->hist_cache);
        e->hist_valid = true;
        e->hist_frame = e->disp_frame[slot];
    }
    e->disp_has_hist[slot] = false;
    return true;
}

static uint64_t flush_display(PbEngine *e) {
    uint64_t advanced = 0;
    for (uint32_t k = 0; k < PB_READBACK_SLOTS; k++) {
        uint32_t slot = (e->disp_slot + k) % PB_READBACK_SLOTS;
        if (!e->disp_cb[slot]) continue;
        if (!finish_display_slot(e, slot)) return 0;
        advanced = 1;
    }
    return advanced ? 2 : 1;
}

uint64_t pb_engine_set_display_flags(uint64_t h, uint64_t flags) {
    PbEngine *e = engine_of(h);
    if (!e) return 0;
    e->disp_flags = (uint32_t)(flags & (PB_DISP_ASYNC | PB_DISP_HIST | PB_DISP_NO_DOF | PB_DISP_NO_HAL));
    return 1;
}

uint64_t pb_engine_flush(uint64_t h) {
    PbEngine *e = engine_of(h);
    if (!e) return 0;
    @autoreleasepool { return flush_display(e); }
}

uint64_t pb_engine_render(uint64_t h, const FrameU *u, const FrameU *ub, const FrameU *layers, size_t layer_n, uint64_t layers_a,
                          const CellInst *cells, size_t cell_n, const SegInst *segs, size_t seg_n,
                          const CellInst *parts, size_t part_n, const FieldInst *fields, size_t field_n,
                          const OverlayInst *overlays, size_t overlay_n, const TrailU *trails, size_t trail_n) {
    PbEngine *e = engine_of(h);
    if (!e || !u || !ub) return 0;
    @autoreleasepool {
        PbFrame f = { *u, *ub, layers, layer_n, layers_a, cells, cell_n, segs, seg_n, parts, part_n, fields, field_n, overlays, overlay_n, trails, trail_n };
        if (e->output != PB_OUT_DISPLAY) {
            if (!flush_display(e)) return 0;
            double t0 = now_ms();
            id<MTLCommandBuffer> cb = encode_frame(e, &f, -1, 0u, false);
            if (!cb) {
                snprintf(e->last_error, sizeof e->last_error, "frame rejected: inconsistent inputs or missing LUT, noise, trail or texture memory");
                return 0;
            }
            [cb commit];
            e->cpu_encode_ms = now_ms() - t0;
            [cb waitUntilCompleted];
            if (!finished_ok(e, cb, 0)) return 0;
            update_timings(e, cb, 0);
            e->frames++;
            return 1;
        }

        bool want_async = (e->disp_flags & PB_DISP_ASYNC) != 0u && e->frames > 0;
        bool want_hist = (e->disp_flags & PB_DISP_HIST) != 0u;
        if (!want_async) {
            if (!flush_display(e)) return 0;
            double t0 = now_ms();
            id<MTLCommandBuffer> cb = encode_frame(e, &f, -1, 0u, want_hist);
            if (!cb) {
                snprintf(e->last_error, sizeof e->last_error, "frame rejected: inconsistent inputs or missing LUT, noise, trail or texture memory");
                return 0;
            }
            [cb commit];
            e->cpu_encode_ms = now_ms() - t0;
            [cb waitUntilCompleted];
            if (!finished_ok(e, cb, 0)) return 0;
            update_timings(e, cb, 0);
            e->last_disp = e->ring;
            e->frames++;
            if (want_hist && e->bins[0]) {
                memcpy(e->hist_cache, e->bins[0].contents, sizeof e->hist_cache);
                e->hist_valid = true;
                e->hist_frame = e->frames;
            }
            return 1;
        }

        // Interactive pipelined playback: submit the new frame immediately into the oldest slot,
        // and retire the previous in-flight frame so `present` always hands out a completed texture.
        uint32_t cslot = e->disp_slot;
        uint32_t prev = (cslot + PB_READBACK_SLOTS - 1u) % PB_READBACK_SLOTS;
        if (!finish_display_slot(e, cslot)) return 0;
        double t0 = now_ms();
        id<MTLCommandBuffer> cb = encode_frame(e, &f, -1, cslot, want_hist);
        if (!cb) {
            snprintf(e->last_error, sizeof e->last_error, "frame rejected: inconsistent inputs or missing LUT, noise, trail or texture memory");
            return 0;
        }
        [cb commit];
        e->cpu_encode_ms = now_ms() - t0;
        e->frames++;
        e->disp_cb[cslot] = cb;
        e->disp_ring[cslot] = e->ring;
        e->disp_frame[cslot] = e->frames;
        e->disp_has_hist[cslot] = want_hist && e->bins[cslot] != nil;
        e->disp_slot = (cslot + 1u) % PB_READBACK_SLOTS;
        if (e->disp_cb[prev]) {
            if (!finish_display_slot(e, prev)) return 0;
        }
        return 1;
    }
}

uint64_t pb_engine_render_async(uint64_t h, const FrameU *u, const FrameU *ub, const FrameU *layers, size_t layer_n, uint64_t layers_a,
                          const CellInst *cells, size_t cell_n, const SegInst *segs, size_t seg_n,
                          const CellInst *parts, size_t part_n, const FieldInst *fields, size_t field_n,
                          const OverlayInst *overlays, size_t overlay_n, const TrailU *trails, size_t trail_n, uint64_t slot) {
    PbEngine *e = engine_of(h);
    if (!e || !u || !ub || slot >= PB_READBACK_SLOTS) return 0;
    @autoreleasepool {
        if (!flush_display(e)) return 0;
        if (e->pending_cb[slot]) {
            [e->pending_cb[slot] waitUntilCompleted];
            e->pending_cb[slot] = nil;
        }
        PbFrame f = { *u, *ub, layers, layer_n, layers_a, cells, cell_n, segs, seg_n, parts, part_n, fields, field_n, overlays, overlay_n, trails, trail_n };
        double t0 = now_ms();
        id<MTLCommandBuffer> cb = encode_frame(e, &f, (int)slot, (uint32_t)slot, false);
        if (!cb) {
            snprintf(e->last_error, sizeof e->last_error, "frame rejected: inconsistent inputs or missing LUT, noise, trail or texture memory");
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
        if (!finished_ok(e, cb, (uint32_t)slot)) return 0;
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

// "macOS 27.0.1 (26A434), Apple M4": everything outside this repository that can change a pixel.
uint64_t pb_engine_system(uint64_t h, uint8_t *dst, size_t cap) {
    PbEngine *e = engine_of(h);
    if (!e) return 0;
    char version[64] = "?", build[64] = "?", s[256];
    size_t n = sizeof version;
    sysctlbyname("kern.osproductversion", version, &n, NULL, 0);
    n = sizeof build;
    sysctlbyname("kern.osversion", build, &n, NULL, 0);
    snprintf(s, sizeof s, "macOS %s (%s), %s", version, build, e->device.name.UTF8String);
    n = MIN(strlen(s), cap);
    memcpy(dst, s, n);
    return n;
}

uint64_t pb_engine_stats(uint64_t h, float *out, size_t n) {
    PbEngine *e = engine_of(h);
    if (!e || n < PB_PASS_COUNT + 3) return 0;
    for (int i = 0; i < PB_PASS_COUNT; i++) out[i] = (float)e->pass_ms[i];
    out[PB_PASS_COUNT] = (float)e->total_gpu_ms;
    out[PB_PASS_COUNT + 1] = (float)e->cpu_encode_ms;
    out[PB_PASS_COUNT + 2] = (float)e->last_steps;
    return PB_PASS_COUNT + 3;
}

// The picture last rendered for display, as an 8-bit sRGB buffer the window can show without another
// copy. The caller releases it; the pool takes it back once the window has let go of it too.
uint64_t pb_engine_picture(uint64_t h) {
    PbEngine *e = engine_of(h);
    if (!e || e->output != PB_OUT_DISPLAY || !e->disp[e->last_disp]) return 0;
    @autoreleasepool {
        if (!e->shown) {
            NSDictionary *want = @{
                (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
                (id)kCVPixelBufferWidthKey: @(e->width), (id)kCVPixelBufferHeightKey: @(e->height),
                (id)kCVPixelBufferMetalCompatibilityKey: @YES, (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
            };
            NSDictionary *tags = @{(id)kCVPixelBufferMetalCompatibilityKey: @YES, (id)kCVMetalTextureUsage: @(MTLTextureUsageShaderWrite)};
            CVPixelBufferPoolRef pool = NULL;
            CVMetalTextureCacheRef cache = NULL;
            CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)want, &pool);
            CVMetalTextureCacheCreate(NULL, NULL, e->device, (__bridge CFDictionaryRef)tags, &cache);
            e->shown = CFBridgingRelease(pool);
            e->shown_cache = CFBridgingRelease(cache);
            // a queue of its own: the frame being drawn ahead must not be waited for
            e->shown_queue = [e->device newCommandQueue];
            if (!e->shown || !e->shown_cache || !e->shown_queue) { e->shown = nil; return 0; }
        }
        CVPixelBufferRef buf = NULL;
        CVMetalTextureRef view = NULL;
        if (CVPixelBufferPoolCreatePixelBuffer(NULL, (__bridge CVPixelBufferPoolRef)e->shown, &buf) != kCVReturnSuccess) return 0;
        CVMetalTextureCacheCreateTextureFromImage(NULL, (__bridge CVMetalTextureCacheRef)e->shown_cache, buf, NULL, MTLPixelFormatBGRA8Unorm, e->width, e->height, 0, &view);
        if (!view) { CVPixelBufferRelease(buf); return 0; }
        CVBufferSetAttachment(buf, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, kCVAttachmentMode_ShouldPropagate);
        id<MTLCommandBuffer> cb = [e->shown_queue commandBuffer];
        id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
        [enc setComputePipelineState:e->p.show];
        [enc setTexture:e->disp[e->last_disp] atIndex:0];
        [enc setTexture:CVMetalTextureGetTexture(view) atIndex:1];
        dispatch2d(enc, e->p.show, e->width, e->height);
        [enc endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        CFRelease(view);
        if (cb.status != MTLCommandBufferStatusCompleted) { CVPixelBufferRelease(buf); return 0; }
        return (uint64_t)(uintptr_t)buf;
    }
}

// Counts of the picture last rendered for display: 128 bins of R, G, B, then luma.
uint64_t pb_engine_histogram(uint64_t h, uint32_t *out, size_t count) {
    PbEngine *e = engine_of(h);
    if (!e || count != 512 || e->output != PB_OUT_DISPLAY || !e->disp[e->last_disp]) return 0;
    bool pipelined = e->disp_cb[0] != nil || e->disp_cb[1] != nil;
    if (pipelined) {
        if (!e->hist_valid) return 0;
        memcpy(out, e->hist_cache, sizeof e->hist_cache);
        return 1;
    }
    if (e->hist_valid && e->hist_frame == e->frames) {
        memcpy(out, e->hist_cache, sizeof e->hist_cache);
        return 1;
    }
    @autoreleasepool {
        size_t bytes = count * sizeof(uint32_t);
        if (!e->bins[0]) e->bins[0] = [e->device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
        if (!e->bins[0]) return 0;
        memset(e->bins[0].contents, 0, bytes);
        id<MTLCommandBuffer> cb = [e->queue commandBuffer];
        id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
        [enc setComputePipelineState:e->p.histogram];
        [enc setTexture:e->disp[e->last_disp] atIndex:0];
        [enc setBuffer:e->bins[0] offset:0 atIndex:0];
        dispatch2d(enc, e->p.histogram, (e->width + 1) / 2, (e->height + 1) / 2);
        [enc endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        if (!finished_ok(e, cb, 0)) return 0;
        memcpy(e->hist_cache, e->bins[0].contents, bytes);
        e->hist_valid = true;
        e->hist_frame = e->frames;
        memcpy(out, e->hist_cache, bytes);
        return 1;
    }
}

// Copies one 8- or 4-byte-per-pixel texture into readback buffer 0 and returns its bytes.
static const void *fetch(PbEngine *e, id<MTLTexture> t, NSUInteger bpp) {
    if (!t) return NULL;
    NSUInteger W = e->width, H = e->height;
    if (!e->readback[0]) e->readback[0] = [e->device newBufferWithLength:W * H * 8u options:MTLResourceStorageModeShared];
    if (!e->readback[0]) return NULL;
    id<MTLCommandBuffer> cb = [e->queue commandBuffer];
    id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
    [b copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
            sourceSize:MTLSizeMake(W, H, 1) toBuffer:e->readback[0] destinationOffset:0
   destinationBytesPerRow:W * bpp destinationBytesPerImage:W * H * bpp];
    [b endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    return finished_ok(e, cb, 0) ? e->readback[0].contents : NULL;
}

uint64_t pb_engine_readback_rgb16(uint64_t h, uint16_t *dst, size_t count) {
    PbEngine *e = engine_of(h);
    size_t W = e ? e->width : 0, H = e ? e->height : 0;
    if (!e || count != W * H * 3 || e->output != PB_OUT_EXPORT) return 0;
    @autoreleasepool {
        const uint16_t *src = fetch(e, e->exportt, 8);
        if (!src) return 0;
        size_t px = W * H;
        for (size_t i = 0; i < px; i++) {
            dst[i * 3 + 0] = src[i * 4 + 0];
            dst[i * 3 + 1] = src[i * 4 + 1];
            dst[i * 3 + 2] = src[i * 4 + 2];
        }
        return count;
    }
}

// Half floats of the last frame, untouched: plane 0..2 = G-buffer (rgba), 3 = velocity (rg),
// 4 = scene-linear picture (rgba, `PB_OUT_LINEAR` only). Returns the number of components.
uint64_t pb_engine_readback_half(uint64_t h, uint64_t plane, uint16_t *dst, size_t count) {
    PbEngine *e = engine_of(h);
    if (!e || plane > 4 || (plane == 4 && e->output != PB_OUT_LINEAR)) return 0;
    size_t n = plane == 3 ? 2 : 4, px = (size_t)e->width * e->height;
    if (count != px * n) return 0;
    @autoreleasepool {
        if (!flush_display(e)) return 0;
        id<MTLTexture> t = plane == 4 ? e->exportt : plane == 3 ? e->velocity : e->g[plane];
        const void *src = fetch(e, t, n * 2);
        if (!src) return 0;
        memcpy(dst, src, px * n * 2);
        return n;
    }
}

uint64_t pb_engine_set_output(uint64_t h, uint64_t kind) {
    PbEngine *e = engine_of(h);
    if (!e || kind >= PB_OUT_COUNT) return 0;
    if (e->output == PB_OUT_DISPLAY && (int)kind != PB_OUT_DISPLAY) {
        @autoreleasepool { flush_display(e); }
    }
    e->output = (int)kind;
    return 1;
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


// --- the studio's soundtrack: one player, driven by the play clock (main thread only) ---

static AVAudioPlayer *gSound;

// Takes the bytes of a WAV file, to play once or round and round; none empties the player. Returns 0
// if there is nothing to play.
uint64_t pb_sound_load(const uint8_t *wav, size_t n, uint64_t round) {
    @autoreleasepool {
        [gSound stop];
        gSound = nil;
        if (!wav || !n) return 0;
        gSound = [[AVAudioPlayer alloc] initWithData:[NSData dataWithBytes:wav length:n] error:nil];
        gSound.numberOfLoops = round ? -1 : 0;
        return [gSound prepareToPlay] ? 1 : 0;
    }
}

// Plays so that second `at` of the soundtrack is heard now. The device needs a moment to start: it
// is given one, and the soundtrack enters that much later.
uint64_t pb_sound_play(double at, float volume) {
    const double lead = 0.08;
    if (!gSound || !isfinite(at) || at < 0.0) return 0;
    double dur = gSound.duration;
    double from = 0.0;
    if (dur > 0.0 && isfinite(dur)) {
        from = gSound.numberOfLoops ? fmod(at + lead, dur) : at + lead;
    } else {
        return 0;
    }
    if (!isfinite(from) || from < 0.0 || from >= dur) return 0;
    // stopped and prepared again: a player that was only paused comes back some 60 ms off
    [gSound stop];
    gSound.volume = isfinite(volume) ? volume : 0.0f;
    gSound.currentTime = from;
    [gSound prepareToPlay];
    return [gSound playAtTime:gSound.deviceCurrentTime + lead] ? 1 : 0;
}

void pb_sound_stop(void) { [gSound stop]; }

// Second of the soundtrack being played, or -1 when it is quiet. The player counts from the call to
// `playAtTime`, so this is right during the wait too.
double pb_sound_at(void) { return gSound.playing ? gSound.currentTime : -1.0; }

// Share of the GPU in use right now, all processes together, in percent (UINT64_MAX if unknown).
uint64_t pb_gpu_busy(void) {
    io_iterator_t it = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) != KERN_SUCCESS) return UINT64_MAX;
    uint64_t busy = UINT64_MAX;
    io_object_t dev;
    while ((dev = IOIteratorNext(it)) != IO_OBJECT_NULL) {
        NSDictionary *st = CFBridgingRelease(IORegistryEntryCreateCFProperty(dev, CFSTR("PerformanceStatistics"), kCFAllocatorDefault, 0));
        NSNumber *n = [st isKindOfClass:NSDictionary.class] ? st[@"Device Utilization %"] : nil;
        if (n && (busy == UINT64_MAX || n.unsignedLongLongValue > busy)) busy = n.unsignedLongLongValue;
        IOObjectRelease(dev);
    }
    IOObjectRelease(it);
    return busy;
}

// One-minute load average in hundredths, per logical core.
uint64_t pb_cpu_load(void) {
    double l[1] = {0};
    long cores = sysconf(_SC_NPROCESSORS_ONLN);
    if (getloadavg(l, 1) != 1 || cores < 1) return 0;
    return (uint64_t)(l[0] * 100.0 / (double)cores);
}
