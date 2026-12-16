# Kino 1.15.1

- Publish Kino in its public repository, starting from the current app without the former private release history.
- Document lossless remuxing, external subtitles, chapter editing, language preferences, restored preparations, previews, batch notifications, SMB exports, UDF 2.50 images, MakeMKV decryption, and the included MediaInfo and bdinfo-rs engines.
- Use the public repository name **Kino**, including release links and updater configuration.
- Keep the existing download and updater address, with versioned Apple Silicon DMG and ZIP assets.
- Add a native update popup with daily opt-out automatic checks, manual checking, verified public downloads, normal quit/relaunch and rollback, without GitHub CLI or login.
- Recover from native networking failures through macOS’s included HTTPS transport, with bounded downloads, certificate verification and cancellable owned subprocesses.
