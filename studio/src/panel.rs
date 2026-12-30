//! The panel on the right: the dials, lists and words of the open tab.

use rune::{Cursor, El, ScrollSpec, TextEdit, canvas_with, col, el, row, text};
use rune_kit::{Button, ButtonVariant, ControlSize, IconButton, Kit, SegmentedControl, Select, Slider, TextInput};

use crate::icons;
use crate::link::did;
use crate::parts::Row;
use crate::ui::{GRAPH, LOOK, PREVIEW, SHOT, TITLES, Ui, ink};
use crate::view::{does, histogram, rule, small};

const WIDE: f32 = 348.0;
const NAME: f32 = 96.0;
const VALUE: f32 = 56.0;

/// Order and names of the tabs, with the studio's own numbers.
const TABS: [(usize, &str); 5] = [(SHOT, "Shot"), (LOOK, "Look"), (TITLES, "Titles"), (GRAPH, "Graph"), (PREVIEW, "View")];

/// What a dial is called for whoever reads it: the film's own word, spaced.
fn plain(id: &str) -> String {
    id.replace('_', " ")
}

pub fn side(s: &Ui, k: &Kit, layer: &mut Vec<El>) -> El {
    let names: Vec<&str> = TABS.iter().map(|t| t.1).collect();
    let on = TABS.iter().position(|t| t.0 == s.now.tab);
    let tabs = SegmentedControl::new(&names, on).key("tabs").label("Panel").as_tabs().width(Some(WIDE - 24.0)).on_pick(|s: &mut Ui, i, _| s.tell(did("tab").n(TABS[i].0 as i64))).build(k);
    let mut rows = col().w_full().padding(12.0).gap(2.0);
    // the panel of the tab before is still there for a moment
    if s.panel.tab == s.now.tab {
        rows = match s.now.tab {
            TITLES => titles(s, k, rows, layer),
            PREVIEW => preview(s, k, rows, layer),
            tab => {
                if s.panel.rows.is_empty() {
                    rows = rows.child(empty(k, if tab == GRAPH { "Click a block of the graph to set it." } else { "Nothing to set here." }));
                }
                s.panel.rows.iter().fold(rows, |rows, r| rows.child(line(s, k, r, layer)))
            }
        };
    }
    col()
        .key("side")
        .w(WIDE)
        .h_full()
        .fill(k.c.bg_base)
        .child(histogram(s, k))
        .child(row().w_full().px(12.0).py(8.0).child(tabs))
        .child(rule(k))
        .child(col().key(format!("rows:{}", s.now.tab)).grow(1.0).w_full().min_h(0.0).scroll(ScrollSpec::default()).child(rows))
}

fn empty(k: &Kit, words: &str) -> El {
    text(words).font(k.ty.small).color(k.c.text_muted).wrap()
}

fn named(k: &Kit, name: &str, field: El) -> El {
    row().w_full().h(34.0).items_center().gap(8.0).child(text(plain(name)).font(k.ty.small).color(k.c.text_muted).truncate().w(NAME)).child(field)
}

/// The last word of an id such as `2.face`.
fn word(id: &str) -> &str {
    id.rsplit('.').next().unwrap_or(id)
}

fn line(s: &Ui, k: &Kit, r: &Row, layer: &mut Vec<El>) -> El {
    match r.form.as_str() {
        "head" => row()
            .w_full()
            .h(34.0)
            .items_center()
            .gap(8.0)
            .child(text(plain(&r.label)).font(k.ty.ui_medium).color(k.c.text_base).truncate().shrink())
            .child(text(plain(&r.text)).font(k.ty.small).color(k.c.text_faint)),
        "note" => named(k, &r.label, text(r.text.as_str()).font(k.ty.small).color(k.c.text_faint).truncate().shrink()),
        "choice" => {
            let id = r.id.clone();
            named(k, word(&r.label), list(s, k, &r.id, &r.of, &r.text, layer, move |s, v| s.tell(did("write").id(id.as_str()).text(v))))
        }
        "words" => named(k, word(&r.label), field(s, k, r)),
        _ => dial(s, k, r),
    }
    .key(format!("{}:{}", r.form, r.id))
}

