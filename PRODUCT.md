# Product

## Platform

web

The preview is a web page; the final interface is drawn by an mpv script on a Raspberry Pi 4 and can only use what mpv can draw: text, solid shapes, images.

## Stack
delegated: preview in a single static HTML file, with no dependencies.

## Users
Whoever owns the mini TV, sitting at a desk 30-50 cm from the screen, often while doing something else. They want to turn it on and carry on with the series from where they left off.

## Product Purpose
A small standalone TV that plays in order the episodes of the series loaded in folders. It works if one gesture is enough to go back to watching.

## Operating Context
A 7-inch, 1024x600 screen (or 5-inch, 800x480) inside a 3D-printed case. No keyboard, no touch: only two rotary knobs that can be pressed.

## Capabilities and Constraints
- Series live in `MiniTV`, in the home directory, both on PC and on Raspberry Pi. One folder per series; the folder name is the name in the menu. A video right in `MiniTV` is a film, with an entry of its own.
- Series knob: turn to scroll, press to play or pause, hold to turn off.
- Turning the series knob during an episode opens the menu and pauses; after 15 seconds without input the episode resumes.
- Volume knob: turn to adjust, press to mute, hold to choose the subtitles and, pressing again, the audio. In the menu, turn to choose the episode and hold to choose the language.
- Optional, off by default: after 1, 2 or 3 episodes in a row without input (1, 2 or 3 hours for a live channel) it pauses and asks "Are you still watching?"; pressing the series knob carries on, and after a minute with no answer it turns off. It is set with the T key: on the TV this is done once, with a keyboard plugged in.
- H shows all the keys on screen, for whoever has a keyboard.
- Series and episode only change when confirmed. Episodes play one after another; at the end of a series you return to the menu.
- Each series remembers its episode, position, subtitles and audio.
- The interface is in English by default, and can be switched to Italian, French, Spanish or German.
- PC version (AppImage): same interface, with the keys of a video player instead of the two knobs (Space and Enter stop the video, live channels included, and open the menu, which waits without a time limit; ← → 10 seconds, ↑ ↓ volume), plus full screen and picture scaling, remembered for each series and channel.
- Subtitles sit at the bottom and must not be covered while watching: they move above whatever shows up there.
- The look and the place of everything on screen follow `DESIGN.md`.

## Evidence on Hand
In the preview, names, episodes and images are examples.

## Product Principles
- One gesture to keep watching.
- Everything is readable from half a metre.
- Never cover the video unless asked.
