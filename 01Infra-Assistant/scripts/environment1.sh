#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------------
# Script: environment.sh
# Purpose: Set up a Python virtual environment inside ai-infra-assistant,
#          install FastAPI, Uvicorn and Requests, and freeze requirements.
# ------------------------------------------------------------------

# ---------------------------------------------------------------
# 0. Determine the real user (works even if run via sudo)
# ---------------------------------------------------------------
if [ -n "${SUDO_USER:-}" ]; then
    REAL_USER="$SUDO_USER"
    REAL_HOME=$(getent passwd "$SUDO_USER" | cut -d: -f6)
else
    REAL_USER="$(id -un)"
    REAL_HOME="$HOME"
fi

# Refuse to run as bare root (without sudo) to avoid root-owned files
if [ "$REAL_USER" = "root" ]; then
    echo "❌ Do not run this script as root. Run it as your normal user (sudo is used internally where needed)."
    exit 1
fi

PROJECT_DIR="$REAL_HOME/ai-infra-assistant"
VENV_DIR="$PROJECT_DIR/venv"
REQUIREMENTS_FILE="$PROJECT_DIR/requirements.txt"

echo ">>> Running as user: $REAL_USER"
echo ">>> Project directory: $PROJECT_DIR"

# ---------------------------------------------------------------
# 1. Create project directory and move into it
# ---------------------------------------------------------------
echo ">>> [0/7] Preparing project directory..."
mkdir -p "$PROJECT_DIR"
cd "$PROJECT_DIR"

# ---------------------------------------------------------------
# 2. Check system dependencies
# ---------------------------------------------------------------
echo ">>> [1/7] Checking system dependencies..."

if ! command -v python3 &> /dev/null; then
    echo "  - python3 not found. Installing..."
    sudo apt-get update -qq
    sudo apt-get install -y python3 python3-pip python3-venv
else
    echo "  - python3 found: $(python3 --version)"
fi

if ! python3 -m pip --version &> /dev/null; then
    echo "  - python3-pip not found. Installing..."
    sudo apt-get update -qq
    sudo apt-get install -y python3-pip
fi

if ! python3 -m venv --help &> /dev/null; then
    echo "  - python3-venv not found. Installing..."
    sudo apt-get update -qq
    sudo apt-get install -y python3-venv
fi

if ! python3 -m ensurepip --version &> /dev/null; then
    echo "  - ensurepip not available. Reinstalling python3-venv..."
    sudo apt-get update -qq
    sudo apt-get install -y --reinstall python3-venv
fi

# ---------------------------------------------------------------
# 3. Prepare virtual environment
# ---------------------------------------------------------------
echo ">>> [2/7] Preparing virtual environment..."

if [ -d "$VENV_DIR" ] && [ ! -f "$VENV_DIR/bin/activate" ]; then
    echo "  - Existing venv is incomplete. Removing..."
    sudo rm -rf "$VENV_DIR"
fi

if [ ! -d "$VENV_DIR" ]; then
    echo "  - Creating virtual environment in '$VENV_DIR'..."
    python3 -m venv "$VENV_DIR"
else
    echo "  - Virtual environment already exists, reusing it."
fi

if [ ! -f "$VENV_DIR/bin/activate" ]; then
    echo "❌ Failed to create virtual environment: $VENV_DIR/bin/activate not found." >&2
    echo "   Try: sudo apt install --reinstall python3-venv python3-pip" >&2
    exit 1
fi

# ---------------------------------------------------------------
# 4. Activate virtual environment
# ---------------------------------------------------------------
echo ">>> [3/7] Activating virtual environment..."
# shellcheck disable=SC1091
source "$VENV_DIR/bin/activate"
echo "  - Python in venv: $(python --version)"
echo "  - pip in venv:    $(pip --version)"

# ---------------------------------------------------------------
# 5. Upgrade pip and install dependencies
# ---------------------------------------------------------------
echo ">>> [4/7] Upgrading pip inside the venv..."
pip install --upgrade pip

echo ">>> [5/7] Installing FastAPI, Uvicorn and Requests..."
pip install fastapi "uvicorn[standard]" requests

# ---------------------------------------------------------------
# 6. Freeze requirements
# ---------------------------------------------------------------
echo ">>> [6/7] Freezing requirements to '$REQUIREMENTS_FILE'..."
pip freeze > "$REQUIREMENTS_FILE"
echo "  - Saved $(wc -l < "$REQUIREMENTS_FILE") pinned packages."

# ---------------------------------------------------------------
# 7. Fix ownership (in case script was run with sudo)
# ---------------------------------------------------------------
echo ">>> [7/7] Ensuring ownership of $PROJECT_DIR belongs to $REAL_USER..."
sudo chown -R "$REAL_USER:$REAL_USER" "$PROJECT_DIR"

# ---------------------------------------------------------------
# Final sanity check
# ---------------------------------------------------------------
echo ""
echo "✅ Environment ready."
echo "   Project:      $PROJECT_DIR"
echo "   Activate it:  source $VENV_DIR/bin/activate"
echo "   Requirements: $REQUIREMENTS_FILE"
echo ""
echo "   Quick sanity check:"
python - <<'PY'
import fastapi, uvicorn, requests
print(f"   fastapi={fastapi.__version__}  uvicorn={uvicorn.__version__}  requests={requests.__version__}")
PY
