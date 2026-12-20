# `tinyeyebreak`

A small macOS menu bar app for 20-20-20 eye breaks. By default, every 20 minutes of work
it blacks out all displays for 20 seconds. Press **Esc** or click **Cancel** to skip.

Open the menu bar app to see the next break, change the interval or duration, or enable
**Launch at Login**. The app remembers both time settings across launches!

## Installing

```shell-session
make lint test install
$HOME/.local/bin/tinyeyebreak # Open the menu-bar app
```

Quit any running copy before starting an updated build. To try the app without
installing it, run `swift tinyeyebreak.swift`.