/// A list to choose one word from.
pub fn list(s: &Ui, k: &Kit, id: &str, of: &[String], now: &str, layer: &mut Vec<El>, pick: impl Fn(&mut Ui, &str) + Clone + 'static) -> El {
    let (opens, open) = (id.to_owned(), s.list.as_deref() == Some(id));
    Select::new(format!("list:{id}"), of)
        .current((!now.is_empty()).then_some(now))
        .label(plain(id))
        .placeholder(plain(id))
        .control_size(ControlSize::Small)
        .fill()
        .open(open)
        .on_toggle(move |s: &mut Ui| s.list = if s.list.as_deref() == Some(opens.as_str()) { None } else { Some(opens.clone()) })
        .on_close(|s: &mut Ui| s.list = None)
        .on_choose(move |s: &mut Ui, v: &str, _| {
            s.list = None;
            pick(s, v);
        })
        .build(k, layer)
}

fn field(s: &Ui, k: &Kit, r: &Row) -> El {
    let key = s.field_key(&r.id);
    let Some(edit) = s.fields.get(&key) else { return el().grow(1.0) };
    let hint = match word(&r.id) {
        "dye" | "second" | "light" => "#rrggbb",
        "caption" => "Words on the picture",
        _ => "",
    };
    let (lens, id) = (key.clone(), r.id.clone());
    TextInput::new(edit)
        .placeholder(hint)
        .label(plain(&r.id))
        .width(None)
        .height(28.0)
        .on_edit_opt(move |s: &mut Ui| s.fields.get_mut(&lens))
        .on_change({
            let key = key.clone();
            move |s: &mut Ui, _| {
                if let Some(e) = s.fields.get(&key) {
                    let d = did("write").id(id.as_str()).text(e.text.as_str());
                    s.tell(d);
                }
            }
        })
        .on_submit(|_: &mut Ui, tx| tx.blur())
        .on_blur(|s: &mut Ui, _| s.sync_fields())
        .build(k)
        .key(key)
        .grow(1.0)
}

/// As many digits as the step asks for.
fn figure(v: f64, step: f64) -> String {
    let digits = if step >= 1.0 { 0 } else if step >= 0.1 { 1 } else if step >= 0.01 { 2 } else { 3 };
    let v = if v.abs() < 0.5 * 10f64.powi(-digits) { 0.0 } else { v };
    format!("{v:.*}", digits as usize)
}

fn dial(s: &Ui, k: &Kit, r: &Row) -> El {
    let v = s.dial(&r.id, r.value);
    let moves = r.mark == "between" || r.mark == "here";
    let ink = if moves { ink::moving() } else if r.on { k.c.text_base } else { k.c.text_muted };
    let id = r.id.clone();
    let slider = Slider::new(format!("dial:{}", r.id), v as f32)
        .range(r.lo as f32..=r.hi as f32)
        .step(r.step as f32)
        .label(plain(&r.id))
        .hide_label()
        .value_text(figure(v, r.step))
        .control_size(ControlSize::Small)
        .fill()
        .on_change(move |s: &mut Ui, v, done| s.turn(&id, f64::from(v), done))
        .build(k);
    let picks = r.id.clone();
    let name = text(plain(&r.label)).font(k.ty.small).color(ink).truncate().w(NAME).cursor(Cursor::Pointer).on_press(move |s: &mut Ui| s.tell(did("pick").id(picks.as_str())));
    let base = row().w_full().h(30.0).items_center().gap(8.0).radius(k.radius.sm);
    let base = if r.on { base.fill(k.c.layer_01) } else { base };
    base.child(name).child(el().grow(1.0).min_w(0.0).child(slider)).child(value(s, k, r, v)).child(keyed(k, r))
}

