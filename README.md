# Moku View

[![Tests](https://github.com/eeexception/MokuView/actions/workflows/tests.yml/badge.svg)](https://github.com/eeexception/MokuView/actions/workflows/tests.yml)
[![Build DMG](https://github.com/eeexception/MokuView/actions/workflows/build_dmg.yml/badge.svg)](https://github.com/eeexception/MokuView/actions/workflows/build_dmg.yml)
[![Latest Release](https://img.shields.io/github/v/release/eeexception/MokuView)](https://github.com/eeexception/MokuView/releases/latest)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)

A fast, modern macOS application designed to analyze your disk space, visualize directories, and easily find large files. Moku View helps you track and clean up your drive providing a clean, responsive, and native interface.

![App View](assets/app_view.png)

## Features
- Fast parallel disk scanning and analysis.
- Tiny memory footprint: only a summary tree of the folders that matter is kept in RAM (a disk with 11 million
  files costs about 100 MB), and nothing is ever written to disk — the app stays usable when the drive is full.
- Intuitive directory navigation with accurate size calculations.
- Native macOS UI with precise file system integration.
- Smooth context menu support for quick actions (e.g., move files to Trash). 

## Prerequisites 
- macOS (built natively for Apple platforms).
- Xcode (to build from source) and [XcodeGen](https://github.com/yonaskolb/XcodeGen) for generating the project.

## Installation & Security

Since this is an open-source project and is not signed by an Apple Developer certificate, macOS might prevent it from running the first time.

If you see a message saying the developer cannot be verified:
1. Locate the app in your **Applications** folder.
2. **Right-click** (or Control-click) the application icon and select **Open**.
3. Click **Open** in the dialog that appears.

After this, the app will open normally with a double-click.

## Getting Started

### Using Xcode
1. Generate the project using XcodeGen:
   ```bash
   xcodegen generate
   ```
2. Open the generated `MokuView.xcodeproj`.
3. Select the `MokuView` scheme and press `Cmd + R` to build and run.

### Using Command Line
1. Generate the project:
   ```bash
   ./tools/update_project.sh
   ```
2. Build the application:
   ```bash
   ./tools/build.sh
   ```
   The build will be located at `build/Release/MokuView.app`.

   The app is signed ad-hoc ("Sign to Run Locally"), so no Apple Developer certificate or
   team is required to build and run it on your own Mac.

### Disk access permissions
Moku View reads the whole disk, so macOS asks for consent for every protected location
(Desktop, Documents, other apps' data, …) and the scan waits until each prompt is answered.
To avoid the prompts, add the app in **System Settings → Privacy & Security → Full Disk Access**.
An ad-hoc signed build gets a new identity every time it is rebuilt, so the permission has to be
granted again after each local rebuild.

## Architecture

- **Summary tree** (`DirNode`, owned by `FileStore`): folders only, and only those of at least 1 MB. Files and
  smaller folders are folded into the totals of their parent, so sizes and counts stay exact.
- **Live listing** (`ListingController`): the content of the folder being viewed is read from disk on demand,
  so every file is shown with its exact size; folders too small for the tree are measured on the fly.
- **Scanner** (`DirectoryScanner`): stateless and parallel. It builds detached subtrees in the background and
  `FileStore` splices them into the tree on the main thread — the UI never sees a half-built node.
- Locations are plain paths (no object ids), so selection and history survive rescans.

## Development Tools

The `tools/` directory contains several utility scripts:

- `update_project.sh`: Re-generates the Xcode project file using XcodeGen.
- `generate_icons.py`: Generates the macOS AppIcon set from `assets/icon.png`. Requires `Pillow`.
- `build.sh`: Orchestrates project generation and building the `.app` bundle.
- `build_dmg.sh`: Packages the built `.app` into a `.dmg` installer.
- `release.sh`: Handles the full release process: builds the app, generates a DMG, updates the changelog, and creates/pushes a Git tag.
- `release.py`: A Python helper used by `release.sh` to parse Git logs and update `CHANGELOG.md`.

## Testing

### Using Xcode
- Press `Cmd + U` to run all unit tests in the `MokuViewTests` target.

### Using Command Line
- Run the following command to execute tests:
  ```bash
  xcodebuild test -scheme MokuView -destination 'platform=macOS'
  ```


## License

```text
 Moku View
 Copyright (C) 2026 eeexception

 This program is free software: you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation, either version 3 of the License, or
 (at your option) any later version.

 This program is distributed in the hope that it will be useful,
 but WITHOUT ANY WARRANTY; without even the implied warranty of
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 GNU General Public License for more details.

 You should have received a copy of the GNU General Public License
 along with this program.  If not, see <https://www.gnu.org/licenses/>.
```

See the full [LICENSE](LICENSE) file for exact details on how you may use, distribute, and modify this project.
