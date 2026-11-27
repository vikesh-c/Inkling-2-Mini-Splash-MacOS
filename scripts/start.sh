#!/bin/bash
# start.sh -- launch the Splash server for the Inkling 2 Mini recipe.
#
#   ./scripts/start.sh
#
# Creates the API key once, refuses what the recipe does not guarantee (a
# non-loopback bind, less memory than the measured tier, another Splash version,
# a model or draft that Splash has not installed at the pinned revisions), stops
# a server this recipe started earlier, launches Splash with the launch flags of
# record (composed from config/profile.json), then gates on: readiness, a
# refused keyless request, model identity, and a chat round-trip. Exits 0 only
# when all gates pass, and stops the server it started if one fails.

set -euo pipefail
umask 077   # logs, PID file and key stay owner-only
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

fail() { echo "ERROR: $*" >&2; exit 1; }

PROFILE_PATH="$(get_profile_path)"
HOST="$(profile_value "$PROFILE_PATH" 'host')"
PORT="$(profile_value "$PROFILE_PATH" 'port')"
MODEL_ID="$(profile_value "$PROFILE_PATH" 'modelId')"
CONTEXT="$(profile_value "$PROFILE_PATH" 'context')"
PARALLEL="$(profile_value "$PROFILE_PATH" 'parallel')"
TIER_GB="$(profile_value "$PROFILE_PATH" 'memory.ramTierGb')"
TESTED_VERSION="$(profile_value "$PROFILE_PATH" 'engine.testedVersion')"
MODEL_REPO="$(profile_value "$PROFILE_PATH" 'artifacts.modelRepo')"
MODEL_REVISION="$(profile_value "$PROFILE_PATH" 'artifacts.modelRevision')"
DRAFT_REPO="$(profile_value "$PROFILE_PATH" 'artifacts.draftRepo')"
DRAFT_REVISION="$(profile_value "$PROFILE_PATH" 'artifacts.draftRevision')"
API_ROOT="http://${HOST}:${PORT}"
BASE_URL="${API_ROOT}/v1"
PID_FILE="$(get_pid_file)"

# --- Recipe guarantees ---------------------------------------------------------
[[ "$(uname -s)" == "Darwin" ]] || fail "macOS is required."
if [[ "$HOST" != "127.0.0.1" && "$HOST" != "localhost" ]]; then
    fail "host is '$HOST'; this recipe binds loopback only (see SECURITY.md)."
fi
MEM_GB="$(get_memory_gb)"
(( MEM_GB >= TIER_GB )) || fail "${MEM_GB} GB of unified memory. The recipe needs the measured ${TIER_GB} GB tier or more."
if (( MEM_GB != TIER_GB )); then
    echo "NOTE: ${MEM_GB} GB machine. Only ${TIER_GB} GB is measured, so the ${TIER_GB} GB settings are used unchanged."
fi
command -v splash >/dev/null 2>&1 || fail "Splash is not installed. Run ./scripts/bootstrap.sh."
require_tested_splash "$TESTED_VERSION"
RECORD="$(installed_record "$MODEL_REPO" "$MODEL_REVISION")"
NEED_TARGET="$(printf '\ttarget\t%s\t%s' "$MODEL_REPO" "$MODEL_REVISION")"
NEED_DRAFT="$(printf '\tdraft\t%s\t%s' "$DRAFT_REPO" "$DRAFT_REVISION")"
[[ "$RECORD" == *"$NEED_TARGET"* ]] || fail "Splash has not installed ${MODEL_REPO}@${MODEL_REVISION:0:12}. Run ./scripts/bootstrap.sh."
[[ "$RECORD" == *"$NEED_DRAFT"* ]] || fail "Splash installed a draft other than the pinned ${DRAFT_REVISION:0:12}. Run ./scripts/bootstrap.sh."

# --- Stop a server this recipe started; never one it did not --------------------
"$(dirname "${BASH_SOURCE[0]}")/stop.sh"
LISTENER="$(lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null | head -1 || true)"
if [[ -n "$LISTENER" ]]; then
    fail "port ${PORT} is held by PID ${LISTENER}, which this recipe did not start. Stop it first."
fi

# --- Launch ---------------------------------------------------------------------
API_KEY="$(get_api_key)"
STATE_DIR="$(get_state_dir)"
mkdir -p "$STATE_DIR"
LOG_FILE="${STATE_DIR}/splash-$(date +%Y%m%d-%H%M%S).log"
splash_serve_args "$PROFILE_PATH"
# The key reaches Splash through the environment; it is never a command-line argument.
export SPLASH_API_KEY="$API_KEY"
prepare_hub_environment

echo "Starting Splash (model '$MODEL_ID', context cap ${CONTEXT}, ${PARALLEL} concurrent requests)..."
nohup splash "${SPLASH_SERVE_ARGS[@]}" > "$LOG_FILE" 2>&1 &
SERVER_PID=$!
disown   # not a job of this script, so a stopped server is not reported as "Terminated"
echo "$SERVER_PID" > "$PID_FILE"

# A failed gate below must not leave this server running, unrecorded.
on_failure() {
    local rc=$?
    if [[ "$rc" -ne 0 ]]; then
        echo "Start-up failed; stopping the server it started (PID $SERVER_PID)..." >&2
        "$(dirname "${BASH_SOURCE[0]}")/stop.sh" 0 || true
    fi
}
trap on_failure EXIT
echo "PID: $SERVER_PID | Log: $LOG_FILE"

# --- Readiness gate ---------------------------------------------------------------
echo "Waiting for readiness (about 5 s on the measured machine)..."
READY=0
for ((i = 0; i < 120; i++)); do
    if server_ready "$API_ROOT"; then
        READY=1
        break
    fi
    if ! kill -0 "$SERVER_PID" 2>/dev/null; then
        break
    fi
    sleep 1
done
if [[ "$READY" -ne 1 ]]; then
    echo "----- last lines of $LOG_FILE -----" >&2
    tail -n 30 "$LOG_FILE" >&2 || true
    fail "Splash did not become ready within 120 s."
fi
echo "Readiness: OK"

# --- Key gate ---------------------------------------------------------------------------
if ! key_required "$API_ROOT"; then
    fail "the server answered /v1/models without a key."
fi
echo "Key required: OK (401 without it)"

# --- Model identity -----------------------------------------------------------------
if ! model_advertised "$BASE_URL" "$API_KEY" "$MODEL_ID"; then
    fail "model '$MODEL_ID' is not advertised at $BASE_URL/models."
fi
echo "Model: $MODEL_ID"

# --- Chat round-trip gate -------------------------------------------------------------
BODY='{"model":"'"$MODEL_ID"'","messages":[{"role":"user","content":"What is 17 times 23? Answer with the number only."}],"max_tokens":128,"temperature":0,"reasoning_effort":"none"}'
CONTENT="$(curl_json "$BASE_URL/chat/completions" "$API_KEY" POST "$BODY" | python3 -c "
import json, sys
try:
    print(json.load(sys.stdin)['choices'][0]['message'].get('content', ''))
except Exception:
    print('')
")"
if [[ "$CONTENT" != *391* ]]; then
    fail "chat round-trip returned '$CONTENT', expected 391."
fi
echo "Chat round-trip: OK ('$CONTENT')"

echo ""
echo "Splash is live on $BASE_URL (model '$MODEL_ID', context cap ${CONTEXT}, ${PARALLEL} concurrent requests)."
echo "API key file: $(get_key_file) (its contents are never printed)"
# Success: the server stays up.
trap - EXIT
exit 0
