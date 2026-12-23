"""Drive the real keyboard screen in a Windows console: open a track, type a BPM, start."""
import os
import re
import sys
import threading
import time

from winpty import PtyProcess

os.environ["TERM"] = "xterm"
proc = PtyProcess.spawn(["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", sys.argv[1]], dimensions=(40, 110))
seen = [""]


def pump():
    while True:
        try:
            seen[0] += proc.read(4096)
        except EOFError:
            return


threading.Thread(target=pump, daemon=True).start()


def step(keys, expect, timeout=90):
    at = len(seen[0])
    proc.write(keys)
    end = time.time() + timeout
    while time.time() < end:
        if re.search(expect, seen[0][at:]):
            time.sleep(0.5)
            return
        time.sleep(0.1)
    log = os.path.expandvars(r"%LOCALAPPDATA%\DemonTempo\log.txt")
    print(open(log, encoding="utf-8", errors="replace").read()[-3000:].encode("ascii", "replace").decode())
    print(seen[0][-3000:].encode("ascii", "replace").decode())
    sys.exit(f"no {expect!r} after {keys!r}")


step("", "What tempo")
step("\r", "Demon or keep the key")
step("\r", "Feed me")
step("\r", "START:")
step("\x1b[A", "START:")
step("\r", "tap SPACE")
step("150", "150_")
step("\r", "START:")
step("s", "Done!")
step("q\r", "Back to the cave")
print("keyboard ok")
