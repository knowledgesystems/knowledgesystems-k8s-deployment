#!/usr/bin/env bash
# Self-test for check-oncokb-mcp-guards.sh. Each case builds a throwaway git
# repo under mktemp -d with a minimal copy of the beta/main/production layout,
# runs the guard inside it, and checks the exit status. The real checkout is
# never touched.
# Fixtures hold literal $(VAR) text on purpose.
# shellcheck disable=SC2016
set -euo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
guard="$script_dir/check-oncokb-mcp-guards.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

beta_dir="argocd/aws/175678591974/clusters/oncokb-research/apps/oncokb-beta"
allowed="$beta_dir/oncokb_core_beta.yaml"
public_beta="$beta_dir/oncokb_public_beta.yaml"
main_core="argocd/aws/175678591974/clusters/oncokb-research/apps/oncokb-main/oncokb_core.yaml"
production_dir="argocd/aws/084637913395/clusters/oncokb-production"
production_core="$production_dir/apps/oncokb/oncokb_core.yaml"

passed=0
failed=0

# Create a repo that mirrors the intended state: switches only in the beta
# core, the gateway reading the same Secret, nothing in main or production.
new_repo() {
  repo="$work/repo-$((passed + failed))"
  mkdir -p "$repo/$beta_dir" "$repo/$(dirname "$main_core")" "$repo/$(dirname "$production_core")"
  git -C "$repo" init -q
  cat > "$repo/$allowed" <<'EOF'
      containers:
        - name: oncokb-core-beta
          env:
            - name: MCP_GATEWAY_SECRET
              valueFrom:
                secretKeyRef:
                  name: oncokb-mcp
                  key: MCP_GATEWAY_SECRET
          args:
            - "-Dmcp.enabled=true"
            - "-Dmcp.gateway_secret=$(MCP_GATEWAY_SECRET)"
EOF
  cat > "$repo/$public_beta" <<'EOF'
          env:
            - name: APPLICATION_MCPGATEWAYSECRET
              valueFrom:
                secretKeyRef:
                  name: oncokb-mcp
                  key: MCP_GATEWAY_SECRET
EOF
  cat > "$repo/$main_core" <<'EOF'
          args:
            - "-Dredis.enable=false"
EOF
  cp "$repo/$main_core" "$repo/$production_core"
}

