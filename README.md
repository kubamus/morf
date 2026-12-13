# musfixes

A small SwiftUI background app with a native Finder Sync extension. Requires **macOS 13+**, **Ghostty**, and **Xcode 15+** to build. No third-party dependencies.

- Right-click empty space in a Finder folder → **Open in Ghostty** opens that folder.
- Right-click a directory → opens that directory.
- Right-click a file → opens its parent directory, without executing the file.
- Select several items → opens each distinct containing directory once.
- Right-click images, videos, audio files, or documents → **Convert to** offers one-click conversion right alongside the original files (without overwriting existing files):
  - **Images** (`png`, `jpg`/`jpeg`, `webp`, `heic`/`heif`, `tiff`, `bmp`, `gif`, `ico`, `avif`, `jp2`) → PNG, JPEG, WebP, HEIC, TIFF, GIF, PDF
  - **Videos** (`mp4`, `mov`, `mkv`, `webm`, `avi`, `m4v`, `flv`, `wmv`, `ts`, `mts`, `mpg`, `3gp`, `ogv`) → MP4 (H.264), MOV, WebM, MKV, GIF, plus audio extraction to MP3, M4A, WAV
  - **Audio** (`mp3`, `m4a`, `wav`, `flac`, `aac`, `ogg`, `opus`, `aiff`, `wma`, `caf`, `alac`) → MP3, M4A (AAC), WAV, FLAC, OGG, AIFF
  - **Documents** (`docx`, `doc`, `rtf`, `odt`, `html`, `txt`, `webarchive`) → DOCX, RTF, HTML, Plain Text (TXT), ODT
- Starts at login by default after the first launch. No Dock or menu bar icon, polling, network requests, or background shell processes.

Images, documents, and native macOS media formats convert immediately using built-in macOS frameworks (`ImageIO`, `AVFoundation`, `afconvert`, `textutil`). If `ffmpeg` is installed (e.g. `brew install ffmpeg`), musfixes automatically uses it for full video, audio, animated GIF, and WebP conversion support.

Ghostty receives native folder-open events and follows its `macos-dock-drop-behavior` setting (new window by default; new tab if configured). Works whether Ghostty is already running or closed. Mounted external disks and network volumes are included. Finder virtual views such as Recents, search results, and Trash may not offer the background action; select a real item instead.

## Build and install

```sh
./scripts/install.sh
```

This builds a universal Apple Silicon/Intel app, installs it into `~/Applications`, and opens setup. Set `INSTALL_DIR=/Applications` if preferred. The script refuses to replace an existing installation.

1. In the app, click **Enable Finder Extension…**, then enable **musfixes**. On current macOS versions this is in **System Settings → General → Login Items & Extensions → File Providers** (the ⓘ button). Some versions list it under **Finder Extensions**, including **Privacy & Security → Extensions → Finder Extensions** on older macOS releases.
2. Leave **Launch at login** on. If macOS requests approval, use the app’s **Approve in Login Items…** button.
3. Close setup. The app runs silently with no menu bar or Dock icon. Open musfixes from Applications whenever you need settings or the Quit button.

The app must stay at its installed path for login registration and extension discovery. If Finder hasn’t refreshed the menu, close and reopen its window; logging out and back in also reloads extensions. macOS owns extension approval; installing the app does not bypass it.

To build without installing:

```sh
./scripts/build.sh
```

Output: `build/Build/Products/Release/musfixes.app`. The script uses the first available code signing identity. Override with `SIGNING_IDENTITY="Apple Development: …"`. With no identity it creates an ad-hoc build, which macOS may refuse to load as a Finder extension. For reliable installation, use an Apple Development identity. Distribution to other Macs requires appropriate signing and notarization.

You can also open `musfixes.xcodeproj`, select your signing team for both targets, and run the **musfixes** scheme. No project generator is required.

## Verification

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

Tests cover file-to-parent resolution, deduplication, root paths, missing paths, malformed requests, and names containing spaces, Unicode, URL punctuation, quotes, and newlines. Full Xcode is needed for XCTest when the machine defaults to Command Line Tools.

Manual integration checks after enabling the extension:

- Test background, folder, and file context menus, including a folder with spaces and Unicode.
- Test multiple files in one directory and selections across directories.
- Test with Ghostty closed and already running; test a mounted volume.
- Log out and back in: musfixes should start silently without opening setup.

## Architecture

`FinderExtension/` contributes native context menus and observes root/mounted-volume URLs. It captures the selection when constructing each menu, then forwards it to the containing app using an encoded URL request. It does not read file contents or scan directories.

`App/` resolves the selected paths and sends only directories to Ghostty using `NSWorkspace`. The SwiftUI settings window manages `SMAppService.mainApp` login registration and links to macOS extension management. The host is unsandboxed so it can resolve paths throughout Finder; the extension is sandboxed. No AppleScript or Automation permission is needed.

`Shared/` contains request encoding/validation and directory resolution, exercised by the Swift package tests.

## Uninstall

Turn off **Launch at login** in the app, disable its Finder extension in System Settings, click **Quit musfixes** in settings, and remove `~/Applications/musfixes.app`.

The app retains its original bundle identifiers so existing Finder extension approval and preferences survive the rename. Login registration is refreshed after an app path change when launch at login is enabled.
