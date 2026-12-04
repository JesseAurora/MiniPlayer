# MiniPlayer

A lightweight, native offline music player for macOS with a frosted-glass interface, local folder playback, metadata display, and session memory.

![MiniPlayer](README.assets/MiniPlayer.png)

## Features

* **Frosted-Glass UI:** Translucent dark window built with SwiftUI and macOS `NSVisualEffectView`.
* **Local Folder Playback:** Scans any selected folder for `.mp3`, `.m4a`, `.aac`, `.wav`, `.aiff`, and `.flac` audio files.
* **Metadata & Cover Art:** Automatically displays track title, artist, album, and embedded artwork.
* **Playback Modes:** Supports sequential looping and non-repeating shuffle with a 200-song history stack.
* **Session Memory:** Remembers your last folder, volume, playback mode, track, and timestamp across launches.
* **macOS Media Integration:** Syncs with macOS Now Playing and Control Center.

## Hotkeys

### Global Hotkeys (Work from any app)
* **`fn` + `↑`** *(Page Up)* — Play / Pause
* **`fn` + `←`** *(Home)* — Previous song (or restart current song if past 0:03)
* **`fn` + `→`** *(End)* — Next song
* **`fn` + `↓`** *(Page Down)* — Show / bring MiniPlayer to the front
* **`F7` / `F8` / `F9`** — Previous / Play-Pause / Next media keys

> **Note:** Global hotkeys require **Accessibility** permissions in **System Settings › Privacy & Security › Accessibility**. Once enabled, they activate automatically without restarting the app.

### In-App Shortcuts
* **`Space`** — Play / Pause
* **`⌘O`** — Open Music Folder
* **`⌘Q`** — Quit MiniPlayer
