# ViewInspector, vendored for Nyx (test-only)

A plain copy (not a submodule) of [ViewInspector](https://github.com/nalexn/ViewInspector), used only
by NyxKit's test targets to inspect SwiftUI views without UI automation (the NyxUITests stay skipped).
Never linked into the app or its extensions.

| | |
|---|---|
| Upstream | `https://github.com/nalexn/ViewInspector.git` |
| Tag | `0.10.5`, the latest release on 2026-11-25 (published 2026-09-30) |
| Commit | `2dacb6e514be19379c605a5a11564d0f3fea89d9` |
| Licence | MIT, `LICENSE` here |

## What is copied

`Sources/` (tree `bd3ed38fb52965c66bfb07aa3fa76a008fa3dc02`), `LICENSE` (blob `a0cd94349b9b23115085464f58dfa8ab24fe72ff`), `README.md`, and `Package.swift` (blob `7613ed2afe3152fec0fbcf5f280ac9eaa8083e77`)
with two edits:

1. **No tests.** The `ViewInspectorTests` test target is removed from `Package.swift`, since `Tests/` is not copied.
2. **Lint.** Every `.swift` file starts with `// swift-format-ignore-file` (in `Package.swift` it is
   the second line, after `// swift-tools-version`, which SwiftPM requires first). The gate
   `xcrun swift-format lint --recursive --strict App Packages NotificationService NyxUITests ShareExtension`
   takes `Packages` whole and swift-format has no exclude list, so the one-line marker per file is
   the narrowest way to keep upstream's 4-space style out of the lint; nothing else in a file
   changes. Re-apply it to every `.swift` file, new ones included, when upgrading.

Not copied: `Tests/`, the guides, `ViewInspector.xcodeproj`, the podspec, `CLAUDE.md`, `readiness.md`.
