#!/usr/bin/env bash
# Install a complete, styled dashboard on the same filesystem as the live build.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
url="${1:?Missing dashboard URL}"
api="${2:?Missing API domain}"
web=/var/www/rmm
sudo mkdir -p "$web"
stage=$(sudo mktemp -d "$web/.dashboard.XXXXXXXX")
trap 'sudo rm -rf -- "$stage"' EXIT
sudo chown "$(id -u):$(id -g)" "$stage"
wget -q "$url" -O "$stage/web.tar.gz"
tar -xzf "$stage/web.tar.gz" -C "$stage"
[[ -d "$stage/dist" && ! -L "$stage/dist" && -s "$stage/dist/index.html" ]]
printf 'window._env_ = {PROD_URL: "https://%s"}\n' "$api" >"$stage/dist/env-config.js"
bash "$here/apply.sh" "$stage/dist"
sudo chown -R www-data:www-data "$stage/dist"

# Keep the previous build for rollback. Never delete the live copy on a bad download.
if [[ -d "$web/dist" ]]; then
  if [[ -d "$web/dist.previous" ]]; then
    sudo mv -T "$web/dist.previous" "$stage/old"
  fi
  sudo mv -T "$web/dist" "$web/dist.previous"
fi
if ! sudo mv -T "$stage/dist" "$web/dist"; then
  if [[ -d "$web/dist.previous" ]]; then
    sudo mv -T "$web/dist.previous" "$web/dist"
  fi
  exit 1
fi

# Some deployments also carry the guest viewer theme.
if [[ -f "$here/../mesh-skin/apply.sh" ]]; then
  bash "$here/../mesh-skin/apply.sh" /meshcentral
fi
