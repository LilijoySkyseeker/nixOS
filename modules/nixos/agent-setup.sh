# agent-setup: check the agent's place on torrent and, after asking, fix what's missing.
# run as root: `run0 agent-setup` (check and fix) or `run0 agent-setup --check` (report only)

check_only=0
[ "${1:-}" = "--check" ] && check_only=1
if [ "$(id -u)" -ne 0 ]; then
  echo "run as root: run0 agent-setup${1:+ $1}" >&2
  exit 2
fi

agent_home=/home/agent
vault=/home/lilijoy/Documents/Vault
# the folders agent-user.nix mounts at ~/vault/<name>
vault_folders="Areas Library Projects Old"
state=$agent_home/.claude.json

# run0 keeps the caller's cwd, which the other user may not be able to read
# (git then refuses to run), so each helper starts in that user's home
as_agent() { runuser -u agent -- env -C "$agent_home" HOME="$agent_home" PATH="$PATH:/etc/profiles/per-user/agent/bin:/run/current-system/sw/bin" "$@"; }
as_user() { runuser -u lilijoy -- env -C /home/lilijoy HOME=/home/lilijoy PATH="$PATH:/etc/profiles/per-user/lilijoy/bin:/run/current-system/sw/bin" "$@"; }

if [ -t 1 ]; then green=$'\033[32m' red=$'\033[31m' dim=$'\033[2m' reset=$'\033[0m'; else green='' red='' dim='' reset=''; fi
failed=0
ok() { printf '%s✓%s %s\n' "$green" "$reset" "$1"; }
bad() { printf '%s✗%s %s\n' "$red" "$reset" "$1"; failed=$((failed + 1)); }
note() { printf '  %s%s%s\n' "$dim" "$1" "$reset"; }
confirm() {
  local ans
  printf '  fix: %s? [Y/n] ' "$1"
  read -r ans
  [ "$ans" != n ] && [ "$ans" != N ]
}

# item LABEL CHECK FIX_LABEL FIX: pass, or (unless --check) offer the fix and re-check
item() {
  local label=$1 check=$2 fix_label=$3 fix=$4
  if "$check"; then ok "$label"; return; fi
  if [ "$check_only" -eq 0 ] && [ -n "$fix" ] && confirm "$fix_label"; then
    "$fix" || true
    if "$check"; then ok "$label (fixed)"; return; fi
  fi
  bad "$label"
  note "to fix: $fix_label"
}

chk_module() { id agent >/dev/null 2>&1; }

chk_vault() {
  local folder
  for folder in $vault_folders; do [ -d "$vault/$folder" ] || return 1; done
}
fix_vault() {
  local folder
  for folder in $vault_folders; do as_user mkdir -p "$vault/$folder"; done
}

chk_mount() {
  local folder
  for folder in $vault_folders; do
    as_agent sh -c "touch ~/vault/$folder/.agent-setup-probe && rm ~/vault/$folder/.agent-setup-probe" 2>/dev/null || return 1
  done
}
fix_mount() {
  local folder
  for folder in $vault_folders; do
    systemctl reset-failed "home-agent-vault-$folder.mount" "home-agent-vault-$folder.automount" 2>/dev/null || true
    systemctl restart "home-agent-vault-$folder.automount"
  done
}

chk_egress() {
  iptables -C OUTPUT -m owner --uid-owner agent -j agent-egress 2>/dev/null &&
    ip6tables -C OUTPUT -m owner --uid-owner agent -j agent-egress 2>/dev/null
}
fix_egress() { systemctl reload firewall; }

chk_gh() { [ "$(as_agent gh api user -q .login 2>/dev/null)" = "$BOT" ]; }
fix_gh() {
  note "authorize in a browser logged in as $BOT, not your own account"
  as_agent gh auth login --hostname github.com --git-protocol https --web
}

