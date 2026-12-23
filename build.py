"""Pack src/ into the two files people run: install/mac.sh and install/windows.ps1. --check fails when they are out of date."""
import sys
from pathlib import Path

here = Path(__file__).parent
parts = {
    "@UV@": "0.14.0",
    "@PACKAGES@": "numpy==2.5.5 mutagen==1.48.1 pedalboard==0.9.26",
    "@BPM@": (here / "src/bpm.py").read_text().rstrip(),
    "@SCREEN@": (here / "src/screen.py").read_text().rstrip(),
    "@DEMON@": (here / "src/demon.py").read_text().rstrip(),
}
for name in ("mac.sh", "windows.ps1"):
    text = (here / "src" / name).read_text()
    for mark, value in parts.items():
        assert text.count(mark) == 1, f"{mark} in {name}"
        text = text.replace(mark, value)
    assert text.isascii(), f"{name}: Windows PowerShell misreads anything but plain ASCII"
    out = here / "install" / name
    if "--check" in sys.argv:
        assert out.read_text() == text, f"{out} is out of date: run python3 build.py"
    else:
        out.write_text(text, newline="\n") if sys.version_info >= (3, 10) else out.write_text(text)
