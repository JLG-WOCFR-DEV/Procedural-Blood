//! The window as a whole: the bar, the picture, what is around it, and what it asks.

use rune::{Cx, El, Icon, SurfaceFit, canvas_with, col, el, row, text};
use rune_kit::{Button, ButtonVariant, ControlSize, Dialog, IconButton, Kit, SegmentedControl};

use crate::link::{Did, did};
use crate::ui::{BAR, Export, GRAPH, Leaving, PREVIEW, Place, Ui, ink};
use crate::{board, front, home, icons, panel, timeline};

pub const SHAPES: [&str; 3] = ["16:9", "1:1", "9:16"];

pub fn view(s: &Ui, cx: &mut Cx<Ui>) -> El {
    // a click must not take the keys away from the transport
    cx.keyboard_focus_only();
    let k = &*s.k;
    let mut layer = Vec::new();
    let (key, body) = match s.place {
        Place::Waiting => ("waiting", col().w_full().h_full().child(bar(s, k, cx, el(), el())).child(if s.held_back() { held_back(k) } else { waiting(k, "Opening the studio…") })),
        Place::Home => ("home", home::home(s, k, cx, &mut layer)),
        Place::Studio => ("studio", studio(s, k, cx, &mut layer)),
    };
    if let Some(e) = s.export {
        export(s, k, e, &mut layer);
    }
    if let Some(to) = s.ask {
        ask(s, k, to, &mut layer);
    }
    rune_kit::root(body.key(key).fill(k.c.page), layer)
}

pub fn waiting(k: &Kit, what: &str) -> El {
    col().grow(1.0).w_full().center().child(text(what).font(k.ty.ui).color(k.c.text_muted))
}

/// Nothing came from the studio yet, for longer than it takes.
fn held_back(k: &Kit) -> El {
    let line = |t: &'static str| text(t).font(k.ty.ui).color(k.c.text_muted);
    let words = col()
        .items_center()
        .gap(8.0)
        .child(text("Waiting for access to your films").font(k.ty.ui_medium).color(k.c.text_base))
        .child(line("If macOS asks whether Procedural Blood may read your files, choose Allow. The message may be behind another window."))
        .child(line("Already refused? Allow it in System Settings > Privacy & Security > Files and Folders, then open it again."));
    col().key("held back").grow(1.0).w_full().center().child(words)
}

/// The top of the window, which also moves it.
pub fn bar(_: &Ui, k: &Kit, cx: &Cx<Ui>, left: El, right: El) -> El {
    row()
        .key("bar")
        .w_full()
        .h(BAR)
        .items_center()
        .gap(12.0)
        .px(12.0)
        .window_drag()
        .fill(k.c.bg_base)
        .child(el().w((cx.titlebar_inset() - 12.0).max(0.0)))
        .child(left.shrink())
        .child(el().grow(1.0))
        .child(right)
}

/// A button that is only an icon and does one thing in the studio.
pub fn does(k: &Kit, icon: &'static Icon, label: &str, keys: &str, d: impl Fn() -> Did + 'static) -> El {
    let mut b = IconButton::new(icon).label(label).help(label).control_size(ControlSize::Regular).on_press(move |s: &mut Ui| s.tell(d()));
    if !keys.is_empty() {
        b = b.shortcut(keys);
    }
    b.build(k)
}

pub fn small(k: &Kit, label: &str, d: impl Fn() -> Did + 'static) -> El {
    Button::new(label).variant(ButtonVariant::Neutral).control_size(ControlSize::Small).on_press(move |s: &mut Ui| s.tell(d())).build(k)
}

