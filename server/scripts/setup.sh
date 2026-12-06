#!/usr/bin/env bash
# =====================================================================
#  Crossplay Roam - one-time server setup
#  For a fresh Ubuntu 22.04 / 24.04 x86_64 VM (Oracle Cloud "AMD" shape).
#
#  Run as root:
#     curl -fsSL https://raw.githubusercontent.com/YOU/REPO/main/scripts/setup.sh \
#       | sudo REPO_URL=https://github.com/YOU/REPO.git bash
#
#  What it does: installs 32-bit libs (open.mp is a 32-bit program), makes an
#  unprivileged "omp" user, installs open.mp + your gamemode, opens UDP 7777,
#  runs the server as a service (auto-restart) and checks GitHub every 2 min.
# =====================================================================
set -euo pipefail
[ "$(id -u)" = "0" ] || { echo "Run as root (sudo)."; exit 1; }
: "${REPO_URL:?Set REPO_URL=https://github.com/YOU/REPO.git}"
BRANCH="${BRANCH:-main}"
PORT="${OMP_PORT:-7777}"
BASE=/opt/omp

export DEBIAN_FRONTEND=noninteractive
dpkg --add-architecture i386
apt-get update -qq
apt-get install -y -qq git curl python3 ca-certificates iptables iptables-persistent netfilter-persistent \
    libc6:i386 libstdc++6:i386 libatomic1:i386 zlib1g:i386
apt-get install -y -qq libssl3t64:i386 2>/dev/null || apt-get install -y -qq libssl3:i386

id omp >/dev/null 2>&1 || useradd --system --create-home --shell /usr/sbin/nologin omp
mkdir -p "$BASE" && touch "$BASE/server.log" && chown -R omp:omp "$BASE"

cat > "$BASE/env" <<ENV
REPO_URL=$REPO_URL
BRANCH=$BRANCH
OMP_PORT=$PORT
ENV
chown omp:omp "$BASE/env"

cat > /etc/systemd/system/omp.service <<UNIT
[Unit]
Description=open.mp server (Crossplay Roam)
After=network-online.target
Wants=network-online.target

[Service]
User=omp
WorkingDirectory=$BASE/server
ExecStart=$BASE/server/omp-server
Restart=always
RestartSec=5
StandardOutput=append:$BASE/server.log
StandardError=append:$BASE/server.log

[Install]
WantedBy=multi-user.target
UNIT

cat > /etc/systemd/system/omp-update.service <<UNIT
[Unit]
Description=Pull, compile and deploy the latest Crossplay Roam code
After=network-online.target

[Service]
Type=oneshot
User=omp
EnvironmentFile=$BASE/env
ExecStart=$BASE/repo/scripts/update.sh
UNIT

cat > /etc/systemd/system/omp-update.timer <<UNIT
[Unit]
Description=Check GitHub for new Crossplay Roam code every 2 minutes

[Timer]
OnBootSec=2min
OnUnitActiveSec=2min
AccuracySec=10s

[Install]
WantedBy=timers.target
UNIT

# the updater (user omp) may restart ONLY the game service
echo 'omp ALL=(root) NOPASSWD: /usr/bin/systemctl restart omp' > /etc/sudoers.d/omp-restart
chmod 440 /etc/sudoers.d/omp-restart

cat > /etc/logrotate.d/omp <<LR
$BASE/server.log {
    weekly
    rotate 4
    copytruncate
    missingok
    notifempty
    compress
}
LR

# Firewall: Oracle Ubuntu images ship iptables rules that block everything else
iptables -C INPUT -p udp --dport "$PORT" -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -p udp --dport "$PORT" -j ACCEPT
netfilter-persistent save >/dev/null 2>&1 || true
command -v ufw >/dev/null && ufw status | grep -q active && ufw allow "$PORT"/udp || true

# First deploy (installs open.mp, clones your repo, compiles, starts the server)
systemctl daemon-reload
set -a; . "$BASE/env"; set +a
sudo -E -u omp OMP_NO_SYSTEMD=1 bash -c '
  mkdir -p /opt/omp
  git clone --quiet --branch "$BRANCH" "$REPO_URL" /opt/omp/repo
' 
sudo -E -u omp env OMP_NO_SYSTEMD=1 bash "$BASE/repo/scripts/update.sh" --force || true
pkill -x omp-server 2>/dev/null || true     # first deploy ran it by hand; hand over to systemd
systemctl enable --now omp omp-update.timer

IP="$(curl -fsS https://api.ipify.org 2>/dev/null || echo '<your-public-ip>')"
echo
echo "=============================================================="
echo " Done. Server address to type in your SA-MP launcher:  $IP:$PORT"
echo " Remember: also open UDP $PORT in the Oracle Cloud security list."
echo " Logs:  tail -f $BASE/server.log     Updates: $BASE/update.log"
echo "=============================================================="
