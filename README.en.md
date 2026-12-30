# MetalCast

[简体中文](README.md) · **English**

**MetalCast is a free, open-source Android screen mirroring and control app for macOS.** Connect over USB or Wi-Fi, control phones in separate windows, sync actions across devices, transfer files and record video.

[Website](https://metal-cast.tuanshuji.cn/en/) · [Download](https://github.com/onetreegrove/metal-cast/releases) · [Release notes](https://metal-cast.tuanshuji.cn/en/changelog/) · [Changelog](CHANGELOG.md) · [Installation and migration](docs/RELEASE.md)

Requires macOS 13 or later on Apple silicon or Intel. Download the universal DMG or ZIP, or [build from source](#build-and-run).

Stable releases start at 1.0.0. If you used an earlier build with the same app name or a higher version number, [back up your settings](docs/RELEASE.md), quit the old app and install manually. Use the checksum file from the same release.

## Screenshots and walkthrough

In **Preferences → Shortcuts**, search for recording (录屏) and window (窗口) to find the corresponding keys. The following captures show the Chinese interface of MetalCast 1.0.1. [Watch the original 11-second recording (MP4)](https://metal-cast.tuanshuji.cn/demo/search.mp4)

[![Looking up recording and window shortcuts in MetalCast](docs/media/shortcut-search.gif)](https://metal-cast.tuanshuji.cn/demo/search.mp4)

| General and appearance | Keyboard shortcuts |
| :---: | :---: |
| [![Appearance preferences](website/public/demo/appearance.png)](website/public/demo/appearance.png) | [![Shortcut reference](website/public/demo/shortcuts.png)](website/public/demo/shortcuts.png) |

## Open MetalCast for the first time

MetalCast uses an ad hoc signature and has **not been notarized by Apple**. Before opening it, confirm that the package came from the official GitHub release and verify its checksum.

<details>
<summary>Verify the SHA-256 checksum</summary>

1. Download `SHA256SUMS.txt` from the same release.
2. Type `shasum -a 256` followed by a space in Terminal. Drag the DMG or ZIP into Terminal and press Return.
3. Compare the result with the entry for that filename. Stop if the source is unknown or the hashes differ.

</details>

1. Mount the DMG and drag MetalCast to Applications. If you extracted the ZIP, move `MetalCast.app` into Applications in Finder.
2. Open it from Applications. If macOS warns that Apple cannot check it for malicious software, choose **Done** and keep the app.
3. In **System Settings → Privacy & Security**, find the blocked app under Security and select **Open Anyway**.
4. Authenticate when prompted and select **Open**.

The override appears for about an hour after you try to open the app. If it is missing, try opening MetalCast again. Leave system protections enabled. See [Apple’s instructions](https://support.apple.com/guide/mac-help/mh40616/mac).

## About and updates

**Preferences → About & Updates** shows the version, build commit and bundled release notes. Older builds can use [GitHub Releases](https://github.com/onetreegrove/metal-cast/releases).

- By default the app checks stable releases on launch and periodically while running in the menu bar. Automatic checks are limited to once per channel every 24 hours. Disable them or include prereleases in Preferences. Switching channels triggers a check when automatic checks are enabled.
- Check manually from the control center at any time. Requests for public GitHub release data exclude device identifiers, settings, mirrored content and clipboard data. Background failures are silent. Manual checks report errors.
- A menu bar arrow and control center prompt indicate an update. Remind Later hides the prompt until the next successful check. Skip This Version suppresses automatic reminders for that version. You can still inspect, download or restore it manually.
- Download opens the release in your browser. Finish recordings and transfers, [back up your data](docs/RELEASE.md) and check the package digest before replacing the app. MetalCast never installs updates or restarts itself automatically.

## Features

- **Independent windows.** Connect multiple Android devices via USB or Wi-Fi. Use mDNS discovery, a manual IP and port, six-digit pairing on Android 11+, or switch from USB to wireless. Each window has its own volume, mute, pin, display power, rotation, recording, macros and six-stage diagnostics.
- **Video and screenshots.** If H.265 is unavailable, MetalCast uses H.264. If H.265 startup fails before the first frame, it retries H.264 once with the same resolution, frame rate and bitrate. VideoToolbox decodes Annex-B video into NV12 pixel buffers. Metal maps these buffers directly and applies BT.709 color conversion. Record silent MP4 files without re-encoding or capture just the device image as a PNG.
- **Three layouts.** Workspace shows Control, Tasks, Apps, Files and Settings. Compact keeps the title bar and a toolbar that docks on the right or bottom. Immersive removes the border and collapses the top controls into a thin strip.
- **Task switching.** Use ⌘S for tasks and ⌘K for the launcher in any layout. Reorder pinned apps in a four-column grid, search installed apps, inspect running or recently stopped apps and clear background tasks. Swift extracts APK icons and caches them on disk.
- **Group control.** The first controllable window becomes primary when you enable group control from the control center. Switch primary windows in the workspace. Back, Home, display power, volume and clearing background tasks propagate to other controllable windows.
  - Optionally sync touch, scroll and navigation keys. Positions scale to each screen without checking what is under the pointer. **Only sync matching screens and targets.** Text, clipboard data, mappings and scripts are excluded from this switch. Changing the primary window or stopping group control resets it.
  - The Window menu can tile, show or minimize windows and stop all recordings or automated actions. Tiling collapses sidebars and skips full-screen windows and those with dialogs.
- **Keyboard and mouse mapping.** Manage JSON presets, toggle mouse capture with `~`, move with WASD and use Alt for free look. A floating panel handles clicks and gesture macros with visual feedback.
- **Apps and files.** Manage apps inline or in a separate window. Filter user, cloned, system or all apps. Browse shared storage using breadcrumbs and favorites, search the current folder, create folders, rename, upload and batch-download or delete regular files. Open the bottom drawer for transfers and cleanup records.
  - Choose Keep Both or Skip on conflicts. Transfers time out after 30 seconds of idle I/O with no overall limit while data flows. Check uncertain uploads in the ledger. Interrupted downloads clean up their own temporary files. After a crash, the file service checks recovery records on restart.
  - Drop an APK on a mirror to confirm installation for a device and Android user. Other files open the corresponding file manager and upload to `/sdcard/Download/`.
- **Clipboard and read-only mode.** Only a focused, controllable window with sync enabled exchanges clipboard text. Losing focus or minimizing pauses sync even with one window. Refocusing syncs only new copies. Use ⌘V for older text.
  - On Android 12+, controllable sessions may temporarily suppress clipboard access notifications **for all apps of the current Android user**. Normal shutdown restores the previous setting. After a crash or disconnect, check Android privacy settings.
  - Read-only windows receive video and selected audio but disable input, display power changes, automation, clipboard sync and drops. Device or profile protection also blocks app installs, removals, clone changes and helper updates outside active sessions. You can still browse details and edit local clone aliases.
  - **File management retains separate permissions**, including uploads, downloads, renames and deletions. Uploading an APK there only copies the file.
- **Menu bar.** Manage windows, stop automation or recording and open apps or files. MetalCast can stay in the menu bar with all windows closed and the Dock icon hidden.

## Control center and preferences

### Devices and windows

Open the menu bar launcher to see online and pending devices. Adding devices, inspecting details and editing preferences use separate windows.

- Remove an offline address under Pending or clean up invalid devices in bulk. Only full network addresses still marked `offline`, including emulator ports, are disconnected. Pairings and settings remain. USB devices, pending authorizations and nearby broadcasts are excluded.
- Under projection settings, choose the initial window mode in Display & Window. The default remembers each device’s last mode. Changes apply on the next launch of that window. Immersive mode starts when video is ready.
- Use the sidebar button or ⌘] to toggle Workspace and Compact. Use the viewfinder or ⌘⇧F for Immersive. Drag the top strip or hold ⌘ and drag the image to move it.
- Click the strip for Close, Tasks, Pin, Exit Immersive and Collapse, in that order. A yellow pin means the window stays on top. Exit with the toolbar, ⌘⇧F or ⌘ plus right-click. The red close button ends the session.
- Drag window edges to resize proportionally or the divider to resize the management panel. Remember Last Size stores portrait and landscape sizes separately.
- Changing tabs or modes keeps mirroring and transfers running. Unsaved settings prompt you to save, discard or continue editing.

### Preferences (⌘,)

| Tab | Options |
| --- | --- |
| General and appearance | Preview system, light or dark themes. Hide the Dock icon when all windows close. Mute additional windows by default. |
| Profiles | Create, edit, search, sort and star a default. Review reference counts, inherit or override 25 settings across video, layout, input, audio and power, undo drafts and review affected devices. |
| Screenshots | Copy only or also save PNGs. Choose a shared PNG and MP4 folder, initially Desktop. |
| Shortcuts | Search by action or key combination. |
| Configuration | Review migration details and remove historical device records. |

Filter disconnected devices by 7, 30 or 90 days since last seen. Older entries with unknown dates appear only under All. Select All applies to the current filter and changing filters clears selections.

Cleanup removes selected local history, projection settings, damaged configuration backups, protection settings, layouts, pins and clone aliases. Shared profiles, pairings and phone data remain. ADB-listed devices and open mirrors are protected. To clear both kinds of records, remove offline connections, close their windows and rescan. Both steps are manual.

### Recover settings and uploads

If a device configuration is unreadable or a profile is missing, the device enters read-only mode. Select a valid profile or restore inheritance and save. MetalCast backs up the damaged configuration first. Independent read-only protection remains active. An unreadable profile library leaves all devices read-only and preserves the original library.

The upload ledger lives at `~/Library/Application Support/MetalCast/file-transfer-ledger.json`. Its adjacent `.bak` holds the latest saved copy. On startup the file service preserves a damaged original with a `.corrupt-` marker before restoring a readable backup. Uncertain uploads require manual review and are never automatically retried or cleared.

If no backup is usable, the version is unsupported or the ledger is inaccessible, uploads, directory renames and ledger operations pause. Browsing and downloads remain available. Open the ledger folder, quit MetalCast, preserve the original and restore a trusted backup or correct permissions. Restart and review the records. **Do not empty the ledger.**

Review compares size and the device file’s SHA-256 against the bytes sent. Missing digests, missing files, read errors and mismatches leave records in place. Keep local originals until verified. After a write failure, fix storage and retry the ledger write or restart. Retrying restores local records without repeating uploads.

### Wireless mirroring on physical devices

Switching a read-only USB session to Wi-Fi enables protection on the wireless address. Check the wireless profile and independent device settings if input and clipboard sync are unavailable.

Network ADB devices running Android 10+ start at up to 30 fps and 3 Mbps and can reach 60 fps and 8 Mbps. Lower user limits, long-edge settings, codec and audio choices remain. USB, loopback and MuMu use separate paths. Unknown versions use the original server. Startup failure before the first frame can trigger a compatibility retry.

The adaptive server tracks capture timestamps and acknowledgments, limits outstanding frames to five and reclaims dropped inputs. Congestion reduces bitrate and frame rate. Recovery is gradual. Dragging prioritizes the latest position and sends the final position before release. Keys, scrolling, mappings and scripts preserve their order.

Audio prefers 128 kbps Opus with PCM fallback. Disable capture to save bandwidth during congestion. Local mute only affects playback. Control → Full Diagnostics shows peak acknowledgment time, pending frames, frame rate limits, target and received bitrate and actual audio format. Timing includes capture, encoding, transport and client processing. Static screens may pause updates. See the [wireless server guide](AndroidHelper/wireless-server/README.md).

### Recover a wireless connection

After video starts, a dropped network ADB session (including remote MuMu) can retry once if the original connection is still online. MetalCast clears the old session, checks the device and keeps the window and mute state. Recovery caps video at 30 fps and 2 Mbps. Restart manually to restore saved settings. Manual stops, switching devices, permission changes, recording, automation and microphone capture prevent automatic recovery.

On a physical wireless device with video running, enable continuous reconnection for this session in its menu. Checks run every 15 seconds. Retry delays are 1, 2, 4, 8, 16 and 30 seconds. Recovery verifies the hardware serial, Android user, settings and ADB server generation. It retries only the original address without pairing again. Avoid reusing one address for different devices. This option excludes MuMu, recording, microphone capture and automation. Close the window, stop mirroring, quit or cancel reconnection in the control center to stop waiting.

Full Diagnostics shows the last minute of frame rates, average active frame rate, peak bitrate and decoding time. Switching MuMu screens resets the counters. Without continuous recovery, another failure shows the first failing channel or exit code. The system log category `MirrorTransport` records mode, duration, frame rate and peak acknowledgment time without identifiers, media or input. If several devices stall together, check shared network interfaces and system timeouts.

### MuMu profiles

Recognized instances default to Daily unless explicitly configured. Device overrides remain. In Settings, click the profile name, save and reconnect to apply encoding changes. Device selections persist independently. Select automatic Daily to restore automatic selection. Restoring all inheritance also clears device overrides.

| H.264 profile | Use | Long edge | Max frame rate | Target bitrate | Audio |
| --- | --- | --- | --- | --- | --- |
| Daily | Single window | Uncapped | 30 fps | 4 Mbps | On |
| Multiple instances | Lower load | 1280 px | 15 fps | 2 Mbps | Off |

Both remember the last window mode. Initial migration adds missing presets without replacing namesakes, defaults or device settings. Removing Daily falls back to the global default. Restore the initial profiles to bring it back.

The dedicated server caps MuMu at 30 fps and 4 Mbps, respects lower limits and the configured long edge, and reduces load under slow reception or memory pressure. Preview limits under Settings → Quality and see live limits under Control → Full Diagnostics. See the [MuMu server guide](AndroidHelper/mumu-server/README.md).

## Apps and clones

- **Open** launches or focuses an app for the selected Android user. Read-only mode blocks launching.
- **Install or remove.** Choose Install APK or drop one APK onto the app manager or a device window. Confirm the device and user. Replacing a shared package updates its version across users. Uninstalling removes the target user’s app data only. System apps cannot be uninstalled here.
- **Work profiles.** Choose clone management or … → Create Clone. Confirm installation and launch of `MetalCastHelper.apk`. It requests no internet permission and does not take over an existing corporate profile. Finish setup on the phone, then create, rename or remove clones and sign in separately. See [AndroidHelper](AndroidHelper/README.md).
- **MuMu screens.** On supported instances the mirror follows the foreground app. Home returns to the desktop. Mirroring an app pauses desktop video and preserves audio and clipboard settings. Switching screens ends recording and stops automation to prevent gestures reaching another window.
- **MuMu clones.** When the built-in tool is detected, open it from MuMu clone management to create or remove clones. Press ⌘R to refresh.

## Auto-clicker and macros

Open the finger-tap tool in a controllable mirror or use the control center’s mirroring tools. Pick points or draw swipes on screen, add waits, keys and text, reorder steps and set durations, repetitions, scheduled starts, speed and stop conditions. Import and export JSON scripts.

Recording key mappings or text requires separate opt-ins. **Recorded text is stored in plain text.** Pasting during playback replaces the phone clipboard. Scripts live in `~/Library/Application Support/MetalCast/autoclick/`. Limits are 32 MiB per file, 100,000 events per round and 8 MiB of escaped recorded text.

Playback continues while minimized or unfocused. Stop it from the menu bar. Rotation pauses it. Disconnection, window closure or Mac sleep stops it.

Open `~/Library/Application Support/MetalCast/keymap/` from the control center’s key mapping tool for custom JSON mappings.

## Keyboard shortcuts

### Device window

| Keys | Action |
| --- | --- |
| `⌘B` / `Esc` / 鼠标右键 | Back (right-click is configurable) |
| `⌘H` | Home |
| `⌘S` | Tasks (floating in Immersive) |
| `⌘K` | Quick launcher |
| `⌘R` | Rotate display |
| `⌘N` / `⌘⇧N` / `⌘⇧C` | Notifications / Quick Settings / collapse shade |
| `⌘⇧F` | Toggle Immersive |
| `⌘]` | Switch Workspace and Compact |
| `⌘T` | Toggle toolbar |
| `⌘V` | Paste Mac clipboard text |
| `⌘↑` / `⌘↓` | Volume up / down |
| `⌘⇧P` | Toggle physical display power |
| `⌘⇧S` | Full-resolution screenshot |
| `⌘⇧E` | Start or stop silent MP4 recording |
| `⌘⇧A` | Toggle auto-click or macro playback |
| `⌘⇧R` | Toggle macro recording |
| `~` | Toggle mouse capture in mapping mode |

### Control center

| Keys | Action |
| --- | --- |
| `⌘/` | Toggle shortcut reference |
| `⌘,` | Preferences |
| `⌘F` | Search profiles, descriptions or parameters |
| `⌘S` / `⌘Z` | Save draft / undo edit |
| `⌘R` / `⌘A` | Refresh folder / select all available items |

## Source layout

```text
metal-cast/
├── Package.swift
├── build_app.sh
├── Resources/
│   ├── adb
│   ├── scrcpy-server
│   ├── mumu-server.jar
│   ├── MetalCastHelper.apk
│   └── keymap/
├── AndroidHelper/
├── Sources/
│   ├── MetalCastCore/
│   │   ├── ADB/
│   │   ├── AutoClick/
│   │   ├── Network/
│   │   └── Protocol/
│   ├── MetalCastMedia/
│   │   ├── Parser/
│   │   ├── Decoder/
│   │   ├── Render/
│   │   ├── Audio/
│   │   └── Shaders.metal
│   ├── MetalCastCLI/
│   ├── MetalCastDiagnostics/
│   └── MetalCastApp/
│       ├── DesignSystem/
│       ├── AppManager/
│       ├── FileManager/
│       ├── TaskSwitcher/
│       ├── KeyMap/
│       ├── AutoClick/
│       ├── Launcher/
│       ├── Workspace/
│       │   ├── DeviceWorkspaceCoordinator.swift
│       │   ├── DeviceWorkspaceWindowController.swift
│       │   └── DeviceInspectorView.swift
│       ├── MirrorMTKView.swift
│       ├── SessionManager.swift
│       ├── MirrorSession.swift
│       ├── Projection*.swift
│       ├── PreferencesView.swift
│       └── SessionDiagnosticsSheet.swift
├── website/
└── docs/
    ├── ARCHITECTURE_AND_PLAN.md
    ├── MULTI_DEVICE_MIRRORING_PLAN.md
    ├── ANDROID_FILE_MANAGER_PLAN.md
    └── prototype/
```


## Build and run

### Requirements

Use macOS 13 Ventura or later on Apple silicon or Intel and Xcode with a Swift toolchain that includes Swift Testing. This version was tested with Swift 6.3.3.

### 1. Package the release app (recommended)

```bash
./build_app.sh
open output/MetalCast.app
```

Drag `output/MetalCast.app` to `/Applications` for daily use.

### 2. Run in development

```bash
swift run MetalCast
```

### 3. Offline regression tests

`bash scripts/test-offline.sh` runs Debug and Release tests with real-device tests and default ADB disabled. It checks the Swift Testing summary to catch false passes. Options include `--filter` and `--no-parallel`. Set `METALCAST_MOCK_RENDERER=1` to include simulated renderer and window tests.

### 4. Test transfers on a specific device

Use only a test device you may write to. Set `DEVICE_SERIAL` and `TRANSPORT_ID` from the same line of `adb devices -l`. Both must match the online device. Recheck after reconnecting.

```bash
METALCAST_REAL_DEVICE_TEST=1 METALCAST_FILE_SERIAL="$DEVICE_SERIAL" METALCAST_FILE_TRANSPORT="$TRANSPORT_ID" \
  swift test --filter ADBRealDeviceSmokeTests/endToEndRealDeviceSmoke
```

The test creates randomly prefixed files in shared Download storage, exercises Keep Both and Skip in both directions and compares two downloads byte for byte. Each task has a 90-second timeout. Cleanup attempts to remove only confirmed test files even on failure. After a disconnect, use the logged prefix and isolated ledger path to check for leftovers.

### 5. CLI smoke test and renderer check

```bash
# Check first frame and samples on the specified device without audio, input or clipboard.
swift run metalcast-cli --serial "$DEVICE_SERIAL"

# Initialize the packaged Metal renderer without starting ADB.
output/MetalCast.app/Contents/MacOS/MetalCast --check-renderer
```

## Roadmap

- [x] **M1** ADB process management and scrcpy protocol
- [x] **M2** Annex-B parsing, VideoToolbox decoding and zero-copy Metal NV12 rendering
- [x] **M3** Native windows, floating controls and dockable toolbar
- [x] **M4** Clipboard sync, file management, drag and drop, APK confirmation and physical display controls
- [x] **M5** JSON mappings, mouse capture, auto-clicker and gesture recording
- [x] **M6** Independent devices, window management and profile inheritance
- [x] **M7** Apps, work profiles and MuMu clones
- [x] **M8** Task drawer, quick launcher, APK icon cache and floating control center tools
- [x] **M9** MP4 recording without re-encoding and basic group control
- [x] **M10** Optional synchronized gestures and navigation, persistent reconnection, bulk window actions and performance trends

## Project notes

MetalCast retired the earlier single-app virtual display path to focus on full-device mirroring, task switching and multi-device workflows.

Original project code is available under the [MIT license](LICENSE). See [third-party notices](Resources/Notices/README.md) for bundled components.
