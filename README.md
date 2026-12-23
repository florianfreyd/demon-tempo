# Demon Tempo

**Slow it down until it crawls.**

Demon Tempo takes your tracks and drags them to 100 BPM, or any tempo you choose. Kicks get heavy, grooves turn reptilian, and the voices sink with the speed.

You need no music software and no coding. Paste one line, drop your tracks in a folder, press Enter.

## The manifesto

Everyone is speeding up. We go down.

Take a club track at 125 and drag it to 100. Every kick has more room around it. The bass has time to coil. Details that flew past start looking back at you.

Demon Tempo is a cold-blooded way to dance. Low to the ground, eyes half closed, in no hurry at all.

### Why 100

- **100 is the edge.** A resting heart beats 60 to 100 times a minute. Demon Tempo sits on the last beat before the body starts to run.
- **100 is four fifths of 125.** A house track loses one fifth of its speed, and six minutes become seven and a half.
- **100 leaves a gap.** There are 0.6 seconds between two kicks. The demon lives in there.

### The rules

1. Slow it down until it crawls.
2. Let the kick breathe.
3. If the voice turns evil, keep it.
4. Nobody asks for it faster.

## Get it

### Mac

1. Press `Cmd + Space`, type `Terminal`, press Enter.
2. Copy this line, paste it in the window, press Enter:

```
curl -fsSL https://raw.githubusercontent.com/florianfreyd/demon-tempo/main/install/mac.sh -o /tmp/demon.sh && bash /tmp/demon.sh
```

Your Mac may warn you about pasting into Terminal. It does that because pasted commands can be harmful, so only paste lines from people you trust. The code behind this one is on this page for anyone to read.

### Windows

1. Press the Windows key, type `PowerShell`, press Enter.
2. Copy this line, paste it in the window, press Enter:

```
irm https://raw.githubusercontent.com/florianfreyd/demon-tempo/main/install/windows.ps1 -OutFile $env:TEMP\demon.ps1; powershell -ExecutionPolicy Bypass -File $env:TEMP\demon.ps1
```

The first time takes a minute or two. After that, open the `Demon Tempo` folder on your Desktop and double-click `Start`.

## Use it

1. Type the tempo you want, or press Enter for 100.
2. Press Enter for demon, or type 2 to keep the key.
3. Put your tracks in `Drop tracks here` and press Enter.
4. Check the list. If a track says "not sure", press Enter on it. It plays, and you tap the space bar on the beat.
5. Go down to START and press Enter. Your copies land in `Finished`.

Your original tracks are never changed.

## Demon or keep the key

| Mode | What you hear |
|---|---|
| Demon (default) | The pitch moves with the speed, like the pitch fader on a turntable. The sound stays intact. A 135 BPM track at 100 lands about 5 semitones lower. |
| Keep the key | Master tempo: the speed changes and the pitch stays. The sound has to be rebuilt for that, so the track loses some quality. |

## Good to know

- It reads WAV, AIFF, FLAC, MP3, M4A and OGG. Copies are always lossless, 24-bit: WAV and FLAC keep their format, everything else comes out as AIFF. An MP3 is never compressed a second time, so its copy is a bigger file.
- Title, artist and cover are kept. Cue points and beat grids are left out, because they would sit in the wrong place.
- It guesses tempos between 60 and 160 BPM and prefers the slower count. You can type any BPM from 40 to 250.
- Tracks longer than 20 minutes and copy-protected files are skipped, and it tells you why.
- If something breaks, close the window and start it again. It repairs its own install.
- It needs macOS 11 or newer, or 64-bit Windows 10 or 11, and about 150 MB of space.

## Remove it

Delete the `Demon Tempo` folder, then:

- Mac: delete `~/Library/Application Support/DemonTempo`
- Windows: delete `%LOCALAPPDATA%\DemonTempo`

## For developers

The code is in `src/`. `python3 build.py` packs it into the two files in `install/`, so never edit those by hand. `bpm.py` finds the tempo, `screen.py` is the keyboard screen and `demon.py` runs the show. Pushes are tested on Mac and Windows.

On 69 tracks checked against Rekordbox, the tempo was right on 55 and marked "not sure" on 21. Three were wrong without a warning. Between 110 and 140 BPM, all 34 were right. The settings were tuned on these same tracks.

MIT license. The resampling and time stretching are done by [Pedalboard](https://github.com/spotify/pedalboard), which is installed separately under its own license.
