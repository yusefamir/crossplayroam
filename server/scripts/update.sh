#!/usr/bin/env bash
# =====================================================================
#  Crossplay Roam - pull-based updater
#
#  Runs on the server (systemd timer, every 2 minutes) or by hand:
#      sudo -u omp /opt/omp/repo/scripts/update.sh --force
#
#  Safe by design:
#    1. It compiles your .pwn files FIRST. If compiling fails, nothing
#       on the live server changes.
#    2. After restarting it health-checks the server (real SA-MP query).
#       If the server is not answering, it ROLLS BACK to the last good
#       version automatically.
#    3. A commit that failed is not retried until you push a new one.
# =====================================================================
set -uo pipefail

OMP_VERSION="${OMP_VERSION:-v1.6.7.3218}"   # open.mp server release to run
BASE="${OMP_BASE:-/opt/omp}"
REPO_URL="${REPO_URL:-}"
BRANCH="${BRANCH:-main}"
PORT="${OMP_PORT:-7777}"
NO_SYSTEMD="${OMP_NO_SYSTEMD:-0}"           # 1 = test mode (no systemctl)

REPO="$BASE/repo"
SRV="$BASE/server"
BACKUP="$BASE/last-good"
STATE="$BASE/.deployed_commit"
VERFILE="$BASE/.omp_version"
LOG="$BASE/update.log"
FORCE=0
[ "${1:-}" = "--force" ] && FORCE=1

mkdir -p "$BASE"
log() { echo "[$(date -u +%FT%TZ)] $*" | tee -a "$LOG"; }

# Only one updater at a time
exec 9>"$BASE/.lock"
flock -n 9 || exit 0

# ---------------------------------------------------------------------
install_server() {
    log "Installing open.mp $OMP_VERSION ..."
    local tmp; tmp="$(mktemp -d)"
    curl -fsSL -o "$tmp/omp.tar.gz" \
        "https://github.com/openmultiplayer/open.mp/releases/download/$OMP_VERSION/open.mp-linux-x86.tar.gz" || {
        log "ERROR: could not download open.mp $OMP_VERSION"; rm -rf "$tmp"; return 1; }
    tar -xzf "$tmp/omp.tar.gz" -C "$tmp" || { log "ERROR: bad archive"; rm -rf "$tmp"; return 1; }
    mkdir -p "$SRV"
    # Keep your config, database, bans, gamemodes and filterscripts; refresh the rest.
    (cd "$tmp/Server" && tar cf - --exclude=./config.json --exclude=./scriptfiles \
        --exclude=./gamemodes --exclude=./filterscripts --exclude=./bans.json .) | tar xf - -C "$SRV"
    mkdir -p "$SRV/scriptfiles" "$SRV/gamemodes" "$SRV/filterscripts"
    chmod +x "$SRV/omp-server" "$SRV/qawno/pawncc"
    echo "$OMP_VERSION" > "$VERFILE"
    rm -rf "$tmp"
}

sync_repo() {
    if [ ! -d "$REPO/.git" ]; then
        [ -n "$REPO_URL" ] || { log "ERROR: REPO_URL is not set"; return 1; }
        git clone --quiet --branch "$BRANCH" "$REPO_URL" "$REPO" || { log "ERROR: git clone failed"; return 1; }
    fi
    git -C "$REPO" fetch --quiet origin "$BRANCH" || { log "WARN: git fetch failed (offline?)"; return 1; }
    git -C "$REPO" reset --quiet --hard "origin/$BRANCH"
}

