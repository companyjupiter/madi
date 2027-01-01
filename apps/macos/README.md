# Mac release tools

This directory holds the scripts that build, sign, notarize and publish the Mac app,
plus the ones that fetch the speech engine's assets and build the engine itself. The app
is in [`../desktop`](../desktop/README.md), and releases follow
[docs/RELEASE.md](../../docs/RELEASE.md).

No app code belongs here. The SwiftUI app that lived here before 1.0.0 is retired and was
removed. To look something up in it, read the last commit that had it:

```sh
git show be03c97:apps/macos/Sovereign/SessionController.swift
git checkout be03c97 -- apps/macos   # the whole tree, for a local look only
```

`VERSION` at the repository root is the app's only version number.
`scripts/sparkle-public-key` is the key installed copies use to accept an update. Never
change it: every existing install would refuse the next version.
