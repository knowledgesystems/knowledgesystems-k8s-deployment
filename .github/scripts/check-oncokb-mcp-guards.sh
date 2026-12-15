#!/usr/bin/env bash
# The OncoKB MCP endpoint has no authentication of its own. It may only be
# enabled on the beta core, where a NetworkPolicy and the oncokb-public
# gateway secret bound its reachability. Fail if the switches appear anywhere
# else, and in particular anywhere in the production cluster directory. In the
# beta core manifest itself, the gateway secret may only come from an env var
# that is filled from a Kubernetes Secret, never from a literal value. The beta
# gateway manifest may only read that same Secret, in one exact form.
#
# Self-test: .github/scripts/test-oncokb-mcp-guards.sh
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

allowed="argocd/aws/175678591974/clusters/oncokb-research/apps/oncokb-beta/oncokb_core_beta.yaml"
gateway="argocd/aws/175678591974/clusters/oncokb-research/apps/oncokb-beta/oncokb_public_beta.yaml"
production_dir="argocd/aws/084637913395/clusters/oncokb-production"
# These files name the properties only to forbid them or to test that.
self_script=".github/scripts/check-oncokb-mcp-guards.sh"
self_test=".github/scripts/test-oncokb-mcp-guards.sh"

# Matched case-insensitively, with dot, underscore or hyphen separators:
# mcp.enabled, -DMCP.ENABLED, MCP_ENABLED, mcp-enabled, mcp.gateway_secret,
# mcp.gateway.secret, MCP_GATEWAY_SECRET, mcp-gateway-secret, ...
pattern='mcp[._-](enabled|gateway[._-]?secret)'
secret_key='mcp[._-]gateway[._-]?secret'
# In the gateway manifest the separator is optional, so that
# APPLICATION_MCPGATEWAYSECRET is also caught if it is not the block below.
gateway_pattern='mcp[._-]?(enabled|gateway[._-]?secret)'

# Print the gateway manifest with the one allowed reference blanked out: these
# five consecutive lines, exact apart from indentation. Line numbers are kept.
strip_gateway_ref() {
  awk '
    BEGIN {
      n = split("- name: APPLICATION_MCPGATEWAYSECRET|valueFrom:|secretKeyRef:|name: oncokb-mcp|key: MCP_GATEWAY_SECRET", want, "|")
    }
    {
      line[NR] = $0
      gsub(/^[[:space:]]+|[[:space:]]+$/, "")
      hit = ($0 == want[hit + 1]) ? hit + 1 : ($0 == want[1])
      if (hit == n) {
        for (i = NR - n + 1; i <= NR; i++) line[i] = ""
        hit = 0
      }
    }
    END { for (i = 1; i <= NR; i++) print line[i] }
  ' "$gateway"
}

status=0

while IFS= read -r -d '' file; do
  case "$file" in
    "$allowed"|"$self_script"|"$self_test"|"$gateway") continue ;;
  esac
  if matches=$(grep -niE -e "$pattern" -- "$file" 2>/dev/null); then
    echo "::error file=$file::OncoKB MCP switches are only allowed in $allowed"
    echo "$matches"
    status=1
  fi
done < <(git ls-files -z)

if [ -f "$gateway" ] \
    && matches=$(strip_gateway_ref | grep -niE -e "$gateway_pattern"); then
  echo "::error file=$gateway::The gateway may only fill APPLICATION_MCPGATEWAYSECRET from secretKeyRef oncokb-mcp / MCP_GATEWAY_SECRET; other OncoKB MCP switches are only allowed in $allowed"
  echo "$matches"
  status=1
fi

[ -d "$production_dir" ] || {
  echo "::error::Expected production directory is missing: $production_dir"
  exit 1
}

if matches=$(git grep -niE -e "$pattern" -- "$production_dir"); then
  echo "::error::OncoKB MCP switches must never appear in the production cluster directory"
  echo "$matches"
  status=1
fi

# Inside the allowed file, every mention of the gateway secret key must be
# either a bare name (the MCP_GATEWAY_SECRET env var or Secret key) or an assignment
# from an env reference, key=$(VAR). Anything else, such as key=literal or
# "key: literal", is rejected.
if [ -f "$allowed" ]; then
  token_ok="^${secret_key}(=[$][(][A-Za-z_][A-Za-z0-9_]*[)])?$"
  refs=""
  while IFS= read -r token; do
    [ -n "$token" ] || continue
    if printf '%s\n' "$token" | grep -qiE -e "$token_ok"; then
      # shellcheck disable=SC2016 # literal "=$(" and ")", not expansions
      case "$token" in
        *'=$('*) var=${token#*'=$('}; refs="$refs ${var%')'}" ;;
      esac
    else
      echo "::error file=$allowed::The MCP gateway secret must be set only as \$(VAR) from a secretKeyRef env var, found: $token"
      status=1
    fi
  done < <(grep -oiE -e "${secret_key}[^[:space:]\"']*" -- "$allowed" || true)

  # Each referenced env var must be defined with valueFrom.secretKeyRef.
  for var in $refs; do
    if ! awk -v name="$var" '
      function next_line(  l) {
        while ((getline l) > 0) if (l !~ /^[[:space:]]*$/) return l
        return ""
      }
      $0 ~ "^[[:space:]]*(-[[:space:]]+)?name:[[:space:]]*\"?" name "\"?[[:space:]]*$" {
        found = 1
        if (next_line() !~ /^[[:space:]]*valueFrom:[[:space:]]*$/) exit 1
        if (next_line() !~ /^[[:space:]]*secretKeyRef:[[:space:]]*$/) exit 1
        ok = 1
      }
      END { exit (found && ok) ? 0 : 1 }
    ' "$allowed"; then
      echo "::error file=$allowed::Env var $var must be defined with valueFrom.secretKeyRef"
      status=1
    fi
  done
fi

if [ "$status" -ne 0 ]; then
  exit 1
fi

echo "OK: OncoKB MCP switches are confined to $allowed."