compile_all() {   # -> compiles into $OUT, returns non-zero on any error
    local kind f name rc=0
    for kind in gamemodes filterscripts; do
        for f in "$REPO"/server/$kind/*.pwn; do
            [ -e "$f" ] || continue
            name="$(basename "$f" .pwn)"
            if ! LD_LIBRARY_PATH="$SRV/qawno" "$SRV/qawno/pawncc" "$f" \
                    -i"$SRV/qawno/include" -i"$REPO/server/include" \
                    -o"$OUT/$kind/$name.amx" -d1 >"$OUT/$name.log" 2>&1; then
                log "COMPILE FAILED: $kind/$name.pwn"
                grep -E "error|fatal" "$OUT/$name.log" | head -20 | tee -a "$LOG"
                rc=1
            fi
        done
    done
    return $rc
}

healthy() {   # real SA-MP query ('i' packet); true if the server answers
    python3 - "$PORT" <<'PY'
import socket, struct, sys, time
port = int(sys.argv[1])
deadline = time.time() + 25
while time.time() < deadline:
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.settimeout(2)
        s.sendto(b'SAMP' + bytes([127, 0, 0, 1]) + struct.pack('<H', port) + b'i', ('127.0.0.1', port))
        s.recvfrom(4096); sys.exit(0)
    except Exception:
        time.sleep(1)
sys.exit(1)
PY
}

startup_errors() {   # any [Error] line the server printed since the restart
    tail -c +"$((LOGSIZE + 1))" "$BASE/server.log" 2>/dev/null | grep -F "[Error]" | head -5
}

scripts_exist() {   # every script named in config.json must have been compiled
    python3 - "$REPO/server/config.json" "$OUT" <<'PY'
import json, os, sys
cfg = json.load(open(sys.argv[1])); out = sys.argv[2]; missing = []
for kind, key in (("gamemodes", "main_scripts"), ("filterscripts", "side_scripts")):
    for entry in cfg.get("pawn", {}).get(key, []):
        name = entry.split()[0]
        if not os.path.exists(os.path.join(out, kind, name + ".amx")):
            missing.append(f"{kind}/{name}.pwn")
if missing:
    print("config.json lists scripts that do not exist in the repo: " + ", ".join(missing)); sys.exit(1)
PY
}

restart_server() {
    if [ "$NO_SYSTEMD" = "1" ]; then
        pkill -x omp-server 2>/dev/null; sleep 1
        ( exec 9>&-; cd "$SRV" && exec setsid nohup ./omp-server >>"$BASE/server.log" 2>&1 </dev/null ) &
    else
        sudo systemctl restart omp
    fi
}

# ---------------------------------------------------------------------
# 1. open.mp itself
if [ ! -x "$SRV/omp-server" ] || [ "$(cat "$VERFILE" 2>/dev/null)" != "$OMP_VERSION" ]; then
    install_server || exit 1
    FORCE=1
fi

# 2. your code
sync_repo || exit 1
COMMIT="$(git -C "$REPO" rev-parse HEAD)"
if [ "$FORCE" = "0" ] && [ "$(cat "$STATE" 2>/dev/null)" = "$COMMIT" ]; then
    exit 0   # nothing new
fi
log "New commit $COMMIT - building ..."

# 3. compile first (nothing live is touched yet)
OUT="$(mktemp -d)"; mkdir -p "$OUT/gamemodes" "$OUT/filterscripts"
if ! compile_all; then
    log "Update aborted: fix the compile errors and push again. Live server untouched."
    echo "$COMMIT" > "$STATE"; rm -rf "$OUT"; exit 1
fi
if ! python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$REPO/server/config.json" 2>>"$LOG"; then
    log "Update aborted: server/config.json is not valid JSON. Live server untouched."
    echo "$COMMIT" > "$STATE"; rm -rf "$OUT"; exit 1
fi
if ! MSG="$(scripts_exist)"; then
    log "Update aborted: $MSG Live server untouched."
    echo "$COMMIT" > "$STATE"; rm -rf "$OUT"; exit 1
fi

# 4. back up the current live version, then install the new one
rm -rf "$BACKUP"; mkdir -p "$BACKUP/gamemodes" "$BACKUP/filterscripts"
cp -f "$SRV"/gamemodes/*.amx "$BACKUP/gamemodes/" 2>/dev/null
cp -f "$SRV"/filterscripts/*.amx "$BACKUP/filterscripts/" 2>/dev/null
cp -f "$SRV/config.json" "$BACKUP/config.json" 2>/dev/null
cp -f "$OUT"/gamemodes/*.amx "$SRV/gamemodes/" 2>/dev/null
cp -f "$OUT"/filterscripts/*.amx "$SRV/filterscripts/" 2>/dev/null
cp -f "$REPO/server/config.json" "$SRV/config.json"
rm -rf "$OUT"

# 5. restart + health check, roll back if the server does not come up
LOGSIZE="$(stat -c %s "$BASE/server.log" 2>/dev/null || echo 0)"
restart_server
if healthy && [ -z "$(startup_errors)" ]; then
    log "OK: deployed $COMMIT and the server is answering."
    echo "$COMMIT" > "$STATE"
else
    ERRS="$(startup_errors)"
    [ -n "$ERRS" ] && { log "Server logged errors on startup:"; echo "$ERRS" | tee -a "$LOG"; }
    log "ERROR: update is unhealthy - ROLLING BACK to last good version."
    cp -f "$BACKUP"/gamemodes/*.amx "$SRV/gamemodes/" 2>/dev/null
    cp -f "$BACKUP"/filterscripts/*.amx "$SRV/filterscripts/" 2>/dev/null
    [ -f "$BACKUP/config.json" ] && cp -f "$BACKUP/config.json" "$SRV/config.json"
    LOGSIZE="$(stat -c %s "$BASE/server.log" 2>/dev/null || echo 0)"
    restart_server
    if healthy && [ -z "$(startup_errors)" ]; then
        log "Rolled back; the server is running the previous version."
    else
        log "CRITICAL: still unhealthy after rollback. Check $BASE/server.log"
    fi
    echo "$COMMIT" > "$STATE"   # do not retry this commit in a loop
    exit 1
fi
