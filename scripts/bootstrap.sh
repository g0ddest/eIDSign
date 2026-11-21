#!/usr/bin/env bash
# Installs external tools (Homebrew) and the Python venv used by integration tests.
set -euo pipefail
cd "$(dirname "$0")/.."

brew bundle --file=Brewfile
python3 -m venv .venv
.venv/bin/pip install --upgrade pip
.venv/bin/pip install pikepdf pyhanko
if [ ! -x .venv/bin/pyhanko ]; then
  .venv/bin/pip install pyhanko-cli
fi
scripts/app.sh generate
echo "Bootstrap complete."
