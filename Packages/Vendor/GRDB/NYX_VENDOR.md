# GRDB.swift, vendored for Nyx

A plain copy (not a submodule) of [GRDB.swift](https://github.com/groue/GRDB.swift), the SQLite
toolkit of the app's database (`NyxPersistence`), with the "GRDB+SQLCipher" edits of its
`Package.swift` that GRDB documents for building on SQLCipher.

| | |
|---|---|
| Upstream | `https://github.com/groue/GRDB.swift.git` |
| Tag | `v7.12.0`, the newest 7.x tag on 2026-11-02 (a lightweight tag, reachable from `master`) |
| Commit | `92a554cd0d5e8d67cb18993c6054e73fe42c066c` |
| SQLCipher | `https://github.com/sqlcipher/SQLCipher.swift.git`, exactly `4.20.0` (commit `e7415c5e6b4fd9b78874bb956aad8a42b08e9966`), a binary XCFramework: `https://github.com/sqlcipher/SQLCipher.swift/releases/download/4.20.0/SQLCipher.xcframework.zip`, checksum `1505174fe7f8a0fe81d6ebf87a64b17701b500c12a445ef6b68b9159f012d747` |
| Licence | MIT, `LICENSE` here; bundled with the database as `Packages/NyxKit/Sources/NyxPersistence/Resources/Licenses/GRDB-LICENSE.txt`, and in `THIRD_PARTY_NOTICES.md` with SQLCipher's |

## What is copied

`git archive v7.12.0` of these paths, unchanged but for the edits below. Their git object ids at
the tag:

| Path | Object |
|---|---|
| `GRDB/` (the sources of the `GRDB` target, its `PrivacyInfo.xcprivacy` and its DocC catalog) | tree `174d25ab75b4555eb5cda97230f90e5c12ab93c5` |
| `Sources/GRDBSQLCipher/` (the C module that includes `<SQLCipher/sqlite3.h>`) | tree `54edc101b19621961d14dc65cc0b1aa14d1f9dbc` |
| `Package.swift` | blob `057c6f14eadf9e9282808dbb7df44715387565ff` |
| `LICENSE` | blob `550890c8912ca08ff000249777b9eeb46411f189` |
| `README.md` | blob `8e0e052175b4b73276f7f103a749917fd3934ce4` |

Not copied: `Tests/`, `SQLiteCustom/` (a submodule), `Sources/GRDBSQLite/` (the system SQLite
module, which the edits remove), `Documentation/`, `Scripts/`, `Support/`, the Xcode projects and
workspace, `GRDB.swift.podspec`, `Makefile`, the images, the other Markdown files and the dot
files.

## Edits

Each edit in `Package.swift` is marked with a `// Nyx:` comment next to GRDB's own
`// GRDB+SQLCipher:` instruction.

1. **SQLCipher dependency, pinned.** The four commented lines under
   `// GRDB+SQLCipher: Uncomment those lines` are uncommented: the dependency on SQLCipher.swift,
   pinned to `exact: "4.20.0"` where GRDB's comment has `from: "4.11.0"`, the C define
   `SQLITE_HAS_CODEC`, and the Swift defines `SQLITE_HAS_CODEC` and `SQLCipher`.
2. **No system SQLite.** The `GRDBSQLite` library product and the `GRDBSQLite` system library
   target are deleted, and so is the `GRDB` target's dependency on it.
3. **SQLCipher module.** The `GRDBSQLCipher` target is uncommented, and the `GRDB` target depends
   on it and on the `SQLCipher` product of SQLCipher.swift.
4. **No tests.** The `GRDBTests` test target is deleted, as `Tests/` is not copied.
5. **Lint.** Every `.swift` file starts with `// swift-format-ignore-file` (in `Package.swift` it
   is the second line, after `// swift-tools-version`, which SwiftPM requires first). The gate
   `xcrun swift-format lint --recursive --strict App Packages NotificationService NyxUITests` takes
   `Packages` whole and swift-format has no exclude list, so the one-line marker per file is the
   narrowest way to keep GRDB's own style out of the lint; nothing else in a file changes.

With these, no target of the package links the system `libsqlite3`: `GRDB` imports `SQLCipher` and
`GRDBSQLCipher` (the `#elseif SQLCipher` branch of its imports), and `NyxPersistence` links the
`GRDB` product. At every connection GRDB checks that `PRAGMA cipher_version` reports a version,
and `NyxDatabase` checks it again, before the key is set; either refuses the connection when it
does not.

The other products and settings stay as GRDB has them: the `GRDB-dynamic` product, which Nyx does
not link, and the `SPI_BUILDER` and `SQLITE_ENABLE_PREUPDATE_HOOK` switches, which only
GRDB's own builds set.

## Checking the copy

In a clone of GRDB.swift:

```sh
git checkout v7.12.0
diff -r GRDB <nyx-ios>/Packages/Vendor/GRDB/GRDB
diff -r Sources/GRDBSQLCipher <nyx-ios>/Packages/Vendor/GRDB/Sources/GRDBSQLCipher
diff Package.swift <nyx-ios>/Packages/Vendor/GRDB/Package.swift
```

The only differences are the `// swift-format-ignore-file` lines and the `Package.swift` edits
above.

## Updating

1. In a clone of GRDB.swift, check out the new tag and `git archive` the paths above into this
   directory, replacing them.
2. Redo the edits, checking them against GRDB's `// GRDB+SQLCipher:` comments and its SQLCipher
   documentation, which may have changed; pin SQLCipher.swift to an exact version.
3. Add `// swift-format-ignore-file` to every `.swift` file again.
4. Update this file: tag, commit, object ids, the SQLCipher pin and its checksum, and the edits.
5. Check the licence, and update its copies in `NyxPersistence/Resources/Licenses` and
   `THIRD_PARTY_NOTICES.md` (`DatabaseLicensesTests` holds the GRDB copy to this `LICENSE`).
