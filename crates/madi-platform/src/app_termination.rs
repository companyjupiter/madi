//! Finish saving before AppKit ends the process.
//!
//! ⌘Q, the Dock, logout and Sparkle all send `terminate:`. The window toolkit
//! has no `applicationShouldTerminate:`, so AppKit would exit at once and lose
//! the end of a recording. Add that one method to the toolkit's own delegate.
use objc2::{
    MainThreadMarker, ffi,
    runtime::{AnyClass, AnyObject, Imp, Sel},
    sel,
};
use objc2_app_kit::{NSApplication, NSApplicationTerminateReply};
use std::cell::OnceCell;

type Ready = Box<dyn Fn() -> bool>;
thread_local! { static READY: OnceCell<Ready> = const { OnceCell::new() }; }

extern "C-unwind" fn should_terminate(
    _: *mut AnyObject,
    _: Sel,
    _: *mut AnyObject,
) -> NSApplicationTerminateReply {
    if READY.with(|ready| ready.get().is_none_or(|ready| ready())) {
        NSApplicationTerminateReply::TerminateNow
    } else {
        NSApplicationTerminateReply::TerminateLater
    }
}

/// `ready` starts any unfinished work and says whether the app may end now. If
/// not, call `finish` on the main thread once that work is done.
pub fn install(ready: impl Fn() -> bool + 'static) -> Result<(), String> {
    let mtm = MainThreadMarker::new().ok_or("termination requires the main thread")?;
    let app = NSApplication::sharedApplication(mtm);
    let delegate = app.delegate().ok_or("application delegate missing")?;
    let object: &AnyObject = (*delegate).as_ref();
    let class: *const AnyClass = object.class();
    let imp: extern "C-unwind" fn(*mut AnyObject, Sel, *mut AnyObject) -> _ = should_terminate;
    // The signature matches `NSApplicationTerminateReply (id, SEL, id)`, and the
    // class is registered for the life of the process.
    let added = unsafe {
        ffi::class_addMethod(
            class.cast_mut(),
            sel!(applicationShouldTerminate:),
            std::mem::transmute::<
                extern "C-unwind" fn(
                    *mut AnyObject,
                    Sel,
                    *mut AnyObject,
                ) -> NSApplicationTerminateReply,
                Imp,
            >(imp),
            c"Q@:@".as_ptr(),
        )
    };
    if !added.as_bool() {
        return Err("the window toolkit now handles termination itself".into());
    }
    READY
        .with(|slot| slot.set(Box::new(ready)))
        .map_err(|_| "termination handler already installed".into())
}

/// Let the postponed termination continue.
pub fn finish() {
    if let Some(mtm) = MainThreadMarker::new() {
        NSApplication::sharedApplication(mtm).replyToApplicationShouldTerminate(true);
    }
}
