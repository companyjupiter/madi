# Runtime contracts

Each page here says how one part of the desktop app behaves, and why. The behavior came from
the SwiftUI app that Madi 1.0.0 replaced, so the pages name its Swift files and call it "the
shipping app" or "the original". That source is no longer in the tree: read it with
`git show be03c97:apps/macos/Sovereign/<path>`.

What changed when it was removed:

- The pages say that a check compiles the Swift source and compares it live. The
  `scripts/check_*_parity.py` scripts now compare the Rust and TypeScript with the results
  recorded from that source in [`design/parity`](../../design/parity/README.md), on macOS and
  Windows alike. They have no platform modes and do not need Swift.
- The rules are implemented in `crates/` and `apps/desktop`. Change them there. Swift stays
  only in `crates/madi-platform/native`, for the Apple audio frameworks
  ([where code goes](../../CONTRIBUTING.md#where-code-goes)).
