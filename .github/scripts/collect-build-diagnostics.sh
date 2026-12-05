#!/usr/bin/env bash
# Usage: collect-build-diagnostics.sh WORKDIR OUTDIR
#
# Copy what explains a failed toolchain build in WORKDIR, a build.sh
# --workdir, to OUTDIR: the revision and status of every checkout, and the
# configure, build and module logs.
set -euo pipefail

workdir="$1"
diagnostics="$2"
mkdir -p "$diagnostics"

# Record the actual checkouts: make update follows upstream branches.
for repo in "$GITHUB_WORKSPACE" "$workdir"/* "$workdir"/*/projects/*; do
  if [[ -d "$repo/.git" ]]; then
    printf '\n%s\n' "$repo"
    git -C "$repo" rev-parse HEAD || true
    git -C "$repo" status --short || true
  fi
done > "$diagnostics/source-revisions.txt"

# Preserve directory names to distinguish multilib config logs.
if [[ -d "$workdir" ]]; then
  while IFS= read -r -d '' file; do
    dest="$diagnostics/${file#"$workdir/"}"
    mkdir -p "$(dirname "$dest")"
    cp "$file" "$dest"
  done < <(find "$workdir" -type d -name .git -prune -o \
    -type f \( -name config.log -o -path '*/log/*.log' \
    -o -name .manifest -o -name .repos -o -name default-repos \) -print0)
fi