# a claude.ai sign-in ends on a fixed date that refreshing doesn't move
# (the CLI's own warning gives a window ending up to three days before the
# reported date); flag it three weeks ahead so the jobs don't stop
claude_signed_in() {
  local status ends
  status=$(as_agent claude auth status 2>/dev/null) || return 1
  jq -e '.loggedIn == true' <<<"$status" >/dev/null || return 1
  ends=$(jq -r '.loginExpiresAt // empty' <<<"$status")
  # no end date (a setup-token login): nothing to warn about
  [ -z "$ends" ] && return 0
  ends=$(date -d "$ends" +%s 2>/dev/null) || return 1
  [ "$ends" -ge "$(date -d '+21 days' +%s)" ]
}
claude_trusted() {
  jq -e '.projects["/home/agent/work"].hasTrustDialogAccepted == true' "$state" >/dev/null 2>&1
}
chk_claude() {
  [ -s "$agent_home/.claude/.credentials.json" ] && claude_signed_in && claude_trusted
}
fix_claude() {
  if ! claude_signed_in; then
    note "signed out, or the sign-in ends within three weeks: log in with your claude.ai account"
    as_agent claude auth login || true
  fi
  claude_trusted && return
  note "accept the trust dialog, log in with your claude.ai account if asked, then type /exit"
  as_agent env -C "$agent_home/work" ENABLE_CLAUDEAI_MCP_SERVERS=false claude || true
}

chk_codex_login() { as_agent codex login status >/dev/null 2>&1; }
fix_codex_login() {
  note "sign in with your ChatGPT account at the URL shown, using the code it prints"
  as_agent codex login --device-auth || true
}

# cold reads (other-agents skill): a second codex login in an empty home, so
# it reads no AGENTS.md, skills or config; its own tokens, never a copy
as_cold() { as_agent env HOME="$agent_home/.cold" CODEX_HOME="$agent_home/.cold/.codex" "$@"; }
chk_codex_cold() { as_cold codex login status >/dev/null 2>&1; }
fix_codex_cold() {
  note "sign in with your ChatGPT account again, at the URL shown, using the code it prints"
  as_cold codex login --device-auth || true
}

chk_collab() {
  local repo
  for repo in $BOT_REPOS; do
    [ "$(as_agent gh api "repos/$OWNER/$repo" -q .permissions.push 2>/dev/null)" = true ] || return 1
  done
}

chk_protection() {
  local n
  # master is protected by a ruleset, which the classic protection endpoint doesn't show
  n=$(as_agent gh api "repos/$OWNER/nixOS/rules/branches/master" \
    -q '[.[] | select(.type == "pull_request") | .parameters.required_approving_review_count] | max // 0' 2>/dev/null) || return 1
  [ "${n:-0}" -ge 1 ]
}

echo "agent's place on torrent"
if ! chk_module; then
  bad "agent-user module deployed"
  note "switch to a configuration that imports agent-user, then rerun"
  exit 1
fi
ok "agent-user module deployed"
item "vault folders" chk_vault "create the shared folders in $vault (as lilijoy)" fix_vault
item "vault mounts" chk_mount "reset and restart the vault automounts" fix_mount
item "LAN/tailnet egress blocked" chk_egress "reload the firewall" fix_egress
item "gh logged in as $BOT" chk_gh "log the agent's gh in as the bot" fix_gh
item "Claude login and workspace trust" chk_claude "run claude once in ~agent/work" fix_claude
item "codex logged in" chk_codex_login "log the agent's codex in with your ChatGPT account" fix_codex_login
item "cold codex logged in" chk_codex_cold "log the cold-read codex in with your ChatGPT account" fix_codex_cold
item "bot is a collaborator on: $BOT_REPOS" chk_collab "invite $BOT in each repo's Settings → Collaborators" ""
item "nixOS master needs a PR + review" chk_protection "Settings → Rules → Rulesets: a ruleset on master needing a PR with 1 approval, admin bypass on" ""

if [ "$failed" -eq 0 ]; then
  echo "all good"
else
  echo "$failed item(s) need attention"
  exit 1
fi
