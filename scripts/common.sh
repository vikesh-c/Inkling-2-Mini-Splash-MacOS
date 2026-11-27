#!/bin/bash
# Shared helpers for the Inkling-2-Mini-Splash-MacOS recipe (bash).
# macOS/Apple Silicon only. Strict mode; native command failures abort.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RECIPE_ROOT="$(dirname "$SCRIPT_DIR")"
RECIPE_NAME='Inkling-2-Mini-Splash-MacOS'

# --- recipe root (override with SPLASH_RECIPE_ROOT) -----------------------------
get_recipe_root() {
    if [[ -n "${SPLASH_RECIPE_ROOT:-}" ]]; then
        echo "${SPLASH_RECIPE_ROOT%/}"
    else
        echo "$RECIPE_ROOT"
    fi
}

# --- profile ----------------------------------------------------------------
get_profile_path() {
    local root
    root="$(get_recipe_root)"
    local local_profile="${root}/config/profile.json"
    if [[ -f "$local_profile" ]]; then
        echo "$local_profile"
    else
        echo "${root}/config/profile.example.json"
    fi
}

profile_value() {
    local profile_path="$1" key="$2"
    python3 - "$profile_path" "$key" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    d = json.load(f)
v = d
for k in sys.argv[2].split('.'):
    if isinstance(v, dict) and k in v:
        v = v[k]
    else:
        sys.exit(1)
print(v)
PY
}

# The launch flags of record, composed from the profile into SPLASH_SERVE_ARGS
# (the first word is the serve subcommand; the API key is never among them).
# Refuses a non-loopback host, so neither start.sh nor bootstrap's online
# install start can expose the server.
splash_serve_args() {
    local p="$1" host verify_rows
    host="$(profile_value "$p" 'host')"
    if [[ "$host" != "127.0.0.1" && "$host" != "localhost" ]]; then
        echo "ERROR: host is '$host'; this recipe binds loopback only (see SECURITY.md)." >&2
        return 1
    fi
    SPLASH_SERVE_ARGS=(
        serve
        --model "$(profile_value "$p" 'artifacts.modelRepo')"
        --revision "$(profile_value "$p" 'artifacts.modelRevision')"
    )
    if [[ "$(profile_value "$p" 'splash.offline')" == True ]]; then
        SPLASH_SERVE_ARGS+=(--offline)
    fi
    SPLASH_SERVE_ARGS+=(
        --served-model-name "$(profile_value "$p" 'modelId')"
        --host "$host"
        --port "$(profile_value "$p" 'port')"
    )
    if [[ "$(profile_value "$p" 'splash.noWebui')" == True ]]; then
        SPLASH_SERVE_ARGS+=(--no-webui)
    fi
    SPLASH_SERVE_ARGS+=(
        --max-memory "$(profile_value "$p" 'splash.maxMemory')"
        --max-context "$(profile_value "$p" 'context')"
        --max-concurrent-requests "$(profile_value "$p" 'parallel')"
        --kv-format "$(profile_value "$p" 'splash.kvFormat')"
        --activations "$(profile_value "$p" 'splash.activations')"
    )
    if [[ "$(profile_value "$p" 'splash.persistentCache')" == True ]]; then
        SPLASH_SERVE_ARGS+=(--persistent-cache)
    fi
    SPLASH_SERVE_ARGS+=(--idle-release "$(profile_value "$p" 'splash.idleRelease')")
    # auto is Splash's default and is not passed; any other value in the profile
    # (for example all, for repeatable outputs) is passed as --verify-rows.
    verify_rows="$(profile_value "$p" 'splash.verifyRows')"
    if [[ -n "$verify_rows" && "$verify_rows" != auto ]]; then
        SPLASH_SERVE_ARGS+=(--verify-rows "$verify_rows")
    fi
}

# --- runtime state (outside the repository; override with INKLING_STATE_DIR) -----
get_state_dir() {
    echo "${INKLING_STATE_DIR:-${HOME}/.config/inkling-2-mini-splash}"
}
get_key_file() {
    echo "$(get_state_dir)/splash.key"
}
get_pid_file() {
    echo "$(get_state_dir)/splash.pid"
}

