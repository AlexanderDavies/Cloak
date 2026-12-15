# 0004 — iOS: libsignal and GRDB/SQLCipher through CocoaPods

- **Status:** accepted
- **Date:** 2026-06-20
- **Related spec(s):** docs/specs/changes/archive/2026-06-20-slice-1-onboarding-keys

## Context
libsignal has no root `Package.swift` and says SwiftPM use is unsupported. The app needs SQLCipher-encrypted GRDB
for keys, sessions and history.

## Options considered
1. CocoaPods for `LibSignalClient` (Signal's canonical path, prebuilt FFI) and `GRDB.swift/SQLCipher`.
2. The prebuilt libsignal XCFramework vendored by hand: no CocoaPods, but manual updates and checksums.

## Decision
CocoaPods for both, confined to the encryption and persistence code. Build: `xcodegen generate && pod install`, then
`Cloak.xcworkspace`.

## Consequences
The app is not yet Keel's SwiftPM package graph (keel-ios §10.1 allows a Podfile only for an SDK that is not
SwiftPM-consumable). The package split keeps libsignal behind one Foundation package (roadmap). CI installs CocoaPods.
