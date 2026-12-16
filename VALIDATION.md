# Validation

Kino is built for macOS 13 or later, on Apple Silicon only. Media integration tests use small, generated fixtures rather than user films.

## Run the media checks

Install Xcode or compatible Apple command line tools, then run:

```sh
brew install mkvtoolnix ffmpeg
Tests/test.sh
Tests/playlist-test.sh
```

The media suite covers source discovery, lossless editing, previews, output publication, folder/ISO creation, MakeMKV, bdinfo-rs, MediaInfo and dependency installation. GitHub Actions runs it and the mixed-playlist regressions before packaging a release. Check totals are printed by each executable.

## Source discovery and remuxing

- ISO and BDMV discovery, read-only mounting, playlist order, multiple M2TS items and individual streams.
- Track filtering, literal filenames, chapters, attachments, forced/default flags and language metadata.
- Extracted video/audio/subtitle payload hashes before and after lossless MKV remuxing.
- Streams appearing after silent intros, delayed subtitles, repeated clips and trimmed playlist in/out points.
- Forward-compatible identification JSON, invalid inputs, cancellation and atomic saves that cannot replace existing output files.

## Preparation and previews

- Multiple sources, unique title identities, per-title track choices and stable ISO-relative references.
- Language aliases, regional codes, unknown-language handling and the no-preferred-audio fallback.
- Atomic session persistence, unavailable-source recovery, interrupted tasks and preservation of completed results.
- Safe queue cleanup and progress-based remaining-time estimates.
- Saved IINA/VLC player preference, the existing IINA default and recovery from an unrecognized stored value.
- Three decodable JPEG previews at distinct positions in MKV/M2TS files, original-source routing and cancellation of preview reads.

## External subtitles and chapter names

- Real SRT, ASS, PGS/SUP and WebVTT inputs, plus several tracks from one subtitle-only Matroska container.
- Added track counts, language/name/Forced metadata, duplicate imports, unchecked inputs and missing-file failures.
- Original media and external subtitle file integrity, with byte-identical retained video/audio payloads.
- Nested chapters, multiple editions and multilingual display names. Canonical chapter XML is identical after masking only the renamed strings.
- Accents and XML-sensitive characters, unchanged start/end times, UIDs and playback flags.
- Compatibility with saved sessions that predate external subtitles and chapter name editing.

VobSub/IDX uses MKVToolNix's format reader and requires the companion SUB file. The generated bitmap regression fixture uses PGS/SUP.

## Folder-to-ISO images

- Raw UDF 2.50 headers, read-only remounting, Blu-ray catalog discovery and actual MKVToolNix playlist identification.
- Byte-identical contents for BDMV, CERTIFICATE, extras, hidden files and empty directories, including Unicode and literal dollar-sign filenames.
- A real image containing a file larger than 4 GiB, with data verified beyond the 4 GiB boundary.
- Cancellation during copying and verification, original-file preservation, changed-source detection and cleanup of owned mounts and temporary images.
- Rejection of symbolic links, invalid sources and output paths inside the source folder.
- Canonical source-root aliases and macOS temporary-directory aliases preserve correct relative paths and cannot bypass the recursive-output guard.
- A destination created just before the final save remains intact; an intentionally corrupted image payload is rejected before publication.
- Library operation guards keep an ISO request separate from MKV exports, prevent a second simultaneous ISO and restore preparation after cancellation.

These checks validate file-image creation and reimporting on macOS. They do not certify physical disc burning or hardware Blu-ray player compatibility.

## Native interface checks

Native UI checks have covered source import/removal, track selection, batch creation/cleanup, IINA routing, external subtitle import, chapter editing/reset and restoration after a fresh launch. Produced MKVs were reread independently through the CLI.

Player-selection checks cover both choices, persistence after a fresh app launch, source/result button labels and missing-player errors. Playback inside VLC itself has not been exercised.

The native folder-to-ISO flow has been checked through its folder/save panels, progress and result sheets, and reimport of the generated ISO. Cancelling a copy with a file over 4 GiB removed its partial output while preserving an already imported ISO mount.

