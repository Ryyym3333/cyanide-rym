# Cyanide-rym 2.0.12 (based on Cyanide Terminus Beta 9)

Fork of **Cyanide Terminus Beta 9 (2.0.11)** by [Ryyym3333](https://github.com/Ryyym3333), with one new SpringBoard tweak: **Dynamic Island Glow**.

> ⚠️ Cyanide Terminus is still an early beta. On iOS 27, a tweak run can crash or restart your device. Back up anything important first, and keep Cyanide open with the screen on until a run finishes.

## New in this fork

- **Dynamic Island Glow:** adds a colored rim and soft glow around the Dynamic Island. Choose any color, rim width (1–16 pt), glow intensity (0–100%) and an optional breathing pulse.
- The glow is a transparent overlay placed into SpringBoard's own Dynamic Island container through RemoteCall. It does not hook or replace system methods, stays after Cyanide closes, and follows the island as it resizes.
- Turning the tweak off and running Cyanide removes the glow without a respring. A respring also clears it until the next run.

## Updated base: Cyanide Terminus Beta 9 (2.0.11)

- More iPads and iOS builds in Experimental mode, iPhone 12 models on 27.0 no longer need Experimental mode, and iPhone 11 on 27.0 RC is supported.
- **Hide Home Bar** works on iOS 27 without a respring; **Font Overwrite** is available on iOS 27; Home Screen margins can go below 0.
- **Cylinder** updates, fixes for custom layouts, fast swipes, combined effects and the iPhone Duo inner screen.
- **LiveWP** keeps the video running from SpringBoard; **Gravity Lite** uses less power and adds experimental icon dragging.
- New unified title bar, slim landscape tab column, matching notice cards with tappable links, more Simplified Chinese translations.
- **Powercuff and CarPlay without Siri** on iPhone 11 models and iPhone SE (2nd generation); Powercuff is remembered after closing Cyanide.
- Apple patched Terminus in iOS 27.3, so Cyanide still runs only on iOS 27.0 to 27.2.1.

## Unchanged from Cyanide

- Cyanide's UI, icon, English UI and all built-in tweaks, including Cylinder, are preserved.
- The Aion name, icon, Japanese UI and Aion-specific TweakLoader / 3 App Bypass are not part of this fork.
- Upstream credits and licenses are preserved: Cyanide is AGPL-3.0, embedded Terminus is GPL-3.0, and Cylinder/Cylinder-Reborn scripts keep their MIT/AGPL notices. See `LICENSE`, `Cyanide/terminus/NOTICE-Terminus.txt`, `Cyanide/LICENSE-Cylinder`, `Cyanide/LICENSE-Lua` and `FORK-NOTES.md`.

## Install

Download the unsigned IPA from this repository's Releases page and sideload it with your signing tool of choice. The fork uses the same bundle identifier as Cyanide (`com.zeroxjf.ios-cyanide1`), so it replaces an installed Cyanide build; back up anything you need first.

## Credits

- Cyanide Terminus by [kolbicz](https://github.com/kolbicz) and the Cyanide contributors, based on Cyanide by zeroxjf.
- Terminus kernel r/w by the [Revealer team](https://github.com/Revealer-team/Terminus).
- Cylinder by Reed Weichler and Cylinder-Reborn by Ryan Nair.
- Dynamic Island Glow fork addition by Ryyym3333.
