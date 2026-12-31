//! What the window remembers of its own, how it takes what the studio says, and its keys. Everything
//! about the film belongs to the studio.

use std::cell::Cell;
use std::collections::HashMap;
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::Arc;
use std::time::{Duration, Instant};

use rune::{App, AppSpec, CloseResponse, Color, ColorScheme, Image, ImageCache, Key, KeyEvent, QuitResponse, TextEdit, Titlebar, Tx, Waker};
use rune_kit::{Kit, NodeGraphState, PaletteSeed};

use crate::front::Stroke;
use crate::link::{Did, Link, did};
use crate::parts::{Board, Film, Hist, Home, Movie, Now, Panel, Words};
use crate::{board, view};

/// Tabs as the studio numbers them.
pub const SHOT: usize = 0;
pub const LOOK: usize = 1;
pub const PREVIEW: usize = 2;
pub const GRAPH: usize = 3;
pub const TITLES: usize = 4;

pub const BAR: f32 = 48.0;

/// How long the studio may stay silent at first before the window says what can hold it back.
const PATIENCE: Duration = Duration::from_secs(3);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Place {
    Waiting,
    Home,
    Studio,
}

/// What to do once the unsaved edits are dealt with.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Leaving {
    Films,
    Quit,
}

/// A dial under the hand: the studio's own value lags behind it.
pub struct Held {
    pub id: String,
    pub v: f64,
    pub done: bool,
}

pub struct NewFilm {
    pub name: TextEdit,
    pub r#gen: String,
}

/// What to export, while it is being chosen.
#[derive(Clone, Copy)]
pub struct Export {
    pub format: usize,
    pub large: bool,
}

pub struct Ui {
    pub link: &'static Link,
    pub k: Rc<Kit>,
    pub place: Place,
    since: Instant,
    pub opening: Option<String>,
    pub words: Rc<Words>,
    pub now: Now,
    pub film: Rc<Film>,
    pub panel: Rc<Panel>,
    pub board: Rc<Board>,
    pub hist: Rc<Hist>,
    pub home: Rc<Home>,
    /// Fields being typed in, by what they stand for.
    pub fields: HashMap<String, TextEdit>,
    pub held: Option<Held>,
    /// The dial whose value is being typed.
    pub typed: Option<(String, TextEdit)>,
    /// The list that is open.
    pub list: Option<String>,
    pub ask: Option<Leaving>,
    pub new_film: Option<NewFilm>,
    pub export: Option<Export>,
    pub movie: Option<Movie>,
    pub stroke: Stroke,
    pub graph: NodeGraphState,
    /// Room the graph has, as last laid out; at first, that of the window as it opens.
    pub stage: Cell<[f32; 2]>,
    /// The camera of the graph has yet to be put on it.
    pub graph_new: bool,
    /// Frame the press on the loop lane began at.
    pub lane_from: u64,
    images: Option<ImageCache>,
    pub thumbs: HashMap<String, (i64, Image)>,
    /// How many of them were there to be drawn.
    ready: usize,
    /// Whether the window says that it is held back.
    slow: bool,
}

/// The studio's own colours, over the kit's.
pub mod ink {
    use rune::Color;
    pub fn accent() -> Color {
        Color::srgb(0x48be96)
    }
    pub fn playhead() -> Color {
        Color::srgb(0xffd678)
    }
    pub fn moving() -> Color {
        Color::srgb(0xe8b054)
    }
    pub fn keyed() -> Color {
        Color::srgb(0xf8c460)
    }
    pub fn stage() -> Color {
        Color::srgb(0x030808)
    }

    pub fn block(g: &str) -> Color {
        Color::srgb(match g {
            "cells" => 0x226860,
            "laminar" => 0x26547a,
            "voronoi" => 0x5c5280,
            "vogel" => 0x8a622e,
            "fern" => 0x42703a,
            "venation" => 0x804242,
            "gel" => 0x96542c,
            "physarum" => 0x8c7628,
            _ => 0x2c4a4c,
        })
    }

    /// The colour of a wire as the head of a block that gives it, under white words.
    pub fn dim(t: &str) -> Color {
        Color::srgb(match t {
            "Time" | "time" => 0x3f4b58,
            "Field" | "field" => 0x5c3f66,
            "Signal" | "signal" => 0x6e5a30,
            "Sound" | "sound" => 0x6c3d35,
            "State" | "state" => 0x3a4870,
            "Layer" | "layer" => 0x2a6450,
            _ => 0x2c4a4c,
        })
    }

