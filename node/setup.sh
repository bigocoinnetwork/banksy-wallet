#!/usr/bin/env bash
# Sets up a public Banksy node for the web wallet on a fresh Ubuntu 24.04 server.
#
# What it installs:
#   - banksyd from the newest public release (banksy-linux-x64.tar.gz), as a
#     systemd service that starts on boot and restarts if it stops
#   - Caddy as an HTTPS front: it gets a free Let's Encrypt certificate for
#     your node address and passes requests to the node's RESTRICTED RPC
#     (read-only chain data and sending finished transactions; no wallet,
#     no mining control, no admin calls)
#   - a firewall (ufw) that opens only SSH, HTTP, HTTPS and the Banksy P2P port
#
# Run as root:
#   bash setup.sh --domain node.example.com --site https://wallet.example.com \
#                 [--network testnet|mainnet] [--repo OWNER/NAME] [--token GITHUB_TOKEN] [--mine-to ADDRESS]
#
#   --domain   the node's own address. Its DNS A record must point to this server.
#              "auto" uses a free name that always points to this server's IPv4
#              address (203-0-113-5.sslip.io for 203.0.113.5): no domain needed.
#   --site     the web wallet's address. Only pages from it may use the node.
#              Repeat it for more than one site.
#   --network  testnet (default) or mainnet. Mainnet only after the public launch.
#   --repo     where to download banksyd from: the public releases of
#              bigocoinnetwork/banksy-wallet (default), or bigocoinnetwork/banksy
#              with --token.
#   --token    a GitHub token that can read --repo, only for a private repository
#              (fine-grained, Contents: Read-only).
#   --mine-to  also mine on this server, rewards to this Banksy address (1 thread).
#              Only where the hosting company allows mining in writing.
#
# Running it again updates banksyd to the newest release and keeps the chain.

set -euo pipefail

REPO=bigocoinnetwork/banksy-wallet
ASSET=banksy-linux-x64.tar.gz
DOMAIN=""
SITES=()
NETWORK=testnet
TOKEN="${GITHUB_TOKEN:-}"
MINE_TO=""

die() { echo "ERROR: $*" >&2; exit 1; }
step() { printf '\n== %s\n' "$*"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --domain) DOMAIN="${2:-}"; shift 2 ;;
    --site) SITES+=("${2:-}"); shift 2 ;;
    --network) NETWORK="${2:-}"; shift 2 ;;
    --repo) REPO="${2:-}"; shift 2 ;;
    --token) TOKEN="${2:-}"; shift 2 ;;
    --mine-to) MINE_TO="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,34p' "$0"; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done

