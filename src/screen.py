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
PURPLE = "38;5;98"  # reads equally well on a white and a black window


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
            lines += [("", ""), (f"  {'>' if at == len(paths) else ' '} {start}", "7" if at == len(paths) else PURPLE), ("", ""),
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
