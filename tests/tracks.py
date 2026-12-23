"""Make test tracks, or check what the tool made of them: tracks.py make|check <Demon Tempo folder>. Runs on the tool's own Python."""
import sys
from pathlib import Path

import mutagen
import numpy as np
from mutagen.id3 import TBPM, TIT2, TKEY
from pedalboard.io import AudioFile

sys.path.insert(0, str(Path(__file__).parent.parent / "src"))
import bpm as finder  # noqa: E402

RATE, TONE = 44100, 440.0
BEATS = {"click125.wav": 125, "click 132 \u00e9.mp3": 132, "click90.flac": 90, "sub/tagged179.aiff": 89.5}


def make(folder):
    for name, bpm in BEATS.items():
        t = np.arange(RATE * 40) / RATE
        beat = (t * bpm / 60) % 1 * 60 / bpm
        kick = np.sin(2 * np.pi * 55 * beat) * np.exp(-beat * 18)
        off = ((t * bpm / 60 + 0.5) % 1) * 60 / bpm
        hat = np.random.default_rng(1).normal(size=len(t)) * np.exp(-off * 90) * 0.2
        sound = np.stack([0.6 * kick + hat + 0.05 * np.sin(2 * np.pi * TONE * t)] * 2).astype(np.float32)
        path = folder / "Drop tracks here" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        with AudioFile(str(path), "w", RATE, 2, **({"quality": 320} if path.suffix == ".mp3" else {})) as f:
            f.write(sound)
        if path.suffix == ".aiff":
            tags = mutagen.File(path)
            tags.add_tags()
            for frame in (TBPM, "179"), (TIT2, "Tagged"), (TKEY, "Am"):
                tags.tags.add(frame[0](encoding=3, text=[frame[1]]))
            tags.save()
    (folder / "Drop tracks here/broken.mp3").write_bytes(b"\x07" * 5000)
    (folder / "Drop tracks here/notes.txt").write_text("hi")


def check(folder, target, mode):
    mark = f"_to{target}bpm" + ("_demon" if mode == "demon" else "")
    for name, bpm in BEATS.items():
        src = Path(name)
        out = folder / "Finished" / src.parent / f"{src.stem}{mark}{'.aiff' if src.suffix == '.mp3' else src.suffix}"
        with AudioFile(str(out)) as f:
            seconds, sound = f.frames / f.samplerate, f.read(f.frames)[0]
        want = 40 * bpm / target
        assert abs(seconds - want) < 0.2, (name, seconds, want)
        with AudioFile(str(out)).resampled_to(finder.SR) as f:
            heard = finder.detect(f.read(int(f.frames))[0])[0]
        assert min(abs(heard * m / target - 1) for m in (0.5, 1, 2)) < 0.003, (name, heard)
        spectrum = np.abs(np.fft.rfft(sound * np.hanning(len(sound))))
        hz = np.fft.rfftfreq(len(sound), 1 / RATE)
        near = (hz > 250) & (hz < 700)
        tone, right = hz[near][np.argmax(spectrum[near])], TONE * (target / bpm if mode == "demon" else 1)
        assert abs(tone / right - 1) < 0.005, (name, tone, right)
        print(f"ok {out.name}: {seconds:.1f} s, {heard} BPM, tone {tone:.0f} Hz")
    tags = mutagen.File(folder / f"Finished/sub/tagged179{mark}.aiff").tags
    assert str(tags["TBPM"]) == str(target) and str(tags["TIT2"]) == "Tagged"
    assert ("TKEY" in tags) == (mode == "keep-key")
    assert not list((folder / "Finished").glob("broken*"))


if __name__ == "__main__":
    folder = Path(sys.argv[2])
    make(folder) if sys.argv[1] == "make" else check(folder, int(sys.argv[3]), sys.argv[4])
