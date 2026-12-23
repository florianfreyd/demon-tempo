# Demon Tempo for Windows: makes copies of your tracks at the tempo you want. https://github.com/florianfreyd/demon-tempo
# This one file is the installer, the launcher and the repair kit: running it again always fixes the install.
# It writes to two places only: the "Demon Tempo" folder and %LOCALAPPDATA%\DemonTempo.
# To remove it, delete both.
param([string]$Folder = "")

$ErrorActionPreference = "Continue"
$ProgressPreference = "SilentlyContinue"
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
# Started from PowerShell 7, this older PowerShell would inherit module paths it cannot use.
$env:PSModulePath = (Join-Path $PSHOME "Modules") + ";" + (Join-Path $env:ProgramFiles "WindowsPowerShell\Modules")
$App = Join-Path $env:LOCALAPPDATA "DemonTempo"
$Rt = Join-Path $App "runtime"
$Py = Join-Path $Rt "venv\Scripts\python.exe"
$Log = Join-Path $App "log.txt"

function Stop-Here($Text) {
  Write-Host "`n$Text`n"
  if (-not [Console]::IsInputRedirected) { Read-Host "Press Enter to close" | Out-Null }
  exit 1
}
function Write-Log($Lines) { $Lines | Out-String | Add-Content -LiteralPath $Log -Encoding UTF8 }

function Test-Folder($Path) {
  try {
    foreach ($Name in "Drop tracks here", "Finished") { [IO.Directory]::CreateDirectory((Join-Path $Path $Name)) | Out-Null }
    $Probe = Join-Path $Path "Finished\.ok"
    [IO.File]::WriteAllText($Probe, "")
    [IO.File]::Delete($Probe)
    return $true
  } catch { return $false }
}

function Test-Install {
  if (-not (Test-Path -LiteralPath $Py)) { return $false }
  Write-Log (& $Py -I -c "import numpy, mutagen, pedalboard.io" 2>&1)
  return $LASTEXITCODE -eq 0
}

function Install-Runtime {
  $env:UV_CACHE_DIR = Join-Path $Rt "cache"
  $env:UV_PYTHON_INSTALL_DIR = Join-Path $Rt "python"
  $env:UV_UNMANAGED_INSTALL = Join-Path $Rt "bin"
  $env:UV_NO_CONFIG = "1"
  $Uv = Join-Path $Rt "bin\uv.exe"
  try {
    [IO.Directory]::CreateDirectory($Rt) | Out-Null
    Invoke-WebRequest -UseBasicParsing "https://astral.sh/uv/0.14.0/install.ps1" -OutFile (Join-Path $Rt "uv.ps1") -ErrorAction Stop
  } catch { Write-Log $_; return }
  Write-Log (& (Join-Path $PSHOME "powershell.exe") -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Rt "uv.ps1") 2>&1)
  if (-not (Test-Path -LiteralPath $Uv)) { return }
  # The Intel build on every PC: Windows on Arm runs it too, and the audio library has no Arm build.
  Write-Log (& $Uv venv --clear --managed-python --python cpython-3.12-windows-x86_64 (Join-Path $Rt "venv") 2>&1)
  if ($LASTEXITCODE -ne 0) { return }
  # msvc-runtime: the audio library needs a Microsoft file that a fresh Windows does not have.
  Write-Log (& $Uv pip install --python $Py --only-binary ":all:" numpy==2.5.5 mutagen==1.48.1 pedalboard==0.9.26 msvc-runtime==14.51.36231 2>&1)
  Remove-Item -LiteralPath (Join-Path $Rt "cache") -Recurse -Force -ErrorAction SilentlyContinue
}

function Get-Ready {
  if (Test-Install) { return $true }
  Write-Host "`nWaking the demon. This takes a minute or two, the first time only..."
  foreach ($Try in 1..3) {
    if (Test-Path -LiteralPath $Rt) { Remove-Item -LiteralPath $Rt -Recurse -Force -ErrorAction SilentlyContinue }
    Install-Runtime
    if (Test-Install) { Write-Host "Ready."; return $true }
    try {
      Invoke-WebRequest -UseBasicParsing "https://pypi.org/simple/pip/" -TimeoutSec 15 -ErrorAction Stop | Out-Null
      Write-Host "That did not work, trying again ($Try of 3)..."
      Start-Sleep 2
    } catch {
      Write-Host "I cannot reach the internet. Check your Wi-Fi."
      if (-not [Console]::IsInputRedirected) { Read-Host "Then press Enter to try again" | Out-Null }
    }
  }
  return $false
}

