# Procedural-Blood

Native engine for procedural animation and organic launch films, in the style of microscopy and scientific film stock.
It is written in [Blood](https://github.com/anomalyco/blood) and renders through Metal on Apple Silicon. Its studio is a Mac application whose window
is drawn by [Rune](https://github.com/anomalyco/rune).

![launch_01: six generators, five G-buffer transitions, two LUTs](docs/contact_sheet_launch.jpg)

## Quick start

```sh
export PATH="$HOME/.blood/bin:$PATH"
blood test                                   # 241 tests
blood build pblood.main -o build/pblood      # binary in build/

# The studio: list of films, live knobs, node graph, timeline, export (needs Rust, for the window)
studio/build.sh                              # "build/Procedural Blood.app"; the first time takes about ten minutes
open "build/Procedural Blood.app"            # or: ./build/pblood, and with a film: ./build/pblood --film films/launch_01.json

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

# For a phone or a square: the same film in another shape (Reels, Shorts, posts)
./build/pblood render --film films/launch_01.json --shape tall --preset review    # 1080x1920; --preset master gives 2160x3840
./build/pblood render --film films/launch_01.json --shape square --preset review  # 1080x1080

# How long will it take? A few frames of each shot and a short run of the encoder say so
./build/pblood estimate --preset master --film films/launch_01.json

# Archival: lossless video, or scene-linear EXR with the G-buffer as separate passes
./build/pblood render --film films/launch_01.json --format ffv1 --verify           # FFV1 RGB48, decoded again and compared
./build/pblood render --film films/launch_01.json --format exr --passes --out out/launch_exr
./build/pblood render --film films/launch_01.json --format exr --passes --out out/launch_exr --resume --plan   # what would an edit redraw, and why?
./build/pblood render --film films/launch_01.json --format exr --passes --out out/launch_exr --resume   # after an interruption, or an edit

# The film with its LUTs and its sound, in one folder to move, keep or send
./build/pblood pack --film films/launch_01.json --out out/launch_pack             # film.json, sources/, sources.json
./build/pblood check --film out/launch_pack                                       # is everything there, and unchanged?
./build/pblood render --film out/launch_pack --preset master                      # from wherever the folder now is

# After any change to the shaders or the engine: does it still draw the recorded pictures?
./build/pblood golden                                                            # `--bless` records what this build draws

# Variations of one shot, side by side: choose by eye, then keep one
./build/pblood vary --film films/launch_01.json --shot 0 --count 24               # out/vary_launch_01_0/sheet.jpg + variants.json
./build/pblood vary --film films/launch_01.json --shot 0 --tags dense,fine         # only those; --spread 0.3 stays close, --seed 2 draws others
./build/pblood vary --film films/launch_01.json --shot 0 --like 7          # the closest to number 7 first; or --sort size
./build/pblood vary --film films/launch_01.json --shot 0 --pick 7 --out films/mine.json
./build/pblood view --film films/launch_01.json --shot 0 --compare 3,7            # both in motion: B goes from one to the other, Y keeps one

# One frame at every focus, nearest plane to furthest: where should the focus of the shot be?
./build/pblood focus --film films/layers_01.json --frame 700                      # out/focus_layers_01_700.jpg; --count 24 for finer steps

# Benchmarks & asset generation
./build/pblood suite --out bench/mine.json --baseline bench/launch_01_1080p.json  # every generator and transition
./build/pblood bench --film films/specimen_01.json --size 1920x1080 --strict     # --strict (Safe) or --fast
./build/pblood bench --film films/specimen_01.json --size 3840x2160 --strict
./build/pblood bench --shader my_variant.metal                                 # try a shader without rebuilding
./build/pblood graph --film films/layers_01.json --out out/layers.graph.json    # the film as a typed graph (and back: --graph)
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
| `fields[].kind` / `target` | `radial`, `linear`, `wave`, `noise`, `path` / `size`, `opacity`, `reveal` (up to 4 fields); `path` is a [growth front](#growth-fronts) |
| `audio[].band` | `sub`, `bass`, `mid`, `high`, `onset` |
| `layers[].merge` | `stack`, `depth`, `noise` (up to 2 layers, see below) |
| `transition.open_x`, `open_y`, `open_pull` | `noise` only: the membrane opens first around a point, in picture heights from the centre; `open_pull` goes from 0 (the seed decides) to 1 (one ragged hole there) |
| `caption_at`, `caption_hold`, `caption_fade` | when the caption comes, how long it stays (0: to the end of the shot), how long it takes to come and go; defaults 0.3, 0 and 0.9 s |
| `speed` | playback-rate keys, e.g. `[{"at": 0, "rate": 1.6}, {"at": 2, "rate": 0.35}]` (not on a shot whose own generator is simulated; simulated layers keep their pace) |
| film-level `audio` | a sound file, `"synth"` (scored from the edit), or `""` |
| film-level `score` | with `"synth"`, the film's own music: `{ "tempo": 72, "key": "Em", "seed": 9 }`, see [below](#a-music-of-its-own) |

`density`, `scale` and `wobble` cannot be animated on the simulated generators (`laminar`, `venation`, `physarum`): they define the simulation.
Simulations run on a fixed 1080-line grid, so a 720p draft and a 4K master show the same shapes.

### Growth fronts

A field of kind `path` lets a specimen grow along a curve: what its front has reached is there, the rest is not yet. In the studio, press `D` and draw it on
the picture. In a film:

```json
"fields": [{ "kind": "path", "target": "reveal", "points": [[-0.36, 0.38], [-0.15, 0.07], [0.08, -0.21], [0.32, -0.18]],
             "at": 5.0, "speed": 0.32, "radius": 0.3, "soft": 0.05, "spread": 0.6, "ragged": 0.02, "freq": 6, "pose": 6.0 }]
```

| Setting | What it does |
|---|---|
| `points` | 2 to 32 points `[x, y]` in specimen units (1 is a picture height at zoom 1, the centre is 0, 0): the curve follows the specimen, not the screen, at any zoom and size |
| `at` | age of the specimen, in seconds, at which the front leaves (its `start` is the age the shot takes it at) |
| `speed` | specimen units per second along the curve; at 0, the whole curve has grown already |
| `radius`, `soft` | how far aside it goes, and over how much it fades there and at its edge |
| `spread` | its pace aside next to `speed`, from 0.05 (a thin tongue) to 1 (a round wave) |
| `ragged`, `freq` | how uneven its edge is, and how fine |
| `pose` | age of the specimen the curve was drawn on: what moves (`fern`, `cells`, `vogel`, `voronoi`) is reached where it was then, so the front stays on its branch |
| `target` | `reveal` springs out, `size` swells, `opacity` appears; `invert` makes what the front reaches go away |

A simulation is hidden by its front, not steered by it: it goes on as if the front were not there. [`films/growth_01.json`](films/growth_01.json) has four of them.

![films/growth_01.json: a fern, veins, cells and a slime mould, each along its own curve](docs/growth.jpg)

### Gels, and titles made of light

`films/dna_01.json` is a title sequence made of electrophoresis gels, filmed as if a sheet of film had been laid on them:

![dna_01: ladders, flames, fronts, spots and grains, and a title made of bands](docs/dna.jpg)

```sh
./build/pblood render --film films/dna_01.json --size 1920x804 --format h264 --out out/dna_01.mp4
```

```json
{ "generator": "gel", "mode": "fluorescence", "seconds": 4, "seed": 4,
  "pattern": "smear", "dye": "#ff2f16", "second": "#2a86ff", "split": 1.0,
  "tracks": [{ "param": "pan_x", "keys": [{ "t": 0, "v": -1.05 }, { "t": 4, "v": -0.25, "ease": "linear" }] },
             { "param": "hal_streak", "keys": [{ "t": 0, "v": 2.4 }] }],
  "titles": [{ "text": "DNA", "at": 1, "light": "#ff7a1c", "bands": 14 },
             { "text": "agarose", "face": "serif", "size": 36, "y": 0.8 }] }
```

| Key | Values |
|---|---|
| `pattern` | `ladder` (rungs), `smear` (flames on both sides of a line), `front` (two burning edges that mirror each other), `blot` (overloaded spots), `speckle` (silver grains), `sequence` (short dashes on many strips, made to be panned fast) |
| `dye`, `second`, `split` | the two dyes, and how far the second ran ahead of the first, -1 to 1; without `second`, one dye |
| `density`, `scale`, `wobble`, `flow` | how much was loaded, the size of the lanes, how uneven they ran, how fast they run |
| mode `fluorescence` | nothing but the dyes shines, on black; the light of the other generators has fixed colours there |
| `hal_streak` (a track) | the glow of the film, wider than high: 0 to 6 |
| `titles[].face` | `sans`, `serif`, `mono` |
| `titles[].light` | the title is a lamp of that colour in the scene: it glows, goes out of focus with it, and is in the `exr`; without it, it is ink on the film |
| `titles[].bands` | of a lamp: it is made of that many bands (40 at most) that run into place |

A gel can also be a layer, with its own pattern and dyes, and `fields` hide a part of it: a soft edge makes the line where the samples were laid.

### A music of its own

`"audio": "synth"` writes the soundtrack from the edit: a bed, a pulse, a riser into every transition and an impact in its middle. `score` sets what
makes it this film's and not another's:

```json
"audio": "synth",
"score": { "tempo": 72, "key": "Em", "seed": 9 },
```

- **`tempo`**: 40 to 200 beats per minute, 100 by default. The first beat is at 0.6 s.
- **`key`**: a note, with `#` or `b`, then `m` for minor: `D` (the default), `F#m`, `Bb`. The bed, the pulse, the impacts and the notes move with it.
- **`seed`**: which notes of the key are played, 0 by default.

Without `score`, a film sounds exactly as it did before it existed, sample for sample. In the studio, `T` puts the cuts on the beats and keeps them there:

![the timeline of films/wake_01.json: beats, and three cuts on them](docs/beats.jpg)

A cut counts from the moment it is heard: the middle of its transition. It lands on the frame nearest to the beat, so within half a frame.

### The same specimen over several shots

Every shot starts its specimens over at age 0. `"start": 5` opens on a specimen that has lived 5 s, and `"continues": true` goes on from the age
the previous shot left them at. Repeat the generator, its seed and its settings, and the two sides of the transition show the same specimen:

```json
{ "generator": "physarum", "seed": 9, "seconds": 5, "mode": "phase", "zoom_to": 1.12 },
{ "generator": "physarum", "seed": 9, "seconds": 5, "mode": "dark", "zoom_from": 1.12, "zoom_to": 1.2,
  "continues": true, "transition": { "kind": "dissolve", "seconds": 1 } }
```

The camera does start over: open on the framing the previous shot ended with, or the two pictures slide apart during the dissolve.

### Several specimens in one shot

`layers` adds up to two generators to a shot. They share its clock, camera and microscope, and are merged into its G-buffer
*before* the optics: phase halos, bokeh and halation see a single specimen.

```json
{ "generator": "cells", "mode": "phase",
  "layers": [{ "generator": "physarum", "seed": 5, "density": 0.9, "merge": "noise", "amount": 0.5 }] }
```

| Key | Meaning |
|---|---|
| `merge` | `stack`: light crosses both, absorbance and optical paths add up; `depth`: the nearest hides the other; `noise`: a slowly moving membrane opens onto the layer |
| `amount` | 0 to 1: strength of the layer, or the share of the field the membrane uncovers |
| `soft` | width of the seam of `depth` and `noise` |
| `open_x`, `open_y`, `open_pull` | `noise` only: the membrane opens first around this point of the specimen, as far as `open_pull` (0 to 1) says; it follows the camera |
| `plane` | distance below the shot's own specimen, in focus units (negative: above) |
| `stain` | multiplies what this layer absorbs, 0 to 8: at 0 it is a clear specimen, seen only by its relief; shows most in bright field |
| `relief` | multiplies how strongly it bends light, -8 to 8: negative inverts its contrast; shows in phase, DIC and dark field |
| `glow` | light its matter gives off by itself, 0 (none, the default) to 8; shows in every mode |
| `generator`, `seed`, `density`, `scale`, `wobble`, `flow`, `fields` | as in a shot; the shot's `tracks` and `audio` drive its own generator only |
| `tracks` | keyframes of `amount`, `soft`, `plane`, `stain`, `relief`, `glow`, `density`, `scale`, `wobble`, `trail` or [the motion of the trail](#trails), e.g. `[{ "param": "amount", "keys": [{ "t": 0, "v": 0 }, { "t": 3, "v": 0.6 }] }]` |
| `audio` | the same parameters driven by the soundtrack, as in a shot: `[{ "param": "glow", "band": "bass", "amount": 0.9 }]` |

`density`, `scale` and `wobble` stay fixed on a simulated layer. The microscope mode, exposure and grade belong to the shot and act on all its layers.

![films/layers_01.json: stack, noise and depth merges](docs/layers.jpg)

[`films/pulse_01.json`](films/pulse_01.json): a layer that glows with the bass, one that takes up a stain, one that beats and glows.

![films/pulse_01.json: the light of one layer, by sound and by keyframes](docs/pulse.jpg)

### Trails

`trail`, in a shot or in one of its layers, makes that generator leave a trail: each frame shows what the one before held, a little fainter
and a little moved.

```json
{ "generator": "vogel", "mode": "phase", "start": 2, "trail": { "seconds": 1.2, "grow": 0.25 } }
```

| Key | Meaning, default |
|---|---|
| `seconds` | time after which a tenth of the trail is left, 0.05 to 10 (1) |
| `amount` | how much of it shows, 0 to 1 (1) |
| `drift_x`, `drift_y` | its own motion, in specimen units per second (0) |
| `grow`, `spin` | growth (0.2: a fifth larger) and rotation in radians, per second, around the centre of the picture (0) |
| `of` | whose picture it is made of: `shot`, `layer0` or `layer1` (that of the generator that has the trail) |

What does not move leaves nothing, and stays exactly as sharp as without a trail. The shot and each of its layers may have one, on `cells`,
`voronoi`, `vogel` and `fern`: the simulated ones have their own memory. The trail lies in the specimen, so the camera moves over it, and it
goes on through `continues`.

All but `seconds` can move during the shot, by the `tracks` and `audio` of the shot or layer that leaves the trail: `amount` is their parameter
`trail`, and the motion is `trail_drift_x`, `trail_drift_y`, `trail_grow` and `trail_spin`. What was already left stays where it went, so
a drift that swings from side to side draws a wave.

```json
"trail": { "seconds": 1.5, "amount": 0.15 },
"audio": [{ "param": "trail", "band": "bass", "amount": 0.85 }]
```

The sound adds to `amount` and the sum stays between 0 and 1, so a full trail can only fade: start low for one that comes with the beat, or
give a negative `amount` to the audio. At 0 the trail goes on unseen, and nothing is replayed when it comes back. Changing the motion starts the
trail over, and the studio waits for the hand to rest.

With `of`, a trail is made of another specimen of the shot, and lies with the one that has it: in its plane, under its `stain`, `relief` and
`glow`, merged as it is, moving by its own settings. Here the trail of the cells is made of the fern, then (below) without `of`, of the cells:

```json
{ "generator": "fern", "mode": "darkfield", "start": 3, "layers": [
  { "generator": "cells", "glow": 0.5, "stain": 0.3, "trail": { "seconds": 2, "spin": 0.5, "grow": 0.15, "of": "shot" } }] }
```

![a trail made of the fern, then of the cells that have it](docs/trail_of.jpg)

A simulation cannot be taken that way: its picture is not kept.

The trail is drawn on a grid of 720 lines whatever the output size, one step per frame, with checkpoints as for the simulations: a frame
reached by a jump or backwards is bit for bit the one the film plays. A jump far into a long shot replays the steps before it.

Each trail has its own steps: about 2.2 ms of GPU time per frame on an M4, whatever the output size, and up to 70 MiB, given back once
the film needs fewer. A shot with two layers and three trails takes 7 ms more per frame, and may no longer play at 60 fps.

The studio does not wait for them: it first shows the trail from what is still over a hundredth of it (twice its `seconds`), then runs the
rest while nothing else happens and draws the picture again. Until then the `stats` tab says `finishing the trail`; most trails look the
same, a bright one in dark field can miss a few faint strands. Snapshots, exports and the MCP server always use the whole trail.

![films/trail_01.json: a growing trail, a turning one, the trail of a layer](docs/trail.jpg)

[`films/wake_01.json`](films/wake_01.json) puts them together in 21.8 s, with sound: a trail that turns back, the wake of a fern shown before
the fern itself (its layer waits at `amount` 0, the cells wear its trail), one that opens on the bass, then three at once.

![films/wake_01.json: four shots, up to three trails each](docs/wake.jpg)

### Tall and square films

`--shape tall` or `square` turns the size of a preset or of `--size`; the film file stays the same. The specimens are the same too,
simulations included: a narrower picture shows less of them on the sides. When a subject is cut off or off centre, frame the shot again
for that shape only:

```json
{ "generator": "fern", "zoom_to": 1.2, "tall_zoom": 0.8, "tall_x": 0.15, "square_x": 0.1 }
```

`tall_zoom` multiplies the zoom of the shot, `tall_x` and `tall_y` move its camera by that many specimen units, all along the shot, on top
of its own moves; `square_*` do the same for a square. A 4:5 picture (`--size 1080x1350`) uses the tall ones.

Texts are made to fit: a title or a caption too wide is written smaller and brought back inside, the scale bar goes above a caption it has no
room beside, and gets shorter (50, 20, 10 µm...) if it would not fit. In a 9:16 picture they stay above the lowest 18 %, where phone apps tend to write
over the film. `render` and `estimate` tell what is still hard to read: texts over one another, too small, or out of the picture. In
a 16:9 or wider picture nothing moves: texts go exactly where the film puts them.

![films/launch_01.json in 9:16](docs/shapes.jpg)

### The film as a typed graph

`pblood graph` shows a film as nodes and wires, and turns such a graph back into a film. It is a view of the same `film.json`, not a second
format to keep in sync: only the settings the author wrote appear, and the round trip gives the same film.

```json
{ "nodes": [
    { "id": "c",     "kind": "clock",     "params": { "seconds": 4 } },
    { "id": "cells", "kind": "generator", "params": { "generator": "cells" },    "in": { "time": "c" } },
    { "id": "slime", "kind": "generator", "params": { "generator": "physarum" }, "in": { "time": "c", "state": "memory" } },
    { "id": "memory", "kind": "feedback", "in": { "layer": "slime" } },
    { "id": "mix",   "kind": "merge",     "params": { "merge": "noise", "amount": 0.5 }, "in": { "under": "cells", "over": "slime" } },
    { "id": "scope", "kind": "optics",    "params": { "mode": "phase" }, "in": { "layer": "mix" } },
    { "id": "film",  "kind": "output",    "params": { "name": "demo" }, "in": { "shots": ["scope"] } } ] }
```

| Node | Takes (`*` a list, `!` required) | Gives |
|---|---|---|
| `clock` | `after: Time` (the clock of the shot it continues) | `Time` |
| `field`, `track`, `soundtrack` | | `Field`, `Signal`, `Sound` |
| `audio` | `sound: Sound` | `Signal` |
| `generator` | `time: Time!`, `fields: Field*`, `signals: Signal*`, `state: State` | `Layer` (a G-buffer) |
| `feedback` | `layer: Layer!`, `signals: Signal*` | `State` |
| `merge` | `under: Layer!`, `over: Layer!`, `signals: Signal*` | `Layer` |
| `optics` | `layer: Layer!`, `signals: Signal*` | `Shot` |
| `overlay`, `transition` | `shot: Shot!` / `from: Shot!`, `to: Shot!` | `Shot` |
| `output` | `shots: Shot*!`, `sound: Sound` | the film |

A graph is refused, naming the node and the port, when a wire has the wrong type, a required input is empty, a node does not reach the output,
or a cycle does not go through a `feedback` node. Feedback stands for what a generator remembers from one frame to the next: `laminar`,
`venation` and `physarum` need one looping on themselves; on any other generator the same loop is its trail, and the node holds its
settings and takes what drives `trail`. Wired to another generator of the shot (not a simulated one), it makes the trail of that picture. `pblood graph` alone prints every kind with its settings.

The names you give to nodes are kept in the film, beside what they name: `"name"` in a track, an audio band, a field or a transition,
`"names": { "gen": "moss" }` in a shot (`clock`, `gen`, `memory`, `optics`, `overlay`), a layer (`gen`, `memory`, `merge`) or the film (`output`, `sound`).
They change nothing to the picture. A name like `s1.moss` follows its shot: it becomes `s0.moss` when the first shot goes. Nodes nobody named are called
after their place (`s1.gen`, `s1.merge1`, `s1.optics`), which changes with the edit. A node shared by two others is written in both places in
the film, and comes back as two nodes; the first one keeps the name. Two shots in a row on the same clock are one specimen going on: the second gets `continues`.

### Letting an agent edit films

`pblood mcp` serves the film tools over the Model Context Protocol, on stdio. Start it from the project folder:

```json
{ "mcpServers": { "procedural-blood": { "command": "/path/to/Procedural-Blood/build/pblood", "args": ["mcp"], "cwd": "/path/to/Procedural-Blood" } } }
```

| Tool | Does |
|---|---|
| `guide` | every name, unit and default of a film; short instructions tell the agent to read it first |
| `create_film`, `set_shot`, `remove_shot`, `add_transition`, `set_keyframes`, `cuts_on_beats` | edit a film; the whole film is validated before anything is saved. The answer gives the timeline, the edited shot, and what jumps at the cut of a continued shot |
| `inspect_graph`, `edit_graph`, `create_from_graph` | the same film as a typed graph: read it, rewire it (`add`, `remove`, `set`, `connect`, `disconnect`, `rename`), or write it whole |
| `inspect_film`, `render_frame`, `contact_sheet` | timeline, one frame (or a G-buffer view), evenly spaced frames, as images; wide, square or tall |
| `preview_film` | renders a small film with its sound for the person, and tells the agent what stills hide: how much each shot moves, jumps outside the cuts, stretches where nothing moves |
| `estimate_export` | how long an export would take and what it would weigh |
| `vary_shot` | the shot with other seeds and settings on one sheet, with tags, the `set_shot` fields and the measured look of each; sorted by a measure or by resemblance |
| `focus_sheet` | one frame at every focus on one sheet, with the share of the matter that is sharp at each |
| `verify` | renders frames forwards then backwards and compares them bit for bit |
| `export_film`, `export_status` | exports in a separate process; long exports are picked up, or stopped, with `export_status`, which gives the time left |

Films are read and written inside the project folder only, exports land in `out/`.

### Variations of a shot

`pblood focus` stops time on a frame and turns the focus from 0, the nearest plane, to 1. Each picture is the one the film would give with its
focus kept there, bit for bit, so its number can go straight into `focus_from`, `focus_to` or a key of `focus`; the one closest to the film's own is written in
amber. The percentage is the share of the matter blurred by less than 2 pixels at 1080p. Simulations are run once for the whole sheet; a trail is run again for each picture, since
it was left by a specimen seen at that focus.

`pblood vary` draws a shot again with other seeds and settings (`density`, `scale`, `wobble`, `flow`), within the bounds where its generator
looks good, and puts the frame at the middle of the shot on one sheet, each with its number. Number 0 is the shot as it is. Light, camera, LUT, extra layers,
keyframes and the age of the specimen stay the same, so only the shapes are compared; titles, sound and transition are left out. What a
generator ignores, or what barely shows in its picture, does not vary, nor does a setting the shot animates.

A variation depends only on the shot, `--seed`, `--spread` and its number: `--count 48` goes on where `--count 24` stopped, and `--pick 7`
writes the film with number 7 in place, keeping the rest of its text. `variants.json` gives, for each, the fields to change (as `set_shot` takes them) and
tags such as `dense`, `fine` or `irregular`. A tag is a setting in the lower or upper third of its bounds, not something measured in the picture.

`looks` is measured, on the frame shown and without its number:

| Measure | What it says | Read from |
|---|---|---|
| `cover` | mean density of the specimen, 0 to 1 | density plane |
| `size` | size of the shapes, line to line, in picture heights | its spectrum |
| `angle`, `alignment` | direction the shapes run along, in degrees, and how far they agree, 0 to 1 | its spectrum |
| `spectrum` | share of the detail in each octave, coarse to fine | its spectrum |
| `lightness`, `contrast`, `chroma`, `hue` | Oklab colour | finished picture |

`--sort` orders the sheet by one of them, `--like 7` by resemblance to number 7, all measures together. Among 16 settings of a generator, the
picture with the same settings and another seed comes first 62 times in 100 (by chance 6) and in the first three 82 times (by chance 19). Laminar flows are the
weak spot, 19 and 28: from one seed to the next they differ as much as from one setting to the next. Vogel spirals, which have no seed, are not counted.

### Do the measures agree with the eye?

`pblood triplets` renders 504 variations of seven generators under the same light and LUT, and writes `out/triplets/index.html`: 200 times,
"which of these two looks most like the one above?". Open it in a browser, no server needed. Answer with the arrow keys; answers are kept as you go, and one can stop and
come back in the same browser. Triplets are drawn at random, not by any measure. Twenty come back later with their sides swapped, to see how constant the judge is.

`pblood triplets --answers ~/Downloads/triplets-reponses.json` then says how often each measure, all of them together, and the tags agree with the answers, with 95 %
intervals. The answers stay valid when a measure changes: run `pblood triplets` again, then compare.

### Reference hashes

`--verify` compares a render with itself; `pblood golden` compares it with the past. It renders 66 frames of
[`golden/reference.json`](golden/reference.json) (every generator, microscope mode, transition, merge and field, animated merges, light and specimens of a layer, specimens that go on over two shots) at 1080p `--strict`, forwards
then backwards, and compares them with [`golden/hashes.json`](golden/hashes.json). It exits with 1 when a frame moved, and says whether the
scene moved (G-buffer) or only the picture (optics, grade, graphics, grain).

Two smaller sets go with them: 16 of its frames in 4K (every generator, microscope mode and kind of transition, the trails, every layer), and 3 as the files of an
EXR export with its passes. The EXR frames are also in the 1080p set: when they move alone, look at the linear output or at the file writer.

- **Hashes belong to a macOS build and a GPU.** On another one, the last recorded reference is used, and the answer says so. A difference there
  can come from the system: check with the commit that recorded the hashes.
- **`--bless`** after a change you want, then commit `hashes.json` with it. References of other systems are dropped if this one's pictures moved.
- Editing the reference film or its LUTs makes the hashes void, so tune other films instead.

### Drafts and estimates

- **`--format draft`**: H.264 from the hardware encoder, light on the processor. To look at, not to deliver.
- **`pblood estimate`** takes the options of `render`. It renders a burst in every shot and transition, sends 72 frames through the real
  encoder, and removes its trial file. It measures the machine as busy as it is: an export started later can differ.
- `--progress` lines end with the seconds left, at the pace held so far.

### Archival formats

- **`ffv1`** (`.mkv`): 16-bit RGB without any YUV conversion. With `--verify`, the file is decoded and compared with the rendered frames.
- **`exr`**: half floats, scene-linear BT.709, taken before the film curve, grade, graphics and grain. `--passes` adds one folder per
  G-buffer plane (`density`, `normal`, `depth`, `velocity`); each header says what its channels hold. `velocity` counts the camera: what is at `x` was at
  `x - v` on the frame before.
- **`--resume`** (`exr`, `png16`), after an interruption or an edit: keeps every frame that has not changed since, and draws the others.
  - It first prints the frames to draw again and why: specimen, camera, optics, trail, transition, sound, texts… `--plan` stops there.
  - A frame is recognised by what it is drawn from, whatever part of the film that comes from. So a caption or a LUT redraws no
    `exr`, which is taken before them; and after a moved cut, an `exr` that only changed number is renamed. A `png16` is not: its grain follows the number.
  - Another size, precision or build redraws everything. Each file is read again and compared with its hash before being kept.

### A film with its sources

A film names its LUTs and its sound by their path, seen from where the program runs. `pblood pack` gathers them, to move the film or to keep it:

```
out/launch_pack/
  film.json       the film as it was written, except for the names of its files
  sources/        its LUTs and its sound
  sources.json    the BLAKE3 digest of each, the version and build of the engine, the macOS and the GPU
```

- **`--film` takes the folder** as it takes a film, in every command and in the studio. Put in `films/`, it is in the list of films.
- **Checked before the first frame.** The files are looked for in the folder and nowhere else. If one is missing, changed or was never gathered, nothing is
  drawn and the error names each: `sources/a.cube is missing (it was looks/a.cube)`.
- **Notes, not errors**: a `film.json` edited since, another build of the engine, another macOS or GPU. The film is drawn, but the pictures may differ.
- **Nothing is overwritten**: `--out` must be a new folder. If a file is missing, no folder is made.
- Not in the folder: the engine itself, and the fonts of the titles, which belong to macOS. A file given by its whole path keeps only its name in
  `sources.json`, so that the folders of its author do not travel.

In the studio, `Pack with sources` (in `Export`) gathers the film as it is on screen, unsaved edits included.

### The studio

`Procedural Blood.app`, or `./build/pblood`, opens on the films there are. Click one to open it, duplicate it, or press Cmd+N for a new one:

![films](docs/home.jpg)

![studio](docs/viewer.jpg)

- **Where the films are**: in `films/` of the project the application was built in. Moved elsewhere, it keeps them in `Movies/Procedural Blood`, which
  it starts with a copy of these.
- **Leave to read the disk**: when the films are on an external disk, or in Documents, Desktop or Downloads, macOS asks once whether the application
  may read them. Until it is answered, the window says what it waits for. The answer holds after a new build: `build.sh` signs the application so
  that macOS knows it by its identifier. That signature is made on this Mac, without a certificate: it says nothing of who built it.
- **Shots**: `Add a shot`, the arrows and the bin next to it add, move and remove the shot under the playhead. `Titles` adds, writes and places its titles.
- **Export** (Cmd+E): H.264, HEVC or ProRes 4444, in HD or 4K, of the film on screen or of what loops. It goes on while you work, with the time
  left in the status bar. The file only gets its name in `out/` once it is whole: stopping an export leaves the last good one alone.
- **Knobs** (`Shot`, `Look`) drive the shot under the playhead; only those that act on its generator and microscope mode are shown.
  They edit the film in memory. **Cmd+S writes the file**, touching only the values you turned.
- **Keyframes**: a look knob is a constant until you press ◇, which sets a key at the playhead. From then on, turning it sets a key.
- **Growth fronts**: the pencil at the top, or `D`, then draw on the picture: the specimen grows [along that curve](#growth-fronts), and the panel holds the
  settings of its front. What is still to grow shows faintly while you draw. Drawing again replaces the curve and keeps the settings; a shot with
  layers has one front for each of its specimens, chosen above the picture.
- **Shape**: 16:9, 1:1 or 9:16, next to the title, or `W`. The knobs of its own framing (`tall_*`, `square_*`) appear with it, and `P` copies the
  export command for it.
- **Timeline**: shots, transitions, soundtrack and keyframes. Press or drag to scrub.
- **Cuts on the beat**: the timeline shows the beats of a `"synth"` film and marks a cut in yellow when it is heard on one. `T` moves every cut to its nearest
  beat, in one undo step, and stays on: a length you turn then goes from beat to beat, the shots after it keep theirs, and another tempo finds the cuts
  again. `T` once more frees them, where they are. Tempo, key and seed are the settings of the `soundtrack` node, in the graph.
- **Sound**: playing the film plays its soundtrack, kept within 45 ms of the picture's clock. An edit that changes the score is heard at once.
- **Loops**: press `L` near a cut to play it round and round, with a second on each side, or drag in the lane above the timeline (its ends can be
  moved), or press `I` and `O` at the playhead. The sound goes round with the picture, without a gap. What each turn starts from (trails, simulations)
  is kept ready, so that every turn shows, bit for bit, the frames of the film played from its beginning; when an edit changes it, the last
  picture stays while it is redone. `C` copies the bounds as `--from A --to B`, which `pblood render` takes, and `pblood view` to open on the same loop.
  `P` copies the whole export command, and says so when the file does not hold yet what is on screen. The loop is not written to the film.
- **One specimen alone**: in the graph (`N`), select a generator or a merge of a shot that has layers, then `A` shows its specimen alone and `E`
  hides it; again, and it all comes back. It shows as its merge brings it: amount, light and membrane included. Only the picture on screen changes: the film, its undo steps, its
  exports and its snapshots keep every layer. What is hidden is stepped all the same, simulation and trail, and still makes the trails of others (`of`).
- **Two variations in motion**: `pblood view --film F --shot N --compare 3,7` plays the film over that shot with variation 3 or 7, as `pblood vary`
  numbers them for the same `--seed` and `--spread` (0 is the shot as it is). `B` shows the other on the same frame, while the film plays and the
  sound goes on. An edit goes to both, except on what tells them apart. `Y` keeps the one on screen, in one undo step; `neither` goes back to
  the film. The file only changes with Cmd+S, and the graph shows the film without the variation. The hidden one has an engine of its own, which keeps
  its trails and simulations up with the film.
- **Jumps in simulations**: while the film rests, the studio runs its simulations (`laminar`, `venation`, `physarum`) ahead and keeps up to
  16 of their states, spread over the film, so that a jump replays few steps. The status bar says "getting ready to jump" meanwhile.
  They take 17 MB each (21 for `physarum`), given back when the film has no simulation left. The picture is the same with or without them.
- **Histogram** of the picture on screen, with the share of pixels in the first and last bins.
- **Nothing is lost**: every edit can be undone, a file changed by another program is never overwritten without a second Cmd+S, and
  leaving a film asks what to do with its unsaved edits. Those one chooses not to save are still kept in `out/unsaved_<name>.json`.

| Key | Action |
|---|---|
| N | the graph editor |
| Space | play / pause |
| M | sound on / off |
| ← → | step one frame (`Shift` = ±10) |
| ↑ ↓ | turn the selected knob one step (`Shift` = ±10) |
| Backspace | selected knob back to its default |
| K | add or remove a keyframe of the selected knob |
| D | draw a growth front on the picture, or stop (Escape too) |
| T | cuts on the beats of the film's music, or free |
| W | the picture in 16:9, square, then 9:16 |
| Cmd+Z / Cmd+Shift+Z | undo / redo |
| Cmd+S | write the film file |
| Cmd+O / Cmd+N | back to the films / a new film |
| Cmd+E | export |
| Home / End | jump to start / end, of the loop when there is one |
| L | loop over the nearest cut, or no loop any more |
| I / O | the loop starts / ends at the playhead |
| C | copy the loop's bounds for `pblood render` |
| P | copy the command that exports the loop, or the film without one |
| B / Y | comparing two variations: show the other / keep this one |
| 0 / 1 / 2 / 3 / 4 / 5 | preview: film / brightfield / phase contrast / dark field / DIC (Nomarski) / fluorescence |
| F1..F6 or V | debug view: final / `g0` density / `g1` normal+OPD / `g2` depth+CoC / `g3` velocity / false-color |
| G | preview another generator |
| `[` `]` / F | preview another focus / back to the film's |
| R | reload shader, film JSON, and `.cube` LUT (also automatic when a file is saved) |
| H | show / hide the histogram |
| S | snapshot (16-bit PNG) |

`--replay PATH` plays a script of what is done in the window, one JSON object per line, and `--headless` runs the studio without one: see
`app/words.blood` and `app/replay.blood`.

### The graph editor

The `graph` tab (or N) shows [the film's graph](#the-film-as-a-typed-graph), one lane per shot, under the live picture:

![graph editor](docs/graph.jpg)

- **Wires**: drag from the plug on the right of a card to a socket that takes that type. Click a wire, then Delete or the button that appears, to
  unplug it. Another generator dragged to `feedback.layer` makes the trail of its picture.
- **Pieces**: `layer`, `field`, `trail`, `track`, `audio`, `overlay`, `transition` and `shot` arrive wired to the selected node or to its shot. A new
  shot goes on from the one before it, with the same specimen and framing. A second list adds nodes you wire yourself.
- **Settings** of the selected node are in the panel: its name, knobs, choices, texts, and keyframes for a `track`.
- **Always a film**: a change that makes a valid film is applied at once. A wiring that does not yet is kept as a draft: the editor says
  what is missing and the picture shows the last complete film. Cmd+S never writes a draft.

| Key | Action |
|---|---|
| X or Delete | remove the selected node, or unplug the selected wire |
| Two-finger scroll, or drag the background | move the view |
| Cmd+scroll or pinch | zoom |
| = | see all of it |

Cards are placed by the editor: their position cannot be changed. Nodes nobody named are numbered again after
each edit, and an edit rewrites the JSON in its canonical order. `speed` is shown but edited in the file.

## Architecture

```
Blood (decides everything, deterministic)              Metal (one command buffer per frame)
-----------------------------------------              ------------------------------------
clock     t = frame / fps (ns)                         SIM     checkpointed replay, steps of trails   
film      shots, tracks, speed ramps, transitions      GEN     shot A -> G-buffer g0..g3 (HDR)
layers    more specimens under the same light          BLEND   extra layers folded into their shot,
fields    falloffs -> size / opacity / reveal   ---->          then shot B merged into A
sound     FFT per frame, or a score of the edit        OPTICS  bright / phase / dark / DIC / fluorescence, by the mask
overlay   titles, captions, scale bar, reticle         DOF     near / far bokeh + motion blur
gen       hero cells, fern, vein skeletons             HAL     two-octave film halation
export    FFmpeg pipe, PNG16 or EXR             <----  FINISH  ACES, LUT A/B, graphics, vignette, grain
```

- **One GPU contract.** `FrameU` (288 B) and the instance structs are declared in Blood. The headers of the shader *and* of the Objective-C engine are generated, and a stale one is refused at startup.
- **Explicit precision tiers.** `--strict` (`MTLMathModeSafe`, default) guarantees IEEE-stable bit-exact determinism verified by `--verify`; `--fast` (`MTLMathModeFast`) is opt-in for previews.
- **Single command buffer + GPU counters.** Two exceptions, committed ahead of their frame: the steps of a trail, and a simulation replayed over more than 30 steps after a jump. Per-pass times are raw GPU timestamps, and exports read back asynchronously through two buffers.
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
| `shots/tracks.blood`, `shots/trail.blood`, `shots/transfer.blood`, `shots/overlay.blood`, `shots/shape.blood` | animated parameters, inputs of each step of a trail, particle transfer between shots, titles and scale bars, tall and square pictures |
| `graph/kinds.blood`, `graph/graph.blood` | node kinds, ports and types; the graph and its JSON |
| `graph/check.blood`, `graph/film.blood`, `graph/edit.blood`, `graph/build.blood`, `graph/names.blood` | validation (`pkg/graph` for the cycles), film to graph and back, rewiring operations, whole pieces added to a shot, names of the nodes |
| `sound/analysis.blood`, `sound/score.blood` | per-frame FFT bands, soundtrack synthesised from the edit in the film's tempo and key |
| `films/*.json` | `launch_01` (25.5 s showcase), `physarum_01` (24 s), `layers_01` (13 s, merged layers), `pulse_01` (15 s, layers with their own light, driven by sound), `trail_01` (15 s, trails), `wake_01` (21.8 s, several trails, animated, borrowed, driven by sound), `germination_01` and `germination_02` (22 s, cut by an agent through the MCP server), `dna_01` (52 s, a title sequence made of gels, 2.39:1), `specimen_01` and `specimen_02_all6` (references) |
| `engine/native.blood`, `engine/assets.blood` | `extern service` over Metal engine, `.cube` LUT + blue noise upload |
| `export/export.blood`, `export/exr.blood` | pipelined FFmpeg ProRes/HEVC/H.264/FFV1 export, PNG16 and EXR sequences, BLAKE3 `--verify` |
| `export/pack.blood` | a film gathered with its sources: `pack`, `check`, and what is checked before drawing |
| `export/redo.blood` | `--resume` and `--plan`: what a frame is drawn from, what an edit leaves to keep |
| `export/golden.blood`, `golden/` | reference film and its recorded hashes, per macOS build and GPU |
| `export/estimate.blood`, `export/motion.blood`, `export/sound.blood` | how long an export will take, what moves in a film, level of the soundtrack |
| `export/through.blood` | one frame at every focus |
| `vary/vary.blood`, `export/sheet.blood` | variations of a shot: bounds, drawing, tags; contact sheets |
| `measure/look.blood` | what a picture looks like in a few numbers: cover, size, direction, spectrum, colour |
| `trial/triplets.blood`, `trial/page.html`, `trial/plates.json` | the 200 triplets: questions, page, report |
| `export/bench.blood`, `export/stats.blood` | benchmark suite with baselines, p50/p95 |
| `agent/server.blood`, `agent/edit.blood`, `agent/preview.blood` | `pblood mcp`: film tools for agents, validated JSON edits, strip and motion curve of a preview |
| `app/session.blood`, `app/viewer.blood` | a film being worked on, from opening to leaving; what each act does |
| `app/words.blood`, `app/shown.blood` | what is said between the studio and its window: the acts that come, the parts that go |
| `app/home.blood`, `app/movie.blood`, `app/titles.blood` | the list of films and their pictures; exports started from the window; titles of a shot |
| `engine/face.blood`, `native/pb_face.m` | loads the window's library, runs it on the main thread, hands it the pictures |
| `studio/` | the window, in Rust with Rune: home, panel, timeline, graph, dialogs. It draws what it is told and says what was done; `build.sh` makes the application |
| `core/path.blood`, `app/front.blood` | growth fronts: the curve and who it reaches when; drawing one on the picture |
| `app/looping.blood` | the loop: its bounds, its sound, what each turn starts from |
| `app/isolate.blood` | a specimen shown alone or hidden while a merge is being set |
| `app/versus.blood` | two variations compared in motion, each on its engine; the export command |
| `app/studio.blood`, `app/replay.blood` | what a knob edits, undo and keyframes; event scripts for tests |
| `app/nodes.blood`, `app/board.blood` | graph editor: placement of the cards; wiring, drafts and pieces |
| `native/pb_engine.m` | Metal engine (1 CB, `MTLCounterSampleBuffer`, atomic hot-reload, async readback ring) |
| `shaders/pblood.metal` | 16×16 tiled cells and Voronoi, agent-based Physarum, electrophoresis gels, Optics v2 (Bright/Phase/Dark/DIC/Fluorescence, bi-field DoF, `g3` motion blur, 2-oct halation, titles made of light) |

![physarum: 262,144 agents growing a transport network](docs/physarum.jpg)


Roadmap, audit and measurements: [`ROADMAP.md`](ROADMAP.md).
