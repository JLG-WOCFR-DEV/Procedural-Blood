//! Drawing a growth front on the picture. The studio puts the stroke in the film (`app/front.blood`)
//! and says where the curve is; here is only the hand.

use rune::{Color, Cursor, Drag, El, Phase, Shape, canvas_with, el, row, text};
use rune_kit::{Kit, SegmentedControl};

use crate::link::did;
use crate::ui::{Ui, ink};
use crate::view::small;

/// Steps of the hand shorter than this, in points of the window, are left out.
const STEP: f32 = 3.0;

/// Points kept of one stroke: past them, every other one goes. The studio keeps far fewer.
const MOST: usize = 512;

/// A stroke under the hand, in fractions of the picture.
#[derive(Default)]
pub struct Stroke {
    pub points: Vec<[f32; 2]>,
    /// It was given to the studio, which has not answered yet.
    pub sent: bool,
}

impl Stroke {
    /// Follows the hand to `at`, in a picture `w` by `h` points large.
    fn follow(&mut self, at: [f32; 2], w: f32, h: f32) {
        if self.points.last().is_some_and(|p| ((p[0] - at[0]) * w).hypot((p[1] - at[1]) * h) < STEP) {
            return;
        }
        if self.points.len() >= MOST {
            let mut n = 0;
            self.points.retain(|_| {
                n += 1;
                n % 2 == 1
            });
        }
        self.points.push(at);
    }

    /// As the studio reads it.
    fn said(&self) -> String {
        self.points.iter().map(|[u, v]| format!("{u:.4} {v:.4}")).collect::<Vec<_>>().join(" ")
    }
}

/// Where a picture of that shape is drawn in a room of that size, as `SurfaceFit::Fit` puts it.
fn fitted(room: [f32; 2], ratio: f32) -> [f32; 4] {
    let w = room[0].min(room[1] * ratio);
    let h = w / ratio;
    [(room[0] - w) / 2.0, (room[1] - h) / 2.0, w, h]
}

/// The curve up to the share `run` of its length, then the rest of it. Its points are evenly spread.
fn split(front: &[f32], run: f32) -> (Vec<[f32; 2]>, Vec<[f32; 2]>) {
    let p: Vec<[f32; 2]> = front.chunks_exact(2).map(|c| [c[0], c[1]]).collect();
    if p.len() < 2 {
        return (Vec::new(), Vec::new());
    }
    let at = run.clamp(0.0, 1.0) * (p.len() - 1) as f32;
    let i = (at as usize).min(p.len() - 2);
    let u = at - i as f32;
    let mid = [p[i][0] + (p[i + 1][0] - p[i][0]) * u, p[i][1] + (p[i + 1][1] - p[i][1]) * u];
    let (mut a, mut b) = (p[..=i].to_vec(), vec![mid]);
    a.push(mid);
    b.extend(&p[i + 1..]);
    (a, b)
}

