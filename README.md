# Procedural-Blood

Native engine for procedural animation and organic launch films, in the style of microscopy and scientific film stock.
It is written in [Blood](https://github.com/anomalyco/blood) and renders through Metal on Apple Silicon.

![all 6 organic generators](docs/contact_sheet_all6.jpg)

## Quick start

```sh
export PATH="$HOME/.blood/bin:$PATH"
blood test                                   # 23 tests: contract, clock, LUT, blue noise, cells, fern, venation, shots, JSON, CLI, viewer
blood build pblood.main -o build/pblood      # ~7 s, 2.4 MB binary

# Interactive Metal window (all 6 generators, live hot-reload on shaders/pblood.metal, film JSON, .cube LUT)
./build/pblood --film films/specimen_02_all6.json

# Direct pipelined FFmpeg exports (double-buffered GPU readback, zero temp PNGs)
./build/pblood render --film films/specimen_02_all6.json --format prores --strict  # ProRes 4444 12-bit HW
./build/pblood render --film films/specimen_02_all6.json --format hevc --strict    # HEVC 10-bit HW (~85 fps @ 1080p)
./build/pblood render --film films/specimen_02_all6.json --format h264 --strict    # H.264 CRF 14
./build/pblood render --preset master --film films/specimen_02_all6.json           # 4K60 ProRes 4444 --strict --verify
./build/pblood render --preset proxy  --film films/specimen_02_all6.json           # 720p H.264 --fast
./build/pblood render --film films/specimen_02_all6.json --from 180 --to 245 --format hevc --strict --verify

# Benchmarks & asset generation
./build/pblood bench --film films/specimen_01.json --size 1920x1080 --strict     # --strict (Safe) or --fast
./build/pblood bench --film films/specimen_01.json --size 3840x2160 --strict
./build/pblood header                                                            # writes shaders/generated/contract.h
./build/pblood lut                                                               # writes looks/petrol_emerald.cube
./build/pblood film                                                              # writes films/specimen_01.json
```

### Viewer controls

| Key | Action |
|---|---|
| Space | play / pause |
| ← → | step one frame (`Shift` = ±10) |
| Home / End | jump to start / end |
| 0 / 1 / 2 / 3 / 4 | film / brightfield / phase contrast / dark field / DIC (Nomarski) |
| F1..F6 or V | debug view: final / `g0` density / `g1` normal+OPD / `g2` depth+CoC / `g3` velocity / false-color |
| G | cycle generator |
| `[` `]` / F | manual focus / back to automatic rack focus |
| R | manual reload of shader, film JSON, and `.cube` LUT (also auto-reloads on save) |
| H | show / hide HUD |
| S | snapshot (16-bit PNG) |
| Esc | quit |

## Architecture

```
Blood (decides everything, deterministic)                    Metal (1 CommandBuffer + MTLCounterSampleBuffer)
-----------------------------------------                    ------------------------------------------------
clock   t = frame / fps  (pkg/timeline, ns)                  Pass 0: gen_cells (16x16 tiled) | voro_field + gen_voronoi
shots   films/*.json -> Film, rack focus (pkg/motion)        -> G-buffer g0..g3 (HDR, rgba16f + rg16f velocity)
camera  push-in + noise.wiggle (pkg/noise)         FrameU    Pass 1: opd_down + opd_blur (1/4) -> optics (Bright/Phase/Dark/DIC)
cells   hero cells + mitosis (motion spring)      ---------> Pass 2: dof_pre -> dof_blur (1/2 near/far + cat-eye) -> dof_comp (+ g3 motion blur)
optics  Look per mode (resolution-invariant)      CellInst[] Pass 3: hal_down (1/4) + hal_down8 (1/8) 2-octave film halation
lut     33^3 .cube (pkg/color) ---- 3D texture ------------> Pass 4: chrom_ab, halation, ACES, LUT, vignette, blue-noise, debug views
blue    void-and-cluster 64^2  ---- r16f ------------------>   -> display rgba16f (x3 ring) -> pkg/ui external slot (zero copy)
export  async double-buffered FFmpeg pipe / PNG16 <--- blit -- -> export rgba16unorm -> readback[2] -> rgb48le
viewer  ui.app.Runner, HUD, scrub, live hot-reload
```

- **One GPU contract.** `FrameU` (176 B) and `CellInst` (32 B) are Blood structs with `@derive(abi.Metal)`. The MSL header is generated, never hand-written.
- **Explicit precision tiers.** `--strict` (`MTLMathModeSafe`, default) guarantees IEEE-stable bit-exact determinism verified by `--verify`; `--fast` (`MTLMathModeFast`) is opt-in for maximum preview throughput (113 fps @ 1080p on M4).
- **Single command buffer + GPU counters.** One `MTLCommandBuffer` per frame with `MTLCounterSampleBuffer` stage timestamps and double-buffered async export readback (`ProRes 4444` 12-bit at 71 fps, `HEVC 10-bit` at 80 fps on M4).
- **Live hot-reload.** Saving `shaders/pblood.metal`, `films/*.json`, or `looks/*.cube` reloads live inside the viewer; shader compile errors stay in the HUD while keeping the previous valid pipeline running.

## Layout

| Path | Role |
|---|---|
| `core/contract.blood` | `FrameU` / `CellInst` / `Mode` / `DebugView` / G-buffer planes, MSL header generation |
| `core/clock.blood`, `core/rng.blood` | deterministic clock, integer hashes (identical to the shader's `pcg`) |
| `optics/look.blood`, `optics/lut.blood`, `optics/bluenoise.blood` | optical parameters, petrol/emerald 3D LUT, void-and-cluster blue noise |
| `gen/cells.blood`, `gen/fern.blood`, `gen/venation.blood` | Blood morphogenesis: hero mitosis cells, clothoid/L-system fern + trichomes, Runions Space Colonization + Murray's Law veins |
| `shots/film.blood`, `shots/spec.blood`, `shots/compose.blood` | film, JSON spec, cuts, rack focus, pure frame composition |
| `films/specimen_01.json`, `films/specimen_02_all6.json` | declarative reference films (3-shot baseline + 6-generator 18 s showcase) |
| `engine/native.blood`, `engine/assets.blood` | `extern service` over Metal engine, `.cube` LUT + blue noise upload |
| `export/export.blood`, `export/stats.blood` | pipelined FFmpeg ProRes/HEVC/H.264 export, PNG16, BLAKE3 `--verify`, p50/p95 |
| `app/viewer.blood` | `pkg/ui` window, HUD, scrub, G-buffer debug views, live hot-reload |
| `native/pb_engine.m` | Metal engine (1 CB, `MTLCounterSampleBuffer`, atomic hot-reload, async readback ring) |
| `shaders/pblood.metal` | 16×16 tiled cells, Voronoi, Optics v2 (Bright/Phase/Dark/DIC, bi-field DoF, `g3` motion blur, 2-oct halation) |

![viewer](docs/viewer.jpg)

Roadmap and M4 measurements: [`ROADMAP.md`](ROADMAP.md).