function Write-Program {
  $Utf8 = New-Object Text.UTF8Encoding $false
  [IO.File]::WriteAllText((Join-Path $App "bpm.py"), $BpmPy, $Utf8)
  [IO.File]::WriteAllText((Join-Path $App "screen.py"), $ScreenPy, $Utf8)
  [IO.File]::WriteAllText((Join-Path $App "demon.py"), $DemonPy, $Utf8)
}

$BpmPy = @'
"""Find a track's BPM with numpy only: spectral flux in four bands, then a Fourier tempogram over the whole track."""
import numpy as np

SR = 11025
HOP = 64  # 5.8 ms
WIN = 512
LOW, HIGH = 60.0, 159.6


def onsets(mono):
    """One onset curve per frequency band, each with its slow trend removed."""
    n = (len(mono) - WIN) // HOP
    if n < 500:
        return None
    window = np.hanning(WIN).astype(np.float32)
    frames = np.lib.stride_tricks.sliding_window_view(mono, WIN)[::HOP]
    edges = [(1, 7), (7, 28), (28, 93), (93, 257)]  # up to 150 Hz, 600 Hz, 2 kHz, 5.5 kHz
    bands = [[] for _ in edges]
    last = None
    for start in range(0, len(frames), 4096):
        mag = np.log1p(100 * np.abs(np.fft.rfft(frames[start:start + 4096] * window, axis=1)))
        if last is None:
            last = mag[:1]
        rise = np.maximum(0, np.diff(np.vstack([last, mag]), axis=0))
        last = mag[-1:]
        for i, (a, b) in enumerate(edges):
            bands[i].append(rise[:, a:b].mean(axis=1))
    out = []
    kernel = np.ones(173) / 173  # one second
    for parts in bands:
        curve = np.concatenate(parts)
        curve = np.maximum(0, curve - np.convolve(curve, kernel, "same"))
        spread = curve.std()
        out.append(curve / spread if spread > 1e-6 else curve * 0)
    return np.array(out)


def _spectrum(curves):
    size = 1 << int(np.ceil(np.log2(curves.shape[1] * 4)))
    taper = np.hanning(curves.shape[1])
    spec = np.abs(np.fft.rfft((curves - curves.mean(axis=1, keepdims=True)) * taper, size, axis=1)).sum(axis=0)
    freqs = np.arange(len(spec)) * (SR / HOP) / size * 60  # in BPM
    return freqs, spec / (np.median(spec) + 1e-9)


def detect(mono):
    """(bpm, sure). bpm is None when the track has no steady beat."""
    curves = onsets(np.asarray(mono, dtype=np.float32))
    if curves is None or not curves.any():
        return None, False
    freqs, spec = _spectrum(curves)
    step = freqs[1]
    # A little blur, so that a harmonic a hair off its exact place still counts.
    soft = np.maximum(spec, np.maximum(np.roll(spec, 1), np.roll(spec, -1)))

    def at(bpm):
        return soft[np.clip(np.round(bpm / step).astype(int), 0, len(soft) - 1)]

    grid = np.arange(LOW, HIGH, 0.02)
    score = sum(w * np.sqrt(at(grid * h)) for h, w in ((0.25, .3), (0.5, .4), (1, 1.0), (2, .8), (3, .2), (4, .6)))
    score = score * np.exp(-0.5 * (np.log2(grid / 108) / 0.55) ** 2)
    best = float(grid[int(np.argmax(score))])
    # Read the exact tempo off the strongest harmonic, where the same error in Hz is a smaller error in BPM.
    fine, weight = 0.0, 0.0
    for h in (1, 2, 4):
        centre = best * h
        lo, hi = int((centre - 0.35 * h) / step), int((centre + 0.35 * h) / step) + 2
        k = lo + int(np.argmax(spec[lo:hi]))
        if 0 < k < len(spec) - 1:
            a, b, c = spec[k - 1], spec[k], spec[k + 1]
            shift = 0.5 * (a - c) / (a - 2 * b + c) if a - 2 * b + c else 0
            fine, weight = fine + b * h * (k + shift) * step / h, weight + b * h
    bpm = fine / weight if weight else best
    # Unsure when an unrelated tempo scores nearly as well.
    ratio = grid / best
    related = np.zeros(len(grid), bool)
    for r in (0.5, 1, 2):
        related |= np.abs(ratio / r - 1) < 0.03
    rival = score[~related].max() / score.max()
    return round(bpm, 2), bool(rival < 0.80)
'@
$ScreenPy = @'
"""The keyboard screen: walk through the tracks with the arrows, listen to one, change its BPM."""
import os
import select
import shutil
import subprocess
import sys
import time