    pub fn wire(t: &str) -> Color {
        Color::srgb(match t {
            "Time" | "time" => 0x96a8be,
            "Field" | "field" => 0xc480d6,
            "Signal" | "signal" => 0xf8c460,
            "Sound" | "sound" => 0xe87a62,
            "State" | "state" => 0x7896f0,
            "Layer" | "layer" => 0x54cea0,
            "Shot" | "shot" => 0xecf6f0,
            _ => 0x7f9a98,
        })
    }
}

fn kit() -> Kit {
    Kit::from_palette(PaletteSeed { bg: Color::srgb(0x081416), fg: Color::srgb(0xe6f0ec), accent: ink::accent() })
}

impl Ui {
    fn new(link: &'static Link) -> Ui {
        Ui {
            link,
            k: Rc::new(kit()),
            place: Place::Waiting,
            since: Instant::now(),
            opening: None,
            words: Rc::default(),
            now: Now::default(),
            film: Rc::default(),
            panel: Rc::default(),
            board: Rc::default(),
            hist: Rc::default(),
            home: Rc::default(),
            fields: HashMap::new(),
            held: None,
            typed: None,
            list: None,
            ask: None,
            new_film: None,
            export: None,
            movie: None,
            stroke: Stroke::default(),
            graph: NodeGraphState::new(),
            stage: Cell::new([1092.0, 660.0]),
            graph_new: true,
            lane_from: 0,
            images: None,
            thumbs: HashMap::new(),
            ready: 0,
            slow: false,
        }
    }

    pub fn tell(&self, d: Did) {
        self.link.tell(d);
    }

    /// The name a word field is kept under: what it is about may be renamed while it is typed in.
    pub fn field_key(&self, id: &str) -> String {
        let of = if self.panel.tab == GRAPH { self.board.nodes.iter().position(|n| n.id == self.board.pick).unwrap_or(0) } else { self.now.shot };
        format!("word:{}:{of}:{id}", self.panel.tab)
    }

    /// Brings the fields in step with the panel, but for the one being typed in.
    pub fn sync_fields(&mut self) {
        let panel = self.panel.clone();
        let mut kept = HashMap::new();
        for r in panel.rows.iter().filter(|r| r.form == "words") {
            let key = self.field_key(&r.id);
            let edit = match self.fields.remove(&key) {
                Some(e) if e.focused || e.text == r.text => e,
                _ => TextEdit::new(r.text.clone()),
            };
            kept.insert(key, edit);
        }
        self.fields = kept;
    }

    pub fn dial(&self, id: &str, v: f64) -> f64 {
        self.held.as_ref().filter(|h| h.id == id).map_or(v, |h| h.v)
    }

    /// Puts `v` on a dial; `done` ends the gesture, and with it one step of undo.
    pub fn turn(&mut self, id: &str, v: f64, done: bool) {
        if self.held.as_ref().is_none_or(|h| h.id != id || h.done) {
            self.tell(did("pick").id(id));
        }
        self.tell(did("turn").id(id).v(v).over());
        if done {
            self.tell(did("release"));
        }
        self.held = Some(Held { id: id.to_owned(), v, done });
    }

    /// Goes back to the films or quits, asking first when edits would be lost.
    pub fn leave(&mut self, to: Leaving) {
        if self.edited() || (to == Leaving::Quit && self.exporting()) {
            self.ask = Some(to);
        } else {
            self.go(to, false);
        }
    }

    pub fn go(&mut self, to: Leaving, anyway: bool) {
        self.ask = None;
        let n = i64::from(anyway);
        match to {
            Leaving::Films => self.tell(did("open").text("").n(n)),
            Leaving::Quit => self.tell(did("quit").n(n)),
        }
    }

    /// The studio has not said a word for a while: most often the system makes it wait for the user's
    /// leave to read the disk its films are on.
    pub fn held_back(&self) -> bool {
        self.place == Place::Waiting && self.since.elapsed() >= PATIENCE
    }

    pub fn edited(&self) -> bool {
        self.place == Place::Studio && self.now.edited
    }

    pub fn exporting(&self) -> bool {
        self.movie.as_ref().is_some_and(|m| m.end.is_empty())
    }

    pub fn save_and_go(&mut self, to: Leaving) {
        if self.edited() {
            self.tell(did("save"));
        }
        self.go(to, false);
    }

    pub fn start_export(&mut self) {
        self.export = Some(Export { format: 0, large: false });
    }

    pub fn open(&mut self, path: &str, name: &str) {
        if self.opening.is_none() {
            self.opening = Some(name.to_owned());
            self.tell(did("open").text(path));
        }
    }

