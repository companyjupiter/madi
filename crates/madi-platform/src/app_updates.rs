//! Sparkle's standard updater, present only in release bundles. The framework
//! is loaded at run time, so the parity harness neither links nor ships it.
use objc2::{
    MainThreadMarker, msg_send,
    rc::{Allocated, Retained},
    runtime::{AnyClass, AnyObject},
};
use objc2_foundation::{NSBundle, NSString};
use std::cell::OnceCell;

thread_local! { static CONTROLLER: OnceCell<Retained<AnyObject>> = const { OnceCell::new() }; }

/// Start scheduled checks. Ok(false) means this bundle has no updater.
pub fn start() -> Result<bool, String> {
    MainThreadMarker::new().ok_or("updates require the main thread")?;
    let Some(frameworks) = NSBundle::mainBundle().privateFrameworksPath() else {
        return Ok(false);
    };
    let path = NSString::from_str(&format!("{frameworks}/Sparkle.framework"));
    let Some(framework) = NSBundle::bundleWithPath(&path) else {
        return Ok(false);
    };
    // The code signature seals the framework inside this app bundle.
    if !unsafe { framework.load() } {
        return Err("Sparkle.framework could not be loaded".into());
    }
    let class = AnyClass::get(c"SPUStandardUpdaterController").ok_or("Sparkle class missing")?;
    let none: Option<&AnyObject> = None;
    let controller: Option<Retained<AnyObject>> = unsafe {
        let new: Allocated<AnyObject> = msg_send![class, alloc];
        msg_send![new, initWithStartingUpdater: true, updaterDelegate: none, userDriverDelegate: none]
    };
    let controller = controller.ok_or("Sparkle updater could not be created")?;
    CONTROLLER
        .with(|slot| slot.set(controller))
        .map_err(|_| "updater already started")?;
    Ok(true)
}

/// Show Sparkle's own update window.
pub fn check() {
    let sender: Option<&AnyObject> = None;
    CONTROLLER.with(|slot| {
        if let Some(controller) = slot.get() {
            let _: () = unsafe { msg_send![&**controller, checkForUpdates: sender] };
        }
    });
}