The MakeMKV interface has been checked in an isolated native app using the synthetic CLI stand-in: missing-tool settings, BDMV folder selection, film/bonus checkboxes, successful preparation, reopening both MKVs with audio/subtitle tracks, drive discovery/title selection, output collision, cancellation cleanup and Escape dismissal. Prepared files were reread and hashed independently. This validates the interface and wrapper only; it is not a protected-media or hardware test.

The latest editing checks used synthetic media in Dark appearance. This does not represent exhaustive testing of every commercial disc, codec, macOS version, display setting or hardware architecture. macOS 13 is a compilation target; the documented native runs were on Apple Silicon.

## Release packaging

Release builds verify the ARM64 architecture, strict code signatures, asset sizes and SHA-256 digests. Downloaded app bundles are checked against their identifiers and version metadata. Installation-related checks use isolated temporary folders.

Current distributed builds use an ad-hoc signature and are not notarized by Apple. No test requires disabling macOS protections. Native quit/relaunch checks dismiss modal sheets first and do not force-stop the GUI.

## MakeMKV preparation

`Tests/test.sh` includes `MakeMKVTests.swift` with a clearly identified Python CLI stand-in. It emits the documented robot records and copies existing synthetic MKVs; it does **not** decrypt media or access a real optical drive. The tests exercise ISO/BDMV/backup source resolution, literal paths, robot CSV escaping and progress, short extras, explicit title selection, physical-drive/disc revalidation, independent MKVToolNix output verification, unchanged sources, atomic no-overwrite publication, empty/corrupt/error outputs, source changes, cancellation and normal-quit cleanup, then reopen prepared MKVs in Library with selectable tracks.

MakeMKV is not installed on the validation Mac and no protected disc/compatible optical drive is available. Actual MakeMKV invocation, protected ISO/BDMV support, decryption, activation behavior and physical-drive compatibility remain unverified here. The wrapper uses MakeMKV's [documented automation interface](https://www.makemkv.com/developers/) and its [robot protocol](https://www.makemkv.com/developers/usage.txt); installation and conversion profiles are managed separately by the user. No Homebrew cask install or Gatekeeper bypass is part of this feature.

MakeMKV failure recovery additionally covers the difference between normal exit and process termination by signal, a simulated exit 139 with the user's AACS/no-optical-drive log pattern, retention of stderr, and absence of an invented activation diagnosis. Direct recovery imports both a real synthetic Blu-ray folder and a read-only ISO through MKVToolNix without invoking MakeMKV again, altering sources, or claiming decrypted outputs. Actual SIGSEGV is represented as process-result data; tests do not crash MakeMKV or Python to trigger macOS crash reports.

## Native macOS presentation (1.11.0)

Presentation changes use unified toolbars, NavigationSplitView, a native NSSearchField, system selection and accent colors, and the system Settings scene with tabbed grouped forms. Native checks used an isolated app and synthetic media in Dark appearance at 1100 × 740 and 970 × 660, and Light appearance at an actual 840 × 632 window frame measured through Core Graphics. The main content minimum is 840 × 580; the title bar accounts for the extra frame height. Appearance was overridden only in the test copy.

Checks cover search typing and cancellation, independent title focus/batch checkboxes, audio selection, external French subtitles, chapter renaming, a two-title export and Clear preserving completed files. Output metadata and chapter names were reread through MKVToolNix; retained video and audio payloads match an independent reference by SHA-256. Settings opened from the app menu and from automatic missing-MakeMKV setup, using the correct pane. Sidebar hiding/restoration and switching between BDMV and MKV sources were checked. macOS 13 remains a compilation target; the native run was on the current Apple Silicon Mac. The macOS 13 programmatic Settings path has not been executed on macOS 13 here.

A code review of the native presentation identified a Settings-only error route. The MakeMKV file picker now throws its validation error to dedicated state in Settings instead of publishing it to the main window's alert. A temporary Settings-only app harness reused the production Settings view and Library, closed its startup window, then selected an incompatible subtitle file. The inline error appeared and Detect Again cleared it; no main Kino window was present. This harness was not added to production.

## Blue optical-disc icon (1.11.1)