    /// Takes what the studio said. Whether there was anything.
    fn take(&mut self, tx: &mut Tx) -> bool {
        let m = self.link.mail();
        let mut news = false;
        if let Some(home) = m.at_home {
            let place = if home { Place::Home } else { Place::Studio };
            if place != self.place {
                self.fields.clear();
                self.held = None;
                self.typed = None;
                self.list = None;
                self.ask = None;
                self.new_film = None;
                self.export = None;
                self.graph_new = true;
            }
            self.place = place;
            self.opening = None;
            news = true;
        }
        if let Some(x) = m.words {
            self.words = Rc::new(x);
            news = true;
        }
        if let Some(x) = m.home {
            self.home = Rc::new(x);
            self.load_thumbs();
            news = true;
        }
        if let Some(x) = m.film {
            self.film = Rc::new(x);
            news = true;
        }
        if let Some(x) = m.now {
            news |= self.now != x || self.stroke.sent;
            self.now = x;
            // the curve is where the stroke was, or the stroke was refused
            if self.stroke.sent || !self.now.drawing {
                self.stroke = Stroke::default();
            }
        }
        let paneled = m.panel.is_some();
        if let Some(x) = m.panel {
            self.panel = Rc::new(x);
            if self.held.as_ref().is_some_and(|h| h.done) {
                self.held = None;
            }
            news = true;
        }
        let boarded = m.board.is_some();
        if let Some(x) = m.board {
            self.board = Rc::new(x);
            board::rebuild(self, tx);
            news = true;
        }
        if paneled || boarded {
            self.sync_fields();
        }
        if let Some(x) = m.hist {
            self.hist = Rc::new(x);
            news = true;
        }
        if let Some(x) = m.movie {
            self.movie = Some(x);
            news = true;
        }
        if let Some(text) = m.copy {
            tx.copy(text);
        }
        if self.graph_new && self.place == Place::Studio && self.now.tab == GRAPH && self.stage.get()[0] > 0.0 && !self.board.nodes.is_empty() {
            board::rebuild(self, tx);
            news = true;
        }
        if self.link.is_gone() {
            tx.quit();
        }
        news
    }

    fn load_thumbs(&mut self) {
        let Some(images) = &self.images else { return };
        let home = self.home.clone();
        self.thumbs.retain(|p, _| home.films.iter().any(|f| f.path == *p));
        for f in home.films.iter().filter(|f| !f.picture.is_empty()) {
            if self.thumbs.get(&f.path).is_some_and(|(when, _)| *when == f.when) {
                continue;
            }
            if let Ok(png) = std::fs::read(&f.picture) {
                self.thumbs.insert(f.path.clone(), (f.when, images.load_scaled(png, 264.0, 2.0)));
            }
        }
    }
}

fn setup(s: &mut Ui, waker: Waker) {
    s.images = Some(ImageCache::new(waker.clone()));
    s.link.set_waker(waker);
    let link = s.link;
    std::thread::spawn(move || {
        std::thread::sleep(PATIENCE);
        link.wake();
    });
}

fn poll(s: &mut Ui, _: f64, tx: &mut Tx) -> bool {
    // they are read apart: one that has come since is drawn now
    let ready = s.thumbs.values().filter(|(_, i)| i.is_ready()).count();
    let came = std::mem::replace(&mut s.ready, ready) != ready;
    let held_back = s.held_back();
    let slow = std::mem::replace(&mut s.slow, held_back) != held_back;
    s.take(tx) || came || slow
}

