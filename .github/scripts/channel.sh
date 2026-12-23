#!/usr/bin/env bash
# Prints the release channel of a version, from the tags as they are now:
#   latest  the highest stable tag
#   legacy  a stable version below it (a fix for an older line)
#   next    a prerelease
set -euo pipefail
version="$1"
if ! git fetch --quiet --tags --force origin; then
  echo "::warning::Could not fetch tags; using the tags from checkout." >&2
fi
latest=$(git tag --list 'v*.*.*' | sed 's/^v//' | { grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' || true; } | sort -V | tail -n 1)
if ! printf '%s' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
  channel=next
elif [ "$version" = "$latest" ]; then
  channel=latest
else
  channel=legacy
fi
echo "$version is $channel (highest stable tag: ${latest:-none})." >&2
echo "$channel"