/// The sheet over the picture that the hand draws on, and what goes with it.
pub fn over(s: &Ui, k: &Kit, room: [f32; 2]) -> [El; 2] {
    let ratio = s.now.width.max(1) as f32 / s.now.height.max(1) as f32;
    let [x, y, w, h] = fitted(room, ratio);
    let stroke = s.stroke.points.clone();
    let (gone, left) = if stroke.is_empty() { split(&s.now.front, s.now.run) } else { (Vec::new(), Vec::new()) };
    let lines = canvas_with(move |[w, h], _| {
        let put = |p: &[[f32; 2]]| p.iter().map(|[u, v]| [u * w, v * h]).collect::<Vec<_>>();
        let mut d = Shape::new();
        // dark under light: it must be seen on any specimen
        for (line, c) in [(&left, Color::WHITE.alpha(0.55)), (&gone, ink::playhead()), (&stroke, ink::playhead())] {
            if line.len() > 1 {
                d = d.stroke(put(line), 5.0, Color::BLACK.alpha(0.45)).stroke(put(line), 2.0, c);
            }
        }
        // where it leaves, and where it is
        let start = if stroke.is_empty() { gone.first() } else { stroke.first() };
        for (p, r) in [(start, 4.0), (gone.last(), 6.0)] {
            if let Some([u, v]) = p {
                let (x, y) = (u * w, v * h);
                d = d.rounded_rect([x - r - 1.5, y - r - 1.5, 2.0 * r + 3.0, 2.0 * r + 3.0], r + 1.5, Color::BLACK.alpha(0.45)).rounded_rect([x - r, y - r, 2.0 * r, 2.0 * r], r, ink::playhead());
            }
        }
        d
    });
    let sheet = el()
        .key("sheet")
        .absolute(x, y)
        .size(w, h)
        .label("Draw the growth front here")
        .cursor(Cursor::Crosshair)
        .child(lines.absolute(0.0, 0.0).size(w, h))
        .on_drag(|s: &mut Ui, d: &mut Drag, _| {
            let at = [d.x / d.w.max(1.0), d.y / d.h.max(1.0)];
            match d.phase {
                Phase::Down => {
                    // the picture must hold still under the hand
                    if s.now.playing {
                        s.tell(did("play"));
                    }
                    s.stroke = Stroke::default();
                    s.stroke.follow(at, d.w, d.h);
                }
                Phase::Move => s.stroke.follow(at, d.w, d.h),
                Phase::Up if d.cancelled() || s.stroke.points.len() < 2 => s.stroke = Stroke::default(),
                Phase::Up => {
                    s.stroke.sent = true;
                    s.tell(did("stroke").text(s.stroke.said()));
                }
            }
        });
    let drawn = !s.now.front.is_empty();
    let mut bar = row().key("front").items_center().gap(10.0).px(10.0).h(44.0).radius(k.radius.md).fill(k.c.layer_02).border(1.0, k.c.border_strong);
    if s.now.of.len() > 1 {
        bar = bar.child(SegmentedControl::new(&s.now.of, Some(s.now.on)).key("specimens").label("Specimen that grows").width(Some(92.0 * s.now.of.len() as f32)).on_pick(|s: &mut Ui, i, _| s.tell(did("draw_on").n(i as i64))).build(k));
    }
    bar = bar.child(text(if drawn { "Draw again to replace the front" } else { "Draw where it should grow, from its start" }).font(k.ty.small).color(k.c.text_muted));
    if drawn {
        bar = bar.child(small(k, "Remove", || did("cut_front")));
    }
    let top = if s.film.sides.len() > 1 { 66.0 } else { 14.0 };
    [sheet, bar.child(small(k, "Done", || did("draw"))).absolute(14.0, top)]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_sheet_lies_on_the_picture() {
        assert_eq!(fitted([1600.0, 1000.0], 16.0 / 9.0), [0.0, 50.0, 1600.0, 900.0]);
        assert_eq!(fitted([1600.0, 1000.0], 0.5), [550.0, 0.0, 500.0, 1000.0]);
    }

    #[test]
    fn a_stroke_forgets_small_steps_and_never_gets_long() {
        let mut s = Stroke::default();
        for i in 0..20_000 {
            s.follow([i as f32 / 1000.0, 0.5], 1000.0, 500.0);
        }
        assert!(s.points.len() <= MOST && s.points.len() > MOST / 4, "{}", s.points.len());
        assert_eq!(s.points[0], [0.0, 0.5]);
        assert!(s.points.last().unwrap()[0] > 19.9);
        assert!(s.said().starts_with("0.0000 0.5000 "));
        assert_eq!(s.said().split(' ').count(), 2 * s.points.len());
    }

    #[test]
    fn a_curve_is_cut_where_the_front_stands() {
        let c = [0.0, 0.0, 0.5, 0.0, 1.0, 0.0];
        assert_eq!(split(&c, 0.75), (vec![[0.0, 0.0], [0.5, 0.0], [0.75, 0.0]], vec![[0.75, 0.0], [1.0, 0.0]]));
        assert_eq!(split(&c, 1.0).0.last(), Some(&[1.0, 0.0]));
        assert_eq!(split(&c, 0.0).0, vec![[0.0, 0.0], [0.0, 0.0]]);
        assert!(split(&[], 0.5).0.is_empty());
    }
}