The approved raster artwork is packaged into ten ICNS renditions, from 16 px through 1024 px, using AppKit with a transparent exterior and a rounded plate. The 16, 32, 128 and 512 px renditions were visually inspected. The welcome screen now reads the bundle's application icon, sharing the same artwork as the standard About panel. Both were checked in a separately identified, ad-hoc signed test copy on Apple Silicon; About displays version 1.11.1 (23) and the GPL-3.0 license. The README uses the corresponding 512 px rendition. The production build and strict bundle-signature verification passed.

## Track hierarchy and category checkboxes (1.11.3)

Video, Audio, Subtitles and Chapters use a shared heading layout. Track rows and video details are indented, with external-subtitle fields aligned under their file name. Native collection-based checkboxes beside Audio and Subtitles replace the Select/Deselect All text. An isolated native app was checked in Dark appearance at 1100 × 740 and 970 × 686 and in Light appearance at a measured 840 × 632 window frame. The final external-subtitle spacing and accessibility labels were checked again in the narrow Light window.

Native checks cover all/none/mixed selection, selecting all from a mixed state, inclusion of external files in the subtitle category, and restoration of mixed selections after relaunch. A UI export retained one of two audio tracks and only the external SRT, with chapters preserved. MKVToolNix readback confirmed the output track counts; extracted video/audio SHA-256 hashes match the input, and the extracted SRT text matches the selected external file. This native run used the current Apple Silicon Mac; macOS 13 remains a compilation target.

## README captures and release notes (1.11.4)

Keep Chapters now sits beside its section heading and uses the same callout text style as track counts. Section content indentation is reduced from 52 to 40 points. The layout was inspected in light and dark appearance and at a measured 840 × 632 window frame. Toggling Keep Chapters off and on disables and re-enables Edit Chapters without changing the other track selections.

The README's 2240 × 1836 light/dark captures show the current production MainView through an isolated app with sample metadata, generic paths and generated preview media. Both were visually inspected. GitHub's Markdown renderer retains the picture element and its light/dark sources.

Release publishing now extracts only the relevant version's notes from CHANGELOG.md. Seven regression checks cover current and historical versions, missing/duplicate sections, empty notes and invalid versions. The 22 existing releases were checked: every asset name already matched its release tag. Nine cumulative release descriptions were reduced to their own version's notes; asset IDs, names, sizes and digests were verified unchanged.

## Installation at Applications root (1.11.5)

The updater targets `/Applications/Kino.app` and treats `/Applications/Apps/Kino.app` as the legacy location. An older standalone `maj-kino` must be refreshed through the new release's embedded helper with `--install-from`, as used by the DMG command installer and the commit-pinned SSH transport. Moving an app bundle alone does not refresh the independent command. The app and command are replaced together, preserving the legacy copy until the exact new app has launched.

All 54 updater checks and 35 Python versioning/release/transport/cache checks passed locally. Coverage includes fresh installation, refresh of an already-current command, migration from Apps, preservation of the legacy app during launch, restoration of the previous app and command, two existing locations, refusal to quit, downgrade rejection and redirected destination/legacy folders. Five native lifecycle/migration/rollback checks additionally passed with a signed minimal AppKit fixture and the production updater effects in isolated temporary paths. The fixture reads no media or saved preparation; all its processes were closed normally and its files removed. No installed application or remote Mac was updated by these checks.

## MKV publication on SMB/NAS (1.11.6)

The final save previously required `renamex_np(RENAME_EXCL)`, which depends on filesystem support. Unsupported exclusive renames now try atomic hard-link publication for regular files. If that is unsupported too, MKV exports explicitly allow a cancellable copy that creates the destination with `O_CREAT | O_EXCL | O_NOFOLLOW`. Existing names, including broken symlinks and late collisions, cannot be replaced. Permission, existing-file and cross-device rename failures do not trigger a different strategy. ISO and directory publication retain the atomic-only path.

