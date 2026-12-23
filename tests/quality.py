"""The default mode may change nothing but the speed: pure tones must come out pure. Runs on the tool's own Python."""
import os
import sys
import tempfile
from pathlib import Path

import numpy as np
from pedalboard.io import AudioFile

temp = Path(tempfile.mkdtemp())
os.environ.setdefault("DEMON_BASE", str(temp))
os.environ["DEMON_APP"] = str(temp)
sys.path.insert(0, str(Path(__file__).parent.parent / "src"))
import demon  # noqa: E402

RATE, BPM, TARGET = 44100, 126.3, 100
MODE = sys.argv[1] if len(sys.argv) > 1 else demon.DEMON
t = np.arange(RATE * 12) / RATE
for hz in (60, 1000, 10000, 16000, 20000):
    src, dest = temp / f"{hz}.wav", temp / f"{hz}_out.wav"
    with AudioFile(str(src), "w", RATE, 2, bit_depth=24) as f:
        f.write(np.stack([0.5 * np.sin(2 * np.pi * hz * t)] * 2).astype(np.float32))
    demon.convert(src, dest, BPM, TARGET, MODE)
    with AudioFile(str(dest)) as f:
        assert f.samplerate == RATE and str(f.file_dtype) in ("int24", "int32"), f.file_dtype
        out = f.read(f.frames)[0][RATE:-RATE].astype(float)
    heard = hz * RATE / float(np.float32(RATE * BPM / TARGET))
    at = 2 * np.pi * heard * np.arange(len(out)) / RATE
    waves = np.stack([np.sin(at), np.cos(at)], 1)
    fit = np.linalg.lstsq(waves, out, rcond=None)[0]
    clean = waves @ fit
    noise = 10 * np.log10((out - clean).var() / clean.var())
    level = 20 * np.log10(np.hypot(*fit) / 0.5)
    print(f"{hz} Hz: noise {noise:.0f} dB, level {level:+.3f} dB")
    assert noise < -80 and abs(level) < 0.05, "the sound was changed"
print("quality ok")