# --- API key (environment first, else created once, protected, never printed) ---
get_api_key() {
    if [[ -n "${SPLASH_API_KEY:-}" ]]; then
        echo "$SPLASH_API_KEY"
        return
    fi
    local key_file
    key_file="$(get_key_file)"
    if [[ ! -s "$key_file" ]]; then
        mkdir -p "$(dirname "$key_file")"
        (umask 077; python3 -c "import secrets; print(secrets.token_hex(24))" > "$key_file")
        echo "API key created: $key_file (mode 0600, never printed)" >&2
    fi
    chmod 600 "$key_file"
    cat "$key_file"
}

# --- HTTP helpers -------------------------------------------------------------
# /ready and /health answer without a key; every other route needs the bearer token.
http_code() {
    # Status code of a GET to $1 ("000" when nothing answered); never fails.
    local code
    code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "$1" 2>/dev/null || true)"
    echo "${code:-000}"
}

server_ready() {
    [[ "$(http_code "$1/ready")" == 200 ]]
}

# A request without the key must be refused, so the key is doing its job.
key_required() {
    [[ "$(http_code "$1/v1/models")" == 401 ]]
}

# curl with the bearer header supplied through a configuration on standard
# input, so the key never appears in curl's arguments, where `ps` would show it.
curl_keyed() {
    local key="$1"
    shift
    printf 'header = "Authorization: Bearer %s"\n' "$key" | curl -sS -K - "$@"
}

curl_json() {
    local url="$1" key="$2" method="${3:-GET}" body="${4:-}"
    if [[ -n "$body" ]]; then
        curl_keyed "$key" --max-time 900 -X "$method" "$url" \
            -H 'Content-Type: application/json' \
            -d "$body"
    else
        curl_keyed "$key" --max-time 900 -X "$method" "$url"
    fi
}

model_advertised() {
    local base="$1" key="$2" model_id="$3"
    local resp
    resp="$(curl_keyed "$key" --max-time 10 "$base/models" 2>/dev/null || true)"
    echo "$resp" | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
    ids = [m.get('id','') for m in d.get('data', d.get('models', []))]
    sys.exit(0 if '$model_id' in ids else 1)
except Exception:
    sys.exit(1)
"
}

# "busy" while Splash queues, prefills or decodes anything, else "idle";
# "down" when /status does not answer.
server_load() {
    local base="$1" key="$2" doc
    doc="$(curl_keyed "$key" --max-time 20 "$base/status" 2>/dev/null || true)"
    if [[ -z "$doc" ]]; then
        echo down
        return
    fi
    echo "$doc" | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
except ValueError:
    print('down')
    sys.exit(0)
scheduler = d.get('scheduler', {})
in_flight = sum(int(scheduler.get(k) or 0) for k in (
    'queued', 'waiting_resources', 'waiting_prefix', 'prefilling', 'decoding', 'waiting_mask'))
active = int(d.get('http', {}).get('requests', {}).get('active') or 0)
print('busy' if in_flight or active else 'idle')
"
}

# --- system info --------------------------------------------------------------
get_memory_gb() {
    local total
    total="$(sysctl -n hw.memsize 2>/dev/null || echo 0)"
    echo "$(( total / 1073741824 ))"
}

get_chip() {
    sysctl -n machdep.cpu.brand_string 2>/dev/null || echo unknown
}

get_wired_limit_mb() {
    # The kernel's GPU wired-memory ceiling override: 0 is the macOS default.
    # Empty output reads as "unset".
    local v
    v="$(sysctl -n iogpu.wired_limit_mb 2>/dev/null | tr -dc '0-9' || true)"
    if [[ -n "$v" ]]; then
        echo "$v"
    else
        echo "unset"
    fi
}

get_wired_limit_text() {
    # The same reading in words, for status output.
    local v
    v="$(get_wired_limit_mb)"
    case "$v" in
        0) echo "GPU wired limit at the macOS default" ;;
        unset) echo "GPU wired limit unset" ;;
        *) echo "GPU wired limit ${v} MB (raised on this machine; see README)" ;;
    esac
}

