# Mini TV

A small desktop TV that plays the episodes of your series in order. Turn it on and it picks up where you left off; two knobs control everything. Inside there are a Raspberry Pi 4, a 7-inch screen and a speaker, in a 3D-printed case.

The same program also runs on a Linux PC, as an AppImage. The interface is in English and can be switched to Italian, French, Spanish or German from the menu.

<p>
<img src="images/front.png" width="49%" alt="The 7-inch case from the front: screen and two knobs">
<img src="images/back.png" width="49%" alt="The 7-inch case from the back: four slanted vents and the USB-C socket">
</p>
<p>
<img src="images/menu.png" width="49%" alt="The series menu">
<img src="images/pause.png" width="49%" alt="A paused episode">
</p>

## Status

| Part | Status |
|---|---|
| Program (menu, resume, volume, subtitles, audio) | works on PC, with automated tests |
| AppImage for PC | works, requires `mpv` to be installed |
| Episode conversion | works, tried on a real episode |
| Browser preview | complete |
| Case, 7-inch and 5-inch | designed, **not printed yet**: the 3D files will be published once printed and tested |
| Raspberry Pi: knobs, audio, automatic start, network folder | to do |

## Using it on a PC

You need `mpv` 0.37 or later. Download the AppImage from the releases page, then:

```bash
chmod +x MiniTV-x86_64.AppImage
./MiniTV-x86_64.AppImage
```

Series go in the `MiniTV` folder in your home directory, created on first launch. **There is no need to convert the videos**: mpv plays the originals.

| Key | During an episode | In the menu |
|---|---|---|
| Space, Enter | stop and open the menu | play; on the series you were watching, go back to the episode |
| ← → | back and forward 10 seconds | choose the episode |
| ↑ ↓ | volume | choose the series |
| Page Up, Page Down | previous and next episode | |
| S | subtitles: ↑ ↓ to choose; S, Enter or Esc to close | |
| A | audio language, the same way | |
| L | | language of the interface, the same way |
| M | mute | mute |
| F, F11, double click | full screen on the monitor the window is on: next time it reopens the same way, on the same monitor. Press again to go back to a window | the same |
| Esc | close an open panel, leave full screen, then quit; next time it still reopens in full screen | the same |
| H | all the keys, on screen | the same |
| Z | how the picture fits the screen: automatic, original, fill the screen (cuts the edges), stretch. Remembered for each series and channel | |
| T | how many episodes before "Are you still watching?": 1, 2, 3 or never (the default); on a live channel, how many hours. Remembered | the same |

On a live channel ← →, Page Up and Page Down do nothing.

From source: `tv/minitv` starts the TV version, `MINITV_PC=1 tv/minitv` the PC one. In the TV version the keyboard stands for the two knobs instead: ↑ ↓ and Enter are the series knob, ← → and M the volume knob; H shows the keys. Both accept a different folder as the first argument.

## Your series

Films go straight into the main folder: each one is an entry in the menu, named after its file without details such as `1080p`. Series have one folder each; the folder name is what appears in the menu. It can contain a subfolder for each season.

```
~/MiniTV/
├── Some Film (1976) 1080p.mkv
├── Dragon Ball Z/
│   ├── Dragon Ball Z - S01E01 - The Mysterious Warrior.mkv
│   └── Dragon Ball Z - S01E02 - ....mkv
└── Lupin III/
    └── Season 1/
        └── 1x01.mkv
```

Videos in the main folder numbered like `S01E05` or `1x05` are not films: together they make up one series, named after the main folder.

There is no need to rename files: the most common patterns are recognised (`S01E05`, `1x05`, `Episode 5`, `- 05`), and episode 2 comes before episode 10.

### Links and live channels

Instead of videos, a folder can contain an `.m3u` file with one link per line (`http`, `https`, `rtsp`, `rtmp`):

```
#EXTM3U
#EXTINF:-1,Series - S01E01 - Title
http://server/series/episode1.mkv
#EXTINF:-1,Series - S01E02 - Title
http://server/series/episode2.mkv
```

