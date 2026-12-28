# Procedural-Blood — Roadmap

Native engine for procedural animation and launch films, written in **Blood** (`anomalyco/blood`,
toolchain `0.0.26`) on a **Mac mini M4 (Apple Silicon / Metal)**.

**Look:** organic procedural films in the style of microscopy and scientific film stock.
**Software DNA:**

- **TiXL:** real-time GPU render plus a film timeline driven by curves.
- **TouchDesigner:** one unified HDR pipeline, ping-pong feedback, real-time optics.
- **Cavalry:** fields, springs, parametric behaviours, seeds.
- **Houdini:** procedural morphogenesis kept separate from rendering.
- **Motion Canvas / Remotion:** a deterministic clock, `t = frame / fps`, never `performance.now()`.

Legend: **[x]** done and measured · **[~]** partly done · **[ ]** to do

---

## Phase 0 — Deterministic core and G-buffer contract

- [x] Clean Blood project (`package.blood`, `blood check` / `blood test` / `blood lint` all green) and a git repository.
- [x] Deterministic clock `pblood.clock.Clock { frame, fps, seed }` on `pkg/timeline`.
  - Time is integer nanoseconds (`timeline.frame_to_ns`) and `t = frame / fps`.
  - Timecode is `MM:SS:FF`.
  - Wall time only chooses *which* frame is due during playback.
- [x] **Single-source GPU contract** (`core/contract.blood`).
  - `FrameU` (160 B) and `CellInst` (32 B) are declared once in Blood with `@derive(abi.Metal, abi.C)`.
  - The MSL header (`static_assert` on sizes and offsets) is generated from them and prepended to the shaders at startup.
  - `pblood header` writes it to `shaders/generated/contract.h` for offline `xcrun metal` checks.
- [x] Unified HDR G-buffer `pblood.contract.Plane`:

  | Plane | Format | Contents |
  |---|---|---|
  | g0 | rgba16f | absorbance tint + density |
  | g1 | rgba16f | normal + optical path difference |
  | g2 | rgba16f | depth, signed CoC, emission, layer |
  | g3 | rg16f | velocity (px/frame) |

- [x] Native Metal window via `pkg/ui`.
  - `ui.app.Runner` drives the window; the engine texture is bound to an **external slot** (`blood_mac_set_external_texture`, zero copy, same `MTLDevice`).
  - Frame-by-frame scrubbing: keys and slider.
  - Play/pause runs at the film's fps.
  - HUD shows GPU time per pass, total GPU, CPU encode, RSS and GPU memory.
- [x] Determinism verified:
  - A reverse-order re-render is byte-identical (`render --verify`).
  - Two separate processes produce identical BLAKE3 hashes on 60 frames at 1080p.

## Phase 1 — Microscope and cinema optical chain (built first, so every generator shares the same render)

- [x] Microscope modes, selected per shot or with keys 1/2/3:
  - **Brightfield** (Beer-Lambert absorbance).
  - **Phase contrast**: positive Zernike contrast, a difference of the optical path against its golden-ring low-pass, which gives the bright **halo** and dark objects.
  - **Dark field**: scattering from the gradient of the optical path plus a high-pass of the density, on a black background.
- [x] **Macro DoF / bokeh**:
  - Per-layer analytic defocus inside the generator: edge width = √(px² + CoC²), and stippling fades with CoC.
  - Plus a 40-tap golden-angle scatter-as-gather pass that weights highlights, which gives bokeh discs.
- [x] **Rack focus**: the focal plane is a `pkg/motion` curve (`curve_window`, `Ease.CubicInOut`) defined per shot.
- [x] Soft **halation**: quarter-resolution soft-knee threshold, 2× separable 9-tap blur, warm tint (film red-orange).
- [x] Filmic curve (ACES fit), S contrast, vignette.
- [x] **Deterministic blue-noise grain**:
  - 64×64 Ulichney void-and-cluster tile generated in Blood (`optics/bluenoise.blood`; a test checks its spectrum).
  - Offset per frame by the R2 sequence; amplitude weighted towards the mid-tones.
- [x] **Monochrome petrol / emerald LUT**:
  - 33³ 3D LUT built with `pkg/color` (sRGB `Transfer`, contrast `Curve`, linear-light gradient map, 8% residual chroma).
  - Exported as `.cube` (`looks/petrol_emerald.cube`) and checked by re-parsing it with `color.CubeLut`.
- [ ] DIC (Nomarski) and oblique illumination; per-shot user `.cube` LUT (`color.CubeLut.parse` is already wired in the tests).
- [ ] Chromatic aberration and bokeh "cat-eye" at the frame edges.

## Phase 2 — The 6 organic generators

