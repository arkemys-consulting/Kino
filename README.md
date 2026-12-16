<p align="center">
  <img src="docs/images/kino-icon.png" width="96" height="96" alt="Kino icon">
</p>

<h1 align="center">Kino</h1>

<p align="center"><strong>A small and simple native macOS app GUI for MKVToolNix</strong></p>

<p align="center">
  Turn Blu-ray titles and existing MKVs into the MKVs you want. Choose your tracks, add subtitles and rename chapters, without re-encoding.
</p>

<p align="center">
  <a href="#get-started"><img src="https://img.shields.io/badge/Download_for_macOS-2b3037?style=for-the-badge&amp;logo=apple&amp;logoColor=80bcff" height="36" alt="Download Kino for macOS"></a>
  &nbsp;
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL_3.0-2b3037?style=for-the-badge" height="36" alt="GPL 3.0 license"></a>
</p>

<p align="center">
  <a href="#what-you-can-do">Features</a> · <a href="#get-started">Get started</a> · <a href="#create-your-mkvs">Create your MKVs</a> · <a href="#decrypt-a-blu-ray">Decrypt a Blu-ray</a> · <a href="#create-an-iso">Create an ISO</a> · <a href="#build-from-source">Build from source</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/kino-window.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/images/kino-window-light.png">
    <img src="docs/images/kino-window.png" width="1000" alt="Kino's native macOS interface showing a sample Blu-ray, preview images, audio and subtitle selection, chapters and the MKV batch action">
  </picture>
</p>

## What you can do

- **Keep original quality.** Remux ISO images, BDMV folders, M2TS files and existing MKVs. Video and retained audio/subtitle streams are copied without re-encoding; original files are kept.
- **Decrypt Blu-rays from Kino.** Choose a physical disc, ISO or BDMV folder and create a complete decrypted ISO, a decrypted folder or selected MKV titles. Complete backups preserve menus and the full disc structure. MakeMKV is an external dependency, installed separately.
- **Create an ISO from a folder.** Archive the whole Blu-ray folder, including BDMV, CERTIFICATE, extras and empty directories, in a UDF 2.50 image. File contents are verified before saving.
- **Choose the film and extras.** Review Blu-ray playlists, including titles spanning several M2TS files, and include bonus titles in the same batch. Each selected title becomes a separate MKV.
- **Keep the tracks you want.** Select audio and subtitles per title, or save preferred languages to use as a starting point. Existing MKVs can be remuxed to remove unwanted tracks.
- **Bring your subtitles.** Add external subtitle files, set their language and name, and mark forced subtitles. Rename existing chapters while preserving their times, editions and hierarchy.
- **Save your language choices.** Set preferred audio and subtitle languages in Settings and apply them to the film and extras. Keep per-title choices, external subtitles and chapter names in the restored session.
- **Prepare more than one source.** Add several discs or MKVs, name their outputs, and restore the preparation when you reopen Kino. Follow progress and estimated time remaining in the batch queue, receive a completion notification, and clear completed, failed or cancelled tasks without deleting files.
- **Check what you are keeping.** View three preview images, open source files in IINA or VLC, and play completed MKVs or reveal them in Finder.
- **Read detailed media information.** The **ⓘ** button opens a complete standard MediaInfo report for the selected MKV or M2TS: container, video, audio, subtitles and chapters. Copy or save it as text. MediaInfo is included in Kino.
- **Inspect a Blu-ray with the included bdinfo-rs.** Analyse a playlist or the whole disc and view, copy or save its full technical report. No separate analyzer installation is needed.
- **Export to a NAS.** MKV exports support SMB destinations even when the share does not support atomic rename or hard links. Existing files are protected; the final filename can be visible during the compatibility copy. Full folder and ISO outputs require atomic-save support.
- **Update inside Kino.** A native popup announces new GitHub releases and offers **Install and Relaunch**. Automatic checks run at most once a day and can be disabled; **Kino → Check for Updates…** is always available. No GitHub account or CLI is needed.
- **Install MKVToolNix from Kino.** If the CLI is missing, install it with the Homebrew button in Settings. Homebrew must already be installed.