/// The figure of a dial, typed over when it is pressed.
fn value(s: &Ui, k: &Kit, r: &Row, v: f64) -> El {
    if let Some((id, edit)) = &s.typed
        && *id == r.id
    {
        let of = r.id.clone();
        return TextInput::new(edit)
            .label(format!("{}, exactly", plain(&r.id)))
            .width(Some(VALUE))
            .height(24.0)
            .on_edit_opt(|s: &mut Ui| s.typed.as_mut().map(|t| &mut t.1))
            .on_submit(move |s: &mut Ui, tx| {
                if let Some(v) = s.typed.take().and_then(|(_, e)| e.text.trim().replace(',', ".").parse::<f64>().ok()) {
                    s.turn(&of, v, true);
                }
                tx.blur();
            })
            .on_blur(|s: &mut Ui, _| s.typed = None)
            .build(k)
            .key("typed");
    }
    let (id, shown) = (r.id.clone(), figure(v, r.step));
    row().w(VALUE).justify_end().child(text(shown.as_str()).font(k.ty.mono).color(k.c.text_base)).cursor(Cursor::Text).help("Type a value").on_press(move |s: &mut Ui, tx: &mut rune::Tx| {
        let mut e = TextEdit::new(shown.clone());
        (e.anchor, e.focus) = (0, e.text.len());
        s.typed = Some((id.clone(), e));
        tx.focus("typed", false);
    })
}

/// A diamond for dials that can move in time: hollow when still, full on a keyframe.
fn keyed(k: &Kit, r: &Row) -> El {
    if r.mark == "never" {
        return el().size(18.0, 18.0);
    }
    let (full, faint) = (r.mark == "here", k.c.text_faint);
    let ink = if r.mark == "constant" { faint } else { ink::keyed() };
    let id = r.id.clone();
    canvas_with(move |[w, h], _| {
        let (x, y, r) = (w / 2.0, h / 2.0, 4.5);
        let points = vec![[x - r, y], [x, y - r], [x + r, y], [x, y + r]];
        if full { rune::Shape::new().fill(points, ink) } else { rune::Shape::new().stroke([points.clone(), vec![points[0]]].concat(), 1.25, ink) }
    })
    .size(18.0, 18.0)
    .hover_fill(k.c.hover)
    .radius(k.radius.xs)
    .label(format!("Keyframe of {}", plain(&r.id)))
    .help(if full { "Remove the keyframe here" } else { "Put a keyframe here" })
    .on_press(move |s: &mut Ui| {
        s.tell(did("pick").id(id.as_str()));
        s.tell(did("key").id(id.as_str()));
    })
}

fn titles(s: &Ui, k: &Kit, mut rows: El, layer: &mut Vec<El>) -> El {
    if s.panel.rows.is_empty() {
        rows = rows.child(empty(k, "No title in this shot."));
    }
    for r in &s.panel.rows {
        if r.form == "head" {
            let n: i64 = r.id.parse().unwrap_or(0);
            rows = rows.child(
                row()
                    .key(format!("head:{}", r.id))
                    .w_full()
                    .h(38.0)
                    .items_center()
                    .child(text(if r.label.is_empty() { format!("Title {}", n + 1) } else { r.label.clone() }).font(k.ty.ui_medium).color(k.c.text_base).truncate().shrink())
                    .child(el().grow(1.0))
                    .child(does(k, &icons::BIN, "Remove this title", "", move || did("cut_title").n(n))),
            );
        } else {
            rows = rows.child(line(s, k, r, layer));
        }
    }
    rows.child(el().h(8.0)).child(
        row().child(Button::new("Add a title").icon(&icons::PLUS).variant(ButtonVariant::Neutral).control_size(ControlSize::Small).on_press(|s: &mut Ui| s.tell(did("add_title"))).build(k)),
    )
}

