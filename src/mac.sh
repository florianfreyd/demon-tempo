#!/bin/bash
# Demon Tempo for Mac: makes copies of your tracks at the tempo you want. https://github.com/florianfreyd/demon-tempo
# This one file is the installer, the launcher and the repair kit: running it again always fixes the install.
# It writes to two places only: the "Demon Tempo" folder and ~/Library/Application Support/DemonTempo.
# To remove it, drag both to the Trash.

main() {
  APP="$HOME/Library/Application Support/DemonTempo"
  RT="$APP/runtime"
  PY="$RT/venv/bin/python"
  LOG="$APP/log.txt"
  self="$1"

  stop() { printf '\n%s\n\n' "$1"; [ -t 0 ] && read -r -p "Press Enter to close. " _; exit 1; }

  [ "$(uname -s)" = "Darwin" ] || stop "Sorry, this only works on a Mac."
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 11 ] || stop "Your macOS is too old for this. It needs macOS 11 or newer."
  mkdir -p "$APP" || stop "I could not create my folder in your Library. Restart your Mac and try again."

  # The folder: where Start.command sits, else the Desktop, else the home folder when macOS keeps the Desktop closed.
  usable() { mkdir -p "$1/Drop tracks here" "$1/Finished" 2>/dev/null && ls "$1/Drop tracks here" >/dev/null 2>&1 && touch "$1/Finished/.ok" 2>/dev/null && rm -f "$1/Finished/.ok"; }
  BASE=""
  if [ "$(basename "$self")" = "Start.command" ]; then BASE="$(cd "$(dirname "$self")" && pwd)"; usable "$BASE" || BASE=""; fi
  if [ -z "$BASE" ]; then
    echo "If your Mac asks whether Terminal may use your Desktop, click Allow."
    BASE="$HOME/Desktop/Demon Tempo"
    if ! usable "$BASE"; then
      BASE="$HOME/Demon Tempo"
      usable "$BASE" || stop "I could not create the \"Demon Tempo\" folder."
      echo "Your Mac keeps the Desktop closed to me, so the folder is in your home folder instead."
    fi
  fi
  if [ ! "$self" -ef "$BASE/Start.command" ]; then
    cp "$self" "$BASE/Start.command" && chmod +x "$BASE/Start.command"
  fi

  healthy() { [ -x "$PY" ] && "$PY" -I -c 'import numpy, mutagen, pedalboard.io' >>"$LOG" 2>&1; }
  install() {
    export UV_CACHE_DIR="$RT/cache" UV_PYTHON_INSTALL_DIR="$RT/python" UV_UNMANAGED_INSTALL="$RT/bin" UV_NO_CONFIG=1
    unset PYTHONPATH PYTHONHOME VIRTUAL_ENV
    # uv calls install_name_tool, which this program does not need. On a Mac without Apple's developer tools,
    # that call opens a popup and downloads them. This stand-in does nothing, so the popup never shows.
    mkdir -p "$RT/quiet" && printf '#!/bin/sh\nexit 0\n' >"$RT/quiet/install_name_tool" && chmod +x "$RT/quiet/install_name_tool" &&
    export PATH="$RT/quiet:$PATH" &&
    curl -fsSL --retry 3 --connect-timeout 20 "https://astral.sh/uv/@UV@/install.sh" -o "$RT/uv.sh" &&
    sh "$RT/uv.sh" &&
    "$RT/bin/uv" venv --clear --managed-python --python 3.12 "$RT/venv" &&
    "$RT/bin/uv" pip install --python "$PY" --only-binary :all: @PACKAGES@ &&
    rm -rf "$RT/cache"
  }
  ready() {
    healthy && return 0
    echo
    echo "Waking the demon. This takes a minute or two, the first time only..."
    for try in 1 2 3; do
      rm -rf "$RT"
      install >>"$LOG" 2>&1 && healthy && { echo "Ready."; return 0; }
      if ! curl -fsSI --connect-timeout 10 https://pypi.org >/dev/null 2>&1; then
        echo "I cannot reach the internet. Check your Wi-Fi."
        [ -t 0 ] && read -r -p "Then press Enter to try again. " _
      else
        echo "That did not work, trying again ($try of 3)..."; sleep 2
      fi
    done
    return 1
  }

  : >"$LOG"
  export DEMON_BASE="$BASE" DEMON_APP="$APP" PYTHONDONTWRITEBYTECODE=1
  unset PYTHONPATH PYTHONHOME
  for round in 1 2 3 4 5; do
    ready || stop "The setup did not work. Please send this file to the person who gave you this: $LOG"
    write_program
    export DEMON_ROUND=$round
    caffeinate -i "$PY" "$APP/demon.py" 2>>"$LOG"
    code=$?
    [ $code -eq 0 ] && exit 0
    [ $code -eq 130 ] && exit 0
    printf '\nSomething went wrong. Repairing and starting again...\n'
  done
  stop "It keeps stopping. Please send this file to the person who gave you this: $LOG"
}

write_program() {
cat >"$APP/bpm.py" <<'END_OF_BPM_PY'
@BPM@
END_OF_BPM_PY
cat >"$APP/screen.py" <<'END_OF_SCREEN_PY'
@SCREEN@
END_OF_SCREEN_PY
cat >"$APP/demon.py" <<'END_OF_DEMON_PY'
@DEMON@
END_OF_DEMON_PY
}

main "$0"