## Get started

Kino requires **macOS 13 or later**, on **Apple Silicon only**.

1. Download the Apple Silicon DMG or ZIP from [Releases](https://github.com/arkemys-consulting/Kino/releases/latest), then move **Kino.app** into **Applications**.
2. Open Kino. If MKVToolNix is missing, choose **Settings… → MKVToolNix → Install MKVToolNix with Homebrew**. [Homebrew](https://brew.sh/) must already be installed; Kino does not install Homebrew itself.

You can also install the CLI from Terminal:

```sh
brew install mkvtoolnix
```

Kino detects Homebrew's `mkvmerge` automatically. If needed, use **Kino → Settings… → MKVToolNix → Locate mkvmerge…** to select another installation. Chapter editing uses `mkvextract`, included in the same CLI package. MKVToolNix.app is not required.

<p align="center"><img src="docs/images/kino-mkvtoolnix-setup.png" width="620" alt="Kino Settings showing the Install MKVToolNix with Homebrew button"></p>

Kino is distributed as a native Apple Silicon app. Current builds are ad-hoc signed and not notarized by Apple. If macOS blocks the first launch, follow [Apple's instructions for opening an app from an unidentified developer](https://support.apple.com/en-us/102445).

### Optional previews

Install FFmpeg to enable preview images:

```sh
brew install ffmpeg
```

Kino detects it automatically, or you can select it in **Settings… → Previews**. Install [IINA](https://iina.io/) or [VLC](https://www.videolan.org/vlc/) separately, then choose **Settings… → General → Default player**. This choice applies to source playback and completed MKVs within Kino. Neither a player nor FFmpeg is required for MKV creation.

## Media information

Choose **ⓘ** beside the player button, or **File → Media Information…** (⌘I). Kino displays the standard text report from the included **MediaInfo 26.10** engine, with General, Video, Audio, Text and Menu sections when present. Fields such as unique IDs, bitrates, colour/HDR information, language flags, writing software and chapters are shown exactly as MediaInfo reports them; unavailable information is not invented.

For a Blu-ray playlist containing several M2TS segments, choose **Source file** in the report to inspect each original stream. This is a report about that file, rather than a combined playlist or a future MKV. Use **Copy Report** or **Save Report…** to export the complete text. Reading is cancellable and does not modify the source.

MediaInfo is **included in Kino for Apple Silicon** and updates with the app. No separate installation, Homebrew formula or network download is required at runtime. The ARM64 executable comes from [MediaArea's official macOS CLI distribution](https://mediaarea.net/en/MediaInfo/Download/Mac_OS), with its license and dependency notices included in Kino.

View the included engine version in **Settings… → MediaInfo**.

<p align="center"><img src="docs/images/kino-mediainfo-settings.png" width="620" alt="Kino MediaInfo Settings showing the included engine version"></p>

## Blu-ray reports with BDInfo

**bdinfo-rs 5.0.0 is included in Kino**, built natively for Apple Silicon. No separate installation, Mono or .NET is needed. It reads ISO images directly. The included engine updates with Kino; **Settings… → BDInfo** also lets you choose another executable or return to **Use Included Version**.

<p align="center"><img src="docs/images/kino-bdinfo-settings.png" width="620" alt="Kino BDInfo Settings showing the included bdinfo-rs version"></p>

Open an ISO or BDMV source, then choose **BDInfo…** beside the player button, or **File → BDInfo Report…**. Analyse the focused playlist or choose **Whole Disc**. Kino displays BDInfo's report, including codec, bitrate and stream details, and keeps scan warnings visible. Use **Copy Report** or **Save Report…** to export the text. A full scan reads the source streams and can take several minutes; **Cancel** stops it. The report is temporary until you save or copy it.

Kino does not download an analyzer at runtime, decrypt discs with BDInfo or change the source. Reports are written in a temporary workspace, never beside the source. Normal quit cancels an active analysis before Kino releases its ISO mounts. Existing MKVs continue to use Kino's track details rather than BDInfo. For protected content, use **Decrypt Blu-ray…** first, then open the completed backup in Kino.

## Create your MKVs

1. Drop your sources into Kino, or choose **Add Sources** (⌘O).
2. Review the suggested main title and check any extras. Switch between sources in the left panel.
3. Select the tracks to keep. Use **Add Subtitles…** for external files and **Edit Chapters…** to rename existing chapter names.
4. Choose an output folder and filenames, then select **Create MKV** (⌘R).
5. Open the queue (⌘J) to follow each result. **Clear** removes finished, failed or cancelled tasks without deleting their files. Waiting and running tasks stay in the queue.

Audio and subtitle section checkboxes select or deselect their whole category. **Keep Chapters** controls whether existing chapters are exported. External subtitles support SRT, ASS, SUP/PGS, WebVTT, subtitle-only Matroska and VobSub/IDX with its companion SUB file.

For a Blu-ray playlist, preview images and source playback use the longest original M2TS segment, rather than an assembled or trimmed preview of the full playlist. **Source Files** lets you open the other segments individually.

**Close Source** removes the current import; **File → Close All Sources** clears the preparation. Existing output files are never overwritten. Imported ISO images are mounted read-only and Kino only releases mounts it owns. Direct remuxing requires readable, unencrypted sources. For protected Blu-rays, use the optional MakeMKV preparation step below. The longest title is a suggestion, so review the edition before exporting.

## Decrypt a Blu-ray

Install and activate [MakeMKV](https://www.makemkv.com/download/) separately using its normal macOS installation. Use **Settings… → MakeMKV → Locate MakeMKV…** if it is not found. Select the complete **MakeMKV.app** for full ISO/BDMV backups, which use its included LibMMBD library. Kino does not bundle MakeMKV or manage its license, keys, profiles or drive firmware.

1. Choose **Decrypt Blu-ray…** in the toolbar or **File** menu.
2. Choose **ISO or BDMV → Choose Source…**, or **Blu-ray Disc → Find Discs**, select the drive and choose **Open Disc**. Existing MakeMKV backups with `discatt.dat` are recognized too.
3. In the bottom bar, choose **Output → Decrypted ISO**, **Decrypted Folder** or **MKV Titles**, then choose a destination and a new filename or folder name. For MKVs, check the film and extras you want.
4. Choose **Create Decrypted ISO**, **Create Decrypted Folder** or **Prepare Selected Titles**. Follow progress in Kino, then use **Open in Kino** or **Show in Finder**.

Complete backups keep the disc's menus, titles, extras, playlists, chapters and other regular files. Kino decrypts the streams, verifies the copied contents and omits the original protection metadata from the new output. **Decrypted ISO** automatically builds and verifies a UDF 2.50 image after decryption; no intermediate folder selection or terminal command is needed. Full backups do not require MKVToolNix.

Physical discs use MakeMKV's [`backup --decrypt` command](https://www.makemkv.com/developers/usage.txt). ISO and BDMV backups use MakeMKV's [public LibMMBD API](https://www.makemkv.com/libmmbd/) in Kino's own isolated worker. Both dependencies remain outside Kino and can be updated independently. ISO sources are mounted read-only while their structure is copied.

MakeMKV supports Blu-ray and UHD decryption; success depends on its support for the source, available disc metadata and keys, and a compatible drive for physical UHD discs. An incomplete encrypted folder cannot be repaired by packaging it as an ISO. Kino reports decryption errors and refuses to publish a failed or still-encrypted backup. Commercial Blu-ray/UHD decryption has not been validated with a real disc in Kino's generated-media test suite.

For **MKV Titles**, MakeMKV's conversion profile controls which tracks reach the prepared MKVs. Kino verifies them with MKVToolNix before opening them for track selection, external subtitles and chapter editing. No streams are re-encoded. If MakeMKV fails on an already unencrypted source, choose **Open Source in Kino** or import it normally to use MKVToolNix directly.

Preparation writes into a private temporary folder beside the destination and saves the verified result without replacing existing files. Cancellation or normal quit stops Kino's owned worker and MakeMKV subprocesses, discards unfinished output and releases owned ISO mounts. The source remains unchanged. An ISO backup temporarily needs room for both the decrypted folder and the ISO. Folder/ISO publication requires atomic-save support on the destination filesystem.

## Create an ISO

Choose **Create ISO…** in the toolbar or **File → Create ISO from Folder…**. Select the parent folder containing **BDMV** and **CERTIFICATE**, then choose an `.iso` filename outside that folder. Other folders can also be archived.

Kino uses the tools included with macOS to create a raw **UDF 2.50** image. It copies all regular files and directories, then remounts the image read-only and verifies each file's SHA-256 checksum. No video or audio is re-encoded. Progress covers both copying and verification; **Cancel** discards the temporary output. Existing files and source folders are preserved.

Symbolic links and special files are rejected. Filesystem permissions and macOS extended attributes are not archived. ISO creation is separate from track selection: it includes the entire chosen folder and does not require MKVToolNix or FFmpeg. **Create ISO from Folder…** preserves encryption: use **Decrypt Blu-ray… → Decrypted ISO** to decrypt a protected source first. UDF 2.50 describes the image filesystem, not video compression or decryption.

## Updates

Choose **Kino → Check for Updates…**, then **Install and Relaunch** in the update popup. Kino also checks automatically when opened, at most once every 24 hours; disable this in **Settings… → General → Automatically check for updates**. Checks contact the public GitHub releases API without authentication. Downloads are verified against the release checksum and digest, app signature, version and Apple Silicon binaries before installation. Finish any active media operation first. The installer quits Kino normally, replaces it at its current writable location and relaunches it; a failed launch restores the previous app. It preserves an existing `maj-kino` command without changing shell settings or creating that command for users who did not install it.

For a manual update, quit Kino, download the latest app from [Releases](https://github.com/arkemys-consulting/Kino/releases/latest), and replace the copy in Applications. Older versions without the update popup need this one manual update.

MKVToolNix is installed and updated independently:

```sh
brew upgrade mkvtoolnix
```

## Build from source

You need an Apple Silicon Mac and Xcode or compatible Apple command line tools. Kino uses SwiftUI, AppKit and system frameworks, with no third-party Swift packages.

The build also needs Rust 1.100.1 (`rust-toolchain.toml`). bdinfo-rs and its dependencies are built offline from the checksum-verified source archive in `ThirdParty/`.

```sh
./build.sh
```

The Apple Silicon app is written to `Livraison/Kino.app`. To run the media integration tests:

```sh
brew install mkvtoolnix ffmpeg
Tests/test.sh
Tests/playlist-test.sh
```

Tests generate their own small media files. See [validation coverage](VALIDATION.md) for the checks performed.

## License and credits

Kino's original code is licensed under the [GNU General Public License v3.0](LICENSE).

Kino is an independent GUI for [MKVToolNix](https://mkvtoolnix.download/). The included bdinfo-rs is licensed under LGPL-2.1-or-later. Its complete source archive, dependency notices and Rust library notices are inside Kino.app; open **Kino → Third-Party Licenses and Source…**. The included MediaInfo CLI is copyright MediaArea.net, licensed under BSD-2-Clause, with ZenLib and TinyXML2 notices included. MKVToolNix, MakeMKV, FFmpeg, IINA and VLC are separate projects with their own licenses. Screenshots show the native interface with sample metadata and generated preview media.
