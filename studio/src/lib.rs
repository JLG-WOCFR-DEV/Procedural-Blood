//! The studio's window, drawn by Rune. The studio itself is the Blood program: it says what there is
//! to draw, and is told what was done. It loads this library when it opens a window, and speaks to
//! it through the five functions below (`native/pb_face.m`).

mod board;
mod front;
mod home;
mod icons;
mod link;
mod panel;
mod parts;
mod timeline;
mod ui;
mod view;

use std::ffi::c_void;
use std::time::Duration;

use link::Link;

pub use ui::still;

/// # Safety
/// `p` points to `n` bytes that stay there for the call, or `n` is 0.
unsafe fn bytes<'a>(p: *const u8, n: usize) -> &'a [u8] {
    if p.is_null() || n == 0 { &[] } else { unsafe { std::slice::from_raw_parts(p, n) } }
}

/// Opens the window and stays there until it is closed. On the main thread.
///
/// # Safety
/// `title` points to `n` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pbs_run(title: *const u8, n: usize) -> u64 {
    let title = String::from_utf8_lossy(unsafe { bytes(title, n) }).into_owned();
    // the studio must hear that nobody is there any more, however the window ended
    let ran = std::panic::catch_unwind(|| ui::run(title));
    Link::get().tell(link::did("quit").n(1));
    // closed before the first word of a studio that the system keeps from reading its disk: it has
    // nothing to put away, and the program would wait for it for ever
    if !Link::get().has_spoken() && !Link::get().wait_gone(Duration::from_secs(1)) {
        std::process::exit(0);
    }
    match ran {
        Ok(Ok(())) => 1,
        Ok(Err(why)) => {
            eprintln!("studio: {why}");
            0
        }
        Err(_) => 0,
    }
}

/// The oldest thing done in the window, waited for at most `wait_ns`: its length, 0 for none.
///
/// # Safety
/// `out` points to room for `cap` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pbs_take(out: *mut u8, cap: usize, wait_ns: u64) -> u64 {
    let Some(line) = Link::get().take(Duration::from_nanos(wait_ns)) else { return 0 };
    if line.len() > cap || out.is_null() {
        eprintln!("studio: {} bytes at once is too long", line.len());
        return 0;
    }
    unsafe { std::ptr::copy_nonoverlapping(line.as_ptr(), out, line.len()) };
    line.len() as u64
}

/// Replaces one part of what the window draws.
///
/// # Safety
/// `json` points to `n` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pbs_show(json: *const u8, n: usize) {
    if let Err(why) = Link::get().show(unsafe { bytes(json, n) }) {
        eprintln!("studio: cannot read what to draw: {why}");
    }
}

/// The picture of the film, a `CVPixelBuffer` that the caller still owns.
///
/// # Safety
/// `buffer` is a live `CVPixelBuffer`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pbs_picture(buffer: *mut c_void, id: u64) {
    let pushed = unsafe { rune::native_surface::macos::PixelBuffer::from_raw(buffer.cast()) }
        .map_err(|e| format!("{e:?}"))
        .and_then(|b| Link::get().surface().push(b, id).map_err(|e| format!("{e:?}")));
    if let Err(why) = pushed {
        eprintln!("studio: cannot show the picture: {why}");
    }
}

/// The studio has put its things away.
#[unsafe(no_mangle)]
pub extern "C" fn pbs_gone() {
    Link::get().leave();
}