WINDOWS = os.name == "nt"
if WINDOWS:
    import msvcrt
    import winsound
else:
    import termios
    import tty

LOW, HIGH = 60, 160
KEYS = {"[A": "up", "[B": "down", "OA": "up", "OB": "down"}
WINDOWS_KEYS = {"H": "up", "P": "down"}
NAMED = {"\r": "enter", "\n": "enter", "\x7f": "delete", "\x08": "delete", "\x1b": "esc", "\x03": "quit"}
GREEN = "38;5;118"


def usable():
    return sys.stdin.isatty() and sys.stdout.isatty() and (WINDOWS or os.environ.get("TERM", "dumb") != "dumb")


class Sound:
    """Plays a WAV file in the background until stop()."""

    def __init__(self, path):
        self.player = None
        self.path = path
        try:
            if path and WINDOWS:
                winsound.PlaySound(path, winsound.SND_FILENAME | winsound.SND_ASYNC | winsound.SND_NODEFAULT)
            elif path:
                self.player = subprocess.Popen(["afplay", path], stderr=subprocess.DEVNULL)
        except (OSError, RuntimeError):
            self.path = None  # no speakers: choosing by eye still works

    def stop(self):
        if self.player:
            self.player.kill()
            self.player.wait()
        elif self.path and WINDOWS:
            winsound.PlaySound(None, 0)


class Keys:
    """Single key presses, with the terminal put back as it was at the end."""

    def __enter__(self):
        if not WINDOWS:
            self.fd = sys.stdin.fileno()
            self.before = termios.tcgetattr(self.fd)
            tty.setcbreak(self.fd)
        sys.stdout.write("\033[?25l")
        return self

    def __exit__(self, *_):
        if not WINDOWS:
            termios.tcsetattr(self.fd, termios.TCSADRAIN, self.before)
        sys.stdout.write("\033[?25h")
        sys.stdout.flush()

    def _more(self, wait):
        return bool(select.select([self.fd], [], [], wait)[0])

    def read(self):
        if WINDOWS:
            char = msvcrt.getwch()
            if char in ("\x00", "\xe0"):
                return WINDOWS_KEYS.get(msvcrt.getwch(), "")
            return NAMED.get(char, char.lower())
        data = os.read(self.fd, 1)
        if not data:
            return "quit"  # the window went away
        if data == b"\x1b":
            if not self._more(0.05):
                return "esc"
            return KEYS.get(os.read(self.fd, 8).decode(errors="ignore")[:2], "")
        char = data.decode(errors="ignore")
        return NAMED.get(char, char.lower())


def draw(lines):
    width = shutil.get_terminal_size().columns - 1
    out = "\033[H\033[2J"
    for text, style in lines:
        out += (f"\033[{style}m" if style else "") + text[:width] + ("\033[0m" if style else "") + "\n"
    sys.stdout.write(out)
    sys.stdout.flush()


def choices(bpm, other):
    """The tempos a track could also have, most likely first."""
    out = [bpm] if bpm else []
    for value in [other] + [bpm * r for r in (1 / 2, 2, 3 / 4, 4 / 3, 2 / 3, 3 / 2) if bpm]:
        if value and LOW <= value <= HIGH and all(abs(value / o - 1) > 0.02 for o in out):
            out.append(value)
    return out


def tapped(times, known):
    """The tempo of the taps. Taps are rough, so a tempo already on the list wins when it is close."""
    if len(times) < 5:
        return None
    value = 60 * (len(times) - 1) / (times[-1] - times[0])
    if not 40 <= value <= 250:  # SPACE held down, or a double press
        return None
    close = [k for k in known if abs(k / value - 1) < 0.05]
    return min(close, key=lambda k: abs(k - value)) if close else round(value, 1)


