#!/bin/bash
# validate.sh -- static repo validation (CI and local).
#
#   ./scripts/validate.sh
#
# Checks: bash syntax of all scripts, JSON validity of every config and result
# file, the profile's identity and safety invariants, that the README's
# performance tables match results/sparkdash-2026-11-26.json, and forbidden
# content in every text file, results included: credentials, absolute user
# paths, tailnet addresses, and binaries or logs. Exits 0 when clean.

set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ERRORS=0
add_error() { ERRORS=$((ERRORS+1)); echo "ERROR: $1" >&2; }

# --- bash syntax -----------------------------------------------------------------
while IFS= read -r -d '' f; do
    if ! bash -n "$f" 2>/dev/null; then
        add_error "bash syntax: $f"
    fi
done < <(find "$ROOT/scripts" -name '*.sh' -type f -print0 2>/dev/null)

# --- JSON validity -----------------------------------------------------------------
while IFS= read -r -d '' f; do
    if ! python3 -c 'import json, sys; json.load(open(sys.argv[1]))' "$f" 2>/dev/null; then
        add_error "JSON parse failed: $f"
    fi
done < <(find "$ROOT" -name '*.json' -type f -not -path '*/.git/*' -print0 2>/dev/null)

# --- Profile invariants ------------------------------------------------------------
PROFILE="${ROOT}/config/profile.example.json"
if [[ ! -f "$PROFILE" ]]; then
    add_error "Missing profile: $PROFILE"
else
    python3 - "$PROFILE" <<'PY' || add_error "Profile invariant violation"
import json, re, sys
p = json.load(open(sys.argv[1]))
errors = []
if p.get('schema') != 1 or p.get('profile') != 'inkling-2-mini-splash-official-dflash2':
    errors.append('profile identity/schema')
if p.get('host') not in ('127.0.0.1', 'localhost'):
    errors.append('host must be loopback')
if p.get('parallel') != 4:
    errors.append('parallel must be 4 (the measured lane count)')
if p.get('context') != 262144 or p.get('maxContext') != 1048576:
    errors.append('context must be 262144 of the 1048576 native window')
m = p.get('memory', {})
if m.get('ramTierGb') != 48 or m.get('measured', {}).get('kvCapacityTokens') != 1000480:
    errors.append('memory tier must be the measured 48 GB plan (1,000,480 KV tokens)')
s = p.get('splash', {})
if s.get('offline') is not True or s.get('maxMemory') != '36G' or s.get('kvFormat') != 'int8':
    errors.append('splash must start offline with --max-memory 36G and int8 KV')
a = p.get('artifacts', {})
for key in ('modelRepo', 'modelRevision', 'draftRepo', 'draftRevision'):
    if not a.get(key):
        errors.append(f'artifacts.{key} missing')
for key in ('modelRevision', 'draftRevision'):
    if not re.fullmatch(r'[0-9a-f]{40}', a.get(key, '')):
        errors.append(f'artifacts.{key} must be a full 40-hex commit hash')
for key in ('modelFiles', 'draftFiles'):
    for entry in a.get(key, []):
        if not re.fullmatch(r'[0-9a-f]{64}', entry.get('sha256', '')):
            errors.append(f"artifacts.{key}: {entry['name']} needs a sha256 value")
if p.get('safety', {}).get('apiKeyMustStayOutsideRepository') is not True:
    errors.append('api key must stay outside the repository')
if p.get('safety', {}).get('launchRequiresLoopback') is not True:
    errors.append('launch must require loopback')
if errors:
    sys.stderr.write('profile: ' + ', '.join(errors) + '\n')
    sys.exit(1)
PY
fi

# --- Benchmark results against the README ------------------------------------------
# Every row of the README's performance tables must be the row this file
# produces from results/sparkdash-2026-11-26.json, so the two cannot drift apart.
python3 - "$ROOT" <<'PY' || add_error "README and benchmark results disagree"
import json, os, sys
root = sys.argv[1]
try:
    results = json.load(open(os.path.join(root, "results", "sparkdash-2026-11-26.json")))
    readme = open(os.path.join(root, "README.md"), encoding="utf-8").read()
except (OSError, ValueError) as exc:
    sys.stderr.write(f"results: {exc}\n")
    sys.exit(1)
missing = []
for prose, code in zip(results["decode"]["prose"], results["decode"]["code"]):
    row = (f"| {prose['parallel']} | {prose['per_stream_tok_s']['mean']:.1f} | {prose['total_tok_s']['mean']:.1f} | "
           f"{code['per_stream_tok_s']['mean']:.1f} | {code['total_tok_s']['mean']:.1f} |")
    if row not in readme:
        missing.append(row)
for entry in results["prefill"]:
    row = f"| {entry['prompt_tokens']:,} | {entry['tok_s']:,.1f} | {entry['time_to_first_token_s']:,.2f} s |"
    if row not in readme:
        missing.append(row)
for row in missing:
    sys.stderr.write(f"ERROR: README lacks the benchmark row {row}\n")
sys.exit(1 if missing else 0)
PY

# --- Forbidden content -----------------------------------------------------------------
python3 - "$ROOT" <<'PY' || add_error "Forbidden content"
import os, re, sys
root = sys.argv[1]
rules = (
    ('GitHub token', re.compile(r'\bgh[pousr]_[A-Za-z0-9]{20,}|\bgithub_pat_[A-Za-z0-9_]{20,}')),
    ('private key block', re.compile(r'BEGIN (RSA|OPENSSH|EC|DSA|PGP|ENCRYPTED |)PRIVATE KEY')),
    ('Hugging Face token', re.compile(r'\bhf_[A-Za-z0-9]{20,}')),
    ('bare hex credential', re.compile(r'(?<![0-9a-fA-F])[0-9a-f]{48}(?![0-9a-fA-F])')),
    ('absolute user path', re.compile(r'/Users/|/home/[A-Za-z0-9_.-]+|/root/')),
    ('tailnet address', re.compile(r'\b100\.(?:6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]{1,3}\.[0-9]{1,3}\b|\b[a-z0-9-]+(?:\.[a-z0-9-]+)*\.ts\.net\b')),
)
banned_ext = ('.gguf', '.safetensors', '.exe', '.dll', '.zip', '.log', '.bin', '.pyc', '.pid', '.key')
text_ext = ('.sh', '.json', '.md', '.yml', '.yaml', '.txt', '.py', '')
problems = 0
for dirpath, dirnames, filenames in os.walk(root):
    dirnames[:] = sorted(d for d in dirnames if d not in ('.git', '__pycache__'))
    for name in sorted(filenames):
        path = os.path.join(dirpath, name)
        rel = os.path.relpath(path, root)
        if name.endswith(banned_ext):
            print(f"ERROR: binary, log or key file present: {rel}", file=sys.stderr)
            problems += 1
            continue
        ext = os.path.splitext(name)[1].lower()
        if ext not in text_ext:
            continue
        if rel == 'scripts/validate.sh':
            continue  # this file lists the patterns it searches for
        try:
            text = open(path, encoding='utf-8').read()
        except UnicodeDecodeError:
            print(f"ERROR: not UTF-8 text: {rel}", file=sys.stderr)
            problems += 1
            continue
        for label, pattern in rules:
            hit = pattern.search(text)
            if hit:
                print(f"ERROR: {label} in {rel}: '{hit.group(0)[:24]}'", file=sys.stderr)
                problems += 1
sys.exit(1 if problems else 0)
PY

if [[ "$ERRORS" -gt 0 ]]; then
    echo "Repository validation failed with $ERRORS error(s)." >&2
    exit 1
fi
echo 'Repository validation passed.'
exit 0
