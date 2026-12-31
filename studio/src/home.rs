//! The films there are, and a new one.

use rune::{Cx, El, ScrollSpec, SurfaceFit, TextEdit, col, el, row, text};
use rune_kit::{Button, ButtonVariant, ControlSize, Dialog, Kit, TextInput};

use crate::icons;
use crate::link::did;
use crate::parts::Card;
use crate::ui::{NewFilm, Ui, ink};
use crate::view::{bar, exported, rule, waiting};

const WIDE: f32 = 264.0;
const TALL: f32 = WIDE * 9.0 / 16.0;

impl Ui {
    pub fn start_new(&mut self) {
        let mut name = TextEdit::new(String::new());
        name.focused = true;
        self.new_film = Some(NewFilm { name, r#gen: self.home.gens.first().cloned().unwrap_or_default() });
    }

    fn make(&mut self) {
        let Some(n) = self.new_film.take() else { return };
        let name = n.name.text.trim().to_owned();
        self.opening = Some(if name.is_empty() { "film".into() } else { name.clone() });
        self.tell(did("new").id(n.r#gen).text(name));
    }
}

pub fn home(s: &Ui, k: &Kit, cx: &mut Cx<Ui>, layer: &mut Vec<El>) -> El {
    let h = &s.home;
    let left = text("Procedural Blood").font(k.ty.ui_medium).color(k.c.text_base);
    let right = row().items_center().gap(12.0).child(exported(s, k)).child(Button::new("New film").icon(&icons::PLUS).variant(ButtonVariant::Contrast).shortcut("⌘N").on_press(|s: &mut Ui| s.start_new()).build(k));
    let page = col().w_full().h_full().child(bar(s, k, cx, left, right)).child(rule(k));
    if let Some(name) = &s.opening {
        return page.child(waiting(k, &format!("Opening {name}…")));
    }
    new_film(s, k, layer);
    let mut body = col().w_full().padding(28.0).gap(20.0);
    if !h.note.is_empty() {
        body = body.child(text(h.note.as_str()).font(k.ty.ui).color(k.c.danger.fg).wrap());
    }
    if h.films.is_empty() && h.note.is_empty() {
        body = body.child(text("No film in films/ yet. Start one with New film.").font(k.ty.ui).color(k.c.text_muted));
    }
    let cards = h.films.iter().fold(row().w_full().flex_wrap().gap(20.0), |r, f| r.child(card(s, k, f)));
    page.child(col().key("films").grow(1.0).w_full().min_h(0.0).scroll(ScrollSpec::default()).child(body.child(cards)))
}

fn card(s: &Ui, k: &Kit, f: &Card) -> El {
    let picture = el().size(WIDE, TALL).fill(ink::stage());
    let picture = match s.thumbs.get(&f.path) {
        Some((_, img)) => picture.pixels_fit(&img.pixels(), SurfaceFit::Fit),
        None => picture.center().child(text(if f.broken.is_empty() { "" } else { "Cannot be read" }).font(k.ty.small).color(k.c.text_faint)),
    };
    let facts = if f.broken.is_empty() {
        format!("{:.0} s   {} {}   {}", f.seconds, f.shots, if f.shots == 1 { "shot" } else { "shots" }, f.gens.join(", "))
    } else {
        f.broken.clone()
    };
    let (path, name, from) = (f.path.clone(), f.name.clone(), f.path.clone());
    let copy = rune_kit::IconButton::new(&icons::COPY)
        .label(format!("Duplicate {}", f.name))
        .help("Duplicate")
        .control_size(ControlSize::Small)
        .on_press(move |s: &mut Ui| {
            s.opening = Some("the copy".into());
            s.tell(did("copy").text(from.as_str()));
        })
        .build(k);
    let words = row()
        .w_full()
        .padding(10.0)
        .items_center()
        .gap(6.0)
        .child(
            col()
                .grow(1.0)
                .min_w(0.0)
                .gap(2.0)
                .child(text(f.name.as_str()).font(k.ty.ui_medium).color(k.c.text_base).truncate())
                .child(text(facts).font(k.ty.small).color(if f.broken.is_empty() { k.c.text_muted } else { k.c.danger.fg }).truncate()),
        )
        .child(copy);
    let c = col().key(format!("film:{}", f.path)).w(WIDE).radius(k.radius.lg).clip_rounded(k.radius.lg).fill(k.c.layer_01).border(1.0, k.c.border_base).hover_border(k.c.border_strong).label(format!("Open {}", f.name)).child(picture).child(words);
    if f.broken.is_empty() { c.on_press(move |s: &mut Ui| s.open(&path, &name)) } else { c }
}

fn new_film(s: &Ui, k: &Kit, layer: &mut Vec<El>) {
    let Some(n) = &s.new_film else { return };
    let name = TextInput::new(&n.name)
        .placeholder("Name")
        .label("Name of the film")
        .width(None)
        .on_edit_opt(|s: &mut Ui| s.new_film.as_mut().map(|n| &mut n.name))
        .on_submit(|s: &mut Ui, _| s.make())
        .build(k)
        .key("new-name");
    let gens = s.home.gens.iter().fold(row().w_full().flex_wrap().gap(8.0), |r, g| {
        let (on, pick) = (*g == n.r#gen, g.clone());
        r.child(
            row()
                .key(format!("gen:{g}"))
                .h(36.0)
                .w(140.0)
                .gap(8.0)
                .px(10.0)
                .items_center()
                .radius(k.radius.md)
                .fill(if on { k.c.layer_03 } else { k.c.layer_01 })
                .hover_fill(k.c.layer_03)
                .border(1.0, if on { ink::accent() } else { k.c.border_base })
                .child(el().size(12.0, 12.0).radius(3.0).fill(ink::block(g)))
                .child(text(g.as_str()).font(k.ty.small_medium).color(k.c.text_base))
                .on_press(move |s: &mut Ui| {
                    if let Some(n) = &mut s.new_film {
                        n.r#gen = pick.clone();
                    }
                }),
        )
    });
    let foot = row()
        .w_full()
        .gap(8.0)
        .justify_end()
        .child(Button::new("Cancel").variant(ButtonVariant::Ghost).on_press(|s: &mut Ui| s.new_film = None).build(k))
        .child(Button::new("Create").variant(ButtonVariant::Contrast).on_press(|s: &mut Ui| s.make()).build(k));
    let body = col().w_full().padding(16.0).gap(16.0).child(name).child(text("What its first shot shows").font(k.ty.small).color(k.c.text_muted)).child(gens).child(foot);
    Dialog::new("new-film", "New film").width(492.0).fit().open(true).on_close(|s: &mut Ui| s.new_film = None).child(body).build(k, layer);
}