def edit(keys, name, bpm, other, excerpt):
    """One track: it plays while she picks, types or taps. The new BPM, or None to leave it."""
    known = choices(bpm, other)
    at, typed, taps, tap = 0, "", [], None
    sound = excerpt()
    player = Sound(sound)
    try:
        while True:
            rows = known + ([tap] if tap and tap not in known else [])
            lines = [("", ""), (f"  {name}", "1"), ("  (playing now)" if sound else "", "2"), ("", "")]
            for i, value in enumerate(rows):
                label = "  <- your taps" if value == tap else "  <- current" if i == 0 and bpm else ""
                lines.append((f"  {'>' if i == at and not typed else ' '} {value:6.1f} BPM{label}", "7" if i == at and not typed else ""))
            lines += [("", ""), (f"  Your own number: {typed}_" if typed else "  Or type the BPM yourself.", "7" if typed else ""),
                      (f"  Or tap SPACE on every beat of the music{f' ({len(taps)} taps)' if taps else ''}.", ""),
                      ("", ""), ("  UP/DOWN choose    ENTER save    ESC go back", "2")]
            draw(lines)
            key = keys.read()
            if key in ("esc", "quit", "q"):
                return None
            if key == "enter":
                if typed:
                    value = float(typed.replace(",", ".")) if typed.strip(".,") else 0
                    if 40 <= value <= 250:
                        return value
                    typed = ""
                elif rows:
                    return rows[at]
            elif key == " ":
                now = time.monotonic()
                taps = [t for t in taps if now - taps[-1] < 2.5] + [now]
                tap, typed = tapped(taps, known), ""
                if tap:
                    rows = known + ([tap] if tap not in known else [])
                    at = rows.index(tap)
            elif key == "delete":
                typed = typed[:-1]
            elif len(key) == 1 and (key.isdigit() or key in ".,") and len(typed) < 6 and not (key in ".," and set(typed) & set(".,")):
                typed += key
            elif key in ("up", "down") and rows:
                typed, at = "", (at + (1 if key == "down" else -1)) % len(rows)
    finally:
        player.stop()