/// How the film is looked at, which the film does not hold, and what it costs.
fn preview(s: &Ui, k: &Kit, rows: El, layer: &mut Vec<El>) -> El {
    let n = &s.now;
    let views = &s.words.views;
    let of = views.clone();
    let view = list(s, k, "view", views, &n.view, layer, move |s, v| s.tell(did("view").n(of.iter().position(|x| x == v).unwrap_or(0) as i64)));
    let mut modes = vec!["as in the film".to_owned()];
    modes.extend(s.words.modes.iter().cloned());
    let of = modes.clone();
    let mode = list(s, k, "lighting", &modes, modes.get(n.lit).map_or("", |m| m), layer, move |s, v| s.tell(did("preview_mode").n(of.iter().position(|x| x == v).unwrap_or(0) as i64)));
    let focus = row()
        .grow(1.0)
        .items_center()
        .gap(6.0)
        .child(text(format!("{:.2}", n.focus)).font(k.ty.mono).color(k.c.text_base))
        .child(does(k, &icons::BACK, "Nearer", "[", || did("focus").v(-0.02)))
        .child(does(k, &icons::FORTH, "Farther", "]", || did("focus").v(0.02)))
        .child(small(k, "As in the film", || did("focus_auto")));
    let proxy = row()
        .grow(1.0)
        .gap(6.0)
        .child(switch(k, "Proxy", n.light, "Q", "light"))
        .child(switch(k, "Histogram", n.hud, "H", "hud"));
    let rows = rows.child(empty(k, "None of this is written in the film.")).child(el().h(4.0)).child(named(k, "show", view)).child(named(k, "lighting", mode)).child(named(k, "focus", focus)).child(named(k, "picture", proxy));
    let names = ["simulation and drawing", "blend", "optics", "depth of field", "halation", "finish", "all of the GPU", "processor"];
    let most = n.stages.iter().copied().fold(0.01, f64::max);
    let rows = rows.child(el().h(10.0)).child(text("Time of the last picture").font(k.ty.small_medium).color(k.c.text_base));
    let rows = names.iter().zip(&n.stages).fold(rows, |rows, (name, ms)| {
        let part = (ms / most) as f32;
        rows.child(
            row()
                .w_full()
                .h(24.0)
                .items_center()
                .gap(8.0)
                .child(text(*name).font(k.ty.small).color(k.c.text_muted).truncate().w(140.0))
                .child(el().w(((WIDE - 240.0) * part).max(1.0)).h(6.0).radius(3.0).fill(ink::accent()))
                .child(el().grow(1.0))
                .child(text(format!("{ms:.2} ms")).font(k.ty.small).color(k.c.text_faint)),
        )
    });
    rows.child(el().h(6.0)).child(text(format!("{} MiB of memory, {} MiB on the GPU", n.rss, n.gpu)).font(k.ty.small).color(k.c.text_faint))
}

fn switch(k: &Kit, label: &str, on: bool, key: &str, act: &'static str) -> El {
    Button::new(label).variant(if on { ButtonVariant::Contrast } else { ButtonVariant::Neutral }).control_size(ControlSize::Small).pressed(on).shortcut(key).on_press(move |s: &mut Ui| s.tell(did(act))).build(k)
}

/// The buttons of the graph's own tools.
pub fn tool(k: &Kit, icon: &'static rune::Icon, label: &str, key: &str, act: &'static str) -> El {
    IconButton::new(icon).label(label).help(label).shortcut(key).control_size(ControlSize::Small).on_press(move |s: &mut Ui| s.tell(did(act))).build(k)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn figures_show_what_the_step_can_change() {
        assert_eq!(figure(1.234, 0.01), "1.23");
        assert_eq!(figure(12.0, 1.0), "12");
        assert_eq!(figure(-0.0004, 0.01), "0.00");
        assert_eq!(figure(0.125, 0.005), "0.125");
    }

    #[test]
    fn ids_of_titles_read_as_words() {
        assert_eq!(word("3.face"), "face");
        assert_eq!(plain("zoom_from"), "zoom from");
    }
}
