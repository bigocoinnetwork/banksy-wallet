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
set -euo pipefail

DATA="${BANKSY_DATA_DIR:-${RAILWAY_VOLUME_MOUNT_PATH:-/data}}"
REPO="${BANKSY_REPO:-bigocoinnetwork/banksy-wallet}"
SITE="${BANKSY_SITE:-https://bigocoinnetwork.github.io}"
NETWORK="${BANKSY_NETWORK:-testnet}"
ASSET=banksy-linux-x64.tar.gz

case "$NETWORK" in
  testnet) NETFLAG=(--testnet); P2P=31080; RPC=31081; RRPC=31089 ;;
  mainnet) NETFLAG=();          P2P=21080; RPC=21081; RRPC=21089 ;;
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

  log "installing the libraries banksyd needs"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  xargs -a "$pkgs" apt-get install -y -qq --no-install-recommends >/dev/null
  # Keep a copy of every library on the volume (the C library itself comes
  # with the image), so the next start of a fresh container skips apt.
  ldd "$DIR/banksyd" | awk '$3 ~ /^\// {print $3}' | while read -r lib; do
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

log "starting banksyd $tag ($NETWORK): web address -> port $RRPC, peers -> port $P2P"
# The host's proxy sends every visitor and peer from its own few addresses, so
# allow many peers per address and never ban an address for bad RPC calls.
exec env LD_LIBRARY_PATH="$DIR/lib" "$DIR/banksyd" "${NETFLAG[@]}" --non-interactive \
  --data-dir "$DATA/chain" --log-file "$DATA/banksyd.log" --max-log-file-size 5000000 --max-log-files 1 \
  --p2p-bind-ip 0.0.0.0 --p2p-bind-port "$P2P" --no-igd --max-connections-per-ip 64 \
  --rpc-bind-ip 127.0.0.1 --rpc-bind-port "$RPC" \
  --rpc-restricted-bind-ip 0.0.0.0 --rpc-restricted-bind-port "$RRPC" --disable-rpc-ban \
  --rpc-access-control-origins "$SITE"
