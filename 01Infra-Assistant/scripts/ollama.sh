#!/usr/bin/env bash
# ollama.sh - Installs/verifies Ollama, configures LAN exposure, and validates the API.
#
# Usage:
#   ./ollama.sh [--expose|--no-expose] [--force] [--wait SECONDS]
#
# Options:
#   --expose         Expose Ollama on the local network (0.0.0.0:11434)
#   --no-expose      Keep Ollama bound to localhost (127.0.0.1:11434)
#   --force          Force reinstall Ollama even if already installed
#   --wait SECONDS   Seconds to wait for the API to respond (default: 30)
#   -h, --help       Show this help
#
# Environment variables:
#   EXPOSE_CHOICE=y|n    Skip the interactive exposure prompt
#   FORCE_REINSTALL=1    Force reinstall Ollama
#   WAIT_SECONDS=30      Wait timeout for API readiness
#   ASSUME_YES=1         Do not prompt; use EXPOSE_CHOICE or default to 'n'
set -euo pipefail

EXPOSE_CHOICE="${EXPOSE_CHOICE:-}"
FORCE_REINSTALL="${FORCE_REINSTALL:-0}"
WAIT_SECONDS="${WAIT_SECONDS:-30}"
ASSUME_YES="${ASSUME_YES:-0}"
OVERRIDE_DIR="/etc/systemd/system/ollama.service.d"
OVERRIDE_FILE="${OVERRIDE_DIR}/override.conf"
EXPOSED=0
SUDO=""

die()  { printf '❌ %s\n' "$*" >&2; exit 1; }
warn() { printf '⚠️  %s\n' "$*" >&2; }
ok()   { printf '✅ %s\n' "$*"; }
info() { printf 'ℹ️  %s\n' "$*"; }

trap 'die "Failed at line ${LINENO}: ${BASH_COMMAND}"' ERR

# ─────────────────────────────────────────────────────────────
# Argument parsing
# ─────────────────────────────────────────────────────────────
parse_args() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --expose)      EXPOSE_CHOICE="y" ;;
            --no-expose)   EXPOSE_CHOICE="n" ;;
            --force)       FORCE_REINSTALL="1" ;;
            --wait)
                [ "$#" -ge 2 ] || die "Missing value for --wait"
                WAIT_SECONDS="$2"
                shift
                ;;
            -y|--yes)      ASSUME_YES="1" ;;
            -h|--help)     sed -n '2,20p' "$0"; exit 0 ;;
            *)             die "Unknown option: $1" ;;
        esac
        shift
    done

    # Validate WAIT_SECONDS is a positive integer
    case "$WAIT_SECONDS" in
        ''|*[!0-9]*) die "--wait requires a positive integer, got: '$WAIT_SECONDS'" ;;
    esac
    [ "$WAIT_SECONDS" -gt 0 ] || die "--wait must be greater than 0"
}

# ─────────────────────────────────────────────────────────────
# Privileges
# ─────────────────────────────────────────────────────────────
need_sudo() {
    if [ "$(id -u)" -eq 0 ]; then
        SUDO=""
        return
    fi
    command -v sudo >/dev/null 2>&1 || die "root or sudo is required."
    SUDO="sudo"
    $SUDO -v || die "sudo authentication failed."
}

# ─────────────────────────────────────────────────────────────
# Systemd availability
# ─────────────────────────────────────────────────────────────
ensure_systemd() {
    command -v systemctl >/dev/null 2>&1 && systemctl --version >/dev/null 2>&1 \
        || die "systemd is not available. Run 'ollama serve' manually or use a systemd-enabled container."
}

# ─────────────────────────────────────────────────────────────
# Prerequisites
# ─────────────────────────────────────────────────────────────
ensure_prereqs() {
    local pkgs=()
    command -v curl >/dev/null 2>&1 || pkgs+=(curl)
    [ -s /etc/ssl/certs/ca-certificates.crt ] || [ -d /etc/ssl/certs ] || pkgs+=(ca-certificates)
    command -v zstd >/dev/null 2>&1 || pkgs+=(zstd)

    if [ "${#pkgs[@]}" -eq 0 ]; then
        ok "Prerequisites already present (curl, ca-certificates, zstd)."
        return
    fi

    if command -v apt-get >/dev/null 2>&1; then
        info "Installing prerequisites: ${pkgs[*]}"
        $SUDO apt-get update -y || warn "apt-get update failed; using cached package lists."
        $SUDO apt-get install -y "${pkgs[@]}"
        ok "Prerequisites installed."
    else
        warn "apt-get not available; install manually: ${pkgs[*]}"
    fi
}

# ─────────────────────────────────────────────────────────────
# Install Ollama (idempotent)
# ─────────────────────────────────────────────────────────────
install_ollama() {
    if command -v ollama >/dev/null 2>&1 && [ "$FORCE_REINSTALL" != "1" ]; then
        ok "Ollama already installed: $(ollama --version 2>/dev/null || echo 'unknown')"
    else
        info "Downloading/installing Ollama..."
        curl -fsSL https://ollama.com/install.sh | sh
    fi
    command -v ollama >/dev/null 2>&1 || die "'ollama' binary not found in PATH after installation."
    ok "ollama binary found at $(command -v ollama)"
}

