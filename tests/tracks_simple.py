"""A 30 second click at 125 BPM, with nothing but the standard library."""
import math
import struct
import sys
import wave

RATE = 44100
with wave.open(sys.argv[1], "wb") as f:
    f.setnchannels(1)
    f.setsampwidth(2)
    f.setframerate(RATE)
    period = int(RATE * 60 / 125)
    beat = [int(20000 * math.exp(-i / 2000) * math.sin(i * 0.02)) for i in range(period)]
    f.writeframes(struct.pack(f"<{RATE * 30}h", *(beat[i % period] for i in range(RATE * 30))))