fn studio(s: &Ui, k: &Kit, cx: &mut Cx<Ui>, layer: &mut Vec<El>) -> El {
    let f = &s.film;
    let left = row()
        .items_center()
        .gap(8.0)
        .child(Button::new("Films").icon(&icons::BACK).variant(ButtonVariant::Ghost).help("All films").shortcut("⌘O").on_press(|s: &mut Ui| s.leave(Leaving::Films)).build(k))
        .child(text(f.name.as_str()).font(k.ty.ui_medium).color(k.c.text_base).truncate())
        .child(el().size(6.0, 6.0).radius(3.0).fill(if s.now.edited { ink::moving() } else { k.c.bg_base }).label(if s.now.edited { "Unsaved edits" } else { "" }));
    let shape = ["wide", "square", "tall"].iter().position(|x| *x == f.shape);
    let right = row()
        .items_center()
        .gap(6.0)
        .child(does(k, &icons::UNDO, "Undo", "⌘Z", || did("undo")))
        .child(does(k, &icons::REDO, "Redo", "⇧⌘Z", || did("redo")))
        .child(el().w(6.0))
        .child(SegmentedControl::new(&SHAPES, shape).key("shape").label("Shape of the picture").width(Some(168.0)).on_pick(|s: &mut Ui, i, _| s.tell(did("shape").n(i as i64))).build(k))
        .child(el().w(6.0))
        .child(IconButton::new(&icons::PENCIL).label("Draw a growth front").help("Draw a growth front").shortcut("D").pressed(s.now.drawing).on_press(|s: &mut Ui| s.tell(did("draw"))).build(k))
        .child(does(k, &icons::CAMERA, "Save this frame as a picture", "S", || did("snap")))
        .child(Button::new("Export").icon(&icons::EXPORT).variant(ButtonVariant::Neutral).shortcut("⌘E").on_press(|s: &mut Ui| s.start_export()).build(k))
        .child(
            Button::new("Save")
                .variant(if s.now.edited { ButtonVariant::Contrast } else { ButtonVariant::Neutral })
                .shortcut("⌘S")
                .on_press(|s: &mut Ui| s.tell(did("save")))
                .build(k),
        );
    let middle = row().grow(1.0).w_full().min_h(0.0).items_stretch().child(stage(s, k, cx, layer)).child(panel::side(s, k, layer));
    col().w_full().h_full().child(bar(s, k, cx, left, right)).child(rule(k)).child(middle).child(rule(k)).child(timeline::strip(s, k, cx)).child(status(s, k))
}

pub fn rule(k: &Kit) -> El {
    el().w_full().h(1.0).fill(k.c.border_base)
}

/// The picture, or the graph with the picture in its corner.
fn stage(s: &Ui, k: &Kit, cx: &mut Cx<Ui>, layer: &mut Vec<El>) -> El {
    let base = col().key("stage").grow(1.0).h_full().min_w(0.0).fill(ink::stage()).clip_soft(0.0);
    let laid = cx.layout_size("stage");
    if let Some(size) = laid
        && size != s.stage.replace(size)
        && s.graph_new
    {
        // the graph can be framed now
        s.link.wake();
    }
    let size = laid.unwrap_or([1100.0, 600.0]);
    let base = if s.now.tab == GRAPH {
        let ratio = s.now.width.max(1) as f32 / s.now.height.max(1) as f32;
        let (w, h) = if ratio >= 1.0 { (240.0, 240.0 / ratio) } else { (220.0 * ratio, 220.0) };
        let small = picture(s, "small").size(w, h).radius(k.radius.md).border(1.0, k.c.border_strong).absolute(size[0] - w - 14.0, size[1] - h - 14.0);
        base.child(board::graph(s, k, size)).child(small).child(board::tools(s, k, layer))
    } else {
        let base = base.child(picture(s, "picture").grow(1.0).w_full().min_h(0.0));
        if s.now.drawing { front::over(s, k, size).into_iter().fold(base, El::child) } else { base }
    };
    let base = if s.film.sides.len() > 1 { base.child(compared(s, k)) } else { base };
    if s.film.aside.is_empty() { base } else { base.child(note(k, &s.film.aside, small(k, "Show all", || did("show_all"))).absolute(14.0, size[1] - 50.0)) }
}

fn picture(s: &Ui, key: &str) -> El {
    el().key(key.to_owned()).native_surface(s.link.surface(), SurfaceFit::Fit).label("The film")
}

/// A strip of words over the picture, with something to do about them.
pub fn note(k: &Kit, words: &str, act: El) -> El {
    row().items_center().gap(10.0).px(12.0).h(36.0).radius(k.radius.md).fill(k.c.layer_02).border(1.0, k.c.border_strong).child(text(words).font(k.ty.small).color(k.c.text_base)).child(act)
}

/// The variations being compared.
fn compared(s: &Ui, k: &Kit) -> El {
    let names: Vec<String> = s.film.sides.iter().map(|x| format!("Variation {}", x.id)).collect();
    let tags = s.film.sides.get(s.film.side).map_or("", |x| x.tags.as_str());
    row()
        .items_center()
        .gap(10.0)
        .px(10.0)
        .h(44.0)
        .radius(k.radius.md)
        .fill(k.c.layer_02)
        .border(1.0, k.c.border_strong)
        .absolute(14.0, 14.0)
        .child(SegmentedControl::new(&names, Some(s.film.side)).key("sides").label("Variation shown").width(Some(220.0)).on_pick(|s: &mut Ui, i, _| s.tell(did("show_side").n(i as i64))).build(k))
        .child(text(tags).font(k.ty.small).color(k.c.text_muted))
        .child(small(k, "Keep this one", || did("keep_side")))
        .child(small(k, "Stop comparing", || did("end_compare")))
}

