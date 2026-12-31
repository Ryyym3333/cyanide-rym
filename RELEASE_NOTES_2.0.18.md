# Cyanide-rym 2.0.18 (based on Cyanide Terminus Beta 9)

Fork of **Cyanide Terminus Beta 9 (2.0.11)** by [Ryyym3333](https://github.com/Ryyym3333), with one new SpringBoard tweak: **Dynamic Island Glow**.

## Fixed

- **Reverted the oversized halo fill that turned most of the screen red in 2.0.17.** The halo view now has a clear background and draws only a single even-odd CAShapeLayer: the outer rounded ring minus the island's rounded rectangle. Only the ring is colored; the island area stays transparent.
- **The rim thickness is the configured width (1–16 pt).** The halo view extends only `width` points beyond the island; the glow is its shadow, not extra filled area.
- **Correct coordinates for both states:** the compact curtain view (resting) and expanded container view each get a halo on the view and in their host window at the island's converted position.
- Fixed an invalid associated-object key that caused RemoteCall errors during apply.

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