1. [x] **Cells / translucent membranes**:
   - 4 depth planes of jittered cells.
   - Membranes deformed by an animated angular Fourier series.
   - Dome thickness gives the optical path and the normals.
   - Nucleus and internal granule stippling.
   - **Hero cells** come from Blood (`gen/cells.blood`): `pkg/noise` wiggle drift and **mitosis** as a closed-form `pkg/motion` spring (two-lobe smooth union and a split nucleus).
2. [ ] **Laminar flows and ribbons**: 2D/3D curl-noise advection plus ping-pong feedback.
   - Planned design: deterministic replay from the start of the shot, plus feedback checkpoints every N frames so scrubbing stays exact.
3. [x] **3D cellular mesh**:
   - Voronoi F2−F1 (exact border distance) on two octaves.
   - Height pass (rg32f) followed by a shading pass: normals from neighbours, **GGX grazing light**.
   - Tilted focal slab, so the rack focus sweeps across the frame.
4. [ ] Vogel phyllotaxis (137.5°) turning into a double-spiral vortex.
5. [ ] Fractal fern crozier (Euler spiral / clothoid unrolling, L-system, trichomes).
6. [ ] Leaf venation (space colonisation, Runions 2005) turning into luminous branching growth (Physarum / DLA).
   - Growth simulated in Blood, CPU or GPU, with deterministic checkpoints.

## Phase 3 — Multi-shot timeline, transitions and behaviours

- [x] Shot list `pblood.shots.Film`: cuts on the `timeline.ShotWindow` axis, shot cursor, per-shot overrides (mode, generator, focus, camera).
- [x] Camera: `motion` push-in plus `noise.wiggle` drift, deterministic in `t`.
- [ ] Transitions between generators: depth mask, noise dissolve, particle transfer (G-buffer A/B plus a mask).
- [ ] Cavalry-style fields (falloffs, spring behaviours on parameters, seeds per instance).
- [ ] Deterministic FFT audio reactivity (offline analysis per frame, `pkg/audio`).

## Phase 4 — Deterministic film export

- [x] Frame-by-frame loop → **16-bit PNG** (sRGB-encoded RGB16, `image.png_encode_16`) plus `manifest.json` (BLAKE3 per frame).
- [x] `--verify` mode: re-render in reverse order and compare hashes.
- [x] H.264 preview through local FFmpeg (in a shell for now: `ffmpeg -framerate 60 -i frame_%05d.png ...`).
- [ ] Direct FFmpeg pipe from Blood (`std.sys.spawn_io`): MP4 H.264/HEVC (VideoToolbox) at 1080p/4K 60 fps, **ProRes 4444** (`prores_ks`) for DaVinci Resolve.
- [ ] `pkg/ffv1` lossless output (RGB48/RGBA64 → `.mkv`).
- [ ] Pipeline the export: double-buffer GPU readback while Blood encodes the previous frame. Today PNG16 encoding (~45 ms/frame) is the bottleneck, not the GPU (~13–18 ms).
- [ ] Shutter motion blur: sub-samples `timeline.subsample_ns` / `ShutterKernel` plus the g3 velocity.

## Phase 5 — Lightweight node editor and agent-native CLI/MCP

- [ ] Operator graph serialisable to JSON/Blood (`@derive(std.Json)`), hot-reloading the shaders (`Engine.open(source)` is already supported).
- [ ] CLI/MCP tools (`pkg/mcp`): `render_contact_sheet`, `set_shot`, `export_film`, `bench`.
- [x] Today's CLI: `pblood view | render | bench | header | lut`.

---

## Measurements (Mac mini M4, macOS, Blood 0.0.26, Metal) — milestone 1

| Measure | Value |
|---|---|
| `pblood` binary (window + engine + export) | **2.0 MB** (2,007,827 B); system frameworks only |
| Build `blood build` (warm) | ~7 s |
| GPU frame 1080p, whole film (p50 / p95) | **12.9 / 13.5 ms** (gen 9.1, optics 1.4, DoF 1.7, halation 0.2, finish 0.5) |
| GPU frame 1080p, cells generator | 13.2 ms (gen 9.3) |
| GPU frame 1080p, Voronoi generator | 12.5 ms (gen 6.9) |
| GPU frame 4K UHD, whole film (p50 / p95) | **52.4 / 54.5 ms** (gen 35.3) |
| Synchronous throughput 1080p | 79 frames/s (19.8 at 4K) |
| Interactive window 1080p | **60 fps** stable (paced to the film's fps), RSS ~99–117 MB, footprint ~300 MB |
| CLI bench RSS | 23 MB (GPU allocation 187 MB at 1080p, 742 MB at 4K) |
| Export 720 frames 1080p PNG16 | 60.8 s (11.8 fps; PNG16 encode 45 ms/frame), max RSS 78 MB, 7.5 GB |
| Determinism | 60/60 frames identical across processes and in reverse order |

See `README.md` for commands and architecture.
