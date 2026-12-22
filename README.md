# morf

A small SwiftUI background app with a native Finder Sync extension. Requires **macOS 13+** and **Xcode 15+** to build. No third-party dependencies.

- **Configurable Open in shortcuts**: Right-click empty space, folders, or files in Finder to open them in any configured app (Ghostty by default; add VS Code, Cursor, Zed, Terminal, iTerm, Warp, or any `.app` in settings). Choose **Folder** mode for terminals (opens parent folder for files without executing scripts) or **Files & Folders** mode for editors.
- **Copy Path**: Right-click files, folders, or empty folder space in Finder to copy POSIX paths to the clipboard (newline-separated for multiple selections).
- **Custom context menu actions & reordering**: Add custom shell command actions (with `{path}`, `{paths}`, `{dir}`, `{name}` placeholders, `"$@"`, and `$MORF_*` environment variables, scoped to files, folders, or specific file extensions), toggle any action on or off, and reorder all morf actions in Finder's right-click menu.
- **New File in Finder**: Create new files right from Finder's right-click menu or the customizable **New File** Finder toolbar button (`View → Customize Toolbar`). Includes presets (`.txt`, `.md`, `.json`, `.sh`, `.env`, `.yml`, `.gitignore`, `.html`, `.rtf`), custom file types, starter templates, and collision-safe numbering.
- **Cut & paste files in Finder (`⌘X` / `⌘V`)**: Press `⌘X` on selected files in Finder and `⌘V` in the destination folder to move them using Finder's native Move (`⌘⌥V`) — preserving Finder Undo (`⌘Z`) and conflict dialogs while leaving text editing (renaming, search bars) completely untouched.
- **Fast Convert to**: Right-click images, PDFs, videos, audio files, or documents → **Convert to** for one-click conversion saved alongside the originals without overwriting:
  - **Images** (`png`, `jpg`/`jpeg`, `webp`, `heic`/`heif`, `tiff`, `bmp`, `gif`, `ico`, `avif`, `jp2`) → PNG, JPEG, WebP, HEIC, TIFF, GIF, PDF
  - **PDFs** (`pdf`) → PNG, JPEG, WebP, HEIC, TIFF (single-page or numbered multi-page images)
  - **Videos** (`mp4`, `mov`, `mkv`, `webm`, `avi`, `m4v`, `flv`, `wmv`, `ts`, `mts`, `mpg`, `3gp`, `ogv`) → MP4 (H.264), MOV, WebM, MKV, GIF, plus audio extraction to MP3, M4A, WAV
  - **Audio** (`mp3`, `m4a`, `wav`, `flac`, `aac`, `ogg`, `opus`, `aiff`, `wma`, `caf`, `alac`) → MP3, M4A (AAC), WAV, FLAC, OGG, AIFF
  - **Documents** (`docx`, `doc`, `rtf`, `odt`, `html`, `txt`, `webarchive`) → DOCX, RTF, HTML, Plain Text (TXT), ODT
- **Keep running with lid closed** (off by default): While Keep Awake is active, closing the lid doesn't put the Mac to sleep. The Mac can get hot, so don't put it in a bag. See [Lid-closed permission](#lid-closed-permission).
- Starts at login by default after the first launch. No Dock or menu bar icon, polling, network requests, or background shell processes.

Images, documents, and native macOS media formats convert immediately using built-in macOS frameworks (`ImageIO`, `AVFoundation`, `afconvert`, `textutil`). If `ffmpeg` is installed (e.g. `brew install ffmpeg`), morf automatically uses it for full video, audio, animated GIF, and WebP conversion support.

Mounted external disks and network volumes are included. Finder virtual views such as Recents, search results, and Trash may not offer the background action; select a real item instead.

## Build and install

```sh
./scripts/install.sh
```

This builds a universal Apple Silicon/Intel app, installs it into `~/Applications`, and opens setup. Set `INSTALL_DIR=/Applications` if preferred. The script refuses to replace an existing installation.

1. In the app, click **Enable Finder Extension…**, then enable **morf**. On current macOS versions this is in **System Settings → General → Login Items & Extensions → File Providers** (the ⓘ button). Some versions list it under **Finder Extensions**, including **Privacy & Security → Extensions → Finder Extensions** on older macOS releases.
2. Click **Grant Accessibility…** to enable `⌘X` / `⌘V` cut and paste in Finder.
3. Configure your **Open in Shortcuts** (Ghostty is preconfigured; click **Add App…** or quick-add installed apps).
4. Leave **Launch at login** on. If macOS requests approval, use the app’s **Approve in Login Items…** button.
5. Close setup. The app runs silently with no menu bar or Dock icon. Open morf from Applications whenever you need settings or the Quit button.

To build without installing:

```sh
./scripts/build.sh
```

Output: `build/Build/Products/Release/morf.app`. The script uses the first available code signing identity. Override with `SIGNING_IDENTITY="Apple Development: …"`. With no identity it creates an ad-hoc build, which macOS may refuse to load as a Finder extension.

You can also open `morf.xcodeproj`, select your signing team for both targets, and run the **morf** scheme.

## Lid-closed permission

macOS only lets root turn off lid-close sleep. When you first turn on **Awake → Keep running with lid closed**, morf asks for administrator approval once and installs `/etc/sudoers.d/morf-lid-sleep`. That rule lets your user account run exactly two commands without a password: `pmset -a disablesleep 1` and `pmset -a disablesleep 0`.

morf disables sleep only while Keep Awake is active and restores it when Keep Awake ends or pauses (including the low-battery pause) and when morf quits. If morf crashes, it restores sleep at its next launch. If you disabled sleep yourself, morf leaves your setting alone.

To restore normal sleep by hand and remove the permission, quit morf and run:

```sh
sudo pmset -a disablesleep 0
sudo rm /etc/sudoers.d/morf-lid-sleep
```

## Verification

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

## Architecture

- `FinderExtension/` contributes native Finder context menus (**Open in** and **Convert to**) and observes root/mounted-volume URLs. It captures the selection when constructing each menu, then forwards it to the containing app using an encoded `morf://` URL request.
- `App/` hosts the background app, configurable target launcher, Finder `⌘X`/`⌘V` event tap (`FinderCutPasteController`), conversion progress coordinator (`ConversionCoordinator`), and SwiftUI settings window.
- `Shared/` contains URL request encoding/validation, configurable `OpenTargetStore`, directory resolution, and the `FileConverter` engine, all exercised by `MorfCoreTests`.

## Uninstall

Turn off **Launch at login** in the app, disable its Finder extension in System Settings, click **Quit morf** in settings, and remove `~/Applications/morf.app`. If you used **Keep running with lid closed**, also run the commands in [Lid-closed permission](#lid-closed-permission).

The app retains its original bundle identifiers so existing Finder extension approval and preferences survive the rename. Login registration is refreshed after an app path change when launch at login is enabled.
