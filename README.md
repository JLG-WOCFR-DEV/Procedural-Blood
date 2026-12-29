# Procedural-Blood

Native engine for procedural animation and organic launch films, in the style of microscopy and scientific film stock.
It is written in [Blood](https://github.com/anomalyco/blood) and renders through Metal on Apple Silicon.

![launch_01: six generators, five G-buffer transitions, two LUTs](docs/contact_sheet_launch.jpg)

## Quick start

```sh
export PATH="$HOME/.blood/bin:$PATH"
blood test                                   # 70 tests
blood build pblood.main -o build/pblood      # binary in build/

# The light studio: live knobs, timeline, histogram, hot-reload of shader, film JSON and .cube LUT
./build/pblood --film films/launch_01.json

# The showcase film with its synthesised soundtrack (H.264 + AAC, or ProRes + PCM)
./build/pblood render --film films/launch_01.json --format h264 --out out/launch_01.mp4
./build/pblood score  --film films/launch_01.json                                 # soundtrack only, WAV

# Direct pipelined FFmpeg exports (double-buffered GPU readback, zero temp PNGs)
./build/pblood render --film films/specimen_02_all6.json --format prores --strict  # ProRes 4444 12-bit HW
./build/pblood render --film films/specimen_02_all6.json --format hevc --strict    # HEVC 10-bit HW
./build/pblood render --film films/specimen_02_all6.json --format h264 --strict    # H.264 CRF 14
./build/pblood render --preset master --film films/specimen_02_all6.json           # 4K60 ProRes 4444 --strict --verify
./build/pblood render --preset proxy  --film films/specimen_02_all6.json           # 720p H.264 --fast
./build/pblood render --film films/specimen_02_all6.json --from 180 --to 245 --format hevc --strict --verify

# Archival: lossless video, or scene-linear EXR with the G-buffer as separate passes
./build/pblood render --film films/launch_01.json --format ffv1 --verify           # FFV1 RGB48, decoded again and compared
./build/pblood render --film films/launch_01.json --format exr --passes --out out/launch_exr
./build/pblood render --film films/launch_01.json --format exr --passes --out out/launch_exr --resume   # after an interruption

# Benchmarks & asset generation
./build/pblood suite --out bench/mine.json --baseline bench/launch_01_1080p.json  # every generator and transition
./build/pblood bench --film films/specimen_01.json --size 1920x1080 --strict     # --strict (Safe) or --fast
./build/pblood bench --film films/specimen_01.json --size 3840x2160 --strict
./build/pblood bench --shader my_variant.metal                                 # try a shader without rebuilding
./build/pblood header                                                            # writes shaders/ and native/generated/contract.h
./build/pblood lut                                                               # writes looks/petrol_emerald.cube
./build/pblood lut --look amber                                                  # writes looks/amber_sepia.cube
./build/pblood film                                                              # writes films/specimen_01.json
```

### Writing a film

Everything in a shot is optional except what you want to change; unknown keys are refused by name.

```json
{ "generator": "vogel", "mode": "phase", "seconds": 4.0, "lut": "looks/amber_sepia.cube",
  "transition": { "kind": "transfer", "seconds": 1.4, "ease": "linear" },
  "fields": [{ "kind": "wave", "target": "size", "freq": 1.4, "speed": 0.5, "amount": 0.25 }],
  "tracks": [{ "param": "exposure", "keys": [{ "t": 0.0, "v": 0.8 }, { "t": 2.0, "v": 1.1, "ease": "bezier(0.2,0,0.4,1)" }] }],
  "audio":  [{ "param": "hal_gain", "band": "onset", "amount": 0.25 }],
  "titles": [{ "text": "PROCEDURAL BLOOD", "at": 1.0, "hold": 2.0, "size": 84 }],
  "caption": "FIG. 2", "scale_bar": 20, "reticle": true }
```

| Key | Values |
|---|---|
| `transition.kind` | `cut`, `dissolve`, `depth`, `noise`, `focus_whip`, `transfer`; it starts on the cut, so cuts never move |
| `fields[].kind` / `target` | `radial`, `linear`, `wave`, `noise` / `size`, `opacity`, `reveal` (up to 4 fields) |
| `audio[].band` | `sub`, `bass`, `mid`, `high`, `onset` |
| `speed` | playback-rate keys, e.g. `[{"at": 0, "rate": 1.6}, {"at": 2, "rate": 0.35}]` (not on the simulated generators) |
| film-level `audio` | a sound file, `"synth"` (scored from the edit), or `""` |

`density`, `scale` and `wobble` cannot be animated on the simulated generators (`laminar`, `venation`, `physarum`): they define the simulation.
Simulations run on a fixed 1080-line grid, so a 720p draft and a 4K master show the same shapes.

### Letting an agent edit films

`pblood mcp` serves the film tools over the Model Context Protocol, on stdio. Start it from the project folder:

```json
{ "mcpServers": { "procedural-blood": { "command": "/path/to/Procedural-Blood/build/pblood", "args": ["mcp"], "cwd": "/path/to/Procedural-Blood" } } }
```

| Tool | Does |
|---|---|
| `create_film`, `set_shot`, `remove_shot`, `add_transition`, `set_keyframes` | edit a film; the whole film is validated before anything is saved |
| `inspect_film`, `render_frame`, `contact_sheet` | timeline, one frame (or a G-buffer view), evenly spaced frames, as images |
| `verify` | renders frames forwards then backwards and compares them bit for bit |
| `export_film`, `export_status` | exports in a separate process; long exports are picked up, or stopped, with `export_status` |

Films are read and written inside the project folder only, exports land in `out/`.

### Archival formats

- **`ffv1`** (`.mkv`): 16-bit RGB without any YUV conversion. With `--verify`, the file is decoded and compared with the rendered frames.
- **`exr`**: half floats, scene-linear BT.709, taken before the film curve, grade, graphics and grain. `--passes` adds one folder per
  G-buffer plane (`density`, `normal`, `depth`, `velocity`); each header says what its channels hold.
- **`--resume`** (`exr`, `png16`): keeps a frame only if it was written by the same film, settings and build, and its content is intact.

### The light studio

`./build/pblood --film films/x.json` opens the film with everything needed to tune it by eye:

![studio](docs/viewer.jpg)

- **Knobs** (`shot`, `look`) drive the shot under the playhead; only those that act on its generator and microscope mode are shown.
  They edit the film in memory. **Cmd+S writes the file**, touching only the values you turned.
- **Keyframes**: a look knob is a constant until you press ◇, which sets a key at the playhead. From then on, turning it sets a key.
- **Timeline**: shots, transitions, soundtrack and keyframes. Press or drag to scrub.
- **Histogram** of the picture on screen, with the share of pixels in the first and last bins.
- **Nothing is lost**: every edit can be undone, a file changed by another program is never overwritten without a second Cmd+S, and
  edits still unsaved when the window closes are kept in `out/unsaved_<name>.json`.

| Key | Action |
|---|---|
| Space | play / pause |
| ← → | step one frame (`Shift` = ±10) |
| ↑ ↓ | turn the selected knob one step (`Shift` = ±10) |
| Backspace | selected knob back to its default |
| K | add or remove a keyframe of the selected knob |
| Cmd+Z / Cmd+Shift+Z | undo / redo |
| Cmd+S | write the film file |
| Home / End | jump to start / end |
| 0 / 1 / 2 / 3 / 4 | preview: film / brightfield / phase contrast / dark field / DIC (Nomarski) |
| F1..F6 or V | debug view: final / `g0` density / `g1` normal+OPD / `g2` depth+CoC / `g3` velocity / false-color |
| G | preview another generator |
| `[` `]` / F | preview another focus / back to the film's |
| R | reload shader, film JSON, and `.cube` LUT (also automatic when a file is saved) |
| H | show / hide the panel |
| S | snapshot (16-bit PNG) |
| Esc | quit |

`--replay PATH` plays a script of pointer and key events into the studio, and `--headless` runs it without a window: see
`app/replay.blood`.

## Architecture

```
Blood (decides everything, deterministic)              Metal (one command buffer per frame)
-----------------------------------------              ------------------------------------
clock     t = frame / fps (ns)                         SIM     checkpointed replay (3 generators)     
film      shots, tracks, speed ramps, transitions      GEN     shot A -> G-buffer g0..g3 (HDR)
fields    falloffs -> size / opacity / reveal   ---->  BLEND   shot B -> second G-buffer, merged into A
sound     FFT per frame, or a score of the edit        OPTICS  bright / phase / dark / DIC, mixed by the mask
overlay   titles, captions, scale bar, reticle         DOF     near / far bokeh + motion blur
gen       hero cells, fern, vein skeletons             HAL     two-octave film halation
export    FFmpeg pipe, PNG16 or EXR             <----  FINISH  ACES, LUT A/B, graphics, vignette, grain
```

- **One GPU contract.** `FrameU` (256 B) and the instance structs are declared in Blood. The headers of the shader *and* of the Objective-C engine are generated, and a stale one is refused at startup.
- **Explicit precision tiers.** `--strict` (`MTLMathModeSafe`, default) guarantees IEEE-stable bit-exact determinism verified by `--verify`; `--fast` (`MTLMathModeFast`) is opt-in for previews.
- **Single command buffer + GPU counters.** Per-pass times are raw GPU timestamps, and exports read back asynchronously through two buffers.
- **Failures are loud.** A frame the GPU could not finish stops the export with its number and Metal's reason.
- **Live hot-reload.** Saving `shaders/pblood.metal`, `films/*.json`, or `looks/*.cube` reloads live inside the viewer; shader compile errors stay in the HUD while keeping the previous valid pipeline running.

## Layout

| Path | Role |
|---|---|
| `core/contract.blood` | `FrameU` / `CellInst` / `Mode` / `DebugView` / G-buffer planes, MSL header generation |
| `core/fields.blood` | spatial falloffs, mirrored in the shader |
| `core/clock.blood`, `core/rng.blood` | deterministic clock, integer hashes (identical to the shader's `pcg`) |
| `optics/look.blood`, `optics/lut.blood`, `optics/bluenoise.blood` | optical parameters, petrol/emerald 3D LUT, void-and-cluster blue noise |
| `gen/cells.blood`, `gen/fern.blood`, `gen/venation.blood` | Blood morphogenesis: hero mitosis cells, clothoid/L-system fern + trichomes, Runions Space Colonization + Murray's Law veins |
| `shots/film.blood`, `shots/spec.blood`, `shots/compose.blood` | film, JSON spec, cuts, rack focus, pure frame composition |
| `shots/tracks.blood`, `shots/transfer.blood`, `shots/overlay.blood` | animated parameters, particle transfer between shots, titles and scale bars |
| `sound/analysis.blood`, `sound/score.blood` | per-frame FFT bands, soundtrack synthesised from the edit |
| `films/*.json` | `launch_01` (25.5 s showcase), `physarum_01` (24 s), `specimen_01` and `specimen_02_all6` (references) |
| `engine/native.blood`, `engine/assets.blood` | `extern service` over Metal engine, `.cube` LUT + blue noise upload |
| `export/export.blood`, `export/exr.blood` | pipelined FFmpeg ProRes/HEVC/H.264/FFV1 export, PNG16 and EXR sequences, BLAKE3 `--verify`, `--resume` |
| `export/bench.blood`, `export/stats.blood` | benchmark suite with baselines, p50/p95 |
| `agent/server.blood`, `agent/edit.blood` | `pblood mcp`: film tools for agents, validated JSON edits |
| `app/viewer.blood`, `app/panel.blood` | `pkg/ui` window and its loop; knobs, timeline strip, histogram |
| `app/studio.blood`, `app/replay.blood` | what a knob edits, undo and keyframes; event scripts for tests |
| `native/pb_engine.m` | Metal engine (1 CB, `MTLCounterSampleBuffer`, atomic hot-reload, async readback ring) |
| `shaders/pblood.metal` | 16×16 tiled cells and Voronoi, agent-based Physarum, Optics v2 (Bright/Phase/Dark/DIC, bi-field DoF, `g3` motion blur, 2-oct halation) |

![physarum: 262,144 agents growing a transport network](docs/physarum.jpg)


Roadmap, audit and measurements: [`ROADMAP.md`](ROADMAP.md).