The compatibility copy handles interrupted and short writes, verifies file sizes and source modification metadata, flushes and closes the complete output, and checks the destination identity before reporting success. Cancellation or failure attempts to remove only the file identity created by the copy, preserving another writer's replacement. Export progress remains below 100% until saving succeeds. Unlike the rename/link paths, the final name can be visible during copying and additional free destination space is required. A lost connection or application/system crash can prevent cleanup; this fallback does not claim atomic visibility or crash-transaction semantics.

All 34 publication checks passed locally with unsupported rename/hard-link operations injected and real local file I/O. They cover normal publication, compatibility copying, byte hashes, existing files/directories/broken symlinks/late collisions, refusal to fall back on real rename errors, cancellation, simulated disk-full writes, short writes/EINTR, source changes, and replacement by another writer with and without cancellation. A real synthetic MKV was filtered to one audio and two subtitle tracks, then saved through the compatibility path: its entire hash matches the verified prepared MKV and the original is unchanged. Another 43 core media checks and the 54 updater/35 Python checks passed locally. An actual SMB server and the user's NAS were not accessed for these checks; filesystem-error simulation does not establish live NAS compatibility.

## Settings tab order (1.11.7)

The native Settings toolbar now reads General, Previews, MKVToolNix, MakeMKV. Only declaration order changed; the existing selection tags (0, 2, 1, 3) remain attached to their original panes. The production Settings view and scene were opened in an isolated app with separate preferences and no session restoration. The toolbar order was inspected, and selecting Previews and MKVToolNix displayed the corresponding FFmpeg and MKVToolNix controls. The isolated app was closed normally and its temporary files/preferences removed. The production build and strict signatures passed locally.

## Blu-ray reports with bdinfo-rs (1.12.0)

Kino uses only the independently installed native macOS `bdinfo-rs` CLI. It checks the executable identity and required capabilities, passes ISO paths directly without mounting them for analysis, and supplies an explicit temporary report folder. Selected and whole-disc scans enable short and looping playlists. Exit code 3 retains a completed report and visibly marks its unreadable-file warnings; other unsuccessful exits, missing/invalid/oversized reports and symbolic-link reports are rejected.

The media suite passed all 325 checks, including 35 explicitly synthetic bdinfo-rs contract/lifecycle checks. These cover literal paths and playlist names, noninteractive arguments, rejection of unrelated/classic executables, warnings, report failures and cleanup, cancellation, source preservation, busy guards and normal quit cleanup. Another 80 playlist checks, 54 updater checks and 35 Python release/versioning/transport/cache checks passed locally. The bdinfo-rs stand-in does not read or decrypt media.

Four additional integration checks ran against the actual Apple Silicon `bdinfo-rs 5.0.0` executable from the supplied VideoHelp archive: a selected-playlist video/audio report, whole-disc inclusion of a one-second bonus, direct analysis of a generated UDF ISO, and unchanged hashes for every source file. Generated CLPI and MPLS metadata declare the fixture's real M2TS stream PIDs. To repeat these optional checks, generate the normal fixtures, run `python3 Tests/bdinfo-fixture.py /path/to/Fixtures`, make a UDF ISO from `Fixtures/Test Disc`, and pass the bdinfo-rs executable, disc folder and ISO as the three extra arguments to the compiled BDInfoTests executable. The downloaded executable is used only for local validation; Kino does not bundle or automatically download it.

The production report view and Settings pane were inspected in an isolated native app with separate preferences, no session restoration and generated media. The missing-tool state disables Analyse; native executable selection enables it. Selected and whole-disc scans completed from the interface. Copy Report produced the complete report; Save Report wrote byte-identical text through the native save panel. The Settings toolbar keeps Previews before MKVToolNix and adds BDInfo, whose pane names only bdinfo-rs. The report was inspected in light and dark appearance, with its engine version displayed separately from the legacy BDInfo-format version inside the unmodified report. The isolated app was closed normally and its temporary preferences/files removed.

No commercial disc, encrypted source, optical drive or user film was scanned. Actual execution was on Apple Silicon; macOS 13 remains a compilation target. Native-process tests do not establish performance superiority or compatibility with every Blu-ray.

## Included analyzer, Homebrew installation and Apple Silicon (1.13.1)

