# Cyanide-rym — Cyanide Terminus Beta 8 fork

This repository is a fork of **Cyanide Terminus Beta 8** (version 2.0.10, upstream commit `e0576d6d4675697eab3461e71c0bf74562785966`), based on `kolbicz/Cyanide-terminus`.

## What is different from upstream

- Adds **Dynamic Island Glow** under the SpringBoard tweaks:
  - arbitrary color (color picker),
  - rim width 1–16 pt,
  - glow intensity 0–100%,
  - optional pulse animation.
- The tweak is implemented as a transient overlay view/layer placed into SpringBoard's own Dynamic Island container (`SBSystemApertureContainerView`) through RemoteCall. It needs no hooks or runtime injection, persists after Cyanide closes, and is removed cleanly by turning the tweak off and running Cyanide.
- The Cyanide name, icon, English UI and upstream tweaks (including Cylinder) are kept. Aion branding, Japanese UI and Aion-specific TweakLoader/3 App Bypass are not included.

## Build

The unsigned IPA is built by GitHub Actions on macOS using the upstream build script:

```sh
./build.sh
```

The workflow `.github/workflows/build-unsigned.yml` runs on manual dispatch and on `v*` tags. It creates a GitHub Release with the unsigned `Cyanide-<version>.ipa` and `SHA256SUMS.txt` when a release tag is given (or on tag push).

## Dynamic Island Glow usage

1. In Cyanide, open **Installer** and install **Dynamic Island Glow**, then run the tweak chain.
2. Open **Settings → Dynamic Island Glow** to pick the color, rim width, glow intensity and pulse.
3. Re-run the tweak chain after changing the look if Cyanide does not have an open SpringBoard session (Cyanide is a one-run-per-launch beta).
4. Turn the tweak off and run Cyanide to remove the overlay without respring, or respring to clear it until the next run.

The overlay is found again by its view tag, so state survives Cyanide closing. Diagnostics are logged with the `[DIG]` prefix in Cyanide's log and include the window count, lookup source, target address, bounds, color, width, intensity and pulse state. If the island container cannot be found on a future SpringBoard build, include that log when reporting the issue.

## Upstream credits and licenses

This fork preserves the upstream license notices and attribution:

- Cyanide is licensed under **AGPL-3.0** (`LICENSE`).
- The embedded iOS 27 support includes code from **Terminus** under **GPL-3.0**; see `Cyanide/terminus/NOTICE-Terminus.txt`, `Cyanide/terminus/LICENSE-Terminus-GPL-3.0.txt` and `Cyanide/terminus/PROVENANCE.txt`.
- Cylinder/Cylinder-Reborn scripts and Lua retain their MIT/AGPL notices (`Cyanide/LICENSE-Cylinder`, `Cyanide/LICENSE-Lua`).
- Upstream credits remain in `README.md` and the release notes.

The Dynamic Island Glow addition is released under the same AGPL-3.0 terms as the rest of this fork.