[ "$(id -u)" = 0 ] || die "run as root (for example: sudo bash setup.sh ...)"
. /etc/os-release
[ "${ID:-}" = ubuntu ] && [ "${VERSION_ID:-}" = 24.04 ] || die "this script is for Ubuntu 24.04 (found ${PRETTY_NAME:-unknown})"
[ "$(uname -m)" = x86_64 ] || die "banksyd is built for x86-64 (AMD or Intel) servers, this one is $(uname -m). On Oracle Cloud choose the shape VM.Standard.E2.1.Micro"
[ "$DOMAIN" = auto ] || [[ "$DOMAIN" =~ ^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || die "give the node's address with --domain, for example --domain node.example.com, or --domain auto"
[[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "--repo must look like owner/name"
[ ${#SITES[@]} -gt 0 ] || die "give the web wallet's address with --site, for example --site https://wallet.example.com"
for s in "${SITES[@]}"; do
  [[ "$s" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?$ ]] || die "--site must look like https://wallet.example.com (no path, no slash at the end): $s"
done
case "$NETWORK" in
  testnet) P2P=31080; RPC=31081; RRPC=31089; NETFLAG=(--testnet); PREFIX=Tb ;;
  mainnet) P2P=21080; RPC=21081; RRPC=21089; NETFLAG=(); PREFIX=bn ;;
  *) die "--network must be testnet or mainnet" ;;
esac
if [ -n "$MINE_TO" ]; then
  [[ "$MINE_TO" == "$PREFIX"* ]] || die "--mine-to must be a $NETWORK address (it starts with $PREFIX)"
fi

step "system packages"
export DEBIAN_FRONTEND=noninteractive
# a new server often runs its first automatic updates now: wait for them
echo 'DPkg::Lock::Timeout "900";' > /etc/apt/apt.conf.d/80banksy-wait-for-lock
apt-get update -q
apt-get install -y -q curl ca-certificates python3 ufw gnupg debian-keyring debian-archive-keyring apt-transport-https dnsutils

MYIP="$(curl -4 -fsS --retry 3 https://api.ipify.org || true)"
if [ "$DOMAIN" = auto ]; then
  [[ "$MYIP" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "could not find this server's public IPv4 address for --domain auto"
  DOMAIN="${MYIP//./-}.sslip.io"
  echo "node address: $DOMAIN (sslip.io: the name holds the IP address, nothing to set up)"
fi

step "check that $DOMAIN points to this server"
DNSIP="$(dig +short A "$DOMAIN" | tail -1 || true)"
echo "this server: ${MYIP:-unknown}   $DOMAIN: ${DNSIP:-no A record}"
if [ -z "$DNSIP" ] || [ "$DNSIP" != "$MYIP" ]; then
  echo "WARNING: $DOMAIN does not point to this server yet. HTTPS starts working a few minutes after it does."
fi

step "swap (helps small servers)"
if [ "$(swapon --noheadings | wc -l)" = 0 ] && [ "$(awk '/MemTotal/ {print $2}' /proc/meminfo)" -lt 4000000 ]; then
  fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
  echo "added 2 GB swap"
else
  echo "not needed"
fi

step "download banksyd (newest release of $REPO)"
AUTH=()
[ -n "$TOKEN" ] && AUTH=(-H "Authorization: Bearer $TOKEN")
REL="$(curl -fsSL "${AUTH[@]}" -H 'Accept: application/vnd.github+json' "https://api.github.com/repos/$REPO/releases/latest")" ||
  die "could not read the releases. While the repository is private, pass --token (a GitHub token that can read $REPO)."
read -r TAG ASSET_URL < <(printf '%s' "$REL" | python3 -c '
import json, sys
r = json.load(sys.stdin)
a = [x for x in r.get("assets", []) if x["name"] == sys.argv[1]]
print(r.get("tag_name", ""), a[0]["url"] if a else "")' "$ASSET")
[ -n "$ASSET_URL" ] || die "release $TAG has no $ASSET yet. Run the 'windows' workflow once (it builds both), then run this again."
DEST="/opt/banksy/$TAG"
if [ ! -x "$DEST/banksyd" ]; then
  TMP="$(mktemp -d)"
  curl -fL --retry 4 "${AUTH[@]}" -H 'Accept: application/octet-stream' -o "$TMP/$ASSET" "$ASSET_URL"
  mkdir -p "$DEST"
  tar -xzf "$TMP/$ASSET" -C "$DEST" --strip-components=1
  rm -rf "$TMP"
fi
ln -sfn "$DEST" /opt/banksy/current
echo "installed $TAG in $DEST"

step "libraries banksyd needs"
xargs -a /opt/banksy/current/ubuntu-24.04-packages.txt apt-get install -y -q
/opt/banksy/current/banksyd --version

step "service user and folders"
id banksy >/dev/null 2>&1 || useradd --system --home /var/lib/banksy --shell /usr/sbin/nologin banksy
install -d -o banksy -g banksy -m 750 /var/lib/banksy /var/log/banksy

step "banksyd service ($NETWORK)"
ORIGINS="$(IFS=,; echo "${SITES[*]}")"
MINE=()
[ -n "$MINE_TO" ] && MINE=(--start-mining "$MINE_TO" --mining-threads 1)
cat > /etc/systemd/system/banksyd.service <<EOF
[Unit]
Description=Banksy node ($NETWORK)
After=network-online.target
Wants=network-online.target

[Service]
User=banksy
Group=banksy
ExecStart=/opt/banksy/current/banksyd ${NETFLAG[*]} --non-interactive \\
  --data-dir /var/lib/banksy --log-file /var/log/banksy/banksyd.log --max-log-file-size 50000000 --max-log-files 5 \\
  --p2p-bind-ip 0.0.0.0 --p2p-bind-port $P2P --no-igd \\
  --rpc-bind-ip 127.0.0.1 --rpc-bind-port $RPC \\
  --rpc-restricted-bind-ip 127.0.0.1 --rpc-restricted-bind-port $RRPC \\
  --rpc-access-control-origins $ORIGINS ${MINE[*]}
Restart=always
RestartSec=10
TimeoutStopSec=120
LimitNOFILE=16384
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=/var/lib/banksy /var/log/banksy

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable banksyd >/dev/null
systemctl restart banksyd

step "Caddy (HTTPS for $DOMAIN)"
if ! command -v caddy >/dev/null; then
  curl -fsSL 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -fsSL 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' > /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -q
  apt-get install -y -q caddy
fi
cat > /etc/caddy/Caddyfile <<EOF
# Banksy node for the web wallet: HTTPS in front of the restricted RPC.
$DOMAIN {
	reverse_proxy 127.0.0.1:$RRPC
	header -Server
}
EOF
systemctl enable caddy >/dev/null
systemctl reload caddy || systemctl restart caddy

step "firewall"
if [ -f /etc/iptables/rules.v4 ] && grep -q -- '-j REJECT' /etc/iptables/rules.v4; then
  # Oracle Cloud's Ubuntu images come with iptables rules that refuse everything
  # but SSH, and ufw's rules would come after them: open the ports in those rules.
  for p in 80 443 "$P2P"; do
    if ! iptables -C INPUT -p tcp -m state --state NEW --dport "$p" -j ACCEPT 2>/dev/null; then
      n="$(iptables -L INPUT --line-numbers -n | awk '$2 == "REJECT" {print $1; exit}')"
      iptables -I INPUT "${n:-1}" -p tcp -m state --state NEW --dport "$p" -j ACCEPT
    fi
  done
  netfilter-persistent save >/dev/null 2>&1 || iptables-save > /etc/iptables/rules.v4
  iptables -L INPUT -n --line-numbers | sed -n '1,14p'
  echo "opened TCP 80, 443 and $P2P here. Your provider's firewall must allow them too"
  echo "(Oracle Cloud: the subnet's security list, see the README)."
else
  ufw allow OpenSSH >/dev/null
  ufw allow 80/tcp >/dev/null
  ufw allow 443/tcp >/dev/null
  ufw allow "$P2P/tcp" >/dev/null
  ufw --force enable >/dev/null
  ufw status | sed -n '1,12p'
fi

step "check"
for _ in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:$RRPC/get_info" >/dev/null 2>&1; then break; fi
  sleep 2
done
curl -fsS "http://127.0.0.1:$RRPC/get_info" | python3 -c 'import json,sys; j=json.load(sys.stdin); print("node:", j["status"], j["nettype"], "height", j["height"])' ||
  echo "the node is still starting; see: journalctl -u banksyd -n 50"
if curl -fsS --max-time 20 "https://$DOMAIN/get_info" >/dev/null 2>&1; then
  echo "HTTPS works: https://$DOMAIN/get_info"
else
  echo "HTTPS is not ready yet. It works once $DOMAIN points to ${MYIP:-this server} and ports 80 and 443 are open"
  echo "(also in your hosting provider's firewall, if it has one). Caddy retries by itself."
fi

cat <<EOF

Done.
  Node address for the web wallet:  https://$DOMAIN
  Network:                          $NETWORK
  P2P port (open):                  $P2P  (other Banksy nodes and the Windows app can add ${MYIP:-SERVER-IP}:$P2P as a peer)
  Allowed web wallet sites:         $ORIGINS

Useful commands:
  systemctl status banksyd           is the node running
  journalctl -u banksyd -n 50        recent node messages
  tail -f /var/log/banksy/banksyd.log
  systemctl status caddy             HTTPS front
EOF
