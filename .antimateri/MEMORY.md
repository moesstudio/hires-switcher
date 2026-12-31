# Project Memory — HiRes Switcher

Updated: 2026-12-22 15:13 UTC | Branch: `main` | Remote: https://github.com/moesstudio/hires-switcher.git

## Summary
- **Stack**: Swift Package (macOS) + Rust desktop companion
- **Status**: Cleaned regenerable build/cache dirs before moving drive/PC (all source, `.git`, configs, DB, models, and release binaries preserved).
- **Notes**: v1.0.1 with separate macOS arm64/x86_64 releases and Windows MPRIS URI support.

## Recent Commits
- `8f79ee8 chore: release v1.0.1`
- `2f859de feat: build separate macOS arm64 and x86_64 releases`
- `e2b6735 fix: support Windows RFC 8089 file URIs in MPRIS parser and test`

## Preserved Local Data & Structure
- **Important preserved items**: dist/, Icon HiRes Switcher.jpeg, site/, .git/
- **Top-level entries**: `.env.example`, `.git`, `.github`, `.gitignore`, `Icon HiRes Switcher.jpeg`, `LICENSE`, `Package.swift`, `README.md`, `Sources`, `Tests`, `desktop`, `dist`, `scripts`, `site`

## Restore / Rebuild Commands After Moving
- `swift build`
- `cd desktop && cargo check`

## Next Steps
- Add the new parent folder path to Antimateri **Allowed Paths**, then resume work directly from this `.antimateri/MEMORY.md` without rescanning the full repository.
