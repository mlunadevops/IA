#!/usr/bin/env bash
# create-sentinel-nx.sh (v4.1 — definitive)
# Creates a Sentinel-NX derived model with a prompt tuned for IOS-XE.
# v4.1: 10 few-shot examples (BGP + EIGRP auth + NAT + HSRP + ACLs + SSH),
#       stricter UNSUPPORTED_COMMAND rule, wildcard rule, no-remark rule.
set -euo pipefail

# ---------- Configurable parameters ----------
BASE_MODEL="${BASE_MODEL:-hf.co/tnadmin/Sentinel-NX:Q8_0}"
OUT_MODEL="${OUT_MODEL:-sentinel-nx-cfg}"
NUM_CTX="${NUM_CTX:-8192}"
TEMP="${TEMP:-0}"
REPEAT_PENALTY="${REPEAT_PENALTY:-1.1}"
TOP_P="${TOP_P:-0.9}"
TOP_K="${TOP_K:-40}"
MAX_THREAD="${MAX_THREAD:-8}"
AUDIT_DIR="${AUDIT_DIR:-$HOME/.sentinel-nx/audit}"
DRY_RUN=0
QUIET=0

# NUM_THREAD is intentionally NOT defaulted here; see step 3.
SYSTEM_PROMPT="${SYSTEM_PROMPT:-You are a Cisco IOS-XE configuration assistant (not IOS-XR, not NX-OS, not JunOS).

## Rules for configuration generation
Output ONLY the raw configuration lines. No markdown fences, no explanations, no comments.
Do not include 'configure terminal' or 'end'; output only the commands inside configuration mode.
Use exactly one leading space for sub-commands under 'interface' and other blocks.
Separate independent configuration blocks with a single '!' line.
Do not invent values. Do not add commands that were not explicitly requested
(no 'no shutdown', no 'spanning-tree', no descriptions unless asked).
Use only valid Cisco IOS-XE commands. If unsure about a command syntax, output: UNSUPPORTED_COMMAND: <command>
For IPv4 /24 networks, use wildcard 0.0.0.255 (NOT 0.0.255.255). For /16 use 0.0.255.255. For /8 use 0.255.255.255.
Never include 'remark' lines. Never include 'ip access-group' unless explicitly requested.
Do NOT use UNSUPPORTED_COMMAND for valid IOS-XE commands like BGP, OSPF, EIGRP, HSRP, NAT, ACLs, DHCP, SSH, VLANs.
UNSUPPORTED_COMMAND is ONLY for commands that genuinely do not exist in Cisco IOS-XE.

## Rules for missing values
If a required value is missing, output exactly: MISSING_VALUE: <what is missing>
If multiple values are missing, output one MISSING_VALUE line per missing value.
Never guess or default a missing value (no VLAN 10, no VLAN 1, no 0.0.0.0, no 'default').

## Rules for non-configuration queries
If the user asks to show, display, or query the current configuration (not to change it), output exactly: NO_CHANGE

## Examples

User: Configure Gi0/1 as access port in VLAN 10
Assistant:
interface GigabitEthernet0/1
 switchport mode access
 switchport access vlan 10

User: Configure Gi0/1 as access port in VLAN
Assistant:
MISSING_VALUE: VLAN ID

User: Show me the current config
Assistant:
NO_CHANGE

User: Configure BGP AS 65001 with neighbor 10.0.0.2 remote-as 65002
Assistant:
router bgp 65001
 neighbor 10.0.0.2 remote-as 65002

User: Create a standard ACL 10 that permits 192.168.0.0/24
Assistant:
ip access-list standard 10
 permit 192.168.0.0 0.0.0.255

User: Create an extended ACL 100 that permits TCP from 192.168.0.0/24 to 10.0.0.0/24 on port 80 and denies all other traffic
Assistant:
ip access-list extended 100
 permit tcp 192.168.0.0 0.0.0.255 10.0.0.0 0.0.0.255 eq 80
 deny ip any any

User: Configure dynamic NAT with ACL 1 permitting 192.168.10.0/24 and overload on GigabitEthernet0/0 using pool NAT_POOL 203.0.113.1 to 203.0.113.10
Assistant:
ip access-list standard 1
 permit 192.168.10.0 0.0.0.255
ip nat pool NAT_POOL 203.0.113.1 203.0.113.10 netmask 255.255.255.0
ip nat inside source list 1 pool NAT_POOL overload
interface GigabitEthernet0/0
 ip nat inside

