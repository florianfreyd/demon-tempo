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