- A link to a **video file** (`.mkv`, `.mp4`...) is an episode: episodes play in the order they are written and the position is remembered. To resume midway, the server must support seeking within the file, as NAS devices and Jellyfin usually do.
- **Any other link**, including `.ts` ones, is a live channel and becomes a menu entry, named after its `#EXTINF` line. If it is the only one in the folder, it takes the folder name.
- An `.m3u` placed directly in the main folder takes the name of the file.
- For series and live channels alike, the menu shows the last frame you watched, saved when you pause, open the menu or turn the TV off, so the link does not have to be opened. If there is no saved frame yet, a series you have already started is loaded from its link, which can take a moment; anything you have never watched has a dark background. After a power cut, or if the system closes the program, the frame may be older than the saved position.
- The position is tied to the link: if it changes (new server or new password), the series restarts from the first episode.
- Links may contain passwords: do not share these files.

## How the TV works

- **Series knob:** turn to scroll, press to play or pause, hold to turn off.
- **Volume knob:** turn to adjust, press to mute, hold to choose the subtitles. If the episode has several languages, press again to choose the audio.
- **Choosing an episode:** in the menu, turn the volume knob, then confirm with the series knob. A different episode starts from the beginning.
- **Choosing the language:** in the menu, hold the volume knob, turn it to the language you want and press.
- The series only changes when you confirm. If you open the menu during an episode and touch nothing for 15 seconds, the episode resumes; on a PC the menu waits for you.
- If you tend to leave it on, the T key makes it ask "Are you still watching?" after 1, 2 or 3 episodes in a row without touching anything; at first it never asks. The next episode waits until you press the series knob (Enter or Space on a PC). With no answer, the TV turns off after a minute, at the start of that episode. A live channel has no episodes, so the same setting counts hours: 1, 2 or 3. On the TV, plug in a keyboard to set it once.
- When an episode ends the next one starts; at the end of a series you return to the menu.
- Each series remembers its episode, position, subtitles and audio. The position is saved every 10 seconds, so it survives a power cut.
- After turning the TV back on, changing series or pausing for more than a minute, playback restarts 5 seconds earlier.
- A damaged file is skipped. If a link does not respond when you open it, you return to the menu with a message.
- If a channel or an episode from a link drops while you are watching, or stands still for 30 seconds, it is opened again every 3 seconds for 10 minutes; only then do you return to the menu. An episode carries on from 5 seconds earlier; if it stops three times at exactly the same point, the file is taken as finished and the next one starts. If the next episode does not open, it is tried for a minute.
- A live channel has no progress bar or resume and keeps playing behind the menu (on a PC it stops); after a pause of more than 20 seconds it jumps back to live.
- 4:3 series stay in 4:3, with black bars at the sides. If the bars are part of the video itself, they are cropped, so on a screen that is not 16:9 you do not get a black border all around. The first time this takes about 40 seconds of playback, then it is almost immediate. Live channels are never cropped: on a PC, use Z.

To try it without any hardware, open `preview/index.html` in a browser.

## Converting episodes

Only needed for the Raspberry Pi, to save space on the microSD card. It is best done on the PC, before copying. Requires `ffmpeg`.

```bash
convert/convert.py SOURCE DESTINATION            # convert whatever is missing
convert/convert.py SOURCE DESTINATION --follow   # and keep waiting for new episodes
```

It produces 8-bit H.265 at up to 1024x600 (smaller videos are not enlarged) with AAC stereo audio, keeping all languages and subtitles. The originals are left untouched. The test episode (24 minutes, 1080p) went from 762 to 157 MB: at that size, a 128 GB card holds about 750 episodes.

## Hardware

