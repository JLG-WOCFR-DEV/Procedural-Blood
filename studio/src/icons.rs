//! Icons on a 16-point grid, 1.25-point strokes.

use rune::Icon;

macro_rules! icons {
    ($($name:ident = $body:literal;)*) => { $(pub static $name: Icon = Icon { name: stringify!($name), view: 16.0, body: $body };)* };
}

icons! {
    PLAY = r#"<path d="M5 3.4v9.2a.6.6 0 0 0 .92.5l7.1-4.6a.6.6 0 0 0 0-1L5.92 2.9A.6.6 0 0 0 5 3.4Z" fill="currentColor"/>"#;
    PAUSE = r#"<path d="M4.4 3h2.2v10H4.4zM9.4 3h2.2v10H9.4z" fill="currentColor"/>"#;
    FIRST = r#"<path d="M4 3.5v9M12 4v8L6.5 8 12 4Z" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"/>"#;
    LAST = r#"<path d="M12 3.5v9M4 4v8l5.5-4L4 4Z" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"/>"#;
    BACK = r#"<path d="M9.8 3.8 5.6 8l4.2 4.2" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"/>"#;
    FORTH = r#"<path d="M6.2 3.8 10.4 8l-4.2 4.2" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"/>"#;
    UNDO = r#"<path d="M5.6 3.2 2.8 6l2.8 2.8M3 6h6.2a3.6 3.6 0 0 1 0 7.2H6.4" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"/>"#;
    REDO = r#"<path d="M10.4 3.2 13.2 6l-2.8 2.8M13 6H6.8a3.6 3.6 0 0 0 0 7.2h2.8" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"/>"#;
    SOUND = r#"<path d="M2.8 6.2v3.6h2.4L8.4 12.6V3.4L5.2 6.2H2.8ZM10.6 6a2.8 2.8 0 0 1 0 4M12.3 4.2a5.4 5.4 0 0 1 0 7.6" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"/>"#;
    SILENT = r#"<path d="M2.8 6.2v3.6h2.4L8.4 12.6V3.4L5.2 6.2H2.8ZM10.8 6.2l3 3.6M13.8 6.2l-3 3.6" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"/>"#;
    PLUS = r#"<path d="M8 3.2v9.6M3.2 8h9.6" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round"/>"#;
    BIN = r#"<path d="M3 4.4h10M6.2 4.2V3h3.6v1.2M4.4 4.6l.5 8.4h6.2l.5-8.4M6.8 7v3.6M9.2 7v3.6" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"/>"#;
    COPY = r#"<path d="M5.6 5.6h7.2v7.2H5.6zM10.2 5.4V3.2H3.2v7h2.2" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linejoin="round"/>"#;
    LOOP = r#"<path d="M11 2.6 13 4.6l-2 2M12.8 4.6H5.2A2.4 2.4 0 0 0 2.8 7v.6M5 13.4l-2-2 2-2M3.2 11.4h7.6a2.4 2.4 0 0 0 2.4-2.4v-.6" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"/>"#;
    MAGNET = r#"<path d="M3.4 3v5a4.6 4.6 0 0 0 9.2 0V3H9.8v5a1.8 1.8 0 0 1-3.6 0V3H3.4ZM3.4 5.6h2.8M9.8 5.6h2.8" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linejoin="round"/>"#;
    PENCIL = r#"<path d="M3 13l.7-3.1 7-7a1.4 1.4 0 0 1 2 0l.4.4a1.4 1.4 0 0 1 0 2l-7 7L3 13ZM9.5 4.1l2.4 2.4" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"/>"#;
    CAMERA = r#"<path d="M2.6 5.2h2.6l1-1.6h3.6l1 1.6h2.6v7.2H2.6V5.2ZM8 10.9a2.2 2.2 0 1 0 0-4.4 2.2 2.2 0 0 0 0 4.4Z" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linejoin="round"/>"#;
    EXPORT = r#"<path d="M8 9.6V2.8M5.4 5.2 8 2.6l2.6 2.6M3 9.4v3.8h10V9.4" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"/>"#;
    FIT = r#"<path d="M3 6V3h3M10 3h3v3M13 10v3h-3M6 13H3v-3" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"/>"#;
    UNPLUG = r#"<path d="M3.8 13.4a1.6 1.6 0 1 0 0-3.2 1.6 1.6 0 0 0 0 3.2ZM12.2 5.8a1.6 1.6 0 1 0 0-3.2 1.6 1.6 0 0 0 0 3.2ZM5.2 10.6 6.7 9.3M9.3 6.7l1.5-1.3M6.2 5.6 4.9 4.3M11.1 11.7l-1.3-1.3" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"/>"#;
    ALONE = r#"<path d="M8 11.4a3.4 3.4 0 1 0 0-6.8 3.4 3.4 0 0 0 0 6.8ZM8 1.8v1M8 13.2v1M1.8 8h1M13.2 8h1" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round"/>"#;
    HIDE = r#"<path d="M2 8s2.2-3.8 6-3.8S14 8 14 8s-2.2 3.8-6 3.8S2 8 2 8ZM3.2 12.8l9.6-9.6" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"/>"#;
}
