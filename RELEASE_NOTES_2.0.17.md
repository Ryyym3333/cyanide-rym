# Cyanide-rym 2.0.17 (based on Cyanide Terminus Beta 9)

Fork of **Cyanide Terminus Beta 9 (2.0.11)** by [Ryyym3333](https://github.com/Ryyym3333), with one new SpringBoard tweak: **Dynamic Island Glow**.

## Fixed

- **The glow now hugs the outside of the island instead of sitting inside it.** The previous ring kept its border inside the island view's bounds, and SpringBoard's own content covered the outermost edge. The glow is now an even-odd shaped **halo strictly outside the island's rounded bounds**: a colored ring around the pill plus a soft outer shadow, with a matching cut-out hole so nothing is drawn inside the island.
- **Compact (resting) state now shows a real red rim, not just a faint glow.** Both the compact curtain view and the expanded container have their own halo at the correct position and size, and both stay aligned through the island's transition.
- Added a soft outer shadow layer so the glow radiates outward past the rim.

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