# The engine this recipe was measured with. Another version may behave
# differently, so it is refused unless SPLASH_ALLOW_UNTESTED=1 says otherwise.
require_tested_splash() {
    local tested="$1" found
    command -v splash >/dev/null 2>&1 || return 0
    found="$(splash --version 2>/dev/null | tr -dc '0-9.' || true)"
    if [[ "$found" != "$tested" && "${SPLASH_ALLOW_UNTESTED:-0}" != 1 ]]; then
        echo "ERROR: Splash ${found:-with an unknown version} is installed; this recipe was measured with Splash ${tested}. Set SPLASH_ALLOW_UNTESTED=1 to run it anyway." >&2
        return 1
    fi
}

# --- Hugging Face cache (where Splash reads an installed model) ------------------
hub_cache_dir() {
    if [[ -n "${HF_HUB_CACHE:-}" ]]; then
        echo "${HF_HUB_CACHE%/}"
    elif [[ -n "${HUGGINGFACE_HUB_CACHE:-}" ]]; then
        echo "${HUGGINGFACE_HUB_CACHE%/}"
    else
        echo "${HF_HOME:-${HOME}/.cache/huggingface}/hub"
    fi
}

snapshot_dir() {
    # hub_cache_dir/models--<owner>--<name>/snapshots/<commit>
    echo "$(hub_cache_dir)/models--${1//\//--}/snapshots/$2"
}

prepare_hub_environment() {
    # Splash sends a saved `hf auth login` token with its Hub requests. On the
    # test machine an expired one made the Hub answer 401 "Repository Not Found"
    # for these public repositories. Unless HF_TOKEN is set, point the token
    # lookup at a path that holds no token, so every request is anonymous.
    if [[ -n "${HF_TOKEN:-}" ]]; then
        return 0
    fi
    export HF_TOKEN_PATH="${HF_TOKEN_PATH:-$(get_state_dir)/no-hf-token}"
}

# --- pinned artifacts ------------------------------------------------------------
# One line per file of the pinned snapshots:
#   repo <TAB> revision <TAB> name <TAB> bytes <TAB> sha256-or-dash
artifact_lines() {
    python3 - "$1" <<'PY'
import json, sys
artifacts = json.load(open(sys.argv[1]))["artifacts"]
for repo_key, revision_key, files_key in (
    ("modelRepo", "modelRevision", "modelFiles"),
    ("draftRepo", "draftRevision", "draftFiles"),
):
    for entry in artifacts[files_key]:
        print("\t".join((artifacts[repo_key], artifacts[revision_key], entry["name"], str(entry["bytes"]), entry.get("sha256", "-"))))
PY
}

# The lines of artifact_lines whose file is absent from the Hub cache or has
# another size, with the local path added as a sixth field.
missing_artifacts() {
    local line repo rev name bytes sha path size
    while IFS=$'\t' read -r repo rev name bytes sha; do
        path="$(snapshot_dir "$repo" "$rev")/$name"
        size="$(stat -Lf %z "$path" 2>/dev/null || echo 0)"
        if [[ "$size" != "$bytes" ]]; then
            printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$repo" "$rev" "$name" "$bytes" "$sha" "$path"
        fi
    done < <(artifact_lines "$1")
}

# --- Splash's record of what it installed -----------------------------------------
# Splash 1.7.3 installs a selection under
# ~/Library/Application Support/Splash/models/.selections/<hash> and records the
# sources it linked in model.json. Prints "source <TAB> kind <TAB> repo <TAB>
# revision" and "file <TAB> path-in-installation <TAB> bytes <TAB> digest <TAB>
# absolute path" lines, nothing when Splash has not installed this selection
# (a first run, or a Splash that moved the record).
installed_record() {
    python3 - "$@" <<'PY'
import hashlib, json, os, sys
model, revision = sys.argv[1], sys.argv[2]
root = os.path.expanduser("~/Library/Application Support/Splash/models")
selection = [model, revision, False, None]
link = os.path.join(root, ".selections", hashlib.sha256(json.dumps(selection, separators=(",", ":")).encode()).hexdigest())
try:
    with open(os.path.join(link, "model.json")) as f:
        record = json.load(f)
except (OSError, ValueError):
    sys.exit(0)
for kind in ("target", "draft"):
    source = record["sources"][kind]
    print("\t".join(("source", kind, source["repo"], source["revision"])))
for path, entry in record["files"].items():
    print("\t".join(("file", path, str(entry["bytes"]), entry["digest"], entry["path"])))
PY
}