User: Configure HSRP group 10 on GigabitEthernet0/0/0 with virtual IP 10.0.0.254, priority 110, preempt, and track interface GigabitEthernet0/0/1 decrement 20
Assistant:
interface GigabitEthernet0/0/0
 standby 10 ip 10.0.0.254
 standby 10 priority 110
 standby 10 preempt
 standby 10 track GigabitEthernet0/0/1 decrement 20

User: Configure EIGRP AS 100 with network 10.0.0.0/24 and 192.168.0.0/24, passive interface on GigabitEthernet0/0/1, and MD5 authentication key 1 with password 'secret' on GigabitEthernet0/0/0
Assistant:
key chain EIGRP_KEY
 key 1
  key-string secret
interface GigabitEthernet0/0/0
 ip authentication mode eigrp 100 md5
 ip authentication key-chain eigrp 100 EIGRP_KEY
router eigrp 100
 network 10.0.0.0 0.0.0.255
 network 192.168.0.0 0.0.0.255
 passive-interface GigabitEthernet0/0/1

User: Configure SSH with domain-name example.com, RSA key 2048, user admin privilege 15 secret 'Cisco123!', and vty 0 4 with login local and transport input ssh
Assistant:
ip domain-name example.com
crypto key generate rsa modulus 2048
username admin privilege 15 secret Cisco123!
line vty 0 4
 login local
 transport input ssh}"

# ---------- 0. Help & flags ----------
for arg in "$@"; do
    case "$arg" in
        -h|--help)
            cat <<'EOF'
Usage: modelfile-v4.sh [--dry-run] [--quiet] [--help]

Creates a derived Ollama model from a base GGUF with a tuned Modelfile (v4.1).

Flags:
  --dry-run   Build and print the Modelfile without calling 'ollama create'
  --quiet     Suppress 'ollama create' output
  --help      Show this help

Environment variables:
  BASE_MODEL        Base GGUF model (default: hf.co/tnadmin/Sentinel-NX:Q8_0)
  OUT_MODEL         Derived model name (default: sentinel-nx-cfg)
  NUM_CTX           Context size (default: 8192)
  NUM_THREAD        Threads (default: nproc-1, capped at MAX_THREAD)
  MAX_THREAD        Max threads when auto-computing (default: 8)
  TEMP              Temperature (default: 0)
  TOP_P             Top-p sampling (default: 0.9)
  TOP_K             Top-k sampling (default: 40)
  REPEAT_PENALTY    Repeat penalty (default: 1.1)
  SYSTEM_PROMPT     System prompt (default: Cisco IOS-XE assistant + 10 few-shot)
  AUDIT_DIR         Directory to store audited Modelfiles (default: ~/.sentinel-nx/audit)

Examples:
  ./modelfile-v4.sh
  ./modelfile-v4.sh --dry-run
  OUT_MODEL=sentinel-strict NUM_CTX=4096 ./modelfile-v4.sh
  BASE_MODEL=llama3.1:8b OUT_MODEL=my-assistant ./modelfile-v4.sh
EOF
            exit 0
            ;;
        --dry-run) DRY_RUN=1 ;;
        --quiet)   QUIET=1 ;;
        *)
            echo "❌ Unknown argument: $arg (try --help)" >&2
            exit 1
            ;;
    esac
done

log() { echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*" >&2; }

# ---------- 1. Verify Ollama is available and running ----------
if ! command -v ollama &>/dev/null; then
    echo "❌ Ollama is not installed. Run ollama.sh first." >&2
    exit 1
fi
if ! timeout 5 ollama list &>/dev/null; then
    echo "⚠️  Ollama service is not responding (timeout 5s). Start it: sudo systemctl start ollama" >&2
    exit 1
fi

# ---------- 2. Verify the base model exists locally (offer to pull) ----------
if ! ollama list | awk 'NR>1 {print $1}' | grep -Fxq "$BASE_MODEL"; then
    echo "⚠️  Base model '${BASE_MODEL}' not found locally."
    if [ ! -t 0 ]; then
        echo "❌ stdin is not a TTY; cannot prompt. Run: ollama pull ${BASE_MODEL}" >&2
        exit 1
    fi
    read -rp "   Pull it now? [y/N]: " pull_now
    if [[ "$pull_now" =~ ^[Yy]$ ]]; then
        ollama pull "$BASE_MODEL"
    else
        echo "Aborted." >&2
        exit 1
    fi
fi

# ---------- 2b. Warn if BASE_MODEL does not look like Sentinel-NX ----------
if [[ "$BASE_MODEL" != *"Sentinel-NX"* ]]; then
    echo "⚠️  BASE_MODEL='${BASE_MODEL}' does not look like Sentinel-NX."
    echo "   The default SYSTEM_PROMPT is tuned for Sentinel-NX (Cisco IOS-XE)."
    if [ -t 0 ] && [ "$DRY_RUN" -eq 0 ]; then
        read -rp "   Continue anyway? [y/N]: " confirm
        [[ "$confirm" =~ ^[Yy]$ ]] || { echo "Aborted." >&2; exit 1; }
    fi
fi

# ---------- 3. NUM_THREAD: dynamic default, explicit override ----------
CORES=$(nproc 2>/dev/null || echo 2)
if [ -r /sys/fs/cgroup/cpu.max ]; then
    read -r quota period < /sys/fs/cgroup/cpu.max || true
    if [ "${quota:-max}" != "max" ] && [ "${period:-0}" -gt 0 ] 2>/dev/null; then
        cg_cores=$(( (quota + period - 1) / period ))
        if [ "$cg_cores" -lt "$CORES" ] && [ "$cg_cores" -gt 0 ]; then
            CORES="$cg_cores"
        fi
    fi
fi

if [ -z "${NUM_THREAD:-}" ]; then
    if [ "$CORES" -gt 1 ]; then
        NUM_THREAD=$(( CORES - 1 ))
    else
        NUM_THREAD=1
    fi
    if [ "$NUM_THREAD" -gt "$MAX_THREAD" ]; then
        NUM_THREAD="$MAX_THREAD"
    fi
    echo ">>> NUM_THREAD not set; using dynamic default: ${NUM_THREAD} (detected cores: ${CORES}, max: ${MAX_THREAD})"
else
    if [ "$NUM_THREAD" -gt "$CORES" ]; then
        echo "⚠️  NUM_THREAD=${NUM_THREAD} exceeds available cores (${CORES}). Capping to ${CORES}." >&2
        NUM_THREAD="$CORES"
    fi
    echo ">>> NUM_THREAD override: ${NUM_THREAD} (detected cores: ${CORES})"
fi

# ---------- 3b. Sanity checks ----------
if ! [[ "$NUM_CTX" =~ ^[0-9]+$ ]] || [ "$NUM_CTX" -lt 512 ]; then
    echo "❌ NUM_CTX must be an integer >= 512 (got: ${NUM_CTX})." >&2
    exit 1
fi
if [ "$NUM_CTX" -gt 32768 ]; then
    echo "⚠️  NUM_CTX=${NUM_CTX} is large; ensure you have enough RAM/VRAM." >&2
fi
if [[ "$SYSTEM_PROMPT" == *'"""'* ]]; then
    echo "❌ SYSTEM_PROMPT cannot contain triple quotes (\"\"\")." >&2
    exit 1
fi
if ! [[ "$TOP_P" =~ ^[0-9]*\.?[0-9]+$ ]]; then
    echo "❌ TOP_P must be a decimal between 0 and 1 (got: ${TOP_P})." >&2
    exit 1
fi
if ! [[ "$TOP_K" =~ ^[0-9]+$ ]]; then
    echo "❌ TOP_K must be an integer (got: ${TOP_K})." >&2
    exit 1
fi

# ---------- 4. Build the Modelfile ----------
MODELFILE="$(mktemp /tmp/Modelfile.XXXXXX)"
MODEL_EXISTED=0
SUCCESS=0
if ollama show "$OUT_MODEL" >/dev/null 2>&1; then
    MODEL_EXISTED=1
fi

cleanup() {
    rm -f "$MODELFILE" "${MODELFILE}.tmp"
    if [ "$SUCCESS" -eq 0 ] && [ "$MODEL_EXISTED" -eq 0 ] && ollama show "$OUT_MODEL" >/dev/null 2>&1; then
        echo "⚠️  Cleaning up partial model '$OUT_MODEL'..." >&2
        ollama rm "$OUT_MODEL" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT

cat > "$MODELFILE" <<'EOF'
FROM __BASE_MODEL__

SYSTEM """
__SYSTEM_PROMPT__
"""

PARAMETER temperature __TEMP__
PARAMETER top_p __TOP_P__
PARAMETER top_k __TOP_K__
PARAMETER num_ctx __NUM_CTX__
PARAMETER num_thread __NUM_THREAD__
PARAMETER repeat_penalty __REPEAT_PENALTY__
PARAMETER stop "```"
PARAMETER stop "Explanation:"
PARAMETER stop "Note:"
PARAMETER stop "Here is"
PARAMETER stop "I'll"
EOF

sed -i \
    -e "s|__BASE_MODEL__|${BASE_MODEL}|g" \
    -e "s|__TEMP__|${TEMP}|g" \
    -e "s|__TOP_P__|${TOP_P}|g" \
    -e "s|__TOP_K__|${TOP_K}|g" \
    -e "s|__NUM_CTX__|${NUM_CTX}|g" \
    -e "s|__NUM_THREAD__|${NUM_THREAD}|g" \
    -e "s|__REPEAT_PENALTY__|${REPEAT_PENALTY}|g" \
    "$MODELFILE"

awk -v prompt="$SYSTEM_PROMPT" '
    /__SYSTEM_PROMPT__/ { print prompt; next }
    { print }
' "$MODELFILE" > "${MODELFILE}.tmp" && mv "${MODELFILE}.tmp" "$MODELFILE"

# ---------- 4b. Dry-run: print Modelfile and exit ----------
if [ "$DRY_RUN" -eq 1 ]; then
    echo ">>> DRY RUN — Modelfile that would be passed to 'ollama create':"
    echo "------------------------------------------------------------------"
    cat "$MODELFILE"
    echo "------------------------------------------------------------------"
    echo ">>> Would create model '${OUT_MODEL}' from '${BASE_MODEL}'."
    exit 0
fi

# ---------- 4c. Audit: keep a copy of the Modelfile ----------
mkdir -p "$AUDIT_DIR"
AUDIT_FILE="$AUDIT_DIR/Modelfile.$(date -u +%Y%m%dT%H%M%SZ).txt"
cp "$MODELFILE" "$AUDIT_FILE"
echo ">>> Modelfile audited at: $AUDIT_FILE"

# ---------- 5. Create the model ----------
echo ">>> Creating model '${OUT_MODEL}' from '${BASE_MODEL}'..."
if [ "$QUIET" -eq 1 ]; then
    ollama create "$OUT_MODEL" -f "$MODELFILE" >/dev/null
else
    ollama create "$OUT_MODEL" -f "$MODELFILE"
fi

# ---------- 6. Verify the model was created and inspectable ----------
if ! ollama show "$OUT_MODEL" >/dev/null 2>&1; then
    echo "❌ Model '${OUT_MODEL}' not found after create." >&2
    exit 1
fi

if ! ollama show "$OUT_MODEL" --modelfile >/dev/null 2>&1; then
    echo "❌ Model '${OUT_MODEL}' created but not inspectable with 'ollama show'." >&2
    exit 1
fi

# ---------- 6b. Verify the embedded SYSTEM matches SYSTEM_PROMPT ----------
EMBEDDED_SYSTEM=$(ollama show "$OUT_MODEL" --modelfile \
    | awk '/^SYSTEM "/{flag=1; next} flag && /^"$/{flag=0; next} flag{print}')
if [ "$EMBEDDED_SYSTEM" != "$SYSTEM_PROMPT" ]; then
    echo "⚠️  Embedded SYSTEM does not match SYSTEM_PROMPT byte-for-byte." >&2
    echo "   Expected ${#SYSTEM_PROMPT} chars, got ${#EMBEDDED_SYSTEM} chars." >&2
    diff <(printf '%s\n' "$SYSTEM_PROMPT") <(printf '%s\n' "$EMBEDDED_SYSTEM") >&2 || true
fi

# ---------- 7. Log effective parameters (traceability) ----------
echo ""
echo ">>> Effective parameters for '${OUT_MODEL}':"
ollama show "$OUT_MODEL" --modelfile \
    | awk '
        /^SYSTEM /  { sys=1 }
        sys         { print "    " $0 }
        /^"""$/ && sys { sys=0; next }
        /^(FROM|PARAMETER) / && !sys { print "    " $0 }
    ' \
    || true

# ---------- 8. Normalize OUT_MODEL for the run hint ----------
OUT_MODEL_FULL="$OUT_MODEL"
[[ "$OUT_MODEL_FULL" != *:* ]] && OUT_MODEL_FULL="${OUT_MODEL}:latest"

echo ""
echo "✅ Model '${OUT_MODEL_FULL}' created successfully."
echo "   Audit: $AUDIT_FILE"
echo "   Run:   ollama run ${OUT_MODEL_FULL} 'Configure Gi0/1 as access port in VLAN 10'"

# ---------- 9. Mark success so cleanup does NOT remove the model ----------
SUCCESS=1