# ─────────────────────────────────────────────────────────────
# Exposure configuration
# ─────────────────────────────────────────────────────────────
configure_exposure() {
    local choice="$EXPOSE_CHOICE"
    if [ -z "$choice" ]; then
        if [ "$ASSUME_YES" = "1" ] || [ ! -t 0 ]; then
            choice="n"
            info "Non-interactive mode: defaulting to no LAN exposure."
        else
            read -r -p "Expose Ollama on the local network (0.0.0.0:11434)? [y/N]: " choice || choice="n"
        fi
    fi
    choice="${choice,,}"

    case "$choice" in
        y|yes|s|si|sí)
            info "Configuring OLLAMA_HOST=0.0.0.0:11434"
            $SUDO mkdir -p "$OVERRIDE_DIR"
            printf '[Service]\nEnvironment="OLLAMA_HOST=0.0.0.0:11434"\n' | $SUDO tee "$OVERRIDE_FILE" >/dev/null
            EXPOSED=1
            ;;
        *)
            info "Keeping Ollama bound to 127.0.0.1:11434"
            if [ -f "$OVERRIDE_FILE" ]; then
                $SUDO rm -f "$OVERRIDE_FILE"
                rmdir "$OVERRIDE_DIR" 2>/dev/null || true
            fi
            EXPOSED=0
            ;;
    esac
}

# ─────────────────────────────────────────────────────────────
# Wait for API and verify service
# ─────────────────────────────────────────────────────────────
wait_and_verify() {
    $SUDO systemctl daemon-reload
    $SUDO systemctl enable ollama >/dev/null
    $SUDO systemctl restart ollama

    local ready=0 i
    for ((i = 1; i <= WAIT_SECONDS; i++)); do
        if curl -fsS http://127.0.0.1:11434/api/version >/dev/null 2>&1; then
            ready=1
            break
        fi
        if $SUDO systemctl is-failed --quiet ollama 2>/dev/null; then
            warn "ollama.service entered failed state after ${i}s."
            break
        fi
        sleep 1
    done

    if [ "$ready" -ne 1 ] || ! $SUDO systemctl is-active --quiet ollama; then
        echo "❌ Service not active or API did not respond. Recent logs:" >&2
        $SUDO journalctl -u ollama -n 25 --no-pager >&2 || true
        die "ollama service did not become active or API did not respond."
    fi

    local payload version="unknown"
    payload="$(curl -fsS http://127.0.0.1:11434/api/version 2>/dev/null || true)"
    if command -v python3 >/dev/null 2>&1 && [ -n "$payload" ]; then
        version="$(printf '%s' "$payload" | python3 -c '
import json, sys
try:
    print(json.load(sys.stdin).get("version", "unknown"))
except Exception:
    print("unknown")
' 2>/dev/null || echo "unknown")"
    fi
    ok "Ollama is ready. Server version: ${version}"
}

# ─────────────────────────────────────────────────────────────
# Verify bind address (only meaningful when EXPOSED=1)
# ─────────────────────────────────────────────────────────────
verify_bind() {
    [ "$EXPOSED" -eq 1 ] || return 0

    if ! command -v ss >/dev/null 2>&1; then
        warn "'ss' not available; cannot verify bind address. Check manually: curl http://<ip>:11434/api/version"
        return 0
    fi

    local ss_out
    ss_out="$(ss -tlnp 2>/dev/null || ss -tln 2>/dev/null || true)"

    if printf '%s\n' "$ss_out" | grep -Eq '(:11434)\s+.*(0\.0\.0\.0|\*):11434|0\.0\.0\.0:11434|\*:11434'; then
        ok "Ollama is listening on 0.0.0.0:11434"
    elif printf '%s\n' "$ss_out" | grep -Eq ':11434\s'; then
        warn "Port 11434 is listening but NOT on 0.0.0.0. Override may not have taken effect."
        warn "Inspect with: systemctl cat ollama  |  journalctl -u ollama -n 20"
    else
        warn "Port 11434 not found in 'ss' output. Check: journalctl -u ollama -n 20"
    fi
}

# ─────────────────────────────────────────────────────────────
# Detect LAN IP (with fallbacks)
# ─────────────────────────────────────────────────────────────
detect_lan_ip() {
    local iface ip=""

    # 1. Default route interface
    iface="$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}' || true)"
    if [ -n "$iface" ]; then
        ip="$(ip -4 -o addr show dev "$iface" scope global 2>/dev/null \
              | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)"
    fi

    # 2. Fallback: hostname -I
    if [ -z "$ip" ]; then
        ip="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
    fi

    # 3. Fallback: first global IPv4 from `ip addr`
    if [ -z "$ip" ]; then
        ip="$(ip -4 -o addr show scope global 2>/dev/null \
              | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)"
    fi

    printf '%s\t%s\n' "${iface:-unknown}" "${ip:-}"
}

# ─────────────────────────────────────────────────────────────
# Informative final output
# ─────────────────────────────────────────────────────────────
print_summary() {
    echo ""
    if [ "$EXPOSED" -eq 1 ]; then
        local iface ip
        IFS=$'\t' read -r iface ip < <(detect_lan_ip)

        echo "🌐 Ollama is exposed on the local network."
        echo "   Detected interface: ${iface}"
        if [ -n "$ip" ]; then
            echo "   Assigned IP: ${ip}"
            echo "   API URL: http://${ip}:11434"
        else
            warn "No active IPv4 address detected. Configure firewall/network manually."
        fi
        echo "   Local URL: http://127.0.0.1:11434"
        echo "   ⚠️  Remember to open port 11434 in your firewall if needed."
    else
        echo "🔒 Ollama is listening only on http://127.0.0.1:11434"
    fi
}

# ─────────────────────────────────────────────────────────────
# Main
# ─────────────────────────────────────────────────────────────
parse_args "$@"
need_sudo
ensure_systemd
ensure_prereqs
install_ollama
configure_exposure
wait_and_verify
verify_bind
print_summary
ok "Done."
