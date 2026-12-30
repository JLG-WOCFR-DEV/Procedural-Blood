//! The film as a graph: blocks laid out by the studio, wires drawn and pulled here.

use std::rc::Rc;

use rune::{Color, El, Tx, col, el, row, text};
use rune_kit::{
    EdgeStroke, GraphEdge, GraphNode, GridStyle, Kit, NodeGraph, NodeGraphChange, NodeGraphState, PortEndpoint, PortSpec, WheelMode,
};
use serde_json::Value;

use crate::icons;
use crate::link::did;
use crate::panel::{list, tool};
use crate::parts::Node;
use crate::ui::{Ui, ink};
use crate::view::{note, small};

const CARD: f32 = 148.0;
const HEAD: f32 = 22.0;
const NOTE: f32 = 15.0;
const PORT: f32 = 14.0;
const OUT: &str = "out";
/// Around the graph when all of it is seen, under the tools.
const MARGIN: f32 = 64.0;
/// How far and how near one may look.
const NEAR: (f32, f32) = (0.2, 3.0);

fn node(n: &Node) -> GraphNode {
    let inputs = n.ports.iter().enumerate().map(|(i, p)| PortSpec::input(p.name.as_str(), p.name.as_str()).data_type(p.takes.as_str()).offset((HEAD + NOTE + (i as f32 + 0.5) * PORT) / n.h.max(1.0)));
    let mut g = GraphNode::new(n.id.as_str(), n.title.as_str(), [n.x, n.y]).subtitle(n.note.as_str()).size(CARD, n.h).draggable(false).ports(inputs);
    if !n.gives.is_empty() {
        g = g.port(PortSpec::output(OUT, n.gives.as_str()).data_type(n.gives.as_str()).offset(HEAD / 2.0 / n.h.max(1.0)));
    }
    g
}

/// Puts the studio's graph in place of the one shown, seen from the same place.
pub fn rebuild(s: &mut Ui, tx: &mut Tx) {
    let b = s.board.clone();
    let seen = s.graph.viewport_snapshot();
    let mut g = NodeGraphState::new();
    // the studio says what may be wired, and why not
    g.set_allow_cycles(true);
    g.set_allow_self_loops(true);
    for (i, l) in b.lanes.iter().enumerate() {
        g.add_node(GraphNode::new(format!("lane:{i}"), l.name.as_str(), [0.0, l.top]).size(b.w.max(CARD), 18.0).draggable(false).selectable(false));
    }
    for n in &b.nodes {
        g.add_node(node(n));
    }
    for (i, w) in b.wires.iter().enumerate() {
        let id = format!("wire:{i}");
        g.add_edge(GraphEdge::new(id.as_str(), PortEndpoint::new(w.from.as_str(), OUT), PortEndpoint::new(w.to.as_str(), w.port.as_str())).color(ink::wire(&w.gives)));
        if w.far {
            g.set_edge_stroke(id.as_str(), EdgeStroke::new().with_dash([5.0, 4.0]).with_opacity(0.6));
        }
    }
    if !b.pick.is_empty() {
        g.select_node(&b.pick.as_str().into(), false);
    }
    // a camera only fits what it has measured
    let size = s.stage.get();
    g.measure_viewport(size, MARGIN, NEAR.0, NEAR.1);
    if s.graph_new && size[0] > 0.0 {
        s.graph_new = false;
        g.fit_graph(tx);
    } else {
        g.restore_viewport(seen, tx);
    }
    s.graph = g;
}

/// Takes wire `id` off, `wire:` and its number among those shown.
fn unplug(s: &mut Ui, id: &str) {
    let b = s.board.clone();
    if let Some(w) = id.strip_prefix("wire:").and_then(|i| i.parse::<usize>().ok()).and_then(|i| b.wires.get(i)) {
        s.tell(did("unwire").id(w.from.as_str()).with("to", Value::from(w.to.as_str())).with("port", Value::from(w.port.as_str())));
    }
}

fn changed(s: &mut Ui, c: NodeGraphChange, tx: &mut Tx) {
    let b = s.board.clone();
    match c {
        NodeGraphChange::SelectionChanged { nodes, .. } => {
            if let [id] = nodes.as_slice()
                && id.as_str() != b.pick
            {
                s.tell(did("node").id(id.as_str()));
            }
        }
        NodeGraphChange::Connect { edge } => {
            s.tell(did("wire").id(edge.from.node.as_str()).with("to", Value::from(edge.to.node.as_str())).with("port", Value::from(edge.to.port.as_str())));
            rebuild(s, tx);
        }
        NodeGraphChange::RemoveEdges { ids } => {
            for id in &ids {
                unplug(s, id.as_str());
            }
            rebuild(s, tx);
        }
        NodeGraphChange::RemoveNodes { ids, .. } => {
            for id in ids {
                s.tell(did("node").id(id.as_str()));
                s.tell(did("cut_node"));
            }
            rebuild(s, tx);
        }
        _ => {}
    }
}