/// What happened last, and how the picture is doing.
fn status(s: &Ui, k: &Kit) -> El {
    let n = &s.now;
    let said = if n.busy.is_empty() { n.status.as_str() } else { n.busy.as_str() };
    let total: f64 = n.stages.get(6).copied().unwrap_or(0.0);
    let mut facts = format!("{} × {}", n.width, n.height);
    if n.light {
        facts.push_str(" proxy");
    }
    if n.playing && n.fps > 0.0 {
        facts.push_str(&format!("   {:.0} fps", n.fps));
    }
    facts.push_str(&format!("   GPU {total:.1} ms"));
    let mut line = row().w_full().h(26.0).items_center().gap(12.0).px(12.0).fill(k.c.bg_base).child(text(said).font(k.ty.small).color(k.c.text_muted).truncate().shrink()).child(el().grow(1.0)).child(exported(s, k));
    if n.preview {
        line = line.child(
            text(format!("preview only: {} {} {}", n.view, n.r#gen, n.mode)).font(k.ty.small).color(ink::moving()).on_press(|s: &mut Ui| s.tell(did("tab").n(PREVIEW as i64))).help("These settings are not in the film").key("aside"),
        );
    }
    line.child(text(facts).font(k.ty.small).color(k.c.text_faint).key("facts"))
}

fn ask(s: &Ui, k: &Kit, to: Leaving, layer: &mut Vec<El>) {
    let edited = s.edited();
    let stops = to == Leaving::Quit && s.exporting();
    let foot = row()
        .w_full()
        .padding(16.0)
        .gap(8.0)
        .child(if edited { Button::new("Don't save").variant(ButtonVariant::Ghost).on_press(move |s: &mut Ui| s.go(to, true)).build(k) } else { el() })
        .child(el().grow(1.0))
        .child(Button::new("Cancel").variant(ButtonVariant::Neutral).on_press(|s: &mut Ui| s.ask = None).build(k))
        .child(
            Button::new(if edited { "Save" } else { "Quit" })
                .variant(ButtonVariant::Contrast)
                .on_press(move |s: &mut Ui| s.save_and_go(to))
                .build(k),
        );
    let (what, why) = match (edited, stops) {
        (true, false) => ("Save your edits?", "The film has edits that are not in its file yet."),
        (true, true) => ("Save your edits?", "The film has edits that are not in its file yet. Quitting also stops the export."),
        _ => ("Stop the export?", "The film being exported is not finished. Quitting stops it."),
    };
    Dialog::new("ask", what)
        .description(why)
        .width(420.0)
        .fit()
        .open(true)
        .on_close(|s: &mut Ui| s.ask = None)
        .child(foot)
        .build(k, layer);
}

/// The formats there are to choose from here, as `render --format` names them, and what each is for.
const FORMATS: [(&str, &str, &str); 3] =
    [("h264", "H.264", "To send and to put online."), ("hevc", "HEVC", "10 bits per colour, for fine gradients."), ("prores", "ProRes 4444", "To go on working in an editing program. Large files.")];

/// What Export does.
pub fn send_export(s: &mut Ui) {
    if let Some(e) = s.export.take() {
        s.tell(did("export").id(FORMATS[e.format].0).n(if e.large { 2 } else { 1 }));
    }
}

fn export(s: &Ui, k: &Kit, e: Export, layer: &mut Vec<El>) {
    let names: Vec<&str> = FORMATS.iter().map(|f| f.1).collect();
    let set = |f: fn(&mut Export, usize)| {
        move |s: &mut Ui, i: usize, _: &mut rune::Tx| {
            if let Some(e) = &mut s.export {
                f(e, i);
            }
        }
    };
    let part = if s.film.loops { format!("Only what loops: frames {} to {}.", s.film.from, s.film.to) } else { format!("The whole film: {:.1} s.", s.film.span()) };
    let foot = row()
        .w_full()
        .gap(8.0)
        .child(
            Button::new("Copy the command")
                .variant(ButtonVariant::Ghost)
                .on_press(|s: &mut Ui| {
                    s.export = None;
                    s.tell(did("copy_export"));
                })
                .build(k),
        )
        .child(
            Button::new("Pack with sources")
                .variant(ButtonVariant::Ghost)
                .on_press(|s: &mut Ui| {
                    s.export = None;
                    s.tell(did("pack"));
                })
                .build(k),
        )
        .child(el().grow(1.0))
        .child(Button::new("Cancel").variant(ButtonVariant::Neutral).on_press(|s: &mut Ui| s.export = None).build(k))
        .child(
            Button::new("Export")
                .variant(ButtonVariant::Contrast)
                .on_press(send_export)
                .build(k),
        );
    let body = col()
        .w_full()
        .padding(16.0)
        .gap(14.0)
        .child(SegmentedControl::new(&names, Some(e.format)).key("format").label("Format").width(Some(468.0)).on_pick(set(|e, i| e.format = i)).build(k))
        .child(text(FORMATS[e.format].2).font(k.ty.small).color(k.c.text_muted))
        .child(SegmentedControl::new(&["1080p", "4K"], Some(usize::from(e.large))).key("size").label("Size").width(Some(200.0)).on_pick(set(|e, i| e.large = i == 1)).build(k))
        .child(text(part).font(k.ty.small).color(k.c.text_muted))
        .child(foot);
    Dialog::new("export", "Export the film").width(500.0).fit().open(true).on_close(|s: &mut Ui| s.export = None).child(body).build(k, layer);
}

/// How the last export is doing.
pub fn exported(s: &Ui, k: &Kit) -> El {
    let Some(m) = &s.movie else { return el() };
    let said = |words: String, ink| text(words).font(k.ty.small).color(ink).truncate();
    let line = row().key(format!("movie:{}", m.end)).items_center().gap(8.0);
    match m.end.as_str() {
        "" => {
            let part = m.done as f32 / m.total.max(1) as f32;
            let mut words = format!("Exporting {:.0} %", part * 100.0);
            if m.done > 1 {
                words.push_str(&format!(", {} left", spell(m.left)));
            }
            line.child(said(words, k.c.text_base))
                .child(el().w(120.0).h(4.0).radius(2.0).fill(k.c.layer_03).child(el().w(120.0 * part).h(4.0).radius(2.0).fill(ink::accent())))
                .child(small(k, "Stop", || did("stop_export")))
        }
        "done" => line.child(said(format!("Exported {}", m.out), k.c.text_base)).child(small(k, "Show in Finder", || did("show_export"))),
        "stopped" => line.child(said("Export stopped".into(), k.c.text_muted)),
        _ => line.child(said(format!("Export failed: {}", m.note), k.c.danger.fg)),
    }
}

fn spell(seconds: u64) -> String {
    if seconds < 60 { format!("{seconds} s") } else { format!("{} min {:02} s", seconds / 60, seconds % 60) }
}

/// Red, green and blue under luma, with what is crushed and blown at the ends.
pub fn histogram(s: &Ui, k: &Kit) -> El {
    let h = s.hist.clone();
    if h.bins.len() < 512 {
        return el().w_full().h(0.0);
    }
    let words = format!("{:.1} % black   {:.1} % white", h.low * 100.0, h.high * 100.0);
    let luma = k.c.text_base.alpha(0.75);
    let plot = canvas_with(move |[w, tall], _| {
        let mut shape = rune::Shape::new();
        // the ends hold the background: they would flatten everything else
        let top = (0..512).filter(|i| i % 128 != 0 && i % 128 != 127).map(|i| h.bins[i]).max().unwrap_or(1).max(1) as f32;
        let y = |v: u32| tall - (v as f32 / top).min(1.0).sqrt() * (tall - 2.0);
        let x = |i: usize| i as f32 / 127.0 * w;
        for (c, ink) in [0xe0524a_u32, 0x58c06a, 0x5486e8].into_iter().enumerate() {
            let mut points = vec![[0.0, tall]];
            points.extend((0..128).map(|i| [x(i), y(h.bins[c * 128 + i])]));
            points.push([w, tall]);
            shape = shape.fill(points, rune::Color::srgb(ink).alpha(0.3));
        }
        let line: Vec<[f32; 2]> = (0..128).map(|i| [x(i), y(h.bins[384 + i])]).collect();
        shape.stroke(line, 1.0, luma)
    });
    col()
        .w_full()
        .gap(4.0)
        .padding(12.0)
        .child(plot.w_full().h(56.0).label("Histogram"))
        .child(text(words).font(k.ty.text_xsmall).color(k.c.text_faint))
}
