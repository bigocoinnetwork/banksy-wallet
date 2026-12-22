#!/bin/bash
# Banksy public node for a container host (Railway, or any host that runs a
# Docker image with a persistent volume). Testnet by default.
#
# Image:          buildpack-deps:noble-curl   (Ubuntu 24.04 with curl)
# Volume:         mounted at /data (Railway sets RAILWAY_VOLUME_MOUNT_PATH)
# Start command:
#   /bin/bash -c "curl -fsSL --retry 5 -o /tmp/banksy-start.sh https://raw.githubusercontent.com/bigocoinnetwork/banksy-wallet/main/node/container-start.sh && exec bash /tmp/banksy-start.sh"
# Ports:          31089 = HTTPS web address for the web wallet (restricted RPC)
#                 31080 = TCP proxy, for the Windows app to connect as a peer
#                 (mainnet: 21089 and 21080; with the BNY sale on, the web
#                 address goes to 21090 / 31090, which also serves the node)
#
# The first start downloads banksyd from the newest public release and keeps it,
# with the libraries it needs, on the volume. Later starts reuse that copy and
# only install again when a newer release exists. The node never mines.
#
# Settings (environment variables, all optional):
#   BANKSY_NETWORK   testnet (default) or mainnet
#   BANKSY_SITE      website allowed to call the node from the browser
#                    (default https://bigocoinnetwork.github.io)
#   BANKSY_REPO      GitHub repository with the releases
#                    (default bigocoinnetwork/banksy-wallet)
#   BANKSY_DATA_DIR  where to keep everything (default: the volume, else /data)
#
# The BNY sale (sale/ in the repository) also runs here when SALE_RECIPIENT is
# set: the project's Solana wallet address that receives the EURC. It sends
# BNY from its own sale wallet, which is made on the volume at the first start
# (its address is printed in the log: send it only the BNY that are on sale).
#   SALE_RECIPIENT       Solana address that receives the payments (switches the sale on)
#   SALE_CAP_EUR         most EUR taken in any 365 days (default 990000)
#   SALE_MAX_BNY         most BNY in one order (default 10000)
#   SALE_SOLANA_RPC      Solana RPC (default https://api.mainnet-beta.solana.com)
#   SALE_WALLET_SEED     optional: the 25 seed words of an existing wallet to use
#                        as the sale wallet, instead of a new one
# Other SALE_* settings are passed on as they are (see sale/main.go).
set -euo pipefail

DATA="${BANKSY_DATA_DIR:-${RAILWAY_VOLUME_MOUNT_PATH:-/data}}"
REPO="${BANKSY_REPO:-bigocoinnetwork/banksy-wallet}"
SITE="${BANKSY_SITE:-https://bigocoinnetwork.github.io}"
NETWORK="${BANKSY_NETWORK:-testnet}"
ASSET=banksy-linux-x64.tar.gz

case "$NETWORK" in
  testnet) NETFLAG=(--testnet); P2P=31080; RPC=31081; RRPC=31089; SALEPORT=31090; WRPC=31095 ;;
  mainnet) NETFLAG=();          P2P=21080; RPC=21081; RRPC=21089; SALEPORT=21090; WRPC=21095 ;;
  *) echo "BANKSY_NETWORK must be testnet or mainnet, not '$NETWORK'" >&2; exit 1 ;;
esac

log() { echo "[banksy] $*"; }

[ "$(uname -m)" = x86_64 ] || { echo "banksyd is built for x86-64, this host is $(uname -m)" >&2; exit 1; }
APP="$DATA/app"
mkdir -p "$APP" "$DATA/chain"

# Newest release, read from the redirect of /releases/latest (no API rate limit).
# If GitHub cannot be reached, the copy already on the volume is used.
tag="$(curl -fsSI --retry 3 --max-time 30 "https://github.com/$REPO/releases/latest" 2>/dev/null \
  | tr -d '\r' | awk 'tolower($1) == "location:" {n = split($2, a, "/"); t = a[n]} END {print t}')" || tag=""
