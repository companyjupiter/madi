//! Read-only access to the settings the shipping Swift app left behind.
use objc2::{AllocAnyThread, rc::Retained};
use objc2_foundation::{NSBundle, NSString, NSUserDefaults};

const DOMAIN: &str = "com.companyjupiter.madi";

/// The release build shares the Swift app's bundle identifier, and Foundation
/// refuses to open an app's own domain as a suite. Use its standard defaults
/// there; the parity harness and command-line tools still open the suite.
pub(crate) fn open() -> Option<Retained<NSUserDefaults>> {
    let own = NSBundle::mainBundle().bundleIdentifier();
    if own.is_some_and(|identifier| identifier.to_string() == DOMAIN) {
        return Some(NSUserDefaults::standardUserDefaults());
    }
    NSUserDefaults::initWithSuiteName(NSUserDefaults::alloc(), Some(&NSString::from_str(DOMAIN)))
}
