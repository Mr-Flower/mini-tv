# Design

One set of rules for everything the TV and the PC version draw over the video. The code is the "Drawing" part of
`tv/mpv/scripts/minitv.lua`; the names in brackets are its constants. A new screen uses these; it does not add its own.

## Size
- Everything is measured on an 800x480 screen and grows with the window, up to twice that size (more if the desktop is
  scaled), but never below two thirds of what would fit.
- Past that limit the window has more room, not bigger margins: the menu shows more rows, lists widen as much as their
  longest name needs (a name is cut only if it would leave the window without picture), bars get longer, the page of the
  keys spreads out. Nothing is laid out on an 800x480 rectangle in the middle of a larger screen.
- On a tiny screen (less than one and a half times 800x480, more if the desktop is scaled) texts are 12% larger than the
  sizes below, unless they would no longer fit; the places stay the same.

## Lines and spacing
- Two vertical lines on the left, mirrored on the right: panels start at 24 (`EDGE`), every text at 56 (`LEFT`).
- The same two at the bottom: panels end at 24, the last line of text is centred at 56. A hint and the message that
  replaces it sit on the same line.
- Two panels never touch: 12 between them (`GAP`).
- Heights: at least 54 a row of a list (`ROW`), 64 a panel with one line (`STRIP`), 136 a panel with three (`CARD`).

## Text
- One font, BPreplay Bold. Three sizes: 44 for the title, 30 for names and messages, 22 for details (26 for the lines of a
  page). Names in the lists that are a little too long shrink (44 down to 36, 30 down to 26, 22 down to 20); the
  texts of the program can go a little lower, and none is under 18 on the 800x480 screen. A longer one keeps its
  size and ends with three dots; if it is the chosen one, after a second it scrolls to its end and
  back, stands still for a second and starts again.
- White is what you read; grey (`SOFT`) is what helps: hints, headings, counters.

## Surface
- One panel: dark, 90% opaque, corners of 14. The chosen row of a list is a light band inside it.
- Text straight on the picture only in the menu, over a dark veil: on the left under the names, along the bottom under the hint.
- One bar, 10 high, for progress, volume and turning off.

## Places
| Where | What |
| --- | --- |
| Left, full height | the menu |
| Top left | the other lists: subtitles, audio, language. One list at a time: in the menu, language takes its place |
| Bottom centre | the volume, in place of any message |
| Bottom left | every message, one at a time: loading, next episode, picture, errors, "back to the episode" |
| Bottom, full width | how far the episode is |
| Whole screen | what stops everything: the keys, turning off, "are you still watching?", no series |

- Subtitles are never covered by what is at the bottom: they move above it and come back down.
- At the bottom, volume comes before a message, a message before the time bar, the time bar before "loading".

## The menu
- The rows fill the height, whatever the window.
- If there are more series than rows, the card stays still and the series turn behind it in a circle, fading at the
  ends. If they all fit, they stay still and the card moves.
- The card always says what Enter will do; what went wrong is a message at the bottom left.
- Movement lasts about a fifth of a second and slows down at the end.