case "$tag" in v[0-9]*) ;; *) tag="$(cat "$APP/current" 2>/dev/null || true)" ;; esac
[ -n "$tag" ] || { echo "cannot find a Banksy release at https://github.com/$REPO/releases" >&2; exit 1; }
DIR="$APP/$tag"

if [ ! -f "$DIR/.ready" ]; then
  log "installing banksyd $tag from $REPO"
  rm -rf "$DIR"
  mkdir -p "$DIR/lib"
  tmp="$(mktemp -d)"
  curl -fsSL --retry 5 -o "$tmp/$ASSET" "https://github.com/$REPO/releases/download/$tag/$ASSET"
  tar -xzf "$tmp/$ASSET" -C "$tmp"
  bin="$(find "$tmp" -type f -name banksyd | head -n 1)"
  pkgs="$(find "$tmp" -type f -name 'ubuntu-24.04-packages.txt' | head -n 1)"
  [ -n "$bin" ] && [ -n "$pkgs" ] || { echo "$ASSET has no banksyd or package list" >&2; exit 1; }
  install -m 755 "$bin" "$DIR/banksyd"
  # The sale's programs (in releases from v0.1.11 on).
  for p in banksy-wallet-rpc banksy-sale; do
    f="$(find "$tmp" -type f -name "$p" | head -n 1)"
    if [ -n "$f" ]; then install -m 755 "$f" "$DIR/$p"; fi
  done

  log "installing the libraries banksyd needs"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  xargs -a "$pkgs" apt-get install -y -qq --no-install-recommends >/dev/null
  # Keep a copy of every library on the volume (the C library itself comes
  # with the image), so the next start of a fresh container skips apt.
  for b in "$DIR/banksyd" "$DIR/banksy-wallet-rpc"; do if [ -f "$b" ]; then ldd "$b"; fi; done | awk '$3 ~ /^\// {print $3}' | sort -u | while read -r lib; do
    case "${lib##*/}" in
      libc.so.*|libm.so.*|libresolv.so.*|libpthread.so.*|libdl.so.*|librt.so.*|ld-linux*) ;;
      *) cp -L "$lib" "$DIR/lib/" ;;
    esac
  done
  LD_LIBRARY_PATH="$DIR/lib" "$DIR/banksyd" --version
  rm -rf "$tmp"
  touch "$DIR/.ready"
  echo "$tag" > "$APP/current"
  # Older versions are no longer needed.
  find "$APP" -mindepth 1 -maxdepth 1 -type d ! -name "$tag" -exec rm -rf {} +
fi

# The host's proxy sends every visitor and peer from its own few addresses, so
# allow many peers per address and never ban an address for bad RPC calls.
NODE=(env LD_LIBRARY_PATH="$DIR/lib" "$DIR/banksyd" "${NETFLAG[@]}" --non-interactive
  --data-dir "$DATA/chain" --log-file "$DATA/banksyd.log" --max-log-file-size 5000000 --max-log-files 1
  --p2p-bind-ip 0.0.0.0 --p2p-bind-port "$P2P" --no-igd --max-connections-per-ip 64
  --rpc-bind-ip 127.0.0.1 --rpc-bind-port "$RPC"
  --rpc-restricted-bind-ip 0.0.0.0 --rpc-restricted-bind-port "$RRPC" --disable-rpc-ban
  --rpc-access-control-origins "$SITE")

if [ -z "${SALE_RECIPIENT:-}" ]; then
  log "starting banksyd $tag ($NETWORK): web address -> port $RRPC, peers -> port $P2P"
  exec "${NODE[@]}"
fi
if [ ! -x "$DIR/banksy-sale" ] || [ ! -x "$DIR/banksy-wallet-rpc" ]; then
  log "SALE_RECIPIENT is set, but release $tag has no banksy-sale: starting the node only"
  exec "${NODE[@]}"
fi

