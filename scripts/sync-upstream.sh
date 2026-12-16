#!/usr/bin/env bash
# Audit both upstream lines. Optionally stage a merge in a disposable worktree.
set -euo pipefail
root=$(git rev-parse --show-toplevel)
cd "$root"
base=origin/remote-support
line=master
worktree=''
while (( $# )); do
  case "$1" in
    --base) base=${2:?provide a base revision}; shift ;;
    --develop) line=develop ;;
    --prepare) worktree=${2:?provide a new path}; shift ;;
    *) echo 'Usage: bash scripts/sync-upstream.sh [--base REF] [--develop] [--prepare PATH]' >&2; exit 2 ;;
  esac
  shift
done

git fetch --no-tags origin refs/heads/remote-support:refs/remotes/origin/remote-support
git fetch --no-tags upstream refs/heads/master:refs/remotes/upstream/master \
  refs/heads/develop:refs/remotes/upstream/develop
start=$(git rev-parse --verify --end-of-options "$base^{commit}")
echo "Checking $base at $start"
for ref in origin/remote-support upstream/master upstream/develop; do
  count=$(git rev-list --count "$start..$ref")
  echo "$ref $(git rev-parse --short "$ref")  $count missing"
  if (( count )); then
    git log -8 --oneline "$start..$ref"
  fi
done

target=$(git rev-parse "upstream/$line")
# Always include master hotfixes, even when develop lags behind.
tips=(origin/remote-support upstream/master)
if [[ "$line" == develop ]]; then tips+=(upstream/develop); fi
pending=()
for ref in "${tips[@]}"; do
  sha=$(git rev-parse "$ref")
  if ! git merge-base --is-ancestor "$sha" "$start"; then pending+=("$sha"); fi
done
if (( ! ${#pending[@]} )); then
  echo "All requested commits are present."
  exit 0
fi
for sha in "${pending[@]}"; do
  common=$(git merge-base "$start" "$sha")
  echo "Files changed on both sides since $common"
  comm -12 <(git diff --name-only "$common" "$start" | sort) \
           <(git diff --name-only "$common" "$sha" | sort)
  git diff "$common" "$sha" -- api/tacticalrmm/tacticalrmm/settings.py |
    grep -E '^[-+](TRMM_VERSION|WEB_VERSION|MESH_VER|LATEST_AGENT_VER|PIP_VER) =' || true
done
if [[ -z "$worktree" ]]; then
  echo "Run again with --prepare PATH to stage a merge."
  exit 1
fi

# A single merge keeps review and conflict resolution in the new checkout.
# If the public fork has advanced independently, integrate that line first.
for sha in "${pending[@]}"; do
  if ! git merge-base --is-ancestor "$sha" "$target"; then
    target=$sha
    echo "Integrating $target first. Run the audit again after committing."
    break
  fi
done
git -c core.autocrlf=false worktree add --detach "$worktree" "$start"
echo "Review the merge in $worktree. The original checkout is untouched."
git -C "$worktree" merge --no-commit --no-ff "$target"
git -C "$worktree" diff --cached --check
git -C "$worktree" diff --cached --stat
for path in dashboard-skin/skin.css dashboard-skin/deploy.sh \
            api/tacticalrmm/support/static/support/access.js \
            mesh-skin/apply.sh api/tacticalrmm/justconnect/__init__.py \
            api/tacticalrmm/support/static/support/workspace.js; do
  if git cat-file -e "$start:$path" 2>/dev/null && [[ ! -f "$worktree/$path" ]]; then
    echo "Missing fork file $path" >&2
    exit 1
  fi
done
echo "Check the staged changes and run bash scripts/test-upstream.sh in the new checkout before committing."