| Part | Notes |
|---|---|
| Raspberry Pi 4 | with a USB-C power supply |
| Waveshare 7inch DSI LCD **(C)**, 1024x600 | the case is not made for the other versions. For the 5-inch: basic Waveshare 5inch DSI LCD, 800x480 |
| 2 KY-040 rotary encoders | with push button |
| MAX98357A I2S amplifier | |
| 20x40 mm speaker, 4 ohm 3 W | 8 mm thick at most |
| microSD card | 128 GB holds about 750 converted episodes |
| Adhesive wheel balancing weights | about 400 g, for stability |
| 4 adhesive rubber feet, 10 mm | under the stand |
| USB-C panel-mount extension | short, with a compact right-angle plug |

### Planned wiring (not tested yet)

| Component | Pins (BCM numbering) | Power |
|---|---|---|
| Series encoder | CLK 17, DT 27, SW 3 | 3.3 V |
| Volume encoder | CLK 22, DT 23, SW 24 | 3.3 V |
| MAX98357A | BCLK 18, LRC 19, DIN 21 | 5 V |

The series knob button is on GPIO 3 because that pin can wake a Raspberry Pi that has been shut down. **It conflicts with the 7-inch screen**: the official configuration uses GPIO 2 and 3 (I2C1) for the display. Another pin, and another way to turn it back on, must be chosen before wiring.

## Repository layout

| Folder | Contents |
|---|---|
| `tv/` | the program: Lua script for mpv, launcher, tests, AppImage |
| `convert/` | episode conversion and its tests |
| `preview/` | interactive preview of the interface, in English only |
| `images/` | the pictures on this page |
| `DESIGN.md` | the rules of the interface: sizes, places, menu |
| `PRODUCT.md` | product decisions |

## Development

Every text on screen is in `tv/mpv/languages.lua`: to add a language, copy a block and translate it.

```bash
python3 tv/test_minitv.py             # about ten minutes, requires mpv and ffmpeg
python3 convert/test_convert.py
tv/appimage/build.sh APPIMAGETOOL RUNTIME
```

## To do

- [ ] Connect the knobs and map them to the program's commands
- [ ] I2S audio
- [ ] Automatic start and shutdown on the Raspberry Pi (needs a Raspberry Pi OS based on Debian 13: the mpv in Debian 12 is too old)
- [ ] `MiniTV` network folder to load episodes over Wi-Fi
- [ ] Check smoothness and temperature on the Pi 4

### Case

- [x] 7-inch screen: Waveshare 7inch DSI LCD (C)
- [ ] Print and test the case
- [ ] **Publish the 3D files** (parametric model, STEP and STL), only after they have been printed and tested
- [ ] Give the case a more distinctive shape of its own
- [ ] Choose the pin and wake-up method for the series knob (GPIO 3 is taken by the screen)
- [ ] Four versions of the case:

| | Raspberry Pi 4 | Raspberry Pi 5 |
|---|---|---|
| **5-inch** | designed, to be printed | to do |
| **7-inch** | designed, to be printed | to do |

- [ ] For the Pi 5, check the DSI cable (different connector), port positions, heat and power supply

### Publishing

- [ ] Complete guide: shopping, printing, assembly, wiring, installation
- [ ] List of recommended parts for each version, with links
- [ ] Photos of the printed and assembled versions
- [ ] Models on MakerWorld, **only after they have been printed and tested**
- [x] Choose the licences for code and models

## License

Copyright 2026 Mr-Flower. You can use, change and share Mini TV, but not for commercial purposes.

- The program (`tv/`, `convert/`, `preview/`): [PolyForm Noncommercial 1.0.0](LICENSE.md).
- Images, documentation and, once published, the 3D files of the case: [CC BY-NC-SA 4.0](LICENSE-media.txt).
- The font keeps its own license, see below.

## Credits

The font is BPreplay Bold by George Triantafyllakos, the same one [MinUI](https://github.com/shauninman/MinUI) uses, under the SIL Open Font License (`tv/mpv/OFL.txt`). It has no arrows and few letters of Central European languages and Turkish: those come from the fonts of the system, so at least one, such as Noto Sans or DejaVu, must be installed. No videos are included.
