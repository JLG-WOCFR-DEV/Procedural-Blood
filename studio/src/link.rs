//! What goes between the window, on the main thread, and the studio, on its own: things done one way,
//! things to draw the other.

use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Condvar, Mutex, OnceLock, PoisonError};
use std::time::Duration;

use rune::{NativeSurface, Waker};
use serde_json::{Map, Value};

use crate::parts::{Mail, Part};

#[derive(Default)]
pub struct Link {
    done: Mutex<VecDeque<String>>,
    done_bell: Condvar,
    mail: Mutex<Mail>,
    waker: Mutex<Option<Waker>>,
    surface: OnceLock<NativeSurface>,
    /// The studio has said something at least once.
    spoke: AtomicBool,
    gone: Mutex<bool>,
    gone_bell: Condvar,
}

fn hold<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

impl Link {
    pub fn get() -> &'static Link {
        static LINK: OnceLock<Link> = OnceLock::new();
        LINK.get_or_init(Link::default)
    }

    pub fn surface(&self) -> &NativeSurface {
        self.surface.get_or_init(NativeSurface::new)
    }

    pub fn set_waker(&self, waker: Waker) {
        self.surface().set_waker(waker.clone());
        *hold(&self.waker) = Some(waker);
        self.wake();
    }

    pub fn wake(&self) {
        if let Some(w) = &*hold(&self.waker) {
            w();
        }
    }

    /// Something was done in the window. A gesture that is still going replaces its last step when the
    /// studio has not taken it yet.
    pub fn tell(&self, did: Did) {
        let mut q = hold(&self.done);
        if did.replaces && q.back().is_some_and(|l| l.starts_with(&did.head())) {
            q.pop_back();
        }
        q.push_back(did.line());
        self.done_bell.notify_one();
    }

    pub fn take(&self, wait: Duration) -> Option<String> {
        let q = hold(&self.done);
        let (mut q, _) = self.done_bell.wait_timeout_while(q, wait, |q| q.is_empty()).unwrap_or_else(PoisonError::into_inner);
        q.pop_front()
    }

    pub fn show(&self, json: &[u8]) -> Result<(), serde_json::Error> {
        let part: Part = serde_json::from_slice(json)?;
        self.spoke.store(true, Ordering::Release);
        hold(&self.mail).put(part);
        self.wake();
        Ok(())
    }

    /// A still in place of the engine's picture.
    pub fn still(&self, w: u32, h: u32, mut rgba: Vec<u8>) -> Result<(), String> {
        use rune::native_surface::{ByteFrame, Format, macos::PixelBuffer};
        rgba.chunks_exact_mut(4).for_each(|p| p.swap(0, 2));
        let frame = ByteFrame::new(w, h, Format::Bgra, rune::native_surface::ColorInfo::default(), [rgba, Vec::new()]);
        let b = PixelBuffer::from_bytes(&frame).map_err(|e| format!("{e:?}"))?;
        self.surface().push(b, 1).map_err(|e| format!("{e:?}"))
    }

    pub fn mail(&self) -> Mail {
        std::mem::take(&mut *hold(&self.mail))
    }

    pub fn leave(&self) {
        *hold(&self.gone) = true;
        self.gone_bell.notify_all();
        self.wake();
    }

    pub fn has_spoken(&self) -> bool {
        self.spoke.load(Ordering::Acquire)
    }

    pub fn is_gone(&self) -> bool {
        *hold(&self.gone)
    }

    /// Waits for the studio to have put its things away. Whether it has.
    pub fn wait_gone(&self, most: Duration) -> bool {
        let g = hold(&self.gone);
        let (g, _) = self.gone_bell.wait_timeout_while(g, most, |gone| !*gone).unwrap_or_else(PoisonError::into_inner);
        *g
    }
}

/// One thing done in the window, as `app/words.blood` reads it.
pub struct Did {
    act: &'static str,
    id: String,
    with: Map<String, Value>,
    replaces: bool,
}

pub fn did(act: &'static str) -> Did {
    Did { act, id: String::new(), with: Map::new(), replaces: false }
}

impl Did {
    pub fn id(mut self, id: impl Into<String>) -> Did {
        self.id = id.into();
        self
    }
    pub fn text(self, text: impl Into<String>) -> Did {
        self.with("text", Value::from(text.into()))
    }
    pub fn n(self, n: i64) -> Did {
        self.with("n", Value::from(n))
    }
    pub fn v(self, v: f64) -> Did {
        self.with("v", Value::from(if v.is_finite() { v } else { 0.0 }))
    }
    pub fn with(mut self, key: &str, v: Value) -> Did {
        self.with.insert(key.to_owned(), v);
        self
    }
    /// Only the last of a run matters: a drag, a dial being turned.
    pub fn over(mut self) -> Did {
        self.replaces = true;
        self
    }
    /// What two lines about the same thing begin with.
    fn head(&self) -> String {
        format!("{{\"act\":\"{}\",\"id\":{},", self.act, Value::from(self.id.as_str()))
    }
    fn line(&self) -> String {
        let rest = Value::Object(self.with.clone()).to_string();
        if self.with.is_empty() {
            format!("{{\"act\":\"{}\",\"id\":{}}}", self.act, Value::from(self.id.as_str()))
        } else {
            format!("{}{}", self.head(), &rest[1..])
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_turning_dial_keeps_its_last_value_only() {
        let l = Link::default();
        l.tell(did("turn").id("zoom").v(1.0).over());
        l.tell(did("turn").id("zoom").v(2.0).over());
        l.tell(did("turn").id("spin").v(3.0).over());
        l.tell(did("release"));
        let mut got = Vec::new();
        while let Some(x) = l.take(Duration::ZERO) {
            got.push(x);
        }
        assert_eq!(got, [r#"{"act":"turn","id":"zoom","v":2.0}"#, r#"{"act":"turn","id":"spin","v":3.0}"#, r#"{"act":"release","id":""}"#]);
    }

    #[test]
    fn words_are_escaped() {
        assert_eq!(did("write").id("0.text").text("a \"b\"\n").line(), r#"{"act":"write","id":"0.text","text":"a \"b\"\n"}"#);
    }

    #[test]
    fn the_last_part_of_a_kind_wins_and_says_where_we_are() {
        let l = Link::default();
        l.show(br#"{"kind":"home","films":[]}"#).unwrap();
        l.show(br#"{"kind":"film","name":"a","total":24,"fps":24}"#).unwrap();
        l.show(br#"{"kind":"film","name":"b","total":48,"fps":24}"#).unwrap();
        assert!(l.show(b"{}").is_err());
        let m = l.mail();
        assert_eq!(m.film.map(|f| (f.span(), f.name)), Some((2.0, "b".to_owned())));
        assert_eq!(m.at_home, Some(false));
        assert!(l.mail().film.is_none());
    }
}
