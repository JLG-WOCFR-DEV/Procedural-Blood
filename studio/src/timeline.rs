//! The film along its time: what loops, the shots and how they pass into each other, their titles and
//! keyframes, the sound with its beats.

use rune::{Color, Cursor, Cx, Drag, El, LineCap, Phase, Shape, canvas_with, col, el, row, text};
use rune_kit::{IconButton, Kit};

use crate::link::did;
use crate::ui::{Ui, ink};
use crate::view::{does, small};
use crate::{icons, view};

const LANE: f32 = 16.0;
const SHOTS: f32 = 40.0;
const TITLES: f32 = 16.0;
const WAVE: f32 = 34.0;
const TALL: f32 = LANE + SHOTS + TITLES + WAVE + 8.0;

/// How far from an end of the loop a press still takes it, in points.
const NEAR: f32 = 7.0;

pub fn strip(s: &Ui, k: &Kit, cx: &mut Cx<Ui>) -> El {
    col().w_full().px(12.0).fill(k.c.bg_base).child(transport(s, k)).child(lanes(s, k, cx)).child(el().h(6.0))
}

fn transport(s: &Ui, k: &Kit) -> El {
    let n = &s.now;
    let f = &s.film;
    let play = IconButton::new(if n.playing { &icons::PAUSE } else { &icons::PLAY })
        .label(if n.playing { "Pause" } else { "Play" })
        .help(if n.playing { "Pause" } else { "Play" })
        .shortcut("Space")
        .variant(rune_kit::IconButtonVariant::Contrast)
        .on_press(|s: &mut Ui| s.tell(did("play")))
        .build(k);
    let mut left = row()
        .items_center()
        .gap(4.0)
        .child(does(k, &icons::FIRST, "To the start", "Home", || did("home")))
        .child(does(k, &icons::BACK, "One frame back", "←", || did("step").n(-1)))
        .child(play)
        .child(does(k, &icons::FORTH, "One frame on", "→", || did("step").n(1)))
        .child(does(k, &icons::LAST, "To the end", "End", || did("end")))
        .child(el().w(8.0))
        .child(text(n.code.as_str()).font(k.ty.mono).color(k.c.text_base))
        .child(text(format!("/ {:.1} s", f.span())).font(k.ty.small).color(k.c.text_faint))
        .child(el().w(8.0))
        .child(does(k, &icons::LOOP, if f.loops { "Stop looping" } else { "Loop around this cut" }, "L", || did("loop")));
    if f.sound {
        left = left.child(does(k, if n.muted { &icons::SILENT } else { &icons::SOUND }, if n.muted { "Sound" } else { "Mute" }, "M", || did("mute")));
    }
    if f.scored {
        let on = n.magnet;
        left = left
            .child(IconButton::new(&icons::MAGNET).label("Cut on the beat").help("Cut on the beat").shortcut("T").pressed(on).on_press(|s: &mut Ui| s.tell(did("magnet"))).build(k))
            .child(text(format!("{:.0} bpm   {}", f.tempo, f.key)).font(k.ty.small).color(k.c.text_faint));
    }
    let right = row()
        .items_center()
        .gap(4.0)
        .child(small(k, "Add a shot", || did("add_shot")))
        .child(does(k, &icons::BACK, "Move this shot earlier", "", || did("move_shot").n(-1)))
        .child(does(k, &icons::FORTH, "Move this shot later", "", || did("move_shot").n(1)))
        .child(does(k, &icons::BIN, "Remove this shot", "", || did("cut_shot")));
    row().w_full().h(44.0).items_center().child(left).child(el().grow(1.0)).child(right)
}