All three shipped executables — Kino, maj-kino and bdinfo-rs — contain only ARM64. Packaging, the new updater and the publication cache enforce that architecture. Current app bundles declare native execution and Apple Silicon priority. All three executables declare a macOS 13.0 minimum deployment target. Older app bundles remain readable for migration and rollback; two legacy-named ZIP assets carry the exact same ARM64 bytes so already-installed updaters can reach the new release. No second-architecture app is built or published. The actual 1.12.0 updater source was compiled in isolation and successfully verified its legacy-named ZIP, the identical ARM64 payload and the new signed bundle without installing it.

bdinfo-rs 5.0.0 is built from the checksum-verified crates.io source, a locked dependency tree and Rust 1.100.1. Its source archive includes every vendored Cargo dependency and the offline build configuration. The app includes that archive, LGPL license, dependency notices and Rust library notices. No analyzer is downloaded at runtime. Default discovery prefers the included executable, supports a user override and recovers when an override disappears. The media suite now includes 42 analyzer checks, including four against the included ARM64 executable on a generated BDMV, a one-second bonus and a UDF ISO, with source hashes unchanged.

The explicit Homebrew action invokes only version detection, `install --formula mkvtoolnix` and prefix detection using argument arrays. It disables Homebrew's automatic update, analytics, cleanup and interactive prompts. Success requires working mkvmerge and mkvextract executables from the returned prefix. Sixteen synthetic installer/lifecycle checks cover commands and environment, literal prefixes, identity and package errors, missing executables, invalid versions, duplicate starts, busy guards, preference persistence and normal cleanup awaiting package completion. The app offers to quit after an ongoing package transaction finishes, rather than interrupting it. Homebrew itself is not installed by Kino.

Local targeted checks passed for dependency installation, included BDInfo, core media, publication, source lifecycle, previews, workflow and editing. All 56 updater checks and 36 Python version/release/transport/cache checks passed, including rejection of a signed new app missing its included analyzer and mismatched legacy updater ZIP payloads. The full media and playlist suites run in the release CI before publishing; interrupted local runs are not recorded as complete suites.

The native production Settings and report views were checked in an isolated app. The Homebrew flow showed its action, busy state and successful verified selection using a synthetic package manager; the real installed MKVToolNix was detected read-only. The included analyzer was selected automatically and generated a real report through the UI. The 620 × 608-point Settings captures in the README were taken in new isolated instances without a Computer Use session, contain no personal paths or screen-sharing indicator, and were visually inspected. GitHub Markdown rendering retains the new captures and current feature labels. The fixture quit normally and its preferences were removed. Actual package installation on a clean Mac and decryption of a commercial Blu-ray/UHD remain untested.

## Complete decrypted backups and media information (1.14.3)

Full-disc backups use the external MakeMKV robot protocol for physical drives and its public LibMMBD API for existing ISO/BDMV sources. The API is isolated in Kino's own ARM64 worker, using a library from the selected external MakeMKV installation. A folder backup verifies each copied file and the complete structure; every M2TS/SSIF unit must have valid clear transport data. ISO output then uses the existing verified UDF 2.50 writer. Only protection metadata in the new output is omitted. Sources and existing destinations are preserved.

Fifty-eight targeted backup checks passed using generated streams, a clearly synthetic LibMMBD ABI fixture and the robot CLI stand-in. The fixture applies reversible test XOR, not AACS/BD+ decryption. Coverage includes complete stream/metadata hashes, M2TS/SSIF IDs and offsets, positive BD+ fixup counts, ISO and BDMV inputs, physical-disc folder/ISO routing, unchanged originals, bad API output, missing metadata, existing/dangling destinations, cancellation during final ISO creation and normal-quit cleanup. Pre-existing ISO mounts remain attached after success and failure; destinations inside the mounted source are rejected before creating a workspace. Fresh source mounts use unique, read-only macOS mount points and only those owned volumes are released. Blocked API calls create an intentionally unresponsive owned child: cancellation stops that child while a separate sentinel process remains running. Observed PIDs are matched by start time before termination.

