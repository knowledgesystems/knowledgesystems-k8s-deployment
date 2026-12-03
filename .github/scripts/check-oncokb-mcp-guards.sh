#!/usr/bin/env bash
# The OncoKB MCP endpoint has no authentication of its own. It may only be
# enabled on the beta core, where a NetworkPolicy and the oncokb-public
# gateway secret bound its reachability. Fail if the switches appear anywhere
# else, and in particular anywhere in the production cluster directory. In the
# beta core manifest itself, the gateway secret may only come from an env var
# that is filled from a Kubernetes Secret, never from a literal value.
#
# Self-test: .github/scripts/test-oncokb-mcp-guards.sh
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

allowed="argocd/aws/175678591974/clusters/oncokb-research/apps/oncokb-beta/oncokb_core_beta.yaml"
production_dir="argocd/aws/084637913395/clusters/oncokb-production"
# These files name the properties only to forbid them or to test that.
self_script=".github/scripts/check-oncokb-mcp-guards.sh"
self_test=".github/scripts/test-oncokb-mcp-guards.sh"

# Matched case-insensitively, with dot, underscore or hyphen separators:
# mcp.enabled, -DMCP.ENABLED, MCP_ENABLED, mcp-enabled, mcp.gateway_secret,
# mcp.gateway.secret, MCP_GATEWAY_SECRET, mcp-gateway-secret, ...
pattern='mcp[._-](enabled|gateway[._-]?secret)'
secret_key='mcp[._-]gateway[._-]?secret'
# The Kubernetes Secret shared by core and gateway. Its name is not a switch;
# it is removed before matching so it does not trip the pattern above.
secret_name='oncokb-mcp-gateway-secret'

# Print "line:text" for each line of file $1 that names an MCP switch.
find_switches() {
  grep -niE -e "$pattern" -- "$1" 2>/dev/null \
    | sed "s/$secret_name//g" \
    | grep -iE -e "$pattern"
}

status=0

while IFS= read -r -d '' file; do
  case "$file" in
    "$allowed"|"$self_script"|"$self_test") continue ;;
  esac
  if matches=$(find_switches "$file"); then
    echo "::error file=$file::OncoKB MCP switches are only allowed in $allowed"
    echo "$matches"
    status=1
  fi
done < <(git ls-files -z)

[ -d "$production_dir" ] || {
  echo "::error::Expected production directory is missing: $production_dir"
  exit 1
}

if matches=$(git grep -niE -e "$pattern" -- "$production_dir" \
    | sed "s/$secret_name//g" | grep -iE -e "$pattern"); then
  echo "::error::OncoKB MCP switches must never appear in the production cluster directory"
  echo "$matches"
  status=1
fi

# Inside the allowed file, every mention of the gateway secret key must be
# either a bare name (e.g. the MCP_GATEWAY_SECRET env var) or an assignment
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
  done < <(sed "s/$secret_name//g" "$allowed" \
             | grep -oiE -e "${secret_key}[^[:space:]\"']*" || true)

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
