#!/usr/bin/env bash
# The OncoKB MCP endpoint has no authentication of its own. It may only be
# enabled on the beta core, where a NetworkPolicy and the oncokb-public
# gateway secret bound its reachability. Fail if the switches appear anywhere
# else, and in particular anywhere in the production cluster directory.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

allowed="argocd/aws/175678591974/clusters/oncokb-research/apps/oncokb-beta/oncokb_core_beta.yaml"
production_dir="argocd/aws/084637913395/clusters/oncokb-production"
# This file names the properties only to forbid them.
self_script=".github/scripts/check-oncokb-mcp-guards.sh"

pattern='mcp[._](enabled|gateway_secret)'
status=0

while IFS= read -r -d '' file; do
  case "$file" in
    "$allowed"|"$self_script") continue ;;
  esac
  if matches=$(grep -niE -e "$pattern" -- "$file" 2>/dev/null); then
    echo "::error file=$file::OncoKB MCP switches are only allowed in $allowed"
    echo "$matches"
    status=1
  fi
done < <(git ls-files -z)

[ -d "$production_dir" ] || {
  echo "::error::Expected production directory is missing: $production_dir"
  exit 1
}

if matches=$(git grep -niE -e "$pattern" -- "$production_dir"); then
  echo "::error::OncoKB MCP switches must never appear in the production cluster directory"
  echo "$matches"
  status=1
fi

if [ "$status" -ne 0 ]; then
  exit 1
fi

echo "OK: OncoKB MCP switches are confined to $allowed."