The actual LibMMBD library from the official MakeMKV 2.0.0 macOS package was loaded in isolation, using its own external CLI and a deliberately invalid generated source. Context creation and the source-open error path completed normally. This is not a successful protected-media test. No commercial Blu-ray, UHD disc, optical-drive decryption, activation or real keys were used. Support for a particular encrypted source remains conditional on MakeMKV and its required source metadata.

Thirty-six MediaInfo checks passed, including real reports from the included MediaInfo 26.10 ARM64 executable on generated MKV and M2TS files. The MKV report contains General, Video, Audio, Text and Menu data and exactly matches the CLI's standard English text, including units, IDs, languages and writing software. Original payload hashes remain unchanged. Other checks use a synthetic CLI for invalid identity/output, errors, oversized text, source mutation, operation guards, cancellation and normal quit. Playlist choices refer to distinct original M2TS files, never an invented aggregate report.

MediaInfo is the ARM64 slice of the official MediaArea CLI distribution, not a reconstruction from MKVToolNix JSON. The bundled archive and executable are checksum-pinned; only system dynamic dependencies are allowed. Its original license, ZenLib and TinyXML2 notices are supplied. App packaging and the updater require both the Blu-ray worker and MediaInfo to be present as ARM64 executables.

Report/source association checks resolve canonical file paths across macOS temporary-directory aliases and explicitly import a symbolic-link alias. A missing report prints its actual error separately from an identity mismatch.

The production native information button opened the actual MediaInfo report in an isolated app with generated MKV data. Save Report was exercised through the native file chooser; the resulting text file was byte-identical to the included CLI output. Backup source/destination selectors and report saving use asynchronous panel completions to keep the SwiftUI sheet responsive. The native Decrypt Blu-ray → Decrypted ISO workflow also completed with the explicitly synthetic decryption fixture; the finished ISO was independently mounted read-only and all nine clear reference files matched exactly. No user media or installed application was changed.


## Settings and MediaInfo tab (1.14.4)

The production native Settings view was compiled and opened in an isolated app with session restoration and notifications disabled. All six tabs fit in the existing 620-point window. Pointer navigation verified Previews, MKVToolNix, MakeMKV, BDInfo and MediaInfo; their accessibility contents confirm the four requested explanatory panels are absent. MediaInfo shows version 26.10, its included installation status and the official project link. Existing detection and executable-selection controls remain available.

The README's MKVToolNix and BDInfo captures were refreshed, and a MediaInfo capture was added. Each is a fresh 1240 × 1216 native window capture from a separate app instance without a Computer Use session. All three images were visually inspected for untruncated controls, complete tab labels and absence of private paths. The MKVToolNix missing-dependency state is an isolated fixture; no package was installed.


## Failed batch cleanup and output placement (1.14.5)

The workflow suite has 45 checks. A batch containing only a failed job enables Clear; clearing it persists an empty job list for the next launch. Mixed completed, warning, failed and cancelled history is removed while waiting/running jobs remain. The existing output file is preserved, and a real multi-source export still succeeds when old history is cleared during export.

The production native batch sheet was exercised in an isolated app: Clear was enabled for a failed-only batch, removed it on click and became disabled once the list was empty. The sample output file remained present. The Decrypt Blu-ray sheet shows Output in the bottom action bar, and selecting Decrypted Folder from its native menu updates the value. No user media or installed app was modified.

## Public in-app updates

- Public REST metadata, stable release filtering, numeric versions, required ARM64 assets and SHA-256 digests, duplicate/malformed/missing asset rejection.
- Auth-free requests, current/newer installed versions, persistent automatic-check preference, daily throttling, silent background errors and visible manual failures, including a repository with no release yet.
- Signed app-only installation in isolated directories, existing command refresh, no shell edits or unwanted command installation, and the existing transactional rollback and no-downgrade checks.
- Update downloads use HTTPS and the same checksum, signature and architecture verification as the terminal updater. The native popup disables installation during active media work; an external helper requests normal termination and relaunches the installed app.

- Native network failure recovery through the bundled macOS curl, HTTPS-only redirects, no curlrc or credentials, byte limits, and cancellation of an observed owned network subprocess. Public API and complete ZIP/checksum downloads are checked separately against the real public release.