fn lanes(s: &Ui, k: &Kit, cx: &mut Cx<Ui>) -> El {
    let f = s.film.clone();
    let w = cx.layout_size("lanes").map_or(1400.0, |x| x[0]);
    let span = f.span();
    let at = move |t: f64| (t / span) as f32 * w;
    let last = f.total.saturating_sub(1).max(1);
    let frame_x = move |n: u64| n as f32 / last as f32 * w;
    let (quiet, faint, edge) = (k.c.layer_02, k.c.text_faint, k.c.border_strong);
    let drawn = f.clone();
    let shot = s.now.shot;
    let ground = canvas_with(move |[w, _], _| {
        let f = &drawn;
        let at = |t: f64| (t / span) as f32 * w;
        let mut d = Shape::new().rounded_rect([0.0, 3.0, w, LANE - 6.0], 5.0, quiet);
        if f.loops {
            let (a, b) = (frame_x(f.from), frame_x(f.to));
            d = d.rounded_rect([a, 3.0, (b - a).max(2.0), LANE - 6.0], 5.0, ink::accent().alpha(0.55));
            for x in [a, b] {
                d = d.rounded_rect([x - 2.0, 1.0, 4.0, LANE - 2.0], 2.0, ink::accent());
            }
        }
        for m in &f.beats {
            let x = at(m.at);
            d = d.line([x, LANE], [x, TALL - 4.0], 1.0, LineCap::Butt, faint.alpha(if m.strong { 0.35 } else { 0.12 }));
        }
        for (i, x) in f.shots.iter().enumerate() {
            let (a, b) = (at(x.at), at(x.at + x.seconds));
            let on = i == shot;
            let fill = ink::block(&x.r#gen);
            d = d.rounded_rect([a + 1.0, LANE + 1.0, (b - a - 2.0).max(1.0), SHOTS - 2.0], 5.0, if on { fill } else { fill.alpha(0.6) });
            if on {
                d = outline(d, [a + 1.0, LANE + 1.0, (b - a - 2.0).max(1.0), SHOTS - 2.0], ink::playhead().alpha(0.8));
            }
            if x.cut_for > 0.0 {
                // the shot before is still there under a slope
                let c = at(x.at + x.cut_for);
                d = d.fill(vec![[a, LANE + 1.0], [c, LANE + 1.0], [a, LANE + SHOTS - 1.0]], Color::BLACK.alpha(0.35)).line([a, LANE + SHOTS - 1.0], [c, LANE + 1.0], 1.0, LineCap::Butt, faint);
            }
            for t in &x.keys {
                let (kx, ky) = (at(x.at + t).clamp(a + 4.0, b - 4.0), LANE + SHOTS - 7.0);
                d = d.fill(vec![[kx - 3.0, ky], [kx, ky - 3.0], [kx + 3.0, ky], [kx, ky + 3.0]], ink::keyed());
            }
            for t in &x.titles {
                let (ta, tb) = (at(x.at + t.at), at((x.at + t.at + t.hold).min(x.at + x.seconds)));
                d = d.rounded_rect([ta, LANE + SHOTS + 2.0, (tb - ta).max(3.0), TITLES - 4.0], 3.0, edge);
            }
        }
        let mid = LANE + SHOTS + TITLES + WAVE / 2.0;
        let step = w / f.wave.len().max(1) as f32;
        for (i, v) in f.wave.iter().enumerate() {
            let h = (v * WAVE / 2.0).max(0.5);
            d = d.rect([i as f32 * step, mid - h, (step - 1.0).max(0.75), h * 2.0], ink::accent().alpha(0.5));
        }
        for m in &f.cuts {
            let x = at(m.at);
            d = d.line([x, LANE + SHOTS + TITLES], [x, TALL - 4.0], 1.0, LineCap::Butt, if m.strong { ink::playhead().alpha(0.8) } else { faint.alpha(0.6) });
        }
        d
    });
    let mut all = el().key("lanes").w_full().h(TALL).child(ground.absolute(0.0, 0.0).w_full().h(TALL));
    for (i, x) in f.shots.iter().enumerate() {
        let (a, b) = (at(x.at), at(x.at + x.seconds));
        let wide = b - a - 14.0;
        if wide > 24.0 {
            let mut names = col().absolute(a + 8.0, LANE + 5.0).w(wide).child(text(x.r#gen.as_str()).font(k.ty.small_medium).color(k.c.text_base).truncate());
            if wide > 60.0 {
                let mut note = format!("{:.1} s  {}", x.seconds, x.mode);
                if x.layers > 0 {
                    note.push_str(&format!("  +{}", x.layers));
                }
                names = names.child(text(note).font(k.ty.text_xsmall).color(k.c.text_base.alpha(0.6)).truncate());
            }
            all = all.child(names.key(format!("shot:{i}")));
        }
        for (j, t) in x.titles.iter().enumerate() {
            let wide = at(t.hold.min(x.seconds - t.at)) - 8.0;
            if wide > 20.0 {
                all = all.child(text(t.text.as_str()).font(k.ty.text_xsmall).color(k.c.text_muted).truncate().w(wide).absolute(at(x.at + t.at) + 4.0, LANE + SHOTS + 1.0).key(format!("title:{i}:{j}")));
            }
        }
    }
    let x = frame_x(s.now.frame.min(last)).min(w - 1.0);
    let head = canvas_with(|[w, h], _| {
        let m = w / 2.0;
        Shape::new().fill(vec![[m - 5.0, 2.0], [m + 5.0, 2.0], [m, 10.0]], ink::playhead()).rect([m - 0.5, 8.0, 1.0, h - 8.0], ink::playhead())
    });
    let ruler = f.clone();
    all.child(head.key("playhead").absolute(x - 6.0, 0.0).size(12.0, TALL - 2.0))
        // presses come last so that they lie over what is drawn
        .child(
            el().key("loop-lane")
                .absolute(0.0, 0.0)
                .w_full()
                .h(LANE)
                .cursor(Cursor::ResizeEw)
                .label("Loop")
                .help("Drag to loop a part")
                .on_drag(move |s: &mut Ui, d: &mut Drag, _| {
                    let at = frame(d.x, d.w, ruler.total);
                    match d.phase {
                        Phase::Down => s.lane_from = at,
                        Phase::Move => {
                            let near = f64::from(NEAR / d.w.max(1.0)) * ruler.total as f64;
                            s.tell(did("lane").id(s.lane_from.to_string()).n(at as i64).v(near.floor()).over());
                        }
                        Phase::Up => s.tell(did("lane_off")),
                    }
                }),
        )
        .child(el().key("seek").absolute(0.0, LANE).w_full().h(TALL - LANE).label("Playhead").on_drag(move |s: &mut Ui, d: &mut Drag, _| {
            if d.phase != Phase::Up {
                s.tell(did("seek").v(frame(d.x, d.w, s.film.total) as f64).over());
            }
        }))
        .child(view::rule(k).absolute(0.0, TALL - 1.0))
}

fn outline(d: Shape, [x, y, w, h]: [f32; 4], c: Color) -> Shape {
    d.stroke(vec![[x, y], [x + w, y], [x + w, y + h], [x, y + h], [x, y]], 1.25, c)
}

fn frame(x: f32, w: f32, total: u64) -> u64 {
    let last = total.saturating_sub(1);
    ((x / w.max(1.0)).clamp(0.0, 1.0) * last as f32).round() as u64
}

#[cfg(test)]
mod tests {
    #[test]
    fn a_press_beyond_the_ends_stays_in_the_film() {
        assert_eq!(super::frame(-4.0, 100.0, 48), 0);
        assert_eq!(super::frame(50.0, 100.0, 49), 24);
        assert_eq!(super::frame(400.0, 100.0, 48), 47);
        assert_eq!(super::frame(1.0, 0.0, 0), 0);
    }
}
