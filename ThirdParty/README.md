# Included bdinfo-rs

Kino builds bdinfo-rs 5.0.0 for `aarch64-apple-darwin` from the complete, vendored source archive listed and checksummed in `BDInfo.json`. Analyzer source is unchanged; an offline Cargo vendor configuration and provenance file were added. Rust 1.100.1 and the Apple command line tools are required to rebuild it.

`python3 scripts/build-bdinfo.py .build Livraison/Kino.app/Contents` verifies and extracts the archive, then builds it with `cargo +1.100.1 build --offline --locked --release --target aarch64-apple-darwin`. No analyzer executable or Cargo dependency is downloaded by this build. Installing the pinned Rust toolchain is a developer/CI prerequisite.

The app includes this directory, the LGPL-2.1-or-later license, dependency notices, Rust library notices and the complete corresponding source archive. Open Kino → Third-Party Licenses and Source… to access them. The user's custom CLI override remains available in Settings; the included default does not require a separate installation.

## Included MediaInfo

Kino includes only the ARM64 slice of the official MediaArea MediaInfo CLI 26.10 macOS distribution. `MediaInfo.json` records its upstream URL and checksum, the shipped archive checksum and the extracted ARM64 executable checksum. `scripts/include-mediainfo.py` verifies that payload, its native architecture, version and system-only dynamic dependencies. No runtime download is performed. Kino applies its own ad-hoc signature; analyzer code is unchanged.

The executable is BSD-2-Clause licensed; the upstream license and ZenLib/TinyXML2 notices are included here. The optional MakeMKV and LibMMBD installation remains external and is not included in this directory or Kino.