pub fn graph(s: &Ui, k: &Kit, size: [f32; 2]) -> El {
    let b = Rc::clone(&s.board);
    NodeGraph::new(|s: &mut Ui| &mut s.graph)
        .key("graph")
        .label("Graph of the film")
        .grid(GridStyle::Dots { spacing: 24.0 })
        .wheel_mode(WheelMode::Pan)
        .min_scale(NEAR.0)
        .max_scale(NEAR.1)
        .padding(MARGIN)
        .port_radius(4.0)
        .with_look({
            let grid = k.c.layer_02;
            move |look| (look.pane_fill, look.grid) = (ink::stage(), grid)
        })
        .node_view(move |g, ctx, k| match b.nodes.iter().find(|n| n.id == g.id.as_str()) {
            Some(n) => card(k, n, ctx.selected),
            None => lane(k, &g.title),
        })
        .on_change(changed)
        .build(&s.graph, size, k)
}

fn lane(k: &Kit, name: &str) -> El {
    col().w_full().h_full().child(el().w_full().h(1.0).fill(k.c.border_base)).child(text(name).font(k.ty.text_xsmall).color(k.c.text_faint).py(3.0))
}

fn card(k: &Kit, n: &Node, on: bool) -> El {
    let hue = if n.kind == "generator" { ink::block(n.title.rsplit("  ").next().unwrap_or("")) } else if n.gives.is_empty() { Color::srgb(0x2c4a4c) } else { ink::dim(&n.gives) };
    let ports = n.ports.iter().fold(col().w_full(), |c, p| {
        let ink = if p.needed && !p.full { ink::moving() } else { k.c.text_muted };
        c.child(row().h(PORT).w_full().px(10.0).items_center().child(text(p.name.as_str()).font(k.ty.text_xsmall).color(ink).truncate()))
    });
    let c = col()
        .w_full()
        .h_full()
        .radius(k.radius.md)
        .fill(k.c.layer_01)
        .clip_rounded(k.radius.md)
        .border(if on { 1.5 } else { 1.0 }, if on { ink::playhead() } else { k.c.border_strong })
        .child(row().w_full().h(HEAD).px(9.0).items_center().fill(hue).child(text(n.title.as_str()).font(k.ty.small_medium).color(Color::WHITE).truncate()))
        .child(row().w_full().h(NOTE).px(10.0).items_center().child(text(n.note.as_str()).font(k.ty.text_xsmall).color(k.c.text_faint).truncate()))
        .child(ports);
    if n.hidden { c.opacity(0.35) } else if n.loose { c.opacity(0.7) } else { c }
}

/// What can be put on the graph, and done to the block in hand.
pub fn tools(s: &Ui, k: &Kit, layer: &mut Vec<El>) -> El {
    let b = &s.board;
    let mut bar = row()
        .key("tools")
        .items_center()
        .gap(6.0)
        .padding(6.0)
        .radius(k.radius.md)
        .fill(k.c.layer_02)
        .border(1.0, k.c.border_strong)
        .child(el().w(150.0).child(list(s, k, "Add to this shot", &s.words.pieces, "", layer, |s, v| s.tell(did("make").id(v)))))
        .child(el().w(150.0).child(list(s, k, "Add a loose block", &s.words.kinds, "", layer, |s, v| s.tell(did("loose").id(v)))));
    if b.specimen {
        bar = bar.child(tool(k, &icons::ALONE, "Show this one alone", "A", "alone")).child(tool(k, &icons::HIDE, "Leave this one out", "E", "leave_out"));
    }
    if !b.pick.is_empty() {
        bar = bar.child(tool(k, &icons::BIN, "Remove this block", "X", "cut_node"));
    }
    if s.graph.selected_edges().iter().next().is_some() {
        let off = |s: &mut Ui, tx: &mut Tx| {
            let ids: Vec<_> = s.graph.selected_edges().iter().cloned().collect();
            for id in &ids {
                unplug(s, id.as_str());
            }
            rebuild(s, tx);
        };
        bar = bar.child(rune_kit::IconButton::new(&icons::UNPLUG).label("Unplug this wire").help("Unplug this wire").shortcut("Delete").control_size(rune_kit::ControlSize::Small).on_press(off).build(k));
    }
    bar = bar.child(rune_kit::IconButton::new(&icons::FIT).label("See all of it").help("See all of it").shortcut("=").control_size(rune_kit::ControlSize::Small).on_press(|s: &mut Ui, tx: &mut Tx| s.graph.fit_graph(tx)).build(k));
    let all = col().absolute(14.0, if s.film.sides.len() > 1 { 66.0 } else { 14.0 }).gap(8.0).items_start().child(bar);
    if !b.draft {
        return all;
    }
    let why = if b.why.is_empty() { "The graph is unfinished: the film stays as it was".to_owned() } else { format!("Unfinished: {}", b.why) };
    all.child(note(k, &why, row().gap(6.0).child(small(k, "Remove loose blocks", || did("sweep"))).child(small(k, "Drop these changes", || did("drop_draft")))))
}
