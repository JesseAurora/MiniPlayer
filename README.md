# MiniPlayer

A simple offline music player for macOS. Frosted-glass window: song details on
the left, song list on the right, global key hints on top. Remembers your last
song, plays in order or shuffled.

## Global keys (work from any app)

| Keys | Action |
|---|---|
| fn + P | play / pause |
| fn + Left | previous song |
| fn + Right | next song |
| F7 / F8 / F9 | previous / play-pause / next |

They need the **Accessibility** permission (macOS asks once). If it still says
"Not active yet" after you allowed it, also add MiniPlayer under
Privacy & Security > **Input Monitoring**.

Good to know: on a Mac keyboard, fn + Left / Right is delivered as the
**Home / End** key, so those two keys are taken over while MiniPlayer runs
(plain arrow keys are never touched). The top bar shows "last fn key: ..." so
you can see what your keyboard sends.

## Try it locally (optional, needs Xcode command line tools)

    swiftc -O main.swift -o MiniPlayer && ./MiniPlayer

## Get a DMG from GitHub (Intel + Apple Silicon)

1. Create a repo on GitHub and push this folder to it:

       git init -b main
       git add . && git commit -m "MiniPlayer"
       gh repo create miniplayer --public --source=. --push

   (No `gh`? Make an empty repo on github.com, then
   `git remote add origin <url> && git push -u origin main`.)

2. Open the repo's **Actions** tab -> latest **Build DMG** run (2-3 minutes).
3. When it is green, download **MiniPlayer-dmg** under Artifacts, unzip it,
   and you have `MiniPlayer.dmg`.
4. To publish a release instead: `git tag v1.0.0 && git push origin v1.0.0`.

## First launch

1. Open the DMG, drag MiniPlayer into Applications.
2. Right-click the app -> **Open** -> **Open** (it is unsigned, so macOS asks once).
3. Click **Open Folder...** and pick your music folder.
4. Allow **Accessibility** when asked.

If the keys stop working after installing a new build, remove MiniPlayer from
System Settings > Privacy & Security > Accessibility and add it again.

## Files

- `main.swift` - the whole app
- `icon.png` - 1024px app icon (the workflow turns it into AppIcon.icns)
- `icon_source.png`, `make_icon.py` - optional: rebuilds icon.png from your picture
  (needs Pillow + numpy: `python3 make_icon.py`)
- `.github/workflows/build-dmg.yml` - builds MiniPlayer.app and MiniPlayer.dmg
