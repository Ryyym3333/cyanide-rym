# Cyanide-rym 2.0.16 (based on Cyanide Terminus Beta 9)

Fork of **Cyanide Terminus Beta 9 (2.0.11)** by [Ryyym3333](https://github.com/Ryyym3333), with one new SpringBoard tweak: **Dynamic Island Glow**.

## Fixed

- **Compact (resting) Dynamic Island now glows too.** On iPhone 17 / iOS 27.0.1 the compact pill is drawn by `_SBSystemApertureMagiciansCurtainView` in `SBSystemApertureCurtainWindowScene`, while the expanded pill is drawn by `SBSystemApertureContainerView` in `SBSystemApertureWindowScene`. Both now receive a ring view, and it follows each view's size when the island expands or shrinks.
- **No more black outermost edge.** The rim is drawn on a ring view grown outward by `width / 2 + 2` pt, so its outer edge covers the pill's edge and the shadow glows outside it. The old border on SpringBoard's own container layer (painted under its content views, which made only the inner side glow) was removed.
- **Glow is actually at the island position.** Window-level ring views now use the island view's converted frame (origin + size); the previous build placed them at (0, 0).
- Removed the extra overlay `UIWindow`s and the all-window scan that made the previous run take ~28 seconds; only SpringBoard's aperture windows are inspected now.

## New in this fork

- **Dynamic Island Glow:** colored rim and soft glow around the Dynamic Island. Choose any color, rim width (1–16 pt), glow intensity (0–100%) and an optional breathing pulse.
- Turning the tweak off and running Cyanide removes the glow without a respring. A respring also clears it until the next run.

## Updated base: Cyanide Terminus Beta 9 (2.0.11)

- Beta 9 adds more iPad/device support in Experimental mode, Hide Home Bar and Font Overwrite on iOS 27, Home Screen margins below 0, Cylinder fixes, LiveWP running from SpringBoard, Gravity Lite improvements, a new title bar and landscape tab column, and more.

## Unchanged from Cyanide

- Cyanide's UI, icon, English UI and all built-in tweaks, including Cylinder, are preserved.
- The Aion name, icon, Japanese UI and Aion-specific TweakLoader / 3 App Bypass are not part of this fork.
- Upstream credits and licenses are preserved: Cyanide is AGPL-3.0, embedded Terminus is GPL-3.0, and Cylinder/Cylinder-Reborn scripts keep their MIT/AGPL notices. See `LICENSE`, `Cyanide/terminus/NOTICE-Terminus.txt`, `Cyanide/LICENSE-Cylinder`, `Cyanide/LICENSE-Lua` and `FORK-NOTES.md`.

## Install

Download the unsigned IPA from this repository's Releases page and sideload it with your signing tool of choice. The fork uses the same bundle identifier as Cyanide (`com.zeroxjf.ios-cyanide1`).
