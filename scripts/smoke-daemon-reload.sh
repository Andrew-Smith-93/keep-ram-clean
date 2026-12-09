#!/usr/bin/env bash
# Test an extracted binary with an isolated runtime; never install or use a service.
set -euo pipefail

bin="$(realpath "${1:?pass the path to an extracted keep-ram-clean binary}")"
base="$(mktemp -d)"
export HOME="$base/home" XDG_RUNTIME_DIR="$base/runtime"
mkdir -p "$HOME" "$XDG_RUNTIME_DIR" "$base/config"
chmod 0750 "$base/config"
first="$base/config/first.toml"
other="$base/config/other.toml"
printf '[notifications]\nenabled = false\n' | tee "$first" > "$other"
pid=
cleanup() {
    if [[ -n "$pid" ]]; then kill -TERM "$pid" 2>/dev/null || true; wait "$pid" || true; fi
    rm -rf "$base"
}
trap cleanup EXIT

# Root's compiled runtime path targets /run, not XDG_RUNTIME_DIR.
[[ "$(id -u)" != 0 ]] || { echo "Smoke test requires an unprivileged user." >&2; exit 1; }
"$bin" --config "$first" daemon --dry-run >"$base/daemon.log" 2>&1 &
pid=$!
state="$XDG_RUNTIME_DIR/keep-ram-clean/state.json"
for ((i=0; i<80; i++)); do
    [[ -s "$state" ]] && break
    kill -0 "$pid"
    sleep .05
done
grep -Eq "\"pid\"[[:space:]]*:[[:space:]]*$pid[,[:space:]]" "$state"

if timeout 4 "$bin" --config "$other" daemon --dry-run >"$base/duplicate.log" 2>&1; then
    echo "Duplicate daemon unexpectedly started." >&2
    exit 1
fi
grep -F 'already holds this runtime lock' "$base/duplicate.log"
grep -Eq "\"pid\"[[:space:]]*:[[:space:]]*$pid[,[:space:]]" "$state"

"$bin" --config "$other" config set notify false >"$base/other.log"
grep -F 'no signal sent' "$base/other.log"
if "$bin" --config "$other" reload >"$base/wrong.log" 2>&1; then
    echo "Reload accepted for a different config." >&2
    exit 1
fi
grep -F 'no signal sent' "$base/wrong.log"
if grep -F 'Received SIGHUP' "$base/daemon.log"; then echo 'Wrong-config operation reached daemon.' >&2; exit 1; fi
test "$(stat -c '%a' "$base/config")" = 750

"$bin" --config "$first" config set notify false >"$base/same.log"
grep -F 'Reload requested, not yet confirmed.' "$base/same.log"
for ((i=0; i<80; i++)); do
    grep -F "Reloaded configuration from $first" "$base/daemon.log" && break
    kill -0 "$pid"
    sleep .05
done
grep -Fq "Reloaded configuration from $first" "$base/daemon.log"

kill -TERM "$pid"
wait "$pid"
pid=
grep -F '"status": "stopped"' "$state"
echo 'PASS: isolated packaged daemon, duplicate-start protection, config scope, and reload'