def review(tracks, excerpt, start):
    """tracks: {path: (bpm, other)}. Returns {path: bpm} to convert, or None to stop."""
    paths = list(tracks)
    unclear = [i for i, p in enumerate(paths) if not tracks[p][0] or tracks[p][1]]
    at = unclear[0] if unclear else len(paths)  # the last line is the start button
    with Keys() as keys:
        while True:
            left = sum(1 for bpm, other in tracks.values() if not bpm or other)
            room = max(3, shutil.get_terminal_size().lines - 10)
            top = min(max(0, at - room // 2), max(0, len(paths) - room))
            head = f"{left} to check: go to it and press ENTER to listen." if left else "Everything looks clear."
            lines = [("", ""), (f"  {len(paths)} track{'s' if len(paths) > 1 else ''}. {head}", "1"), ("", "")]
            for i in range(top, min(len(paths), top + room)):
                bpm, other = tracks[paths[i]]
                note = "  <- no BPM found, skipped unless you set it" if not bpm else "  <- not sure" if other else ""
                shown = f"{bpm:6.1f} BPM" if bpm else "     ? BPM"
                lines.append((f"  {'>' if i == at else ' '} {shown}{note or '            '}   {paths[i].name}", "7" if i == at else "33" if note else ""))
            lines += [("", ""), (f"  {'>' if at == len(paths) else ' '} {start}", "7" if at == len(paths) else GREEN), ("", ""),
                      ("  UP/DOWN move    ENTER open a track, or start    S start now    Q quit", "2")]
            draw(lines)
            key = keys.read()
            if key in ("q", "quit"):
                draw([])
                return None
            if key in ("up", "down"):
                at = (at + (1 if key == "down" else -1)) % (len(paths) + 1)
            elif key == "s" or (key == "enter" and at == len(paths)):
                draw([])
                return {p: bpm for p, (bpm, _) in tracks.items() if bpm}
            elif key == "enter":
                path = paths[at]
                value = edit(keys, path.name, *tracks[path], lambda: excerpt(path))
                if value:
                    tracks[path] = (value, None)
                    rest = [i for i, p in enumerate(paths) if not tracks[p][0] or tracks[p][1]]
                    at = rest[0] if rest else len(paths)
'@
$DemonPy = @'
"""Demon Tempo: drop tracks in a folder, get copies at the tempo you want. Started by install/mac.sh or install/windows.ps1."""
import errno
import os
import shutil
import subprocess
import sys
from pathlib import Path

import mutagen
import numpy as np
from mutagen.id3 import APIC, ID3, TALB, TBPM, TCON, TDRC, TIT2, TPE1
from pedalboard import time_stretch
from pedalboard.io import AudioFile

import bpm as finder
import screen

if screen.WINDOWS:
    import ctypes
    import msvcrt
else:
    import fcntl

DEFAULT = 100.0
CLEAN, DEMON = "clean", "demon"
LOSSLESS = {".wav": ".wav", ".aif": ".aiff", ".aiff": ".aiff", ".aifc": ".aiff", ".flac": ".flac"}
LOSSY = {".mp3", ".m4a", ".aac", ".ogg", ".mp4"}
MAX_MINUTES = 20
STALE_TAGS = ("GEOB", "PRIV", "TBPM", "TLEN")  # cue points and beat grids of DJ software would sit in the wrong place
KEY_TAGS = ("TKEY", "initialkey", "key")  # wrong once the pitch has moved

EYE = r"""
             .-~~~~~~~~~-.
         .-~'    .|.    '~-.
      .-'       / | \       '-.
    <(         (  |  )         )>
      '-.       \ | /       .-'
         '-.     '|'     .-'
            '-.._____..-'

         D E M O N   T E M P O
     Slow it down until it crawls.

  100 BPM: the last beat before the
  body starts to run."""

BASE = Path(os.environ["DEMON_BASE"])
APP = Path(os.environ["DEMON_APP"])
INBOX, DONE, TMP = BASE / "Drop tracks here", BASE / "Finished", APP / "tmp"
BUSY = APP / "busy.txt"  # the track being worked on; still there at the next start if it crashed the program


class Skip(Exception):
    """A track that cannot be converted, with the reason in plain words."""


def green(text):
    return f"\033[{screen.GREEN}m{text}\033[0m" if screen.usable() else text


def say(text=""):
    print(text, flush=True)


def ask(text):
    try:
        print(text, end="", flush=True)  # input(text) would send the prompt to stderr, which goes to the log
        return input().strip()
    except EOFError:
        return "q"


def reveal(path):
    if not os.environ.get("DEMON_QUIET"):
        if screen.WINDOWS:
            os.startfile(path)
        else:
            subprocess.run(["open", str(path)], check=False)


def tracks():
    found = [p for p in INBOX.rglob("*") if p.is_file() and not p.name.startswith(".")]
    good = [p for p in found if p.suffix.lower() in LOSSLESS or p.suffix.lower() in LOSSY]
    return sorted(good), sorted(set(found) - set(good))


def out_ext(src):
    ext = src.suffix.lower()
    if ext in (".m4a", ".mp4"):
        try:
            if mutagen.File(src).info.codec == "alac":
                return ".aiff"
        except Exception:
            pass
    return LOSSLESS.get(ext, ".mp3")


def plan(sources, target, mode):
    """Where each copy goes. Two tracks never share a name."""
    out, taken = {}, set()
    mark = f"_to{target:g}bpm" + ("_demon" if mode == DEMON else "")
    for src in sources:
        folder, ext = DONE / src.parent.relative_to(INBOX), out_ext(src)
        dest = folder / f"{src.stem}{mark}{ext}"
        if str(dest).lower() in taken:
            dest = folder / f"{src.stem}_{src.suffix[1:].lower()}{mark}{ext}"
        taken.add(str(dest).lower())
        out[src] = dest
    return out


def tag_bpm(src):
    try:
        tags = mutagen.File(src).tags
        for key in ("TBPM", "bpm", "tmpo"):
            if key in tags:
                value = tags[key]
                value = value.text[0] if hasattr(value, "text") else value[0]
                value = float(str(value).replace(",", "."))
                return value if 40 <= value <= 250 else None
    except Exception:
        pass
    return None


def half_or_double(value):
    return value / 2 if value > 110 else value * 2


def decide(tag, heard, sure):
    """(bpm, other): what the ear says, on the octave the file's own BPM tag says. other is set when she should check."""
    while tag and tag > screen.HIGH:  # DJ software often doubles; assume the slower count
        tag /= 2
    if heard is None:
        return tag, tag and half_or_double(tag)
    if tag:
        for times in (1, 0.5, 2):
            if abs(heard * times / tag - 1) < 0.02:
                return heard * times, None
        return tag, heard
    return heard, None if sure else half_or_double(heard)


def analyse(src):
    if src.stat().st_size == 0:
        raise Skip("the file is empty")
    with AudioFile(str(src)) as f:
        seconds = f.frames / f.samplerate
    if seconds > MAX_MINUTES * 60:
        raise Skip(f"longer than {MAX_MINUTES} minutes, so probably a mix with several tempos")
    if seconds < 10:
        raise Skip("shorter than 10 seconds")
    with AudioFile(str(src)).resampled_to(finder.SR) as f:
        mono = f.read(int(f.frames)).mean(axis=0)
    if np.abs(mono).max(initial=0) < 1e-4:
        raise Skip("the file is silent")
    heard, sure = finder.detect(mono)
    return decide(tag_bpm(src), heard, sure)


def copy_tags(src, dest, target, mode):
    """Title, artist, cover and the rest, with the new BPM."""
    stale = STALE_TAGS + (KEY_TAGS if mode == DEMON else ())
    old, new = mutagen.File(src), mutagen.File(dest)
    if dest.suffix == ".flac":
        if old is not None and old.tags:
            for key, value in old.tags.items():
                if key.lower() not in stale:
                    new[key] = value
            for picture in getattr(old, "pictures", []):
                new.add_picture(picture)
        new["bpm"] = f"{target:g}"
        new.save()
        return
    if new.tags is None:
        new.add_tags()
    tags = old.tags if old is not None else None
    if isinstance(tags, ID3):
        for frame in tags.values():
            if frame.FrameID not in stale:
                new.tags.add(frame)
    elif tags:
        names = ((TIT2, "\xa9nam", "title"), (TPE1, "\xa9ART", "artist"), (TALB, "\xa9alb", "album"),
                 (TCON, "\xa9gen", "genre"), (TDRC, "\xa9day", "date"))
        for frame, *keys in names:
            for key in keys:
                try:
                    if key in tags:
                        new.tags.add(frame(encoding=3, text=[str(tags[key][0])]))
                except (KeyError, ValueError):
                    pass
        if "covr" in tags and tags["covr"]:
            cover = tags["covr"][0]
            mime = "image/png" if cover.imageformat == cover.FORMAT_PNG else "image/jpeg"
            new.tags.add(APIC(encoding=3, mime=mime, type=3, desc="", data=bytes(cover)))
    new.tags.add(TBPM(encoding=3, text=[f"{target:g}"]))
    new.save()


def slowed(src, speed, mode):
    """(sound at the new speed, sample rate, sample type). Clean keeps the pitch; demon lets it move with the speed, like a record."""
    with AudioFile(str(src)) as f:
        rate, kind = f.samplerate, str(f.file_dtype)
        if mode == CLEAN:
            audio = f.read(f.frames)[:2]
    if mode == DEMON:
        # More samples per second, played back at the old rate: longer and deeper.
        with AudioFile(str(src)).resampled_to(rate / speed) as f:
            audio = f.read(int(f.frames))[:2]
    if not audio.size:
        raise Skip("there is no sound in it")
    return (time_stretch(audio, rate, stretch_factor=speed) if mode == CLEAN else audio), rate, kind


def convert(src, dest, bpm, target, mode):
    """Write the copy beside the program first, so that Finished only ever holds whole files."""
    slow, rate, kind = slowed(src, target / bpm, mode)
    peak = float(np.abs(slow).max(initial=0))
    if peak > 0.999:
        slow *= 0.999 / peak
    if dest.suffix == ".mp3":
        extra = {"quality": 320}
        if rate not in (32000, 44100, 48000):
            raise Skip(f"MP3 cannot hold its sample rate ({rate:g} Hz)")
    else:
        extra = {"bit_depth": 16 if kind in ("int16", "int8") else 24}
    TMP.mkdir(parents=True, exist_ok=True)
    part = TMP / f"part{dest.suffix}"
    part.unlink(missing_ok=True)
    with AudioFile(str(part), "w", rate, slow.shape[0], **extra) as f:
        f.write(slow)
    try:
        copy_tags(src, part, target, mode)
    except Exception:
        pass  # the music matters more than its labels
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.move(str(part), str(dest))


def reason(error):
    if isinstance(error, Skip):
        return str(error)
    if isinstance(error, PermissionError):
        return "your computer did not let me open it"
    if isinstance(error, MemoryError):
        return "too big for this computer's memory"
    return "the file looks damaged or copy-protected"


def guarded(src, work):
    """Run work on one track; remember its name in case it takes the whole program down."""
    BUSY.write_text(str(src), encoding="utf-8")
    try:
        return work()
    finally:
        BUSY.unlink(missing_ok=True)


def number(text):
    try:
        value = float(text.replace(",", ".").lower().replace("bpm", ""))
        return value if 40 <= value <= 250 else None
    except ValueError:
        return None


def excerpt(src):
    """Half a minute from the middle of a track, to listen to while choosing its BPM."""
    if os.environ.get("DEMON_QUIET"):
        return None
    try:
        TMP.mkdir(parents=True, exist_ok=True)
        path = TMP / "listen.wav"
        with AudioFile(str(src)) as f:
            f.seek(int(max(0, f.frames / 2 - 15 * f.samplerate)))
            audio, rate = f.read(int(30 * f.samplerate))[:2], f.samplerate
        with AudioFile(str(path), "w", rate, audio.shape[0]) as f:
            f.write(audio)
        return str(path)
    except Exception:
        return None


def review(found, start):
    """Show the BPMs, let her correct them. The list to convert, or None to stop."""
    if screen.usable():
        return screen.review(found, excerpt, start)
    while True:
        say()
        for i, (src, (bpm, other)) in enumerate(found.items(), 1):
            shown = f"{bpm:6.1f} BPM" if bpm else "   not found"
            note = ""
            if not bpm:
                note = "  <- type its BPM, or it is skipped"
            elif other:
                note = f"  <- please check (could be {other:.1f})"
            say(f"  {i:3}. {shown}   {src.name[:60]}{note}")
        say()
        say("If the numbers look right, press Enter to start.")
        answer = ask("To change one, type its number from the list (1, 2, 3...) and press Enter: ")
        if answer == "":
            return {s: b for s, (b, _) in found.items() if b}
        if answer.lower() in ("q", "quit", "exit"):
            return None
        if not answer.isdigit() or not 1 <= int(answer) <= len(found):
            say(f"\n  I did not get that. Type a number from 1 to {len(found)}, or just press Enter.")
            continue
        src = list(found)[int(answer) - 1]
        value = number(ask(f"  The BPM of \"{src.name[:60]}\": "))
        if value:
            found[src] = (value, None)
        else:
            say("  That is not a BPM between 40 and 250, so I left it as it was.")


def setup():
    """(target BPM, clean or demon), or None to quit."""
    while True:
        answer = ask(f"\nWhat tempo do you want? Press Enter for {DEFAULT:g}, or type a number: ")
        if answer.lower() in ("q", "quit", "exit"):
            return None
        target = number(answer) if answer else DEFAULT
        if target:
            break
        say("  Type a number between 40 and 250, like 95.")
    say()
    say("Clean or demon?")
    say("  1. Clean: only the speed changes. Voices sound normal.")
    say("  2. Demon: the pitch moves with the speed, like a record. Slower means deeper and darker.")
    while True:
        answer = ask("Press Enter for clean, or type 2 for demon: ").lower()
        if answer in ("q", "quit", "exit"):
            return None
        if answer in ("", "1", "clean", "c"):
            return target, CLEAN
        if answer in ("2", "demon", "d"):
            return target, DEMON
        say("  Type 1 or 2.")


def one_round(crashed, target, mode):
    sources, other = tracks()
    places = plan(sources, target, mode)
    todo = [s for s in sources if not places[s].exists()]
    if len(todo) < len(sources):
        say(f"\n{len(sources) - len(todo)} already done. (To redo one, delete its copy from Finished.)")
    if other:
        say(f"\nNot music I can read, so left alone: {', '.join(p.name for p in other[:5])}{' ...' if len(other) > 5 else ''}")
    if not todo:
        say("\nThere is no new track in \"Drop tracks here\" yet.")
        return
    say(f"\nListening to {len(todo)} track{'s' if len(todo) > 1 else ''} to find the BPM...")
    found, skipped = {}, []
    for src in todo:
        try:
            if str(src) in crashed:
                raise Skip("it made the program stop last time")
            found[src] = guarded(src, lambda: analyse(src))
        except Exception as error:
            skipped.append((src, reason(error)))
    chosen = review(found, f"START: {mode} copies at {target:g} BPM") if found else {}
    if chosen is None:
        return
    skipped += [(s, "no BPM") for s in found if s not in chosen]
    made = 0
    for i, (src, bpm) in enumerate(chosen.items(), 1):
        say(f"  [{i}/{len(chosen)}] {src.name[:60]}: {bpm:.1f} to {target:g} BPM")
        try:
            guarded(src, lambda: convert(src, places[src], bpm, target, mode))
            made += 1
        except OSError as error:
            if error.errno == errno.ENOSPC:
                say("\nYour disk is full. Free some space, then press Enter to carry on from here.")
                return
            skipped.append((src, reason(error)))
        except Exception as error:
            skipped.append((src, reason(error)))
    if skipped:
        say("\nSkipped:")
        for src, why in skipped:
            say(f"  - {src.name}: {why}")
    if made:
        say(f"\nDone! {made} new track{'s' if made > 1 else ''} at {target:g} BPM in \"Finished\".")
        reveal(DONE)


def hold_lock():
    """The open lock file, or None when another window has it."""
    lock = open(APP / "lock", "a+")
    try:
        if screen.WINDOWS:
            lock.seek(0)
            msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
        else:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return lock
    except OSError:
        lock.close()
        return None


def prepare_windows():
    kernel = ctypes.windll.kernel32
    kernel.SetThreadExecutionState(0x80000001)  # do not fall asleep halfway
    out, mode = kernel.GetStdHandle(-11), ctypes.c_ulong()
    if kernel.GetConsoleMode(out, ctypes.byref(mode)):
        kernel.SetConsoleMode(out, mode.value | 4)  # colours and cursor moves


def main():
    lock = hold_lock()
    if not lock:
        say("Demon Tempo is already open in another window. Use that one, or close it first.")
        return 0
    if screen.WINDOWS:
        prepare_windows()
    busy_file, crash_file = BUSY, APP / "crashed.txt"
    if os.environ.get("DEMON_ROUND", "1") == "1":  # a fresh start: a window closed halfway is no crash
        busy_file.unlink(missing_ok=True)
        crash_file.unlink(missing_ok=True)
    if busy_file.exists():
        with open(crash_file, "a", encoding="utf-8") as f:
            f.write(busy_file.read_text(encoding="utf-8") + "\n")
        busy_file.unlink()
    crashed = set(crash_file.read_text(encoding="utf-8").splitlines()) if crash_file.exists() else set()
    shutil.rmtree(TMP, ignore_errors=True)
    say(green(EYE))
    choice = setup()
    if choice:
        INBOX.mkdir(parents=True, exist_ok=True)
        DONE.mkdir(parents=True, exist_ok=True)
        where = f"your Desktop > {BASE.name}" if BASE.parent.name == "Desktop" else str(BASE)
        say(green("\nFeed me."))
        say(f"""
  1. A window just opened. Drag your tracks into the
     folder "Drop tracks here" (whole folders work too).
  2. Come back here and press Enter.
  3. Your copies land in "Finished".

  Your original tracks are never changed.
  The folder is here: {where}""")
        reveal(BASE)
    while choice:
        INBOX.mkdir(parents=True, exist_ok=True)
        DONE.mkdir(parents=True, exist_ok=True)
        answer = ask("\nPress Enter when your tracks are in the folder (t: change the tempo, q: quit): ").lower()
        if answer in ("q", "quit", "exit"):
            break
        if answer == "t":
            choice = setup()
            continue
        one_round(crashed, *choice)
    launcher = "Start.bat" if screen.WINDOWS else "Start.command"
    say(f"\nBack to the cave. Next time, double-click \"{launcher}\" in the \"Demon Tempo\" folder.")
    return 0


if __name__ == "__main__":
    sys.stdout.reconfigure(errors="replace")
    sys.stderr = open(APP / "log.txt", "a", encoding="utf-8", buffering=1)
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        say("\nStopped. Nothing is lost: start again and it carries on.")
        sys.exit(0)
'@

if (-not [Environment]::Is64BitOperatingSystem -or [Environment]::OSVersion.Version.Major -lt 10) { Stop-Here "Sorry, this needs 64-bit Windows 10 or 11." }
try { [IO.Directory]::CreateDirectory($App) | Out-Null; [IO.File]::WriteAllText($Log, "") } catch { Stop-Here "I could not create my folder. Restart your PC and try again." }

# The folder: where Start.bat sits, else the Desktop, else the user folder.
$Base = ""
if ($Folder) { $Base = [IO.Path]::GetFullPath($Folder); if (-not (Test-Folder $Base)) { $Base = "" } }
if (-not $Base) {
  $Base = Join-Path ([Environment]::GetFolderPath("Desktop")) "Demon Tempo"
  if (-not (Test-Folder $Base)) {
    $Base = Join-Path $env:USERPROFILE "Demon Tempo"
    if (-not (Test-Folder $Base)) { Stop-Here "I could not create the `"Demon Tempo`" folder." }
  }
}

$Kept = Join-Path $App "demon.ps1"
if ($PSCommandPath -ne $Kept) { Copy-Item -LiteralPath $PSCommandPath -Destination $Kept -Force }
$Bat = "@echo off`r`ntitle Demon Tempo`r`n`"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe`" -NoProfile -ExecutionPolicy Bypass -File `"%LOCALAPPDATA%\DemonTempo\demon.ps1`" -Folder `"%~dp0.`"`r`n"
[IO.File]::WriteAllText((Join-Path $Base "Start.bat"), $Bat, [Text.Encoding]::ASCII)

$env:DEMON_BASE = $Base
$env:DEMON_APP = $App
$env:PYTHONDONTWRITEBYTECODE = "1"
$env:PYTHONUTF8 = "1"
Remove-Item Env:PYTHONPATH, Env:PYTHONHOME, Env:VIRTUAL_ENV -ErrorAction SilentlyContinue
foreach ($Round in 1..5) {
  if (-not (Get-Ready)) { Stop-Here "The setup did not work. Please send this file to the person who gave you this: $Log" }
  Write-Program
  $env:DEMON_ROUND = "$Round"
  & $Py (Join-Path $App "demon.py")
  if ($LASTEXITCODE -eq 0) { exit 0 }
  Write-Host "`nSomething went wrong. Repairing and starting again..."
}
Stop-Here "It keeps stopping. Please send this file to the person who gave you this: $Log"
