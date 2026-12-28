# Procedural-Blood

Native engine for procedural animation and organic launch films, in the style of microscopy and scientific film stock.
It is written in [Blood](https://github.com/anomalyco/blood) and renders through Metal on Apple Silicon.

![contact sheet](docs/contact_sheet.jpg)

## Quick start

```sh
export PATH="$HOME/.blood/bin:$PATH"
blood test                                   # 18 tests: contract, clock, LUT, blue noise, cells, shots, CLI, viewer
blood build pblood.main -o build/pblood      # ~7 s, 2.0 MB binary

./build/pblood                               # interactive Metal window (1920x1080 render)
./build/pblood render --to 59 --verify       # 60 frames PNG16 + manifest.json + determinism check
./build/pblood render                        # whole film (720 frames, 12 s @ 60 fps) -> out/specimen_01/
./build/pblood bench --size 3840x2160        # GPU ms per pass, p50/p95, RAM
./build/pblood header                        # writes shaders/generated/contract.h (MSL generated from Blood)
./build/pblood lut                           # writes looks/petrol_emerald.cube

ffmpeg -framerate 60 -i out/specimen_01/frame_%05d.png -c:v libx264 -crf 14 -pix_fmt yuv420p out/specimen_01.mp4
```

### Viewer controls

| Key | Action |
|---|---|
| Space | play / pause |
| ← → | step one frame |
| Shift + ← → | step 10 frames |
| Home / End | jump to start / end |
| 1 / 2 / 3 | brightfield / phase contrast / dark field |
| 0 | use the film's modes |
| G | cycle generator |
| `[` `]` | focus |
| F | back to the automatic rack focus |
| H | show / hide HUD |
| S | snapshot (16-bit PNG) |
| Esc | quit |

You can also drag the scrub slider.

## Architecture

```
Blood (decides everything, deterministic)                    Metal (native/pb_engine.m + shaders/pblood.metal)
-----------------------------------------                    -------------------------------------------------
clock   t = frame / fps  (pkg/timeline, ns)                  gen_cells | voro_field + gen_voronoi
shots   Film -> Shot, rack focus (pkg/motion)       FrameU     -> G-buffer g0..g3 (HDR, rgba16f)
camera  push-in + noise.wiggle (pkg/noise)        ---------->  optics   brightfield / phase contrast / dark field
cells   hero cells + mitosis (motion spring)       CellInst[]  dof      bokeh scatter-as-gather 40 taps
optics  Look per mode                                          hal_*    quarter-res halation
lut     33^3 petrol/emerald (pkg/color) ---- 3D texture ----> finish   filmic, LUT, vignette, blue-noise grain
blue    void-and-cluster 64^2           ---- r16f -------->     -> display rgba16f (x3 ring) -> pkg/ui external slot
export  PNG16 (pkg/image) + BLAKE3      <--- RGB16 readback --  -> export rgba16unorm
viewer  ui.app.Runner, HUD, scrub
```

- **One GPU contract.** `FrameU` and `CellInst` are Blood structs with `@derive(abi.Metal)`. The MSL header is generated, never hand-written.
- **Pure frames.** `pblood.shots.compose(film, frame, ...)` gives the exact GPU inputs of a frame, and the kernels have no atomics and no clock. Any frame can be rendered in any order with the same bytes; `render --verify` checks this.
- **Zero copy to the window.** The engine creates its textures on the same `MTLDevice` as `pkg/ui` and binds the finished frame to external slot 1. The window composites it with the HUD.
- **Per-pass timings.** Each pass group is its own command buffer, timed with `GPUStartTime`/`GPUEndTime`.
- **Embedded shaders.** C23 `#embed` puts `shaders/pblood.metal` inside the binary. `Engine.open(source)` accepts another source (hot reload).

## Layout

| Path | Role |
|---|---|
| `core/contract.blood` | FrameU / CellInst / G-buffer planes, MSL header generation |
| `core/clock.blood`, `core/rng.blood` | deterministic clock, integer hashes (identical to the shader's `pcg`) |
| `optics/look.blood`, `optics/lut.blood`, `optics/bluenoise.blood` | optical parameters, LUT, blue noise |
| `gen/cells.blood` | morphogenesis of the hero cells (noise drift, mitosis spring) |
| `shots/film.blood`, `shots/compose.blood` | film, shots, cuts, rack focus, frame composition |
| `engine/native.blood`, `engine/assets.blood` | `extern service` over the Metal engine, uploading LUT + blue noise |
| `export/export.blood`, `export/stats.blood` | deterministic PNG16 export, manifest, p50/p95 |
| `app/viewer.blood` | `pkg/ui` window, HUD, scrub |
| `native/pb_engine.m` | Metal engine (resources, pass graph, readback, present) |
| `shaders/pblood.metal` | generators and optical chain (MSL) |

![viewer](docs/viewer.jpg)

Roadmap and measurements: [`ROADMAP.md`](ROADMAP.md).
