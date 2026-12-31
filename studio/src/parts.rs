//! What the studio says there is to draw (`app/shown.blood`, `app/home.blood`), one object per part of
//! the window.

use serde::Deserialize;

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Now {
    pub frame: u64,
    pub shot: usize,
    pub code: String,
    pub second: f64,
    pub playing: bool,
    pub busy: String,
    pub status: String,
    pub muted: bool,
    pub light: bool,
    pub hud: bool,
    pub magnet: bool,
    pub preview: bool,
    pub view: String,
    /// Lighting put over the film's, from 1; 0 for the film's own.
    pub lit: usize,
    pub mode: String,
    pub r#gen: String,
    pub focus: f32,
    pub width: u64,
    pub height: u64,
    pub strict: bool,
    pub fps: f64,
    pub rss: u64,
    pub gpu: u64,
    pub stages: Vec<f64>,
    pub tab: usize,
    pub edited: bool,
    pub leaving: bool,
    /// A growth front is being drawn, for the generator `on` of those `of` the shot. Its curve on the
    /// picture, `u`, `v` after `u`, `v`, and the share of it the front has run.
    pub drawing: bool,
    pub on: usize,
    pub of: Vec<String>,
    pub front: Vec<f32>,
    pub run: f32,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Title {
    pub text: String,
    pub at: f64,
    pub hold: f64,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Shot {
    pub at: f64,
    pub seconds: f64,
    pub r#gen: String,
    pub mode: String,
    pub cut: String,
    pub cut_for: f64,
    pub layers: u64,
    pub trail: bool,
    pub keys: Vec<f64>,
    pub titles: Vec<Title>,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Mark {
    pub at: f64,
    pub strong: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Side {
    pub id: u64,
    pub tags: String,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Film {
    pub name: String,
    pub path: String,
    pub total: u64,
    pub fps: u32,
    pub shape: String,
    pub scored: bool,
    pub tempo: f64,
    pub key: String,
    pub sound: bool,
    pub shots: Vec<Shot>,
    pub beats: Vec<Mark>,
    pub cuts: Vec<Mark>,
    pub wave: Vec<f32>,
    pub loops: bool,
    pub from: u64,
    pub to: u64,
    pub sides: Vec<Side>,
    pub side: usize,
    pub aside: String,
    pub undo: u64,
    pub redo: u64,
}

impl Film {
    /// Length in seconds, never zero.
    pub fn span(&self) -> f64 {
        (self.total as f64 / f64::from(self.fps.max(1))).max(0.001)
    }
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Row {
    pub form: String,
    pub id: String,
    pub label: String,
    pub value: f64,
    pub lo: f64,
    pub hi: f64,
    pub step: f64,
    pub mark: String,
    pub on: bool,
    pub text: String,
    pub of: Vec<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Panel {
    pub tab: usize,
    pub rows: Vec<Row>,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Port {
    pub name: String,
    pub takes: String,
    pub needed: bool,
    pub full: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Node {
    pub id: String,
    pub title: String,
    pub note: String,
    pub kind: String,
    pub gives: String,
    pub x: f32,
    pub y: f32,
    pub h: f32,
    pub lane: usize,
    pub hidden: bool,
    pub loose: bool,
    pub ports: Vec<Port>,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Wire {
    pub from: String,
    pub to: String,
    pub port: String,
    pub gives: String,
    pub far: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Lane {
    pub top: f32,
    pub tall: f32,
    pub name: String,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Board {
    pub w: f32,
    pub h: f32,
    pub pick: String,
    pub draft: bool,
    pub why: String,
    pub specimen: bool,
    pub nodes: Vec<Node>,
    pub wires: Vec<Wire>,
    pub lanes: Vec<Lane>,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Hist {
    /// Red, green, blue and luma, 128 bins each; empty when it is not measured.
    pub bins: Vec<u32>,
    pub low: f32,
    pub high: f32,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Words {
    pub modes: Vec<String>,
    pub gens: Vec<String>,
    pub cuts: Vec<String>,
    pub pieces: Vec<String>,
    pub kinds: Vec<String>,
    pub types: Vec<String>,
    pub views: Vec<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Card {
    pub path: String,
    pub name: String,
    pub seconds: f64,
    pub fps: u32,
    pub shots: u64,
    pub gens: Vec<String>,
    pub picture: String,
    pub when: i64,
    pub broken: String,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Home {
    pub films: Vec<Card>,
    pub gens: Vec<String>,
    pub note: String,
    pub busy: bool,
}

/// The last export.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Movie {
    pub out: String,
    pub done: u64,
    pub total: u64,
    pub left: u64,
    /// Empty while it is going, then `done`, `stopped` or `failed`.
    pub end: String,
    pub note: String,
}

#[derive(Clone, Debug, Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub enum Part {
    Now(Now),
    Film(Film),
    Panel(Panel),
    Board(Board),
    Hist(Hist),
    Words(Words),
    Home(Home),
    Movie(Movie),
    Copy { text: String },
}

/// Parts that came since the window last looked. Of each kind only the last one counts.
#[derive(Default)]
pub struct Mail {
    pub now: Option<Now>,
    pub film: Option<Film>,
    pub panel: Option<Panel>,
    pub board: Option<Board>,
    pub hist: Option<Hist>,
    pub words: Option<Words>,
    pub home: Option<Home>,
    pub movie: Option<Movie>,
    pub copy: Option<String>,
    /// Whether the list of films is what is on now, when that changed.
    pub at_home: Option<bool>,
}

impl Mail {
    pub fn put(&mut self, part: Part) {
        match part {
            Part::Now(x) => self.now = Some(x),
            Part::Film(x) => {
                self.film = Some(x);
                self.at_home = Some(false);
            }
            Part::Panel(x) => self.panel = Some(x),
            Part::Board(x) => self.board = Some(x),
            Part::Hist(x) => self.hist = Some(x),
            Part::Words(x) => self.words = Some(x),
            Part::Home(x) => {
                self.home = Some(x);
                self.at_home = Some(true);
            }
            Part::Movie(x) => self.movie = Some(x),
            Part::Copy { text } => self.copy = Some(text),
        }
    }
}
