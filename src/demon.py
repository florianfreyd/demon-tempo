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
