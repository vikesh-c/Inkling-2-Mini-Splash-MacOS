#!/bin/bash
# status.sh -- report the server's state and Splash's memory plan.
#
#   ./scripts/status.sh
#
# Prints the hardware, the Splash version, the server process state, and, when
# the server is up: readiness, the advertised model with its context cap, the
# memory plan (fixed runtime, budget, KV pool), and what is in flight.

set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

PROFILE_PATH="$(get_profile_path)"
HOST="$(profile_value "$PROFILE_PATH" 'host')"
PORT="$(profile_value "$PROFILE_PATH" 'port')"
MODEL_ID="$(profile_value "$PROFILE_PATH" 'modelId')"
CONTEXT="$(profile_value "$PROFILE_PATH" 'context')"
API_ROOT="http://${HOST}:${PORT}"
BASE_URL="${API_ROOT}/v1"
PID_FILE="$(get_pid_file)"

echo "Recipe:   $RECIPE_NAME"
echo "Profile:  $PROFILE_PATH"
echo "Model:    $MODEL_ID (context cap $CONTEXT)"
echo "Hardware: $(get_chip), $(get_memory_gb) GB unified memory, macOS $(sw_vers -productVersion), $(get_wired_limit_text)"
echo "Splash:   $(splash --version 2>/dev/null || echo 'not installed')"

# --- Server process state -------------------------------------------------------
if [[ -f "$PID_FILE" ]] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
    echo "Process:  running (PID $(cat "$PID_FILE"))"
else
    echo "Process:  not running"
fi

# --- Server ------------------------------------------------------------------------
if ! server_ready "$API_ROOT"; then
    echo "Server:   not ready at $API_ROOT"
    exit 0
fi
echo "Server:   ready at $API_ROOT"

API_KEY="${SPLASH_API_KEY:-}"
if [[ -z "$API_KEY" ]]; then
    KEY_FILE="$(get_key_file)"
    if [[ ! -s "$KEY_FILE" ]]; then
        echo "Server:   no API key at $KEY_FILE; cannot read the memory plan."
        exit 0
    fi
    API_KEY="$(cat "$KEY_FILE")"
fi

MODELS="$(curl_keyed "$API_KEY" --max-time 10 "$BASE_URL/models" 2>/dev/null | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
    print(', '.join(f\"{m.get('id', '')} ({m.get('max_model_len', '?'):,} tokens)\" for m in d.get('data', [])))
except Exception:
    print('(unavailable)')
")"
echo "Models:   $MODELS"
if [[ "$MODELS" != *"$MODEL_ID"* ]]; then
    echo "WARNING: expected model '$MODEL_ID' is not advertised." >&2
fi

curl_json "$API_ROOT/status" "$API_KEY" | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
    b = d['memory_plan']['budget']
    s = d.get('scheduler', {})
    m = d.get('memory_actual', {})
except Exception:
    print('Memory:   (status unavailable)')
    sys.exit(0)
gib = 1024 ** 3
print(f\"Memory:   fixed runtime {b['fixed_runtime_bytes'] / gib:.2f} GiB; budget {b['hard_budget_bytes'] / gib:.2f} GiB; KV pool {b['kv_capacity_bytes'] / gib:.2f} GiB = {b['kv_capacity_tokens']:,} tokens\")
print(f\"In use:   Metal {m.get('current_bytes', 0) / gib:.2f} GiB now, {m.get('peak_bytes', 0) / gib:.2f} GiB peak\")
print(f\"Requests: {s.get('decoding', 0)} decoding, {s.get('prefilling', 0)} prefilling, {s.get('queued', 0)} queued\")
"
exit 0