fn on_key(s: &mut Ui, ev: &KeyEvent, tx: &mut Tx) -> bool {
    // Enter is the main button of a dialog
    if ev.key == Key::Enter && s.list.is_none() {
        if let Some(to) = s.ask {
            s.save_and_go(to);
            return true;
        }
        if s.export.is_some() {
            view::send_export(s);
            return true;
        }
    }
    if s.ask.is_some() || s.new_film.is_some() || s.export.is_some() || s.list.is_some() {
        return false;
    }
    if ev.mods.cmd || ev.mods.ctrl {
        return match &ev.key {
            Key::Command('n') if s.place == Place::Home => {
                s.start_new();
                true
            }
            Key::Command('o') if s.place == Place::Studio => {
                s.leave(Leaving::Films);
                true
            }
            Key::Command('e') if s.place == Place::Studio => {
                s.start_export();
                true
            }
            Key::Command('s') if s.place == Place::Studio => {
                s.tell(did("save"));
                true
            }
            Key::Command('z' | 'Z') if s.place == Place::Studio => {
                s.tell(did(if ev.mods.shift { "redo" } else { "undo" }));
                true
            }
            _ => false,
        };
    }
    if s.place != Place::Studio {
        return false;
    }
    let big = if ev.mods.shift { 10 } else { 1 };
    let on_graph = s.now.tab == GRAPH;
    // a focused node or wire keeps its own keys
    let d = match &ev.key {
        Key::Left => did("step").n(-big),
        Key::Right => did("step").n(big),
        Key::Up => did("nudge").n(big),
        Key::Down => did("nudge").n(-big),
        Key::Home => did("home"),
        Key::End => did("end"),
        Key::Backspace => did("reset"),
        Key::Escape if s.now.drawing => did("draw"),
        Key::Delete if on_graph => did("cut_node"),
        Key::Function(n @ 1..=6) => did("view").n(i64::from(*n) - 1),
        Key::Text(t) => match t.as_str() {
            " " => did("play"),
            "0" | "1" | "2" | "3" | "4" | "5" => did("preview_mode").n(t.parse().unwrap_or(0)),
            "m" => did("mute"),
            "v" => did("next_view"),
            "g" => did("preview_gen"),
            "[" => did("focus").v(-0.02),
            "]" => did("focus").v(0.02),
            "f" => did("focus_auto"),
            "r" => did("reload"),
            "h" => did("hud"),
            "q" => did("light"),
            "w" => did("next_shape"),
            "t" => did("magnet"),
            "s" => did("snap"),
            "k" => did("key"),
            "n" => did("graph"),
            "d" => did("draw"),
            "i" => did("loop_from"),
            "o" => did("loop_to"),
            "l" => did("loop"),
            "c" => did("copy_loop"),
            "p" => did("copy_export"),
            "b" => did("flip"),
            "y" => did("keep_side"),
            "x" if on_graph => did("cut_node"),
            "a" if on_graph => did("alone"),
            "e" if on_graph => did("leave_out"),
            "=" | "+" if on_graph => {
                s.graph.fit_graph(tx);
                return true;
            }
            _ => return false,
        },
        _ => return false,
    };
    s.tell(d);
    true
}

/// The studio decides when the window may close: it still has to put its things away.
fn may_quit(s: &mut Ui) -> bool {
    // before its first word the studio has nothing to put away, and may not be able to hear
    if s.link.is_gone() || !s.link.has_spoken() {
        return true;
    }
    s.leave(Leaving::Quit);
    false
}

fn on_open_files(s: &mut Ui, files: &[PathBuf], _: &mut Tx) {
    let Some(p) = files.first() else { return };
    let path = p.display().to_string();
    if s.place == Place::Studio {
        s.tell(did("open").text(path));
    } else {
        s.open(&path, &p.file_stem().unwrap_or_default().to_string_lossy());
    }
}

fn app(title: String, size: (f32, f32)) -> App<Ui> {
    let spec = AppSpec { min_size: Some((1080.0, 660.0)), setup: Some(setup), poll: Some(poll), on_key: Some(on_key), ..AppSpec::new(title, size, || Ui::new(Link::get()), view::view) };
    App::new(spec).titlebar(Titlebar::new(BAR)).color_scheme(ColorScheme::Dark)
}

pub fn run(title: String) -> Result<(), String> {
    // the program's arguments are the studio's; Rune's own, for tests, come apart
    let flags = std::env::var("PBLOOD_WINDOW").unwrap_or_default();
    app(title, (1440.0, 900.0))
        .args(flags.split_whitespace().map(str::to_owned).collect::<Vec<_>>())
        .standard_menus()
        .on_close_request(|s, _| if may_quit(s) { CloseResponse::Close } else { CloseResponse::Defer })
        .on_quit_request(|s, _| if may_quit(s) { QuitResponse::Quit } else { QuitResponse::Defer })
        .on_quit(|s, _| {
            // the system may end the process as soon as this returns
            s.tell(did("quit").n(1));
            s.link.wait_gone(if s.link.has_spoken() { Duration::from_secs(4) } else { Duration::from_millis(200) });
        })
        .on_open_files(on_open_files)
        .try_run()
}

/// Draws recorded parts without a window: `parts` holds one per line, `args` are Rune's own
/// (`--snap out.png`, `--script`, `--size`). `acts` are done first.
pub fn still(parts: &str, picture: Option<&[u8]>, args: Vec<String>) -> Result<(), String> {
    let link = Link::get();
    for line in parts.lines().filter(|l| l.starts_with('{')) {
        link.show(line.as_bytes()).map_err(|e| e.to_string())?;
    }
    if let Some(png) = picture {
        let cache = ImageCache::new(Arc::new(|| {}));
        let img = cache.load(png.to_vec());
        let _ = img.wait();
        let (w, h, rgba) = img.pixels().to_rgba().ok_or("cannot read the picture")?;
        link.still(w, h, rgba)?;
    }
    app("Procedural Blood".into(), (1440.0, 900.0)).args(args).try_run()?;
    while let Some(line) = link.take(Duration::ZERO) {
        println!("{line}");
    }
    Ok(())
}