# replace FILE OLD NEW: literal, first-to-last substitution inside the repo.
replace() {
  local file="$repo/$1" content
  content=$(cat "$file")
  [[ "$content" == *"$2"* ]] || { echo "test bug: '$2' not in $1" >&2; exit 2; }
  content=${content//"$2"/$3}
  printf '%s\n' "$content" > "$file"
}

append() {
  printf '%s\n' "$2" >> "$repo/$1"
}

run_guard() {
  (cd "$repo" && git add -A && bash "$guard") > "$repo.out" 2>&1
}

# expect pass|fail NAME [OUTPUT_SUBSTRING]
expect() {
  local want=$1 name=$2 needle=${3:-} got=pass
  run_guard || got=fail
  if [ "$got" = "$want" ] && { [ -z "$needle" ] || grep -qF -- "$needle" "$repo.out"; }; then
    passed=$((passed + 1))
    echo "ok   - $name"
  else
    failed=$((failed + 1))
    echo "FAIL - $name (wanted $want${needle:+ with '$needle'}, got $got)"
    sed 's/^/       /' "$repo.out"
  fi
}

# (a) Switches only in the allowed beta core file.
new_repo
expect pass "baseline: switches only in beta core, gateway reads the Secret key"

# (b) Every spelling outside the allowed file fails, in main and in another
# beta file.
spellings=(
  '-Dmcp.enabled=true'
  '-DMCP.ENABLED=true'
  'Mcp.Enabled: true'
  'MCP_ENABLED=true'
  'mcp_enabled=true'
  'mcp-enabled: true'
  '-Dmcp.gateway_secret=x'
  'mcp_gateway_secret=x'
  'MCP_GATEWAY_SECRET'
  'mcp.gateway-secret: x'
  'mcp.gateway.secret: x'
  'mcp-gateway-secret: x'
  'MCP-GATEWAYSECRET=x'
  'mcp.gatewaysecret=x'
)
for spelling in "${spellings[@]}"; do
  new_repo
  append "$main_core" "            - \"$spelling\""
  expect fail "oncokb-main: $spelling" "$main_core"

  new_repo
  append "$public_beta" "            - \"$spelling\""
  expect fail "oncokb-public-beta: $spelling" "$public_beta"
done

new_repo
append "README.md" "Set -Dmcp.enabled=true to turn it on."
expect fail "non-manifest file: -Dmcp.enabled=true" "README.md"

# (b) Any switch inside the production cluster directory fails.
for spelling in '-Dmcp.enabled=true' 'MCP_GATEWAY_SECRET' 'mcp-enabled: true'; do
  new_repo
  append "$production_core" "            - \"$spelling\""
  expect fail "production: $spelling" "must never appear in the production cluster directory"
done

# The gateway manifest may name the Secret key only inside the exact
# APPLICATION_MCPGATEWAYSECRET reference to the oncokb-mcp Secret.
gateway_error="$public_beta::The gateway may only fill APPLICATION_MCPGATEWAYSECRET"

new_repo
append "$public_beta" '            - name: OTHER
              value: "x"'
expect pass "gateway: allowed key line followed by other env vars"

new_repo
replace "$public_beta" 'name: oncokb-mcp' 'name: some-other-secret'
expect fail "gateway: key from a different Secret" "$gateway_error"

new_repo
replace "$public_beta" 'name: oncokb-mcp' 'name: oncokb-mcp-other'
expect fail "gateway: key from a Secret with a longer name" "$gateway_error"

new_repo
replace "$public_beta" 'name: APPLICATION_MCPGATEWAYSECRET' 'name: MCP_GATEWAY_SECRET'
expect fail "gateway: env var named MCP_GATEWAY_SECRET" "$gateway_error"

new_repo
replace "$public_beta" 'name: APPLICATION_MCPGATEWAYSECRET' 'name: SOME_OTHER_VAR'
expect fail "gateway: key filling a different env var" "$gateway_error"

new_repo
replace "$public_beta" '              valueFrom:
                secretKeyRef:
                  name: oncokb-mcp
                  key: MCP_GATEWAY_SECRET' '              value: hunter2-literal-secret'
expect fail "gateway: env var with a literal value" "$gateway_error"

new_repo
replace "$public_beta" 'key: MCP_GATEWAY_SECRET' 'key: MCP_GATEWAY_SECRET=hunter2-literal-secret'
expect fail "gateway: literal text after the key" "$gateway_error"

for line in 'key: MCP_GATEWAY_SECRET' 'MCP_GATEWAY_SECRET: hunter2-literal-secret' \
    '- "-Dmcp.enabled=true"' '- name: MCP_ENABLED' \
    '- "-Dapplication.mcpGatewaySecret=hunter2-literal-secret"'; do
  new_repo
  append "$public_beta" "                  $line"
  expect fail "gateway: allowed reference plus stray '$line'" "$gateway_error"
done

# The gateway exception does not extend to main or production.
new_repo
cp "$repo/$public_beta" "$repo/$main_core"
expect fail "oncokb-main: the allowed gateway reference" "$main_core::OncoKB MCP switches are only allowed in"

new_repo
cp "$repo/$public_beta" "$repo/$production_core"
expect fail "production: the allowed gateway reference" "must never appear in the production cluster directory"

# (c) A missing production directory fails closed.
new_repo
rm -rf "${repo:?}/$production_dir"
expect fail "missing production directory" "Expected production directory is missing"

# The allowed file may not carry a literal gateway secret.
new_repo
replace "$allowed" '$(MCP_GATEWAY_SECRET)' 'hunter2-literal-secret'
expect fail "beta core: -Dmcp.gateway_secret=<literal>" "must be set only as"

new_repo
replace "$allowed" '"-Dmcp.gateway_secret=$(MCP_GATEWAY_SECRET)"' '"-Dmcp.gateway_secret=$(MCP_GATEWAY_SECRET)x"'
expect fail "beta core: \$(VAR) followed by literal text" "must be set only as"

new_repo
append "$allowed" "  mcp.gateway_secret: hunter2-literal-secret"
expect fail "beta core: YAML key with literal value" "must be set only as"

new_repo
replace "$allowed" '$(MCP_GATEWAY_SECRET)' '$(PLAIN_VALUE)'
expect fail "beta core: \$(VAR) with no env definition" "PLAIN_VALUE must be defined with valueFrom.secretKeyRef"

new_repo
replace "$allowed" '              valueFrom:
                secretKeyRef:
                  name: oncokb-mcp
                  key: MCP_GATEWAY_SECRET' '              value: hunter2-literal-secret'
expect fail "beta core: env var with a literal value" "MCP_GATEWAY_SECRET must be defined with valueFrom.secretKeyRef"

# Legitimate names the guard must not flag.
new_repo
append "$main_core" "            - name: APPLICATION_MCPGATEWAYSECRET"
append "$main_core" "            - name: oncokb-mcp"
expect pass "gateway env name and Secret name are not switches"

echo
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
