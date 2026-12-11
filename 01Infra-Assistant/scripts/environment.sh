#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------------
# Script: setup_venv.sh
# Purpose: Create a Python virtual environment and install
#          FastAPI, Uvicorn and Requests, then freeze requirements.
# ------------------------------------------------------------------

VENV_DIR="venv"
REQUIREMENTS_FILE="requirements.txt"

echo ">>> [1/6] Checking system dependencies..."

# Ensure python3 exists
if ! command -v python3 &> /dev/null; then
    echo "  - python3 not found. Installing..."
    sudo apt-get update -qq
    sudo apt-get install -y python3 python3-pip python3-venv
else
    echo "  - python3 found: $(python3 --version)"
fi

# Ensure pip exists for the system python
if ! python3 -m pip --version &> /dev/null; then
    echo "  - python3-pip not found. Installing..."
    sudo apt-get update -qq
    sudo apt-get install -y python3-pip
fi

# Ensure venv module is available.
# Note: the correct package is python3-venv (not python3.14-venv).
if ! python3 -m venv --help &> /dev/null; then
    echo "  - python3-venv not found. Installing..."
    sudo apt-get update -qq
    sudo apt-get install -y python3-venv
fi

# Ensure ensurepip is available (venv depends on it)
if ! python3 -m ensurepip --version &> /dev/null; then
    echo "  - ensurepip not available. Reinstalling python3-venv..."
    sudo apt-get update -qq
    sudo apt-get install -y --reinstall python3-venv
fi

echo ">>> [2/6] Preparing virtual environment..."

# Recreate the venv if it exists but is broken (no activate script)
if [ -d "$VENV_DIR" ] && [ ! -f "$VENV_DIR/bin/activate" ]; then
    echo "  - Existing venv is incomplete. Removing..."
    rm -rf "$VENV_DIR"
fi

if [ ! -d "$VENV_DIR" ]; then
    echo "  - Creating virtual environment in '$VENV_DIR'..."
    python3 -m venv "$VENV_DIR"
else
    echo "  - Virtual environment '$VENV_DIR' already exists, reusing it."
fi

# Sanity check
if [ ! -f "$VENV_DIR/bin/activate" ]; then
    echo "❌ Failed to create virtual environment: $VENV_DIR/bin/activate not found." >&2
    echo "   Try: sudo apt install --reinstall python3-venv python3-pip" >&2
    exit 1
fi

echo ">>> [3/6] Activating virtual environment..."
# shellcheck disable=SC1091
source "$VENV_DIR/bin/activate"
echo "  - Python in venv: $(python --version)"
echo "  - pip in venv:    $(pip --version)"

echo ">>> [4/6] Upgrading pip inside the venv..."
pip install --upgrade pip

echo ">>> [5/6] Installing FastAPI, Uvicorn and Requests..."
# Use the [standard] extra for uvicorn to get uvloop/httptools/watchfiles
pip install fastapi "uvicorn[standard]" requests

echo ">>> [6/6] Freezing requirements to '$REQUIREMENTS_FILE'..."
pip freeze > "$REQUIREMENTS_FILE"
echo "  - Saved $(wc -l < "$REQUIREMENTS_FILE") pinned packages."

echo ""
echo "✅ Environment ready."
echo "   Activate it later with:  source $VENV_DIR/bin/activate"
echo "   Requirements saved to:   $REQUIREMENTS_FILE"
echo ""
echo "   Quick sanity check:"
python - <<'PY'
import fastapi, uvicorn, requests
print(f"   fastapi={fastapi.__version__}  uvicorn={uvicorn.__version__}  requests={requests.__version__}")
PY
