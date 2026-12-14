# DiskCleaner

DiskCleaner is a native macOS app for finding what takes up storage and reclaiming space. Analyze your home folder, clean up temporary and developer files, remove apps and their leftover data, or move large folders to an external drive with verification. DiskCleaner is built with SwiftUI and has no third-party dependencies.

## Download

**[Download DiskCleaner 1.0.0 for macOS](https://github.com/yokki-vans/DiskCleaner/releases/download/v1.0.0/DiskCleaner-1.0.0.dmg)**

Requires **macOS 14 or later**. The universal app runs on Apple Silicon and Intel Macs. Open the DMG, drag **DiskCleaner** into **Applications**, then launch it from there. A signed PKG installer and SHA-256 checksums are available on the [release page](https://github.com/yokki-vans/DiskCleaner/releases/latest).

The interface is available in English and Russian. You can choose the app language in macOS under **System Settings → General → Language & Region → Applications**.

## Features

- **Simple mode** offers a quick cleanup for temporary files that apps can recreate, including caches, logs, and selected developer files. Review the proposed cleanup before moving items to the Trash.
- **Disk Overview** shows used and available storage, an interactive home-folder map, and a list of the largest folders. Open items in Finder, review them for removal, or start a transfer.
- **Cleanup** lets you pick individual items across categories such as browser caches, build folders, iOS and Android simulators, Colima profiles, temporary AI-agent files, and old or large downloads.
- **External-drive transfer** copies files and verifies the result before optionally removing the original. SHA-256 verification is available. DiskCleaner uses a TAR archive when a destination such as exFAT cannot preserve symbolic links or app bundles directly.
- **App uninstaller** finds third-party apps and associated files under `~/Library`, with separate controls for removing the app and its leftover files.

Use the sidebar or press **⌘1** for Simple mode and **⌘2** for Pro mode.

## Screenshots

### Disk Overview

![Disk Overview in Pro mode with a storage breakdown, an interactive home-folder map, and a list of the largest folders](docs/screenshots/overview.png)

### Quick Cleanup

![Simple mode showing available disk space, a quick cleanup button, and the categories it can clean](docs/screenshots/simple.png)

### Pro Tools

| Cleanup | External-drive transfer |
| --- | --- |
| ![Pro cleanup with a category-by-category breakdown of reclaimable space](docs/screenshots/cleanup.png) | ![Transfer setup showing a selected source, an external drive, and verification options](docs/screenshots/transfer.png) |

![App uninstaller showing a selected app and its associated files](docs/screenshots/uninstaller.png)

Screenshots show the English interface with sample data.

## Cleanup safeguards

- DiskCleaner previews selected items and moves ordinary files to the Trash by default. Permanent deletion and cleanup through tools such as `simctl` or `colima` require separate confirmation.
- Before deleting a path, the app checks protected locations, running apps, and Git repositories with uncommitted or unpushed work, stashes, or additional worktrees. Files in personal folders such as Documents, Desktop, and Downloads require explicit selection.
- Some locations, including the Trash, require **Full Disk Access** in **System Settings → Privacy & Security** for a complete scan. The app writes an activity log at `~/Library/Logs/DiskCleaner/actions.log`.
- Empty the Trash to reclaim space from items moved there. macOS may reclaim disk space from removed iOS runtimes after a restart. If removal requires administrator approval, use Finder.

## Build from source

Install Xcode 26 or later, or Command Line Tools with the macOS 26 SDK or later.

```bash
git clone https://github.com/yokki-vans/DiskCleaner.git
cd DiskCleaner
scripts/build-app.sh
open build/DiskCleaner.app
```

`scripts/build-app.sh --install` also copies the app into `/Applications` when writable, or into `~/Applications`.

Run a read-only report from the terminal with `swift run DiskCleaner --report`. Pass a category ID to inspect it individually, such as `swift run DiskCleaner --report caches`.

Maintainers can use `scripts/package.sh` to create the universal DMG and PKG. Set `APP_SIGN_ID` and `PKG_SIGN_ID` to the appropriate Developer ID identities and `NOTARY_PROFILE` to a stored `notarytool` keychain profile to notarize and staple both artifacts.