# ---------------------------------------------------------------- node + sale
log "starting banksyd $tag ($NETWORK) and the BNY sale: web address -> port $SALEPORT, peers -> port $P2P"
pids=()
stop() { kill -TERM "${pids[@]}" 2>/dev/null || true; wait || true; }
trap 'stop; exit 0' TERM INT
"${NODE[@]}" & pids+=($!)
for i in $(seq 1 120); do curl -fsS "http://127.0.0.1:$RPC/get_info" >/dev/null 2>&1 && break; sleep 2; done

SD="$DATA/sale"
mkdir -p "$SD/wallet" && chmod 700 "$SD"
# The sale wallet's password is made once and kept on the volume, next to the wallet.
[ -s "$SD/wallet-password" ] || (umask 077; head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 32 > "$SD/wallet-password")
PASS="$(cat "$SD/wallet-password")"
env LD_LIBRARY_PATH="$DIR/lib" "$DIR/banksy-wallet-rpc" "${NETFLAG[@]}" --non-interactive \
  --daemon-address "127.0.0.1:$RPC" --trusted-daemon --wallet-dir "$SD/wallet" \
  --rpc-bind-ip 127.0.0.1 --rpc-bind-port "$WRPC" --rpc-login "sale:$PASS" \
  --log-file "$SD/wallet-rpc.log" --max-log-file-size 2000000 --max-log-files 1 & pids+=($!)
wallet() { curl -sS --digest -u "sale:$PASS" "http://127.0.0.1:$WRPC/json_rpc" -d "{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"$1\",\"params\":$2}"; }
for i in $(seq 1 60); do wallet get_version '{}' >/dev/null 2>&1 && break; sleep 1; done
if ! wallet open_wallet "{\"filename\":\"sale\",\"password\":\"$PASS\"}" | grep -q '"result"'; then
  if [ -e "$SD/wallet/sale" ]; then
    echo "the sale wallet exists but does not open" >&2; stop; exit 1
  fi
  seed="$(echo "${SALE_WALLET_SEED:-}" | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//')"
  if [ -n "$seed" ]; then
    echo "$seed" | grep -Eq '^[a-z]+( [a-z]+){24}$' || { echo "SALE_WALLET_SEED must be 25 lowercase words" >&2; stop; exit 1; }
    log "making the sale wallet from SALE_WALLET_SEED"
    wallet restore_deterministic_wallet "{\"filename\":\"sale\",\"password\":\"$PASS\",\"seed\":\"$seed\",\"restore_height\":0,\"language\":\"English\"}" | grep -q '"result"' \
      || { echo "could not make the sale wallet from SALE_WALLET_SEED" >&2; stop; exit 1; }
  else
    log "making a new sale wallet"
    wallet create_wallet "{\"filename\":\"sale\",\"password\":\"$PASS\",\"language\":\"English\"}" | grep -q '"result"' \
      || { echo "could not make the sale wallet" >&2; stop; exit 1; }
  fi
fi
addr="$(wallet get_address '{"account_index":0}' | grep -o '"address": *"[^"]*"' | head -n 1 | sed 's/.*"\([^"]*\)"$/\1/' || true)"
log "sale wallet address (send the BNY for sale here): $addr"

env SALE_LISTEN="0.0.0.0:$SALEPORT" SALE_PUBLIC_URL="${SALE_PUBLIC_URL:-https://${RAILWAY_PUBLIC_DOMAIN:-localhost}}" \
  SALE_WALLET_RPC="http://127.0.0.1:$WRPC" SALE_WALLET_LOGIN="sale:$PASS" SALE_DATA_DIR="$SD/orders" \
  SALE_NODE_URL="http://127.0.0.1:$RRPC" SALE_WALLET_SEED= "$DIR/banksy-sale" & pids+=($!)

# If one program stops, stop the others: the host then starts the container again.
set +e
wait -n "${pids[@]}"
code=$?
log "a program stopped (exit $code): stopping the others"
stop
exit 1
