#!/usr/bin/env bash
# Usage: load-deploy-config.sh <file.env> <VAR>...
# Fills $GITHUB_ENV with each <VAR> from <file.env> unless the job already has it
# (GitHub variables win), then fails if a required one is still empty.
set -euo pipefail
file=$1
shift

missing=()
for name in "$@"; do
  value=${!name:-}
  if [ -z "$value" ]; then
    value=$(grep -E "^${name}=" "$file" | tail -n 1 | cut -d= -f2- | tr -d '\r' || true)
    if [ -n "$value" ]; then echo "${name}=${value}" >>"$GITHUB_ENV"; fi
  fi
  if [ -z "$value" ]; then missing+=("$name"); fi
done

if [ ${#missing[@]} -gt 0 ]; then
  echo "::error::Missing production configuration: ${missing[*]} (set it in $file or as a GitHub variable)"
  exit 1
fi
