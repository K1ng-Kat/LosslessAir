# LosslessAir

Native macOS research utility for investigating Apple's proprietary wireless lossless audio transport (ULLA). Version 0.1 is a read-only diagnostic foundation, not a lossless transmitter. No external hardware, private entitlements, or system modifications are required for diagnostics.

Requires macOS 26 or later and Xcode 26 or later. Open `LosslessAir.xcodeproj`, select My Mac, and run. Connect AirPods, play audio, then run a scan. A Core Audio sample rate is not proof of a wireless codec or lossless transport. ULLA log messages are research evidence only, not proof of a successful lossless stream.

## Sync

Clone into the iCloud Drive Documents folder (with Desktop & Documents enabled). Install `scripts/la-sync` with `sudo install -m 755 scripts/la-sync /usr/local/bin/la-sync`. Run `la-sync` from anywhere to commit local changes, pull/rebase remote changes and push. `la-sync --dry-run` shows local status without writing. Use one Mac at a time for this iCloud-hosted Git worktree; concurrent iCloud synchronization of `.git` can cause conflicts or corruption. GitHub is the authoritative backup. Do not commit diagnostic logs or device identifiers.

Research references: [Apple lossless audio](https://support.apple.com/en-us/118295), [OpenULLA](https://github.com/mstampfli/openulla). No third-party source is incorporated.
