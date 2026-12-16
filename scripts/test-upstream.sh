#!/usr/bin/env bash
# Offline tests. All repositories, web roots, and deployment paths are disposable.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
for script in install.sh update.sh dashboard-skin/*.sh scripts/*.sh; do bash -n "$script"; done
for script in install.sh update.sh; do
  grep -qx "TRMM_REPO='JustSuperHuman/tacticalrmm'" "$script"
  grep -qx "TRMM_BRANCH='remote-support'" "$script"
  grep -q '^bash /rmm/dashboard-skin/deploy.sh ' "$script"
done
if grep -Eq 'git (reset --hard|clean )' update.sh; then exit 1; fi
grep -q 'support/access.js' support-site.sh
grep -q 'jc-switch' api/tacticalrmm/support/static/support/access.js

# Exercise the actual skin against minified HTML, re-application and removal.
mkdir -p "$tmp/dist"
echo '<html><head><link href="stock.css"></head><body><script src="app.js"></script></body></html>' >"$tmp/index"
cp "$tmp/index" "$tmp/dist/index.html"
bash dashboard-skin/apply.sh "$tmp/dist"
cp "$tmp/dist/index.html" "$tmp/once"
bash dashboard-skin/apply.sh "$tmp/dist"
cmp "$tmp/once" "$tmp/dist/index.html"
cmp dashboard-skin/skin.css "$tmp/dist/skin/skin.css"
cmp dashboard-skin/mark.webp "$tmp/dist/skin/mark.webp"
test -s "$tmp/dist/skin/fonts/Geist-Variable.woff2"
grep -q '/skin/skin.css?v=' "$tmp/dist/index.html"
bash dashboard-skin/apply.sh --remove "$tmp/dist"
cmp "$tmp/index" "$tmp/dist/index.html"

# Run the deployment helper on local tarballs without sudo or network access.
mkdir -p "$tmp/bin" "$tmp/web/dist" "$tmp/site"
cp -r dashboard-skin "$tmp/site/"
ln -s "$root/api" "$tmp/site/api"
sed -i "s|^web=/var/www/rmm$|web=$tmp/web|" "$tmp/site/dashboard-skin/deploy.sh"
grep -qx "web=$tmp/web" "$tmp/site/dashboard-skin/deploy.sh"
printf '%s\n' '#!/bin/bash' '[[ "$1" == chown ]] || exec "$@"' >"$tmp/bin/sudo"
printf '%s\n' '#!/bin/bash' 'cp "$2" "$4"' >"$tmp/bin/wget"
chmod +x "$tmp/bin/"*
echo previous >"$tmp/web/dist/index.html"
deploy() {
  tar czf "$tmp/web.tar.gz" -C "$tmp" dist
  PATH="$tmp/bin:$PATH" bash "$tmp/site/dashboard-skin/deploy.sh" "$tmp/web.tar.gz" api.example.com
}
deploy
grep -qx previous "$tmp/web/dist.previous/index.html"
cmp "$tmp/once" "$tmp/web/dist/index.html"
grep -q 'https://api.example.com' "$tmp/web/dist/env-config.js"
echo '<html><body>incompatible</body></html>' >"$tmp/dist/index.html"
if deploy; then echo "Invalid build accepted" >&2; exit 1; fi
cmp "$tmp/once" "$tmp/web/dist/index.html"

# Model a patch with no product version bump and an independent develop commit.
export GIT_AUTHOR_NAME=CI GIT_COMMITTER_NAME=CI
export GIT_AUTHOR_EMAIL=ci@example.org GIT_COMMITTER_EMAIL=ci@example.org
repo="$tmp/repo"
git init -q -b remote-support "$repo"
cd "$repo"
mkdir -p api/tacticalrmm/{tacticalrmm,support/static/support}
cp "$root/api/tacticalrmm/tacticalrmm/settings.py" api/tacticalrmm/tacticalrmm/
cp "$root/api/tacticalrmm/support/static/support/access.js" api/tacticalrmm/support/static/support/
cp -r "$root/dashboard-skin" .
sed "s|/rmm|$repo|g" "$root/update.sh" >update.sh
grep -q "^cd $repo " update.sh
git add .
git commit -qm base
git remote add origin "$repo"
git remote add upstream "$repo"
git switch -qc master
echo patch >changes
git add changes
git commit -qm hotfix
git switch -qc develop
echo future >>changes
git commit -qam future
git switch -q remote-support
sha=$(git rev-parse master)
bash update.sh --check --target "$sha" | grep -q 'Preflight passed'
test ! -f changes
echo local >>update.sh
if bash update.sh --check --target "$sha" 2>"$tmp/error"; then exit 1; fi
grep -q 'local changes' "$tmp/error"
sync="$root/scripts/sync-upstream.sh"
if bash "$sync"; then echo "Missed hotfix" >&2; exit 1; fi
bash "$sync" --prepare "$tmp/merge"
grep -qx patch "$tmp/merge/changes"
test ! -f changes
grep -qx local update.sh
git -C "$tmp/merge" commit -qm 'merge hotfix'
merged=$(git -C "$tmp/merge" rev-parse HEAD)
bash "$sync" --base "$merged"
if bash "$sync" --base "$merged" --develop; then echo "Missed development commit" >&2; exit 1; fi
echo "Upstream and dashboard tests passed."
