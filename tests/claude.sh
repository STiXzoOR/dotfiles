#!/usr/bin/env bash
# tests/claude.sh -- regression tests for the 2026-09-21 audit, Claude/docs workstream.
#
# Covers the Claude Code bootstrap (scripts/install_claude.sh), the hooks and
# statusline shipped in claude/, the rules, `bin/dotfiles-claude`, and the
# agent-facing documentation.
#
# shellcheck disable=SC2016,SC2030,SC2031,SC2088
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

section "E1 — hooks"
t "E1.1" "repo hook has the single-instance lock"        'grep -q "mkdir" claude/hooks/index-sessions.sh && grep -qi "lock" claude/hooks/index-sessions.sh'
t "E1.2" "repo hook resolves gtimeout by absolute path"  'grep -qE "gtimeout|coreutils/libexec/gnubin/timeout" claude/hooks/index-sessions.sh'
t "E1.3" "repo hook finds qmd without an interactive shell" 'grep -qE "fnm env|mise|local/bin/qmd|\.local/share/mise/shims" claude/hooks/index-sessions.sh'
t "E1.4" "session-start reads Polaris/top-of-mind.md"    'grep -q "Polaris/top-of-mind.md" claude/hooks/session-start.sh'
t "E1.5" "installer backs up before overwriting hooks"   'grep -qE "\.bak|backup" scripts/install_claude.sh && ! grep -qE "^\s*cp \"\\\$file\" \"\\\$dest_dir/\\\$name\"$" scripts/install_claude.sh'
t "E1.6" "index hook wired to SessionEnd, not Stop"      'jq -e ".hooks.SessionEnd" claude/settings.template.json >/dev/null && [ "$(jq -r ".hooks.Stop[]?.hooks[]?.command" claude/settings.template.json | grep -c index-sessions)" -eq 0 ]'
t "E1.7" "hook comment states its output enters model context" 'grep -qi "context" claude/hooks/session-start.sh'

section "E2 — bootstrap"
t "E2.1" "sessions collection targets the vault"      'grep -q "VAULT_DIR/Claude-Sessions" scripts/install_claude.sh && ! grep -q "sessions_dir=\"\$HOME/.claude/projects\"" scripts/install_claude.sh'
t "E2.2" "settings check finds a dangling path"       '
  W=$(sandbox); printf "{\"hooks\":{\"Stop\":[{\"hooks\":[{\"type\":\"command\",\"command\":\"bash %s/nonexistent.sh\"}]}]}}" "$W" > "$W/settings.json"
  ! (source scripts/install_claude.sh --lib 2>/dev/null; verify_settings_refs "$W/settings.json")'
t "E2.3" "settings check passes on a good file"       '
  W=$(sandbox); touch "$W/ok.sh"; printf "{\"statusLine\":{\"command\":\"bash %s/ok.sh\"}}" "$W" > "$W/settings.json"
  (source scripts/install_claude.sh --lib 2>/dev/null; verify_settings_refs "$W/settings.json")'

# A hook command is a shell command line, so a path with a space in it is
# quoted. Tokenising on whitespace alone splits
# "/Users/x/Library/Application Support/..." into a first half that looks
# exactly like an absolute path and does not exist, so verify reported a
# missing file that was present all along -- and a real dangling path could
# hide in the noise. Quoted runs have to be taken whole.
t "E2.3a" "a quoted path containing a space is not reported missing" '
  W=$(sandbox); mkdir -p "$W/Application Support/tool"
  printf "#!/bin/sh\nexit 0\n" > "$W/Application Support/tool/hook.sh"
  chmod +x "$W/Application Support/tool/hook.sh"
  printf "{\"hooks\":{\"Stop\":[{\"hooks\":[{\"command\":\"%s\"}]}]}}" \
    "'"'"'$W/Application Support/tool/hook.sh'"'"' Idle" > "$W/settings.json"
  (source scripts/install_claude.sh --lib 2>/dev/null; verify_settings_refs "$W/settings.json")'

t "E2.3b" "a genuinely dangling quoted path is still reported" '
  W=$(sandbox); mkdir -p "$W/Application Support"
  printf "{\"hooks\":{\"Stop\":[{\"hooks\":[{\"command\":\"%s\"}]}]}}" \
    "'"'"'$W/Application Support/tool/absent.sh'"'"' Idle" > "$W/settings.json"
  ! (source scripts/install_claude.sh --lib 2>/dev/null; verify_settings_refs "$W/settings.json")'
# Per-event merge, per the lead ruling: a template event overrides the
# same-named existing event, and an existing event the template does not
# mention survives. Replacing .hooks wholesale deleted four of the eight live
# hook events on this machine.
t "E2.4" "merge overrides hook events by name and keeps the rest" '
  W=$(sandbox)
  printf "{\"hooks\":{\"PreToolUse\":[{\"keep\":1}],\"Stop\":[{\"old\":1}]},\"model\":\"keep-me\"}" > "$W/existing.json"
  printf "{\"hooks\":{\"Stop\":[{\"new\":2}],\"SessionEnd\":[{\"added\":3}]},\"model\":\"template\"}" > "$W/template.json"
  (source scripts/install_claude.sh --lib 2>/dev/null; merge_settings_files "$W/template.json" "$W/existing.json" > "$W/out.json")
  [ "$(jq -r .model "$W/out.json")" = keep-me ] &&
  [ "$(jq -r ".hooks.PreToolUse[0].keep" "$W/out.json")" = 1 ] &&
  [ "$(jq -r ".hooks.Stop[0].new" "$W/out.json")" = 2 ] &&
  [ "$(jq -r ".hooks.Stop[0].old" "$W/out.json")" = null ] &&
  [ "$(jq -r ".hooks.SessionEnd[0].added" "$W/out.json")" = 3 ]'
t "E2.5" "bootstrap exits non-zero when a step failed" 'grep -qE "return 1|exit 1" scripts/install_claude.sh && grep -q "FAILURES" scripts/install_claude.sh'
t "E2.6" "hook paths are not hardcoded to ~/.claude/skills" '! grep -q "\.claude/skills/recall" claude/settings.template.json'
t "E2.7" "qmd package name is scoped"                 '! grep -q "add .qmd. to packages" scripts/install_claude.sh && grep -q "@tobilu/qmd" scripts/install_claude.sh'
t "E2.8" "plugins.list marketplace ids match marketplaces.list names" '(for m in $(grep -v "^#" claude/plugins.list | grep -v "^$" | sed "s/.*@//" | sort -u); do grep -q "$m" claude/marketplaces.list || exit 1; done)'
t "E2.9" "install script has a --lib mode for tests" 'grep -q -- "--lib" scripts/install_claude.sh'
t "E2.10" "channel pinned to latest with a version floor" 'jq -e ".autoUpdatesChannel == \"latest\" and (.minimumVersion|type) == \"string\"" claude/settings.template.json >/dev/null'
t "E2.11" "binary is verified against the signed manifest" 'grep -q "manifest.json.sig" scripts/install_claude.sh && grep -q "31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE" scripts/install_claude.sh'

# main() used to call install_claude_binary, merge_settings and
# verify_settings_refs bare, so the return values those functions were rewritten
# to produce went straight in the bin and the bootstrap still exited 0.
# Every step is stubbed here, so nothing reaches the network, the CLI or $HOME.
_main_with_failing() { # _main_with_failing <function-to-fail>
  local failing="$1" w="$2" f
  (
    # A step added to main() but forgotten in the stub list below would run for
    # real; a sandbox HOME keeps that from ever touching the owner's machine.
    export HOME="$w/home"; mkdir -p "$HOME"
    source scripts/install_claude.sh --lib 2>/dev/null
    CLAUDE_INSTALL_LOG="$w/log"
    for f in install_claude_binary verify_claude_install register_marketplaces \
      install_plugins register_mcp_servers install_skills copy_claude_files link_rule_imports install_statusline \
      setup_recall_venv merge_settings verify_settings_refs setup_vault setup_qmd; do
      eval "$f() { :; }"
    done
    eval "$failing() { return 1; }"
    main
  )
}
t "E2.12" "a failed settings merge makes the bootstrap exit non-zero" 'W=$(sandbox); ! _main_with_failing merge_settings "$W"'
t "E2.13" "a dangling settings reference makes the bootstrap exit non-zero" 'W=$(sandbox); ! _main_with_failing verify_settings_refs "$W"'
t "E2.14" "a failed binary install makes the bootstrap exit non-zero" 'W=$(sandbox); ! _main_with_failing install_claude_binary "$W"'
# A sentinel no step calls: passing ":" here would override the shell builtin
# every stub above is built from, and fail the whole run.
t "E2.16" "the template documents the per-event hooks merge" 'out=$(jq -r ".\"\$comment\"[]" claude/settings.template.json); echo "$out" | grep -qi "per event"'
t "E2.15" "the bootstrap still exits 0 when every step succeeds" 'W=$(sandbox); _main_with_failing _no_such_step "$W"'

section "E3 — statusline renders from stdin"
# Every status line run in this file stays off the real keychain, network and
# usage cache; the extra-usage tests below opt back in with sandboxed stubs.
export CLAUDE_STATUSLINE_FETCH=off
CLAUDE_STATUSLINE_CACHE_DIR="$(sandbox)/sl-cache"
export CLAUDE_STATUSLINE_CACHE_DIR
fixture='{"model":{"display_name":"Opus"},"cwd":"/tmp","workspace":{"current_dir":"/tmp"},"cost":{"total_cost_usd":1.5,"total_duration_ms":65000},"context_window":{"context_window_size":200000,"used_percentage":42},"rate_limits":{"five_hour":{"used_percentage":31},"seven_day":{"used_percentage":12}},"effort":"high"}'
t "E3.1" "renders model, context and limits from stdin" 'out=$(printf "%s" "$fixture" | PATH=/usr/bin:/bin bash claude/statusline.sh); echo "$out" | grep -q Opus && echo "$out" | grep -q "42" && echo "$out" | grep -q "31"'
# Extra usage is not in the payload, only in the usage API, so the token is
# read again -- from the keychain only, and handed to curl through its config
# on stdin (-K -), never a command line `ps` shows to every local process.
t "E3.2" "credentials stay on the fetch path: keychain only, token never on a command line" '
  c=$(code_of claude/statusline.sh)
  [ "$(printf "%s\n" "$c" | grep -c "credentials.json")" -eq 0 ] &&
  [ "$(printf "%s\n" "$c" | grep -c "Bearer")" -eq 1 ] &&
  printf "%s\n" "$c" | grep "Bearer" | grep -qE "^[[:space:]]*printf .header = " &&
  [ "$(printf "%s\n" "$c" | grep -c -- "-K -")" -ge 1 ]'
t "E3.3" "renders without rate_limits"                'printf "{\"model\":{\"display_name\":\"X\"}}" | bash claude/statusline.sh | grep -q X'
t "E3.4" "no git status walk per refresh"             '[ "$(code_of claude/statusline.sh | grep -c "status --porcelain")" -eq 0 ]'
t "E3.5" "at most 3 jq invocations"                   '[ "$(code_of claude/statusline.sh | grep -c "jq ")" -le 3 ]'
t "E3.6" "shellcheck clean"                           'shellcheck -e SC1090,SC1091,SC2034,SC2119,SC2154 -s bash claude/statusline.sh'
# The live payload: resets_at is Unix epoch seconds and effort is an object.
# Parsing resets_at as ISO 8601 dropped every reset time without an error.
live='{"model":{"display_name":"Opus"},"workspace":{"current_dir":"/tmp"},"context_window":{"context_window_size":200000,"used_percentage":8},"effort":{"level":"xhigh"},"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1792774800},"seven_day":{"used_percentage":41.2,"resets_at":1793271600}}}'
t "E3.7" "epoch resets_at renders reset times with BSD date" '[ "$(printf "%s" "$live" | PATH=/usr/bin:/bin bash claude/statusline.sh | grep -c "⟳")" -eq 2 ]'
t "E3.8" "epoch resets_at renders reset times with GNU date first" '
  if command -v gdate >/dev/null; then
    W=$(sandbox); mkdir -p "$W/bin"; ln -s "$(command -v gdate)" "$W/bin/date"
    [ "$(printf "%s" "$live" | PATH="$W/bin:/usr/bin:/bin" bash claude/statusline.sh | grep -c "⟳")" -eq 2 ]
  fi'
t "E3.9" "effort.level object renders its level" 'out=$(printf "%s" "$live" | bash claude/statusline.sh); echo "$out" | grep -q "● xhigh" && ! echo "$out" | grep -q "level"'
t "E3.10" "skip-permissions parent shows the bolt" 'printf "%s" "$live" | bash -c "bash claude/statusline.sh; :" claude --dangerously-skip-permissions | grep -q "⚡"'
t "E3.11" "no bolt without skip-permissions"          '! printf "%s" "$live" | bash -c "bash claude/statusline.sh; :" claude | grep -q "⚡"'
# A link, not a copy: `dotfiles sync` fast-forwards the repo unattended but
# never re-runs the bootstrap, so a copy left the other Mac on the old script.
_install_sl() { (HOME="$1"; source scripts/install_claude.sh --lib 2>/dev/null; install_statusline >/dev/null 2>&1); }
t "E3.13" "the status line is installed as a link into the repo" '
  W=$(sandbox); mkdir -p "$W/.claude"; _install_sl "$W"
  [ -L "$W/.claude/statusline.sh" ] && [ "$(readlink "$W/.claude/statusline.sh")" = "$ROOT_DIR/claude/statusline.sh" ]'
t "E3.14" "a differing copy is backed up before the link replaces it" '
  W=$(sandbox); mkdir -p "$W/.claude"; printf "mine\n" >"$W/.claude/statusline.sh"; _install_sl "$W"
  [ -L "$W/.claude/statusline.sh" ] && grep -qx mine "$W"/.claude/statusline.sh.bak.*'
t "E3.15" "re-installing over the link makes no backup" '
  W=$(sandbox); mkdir -p "$W/.claude"; _install_sl "$W"; _install_sl "$W"
  [ -L "$W/.claude/statusline.sh" ] && ! ls "$W/.claude" | grep -q "\.bak\."'
t "E3.12" "extra usage reset date is inline"         'out=$(printf "{\"model\":{\"display_name\":\"X\"},\"rate_limits\":{\"extra_usage\":{\"is_enabled\":true,\"utilization\":10,\"used_credits\":500,\"monthly_limit\":5000}}}" | bash claude/statusline.sh); echo "$out" | grep "extra" | grep -q "⟳" && ! echo "$out" | grep -q "^resets"'

# Extra usage from the usage API. _xu_env: a sandbox with a stub keychain that
# returns a token, a stub curl that records its argv and its stdin separately
# and answers with $W/resp, and no cache yet. _xu <W> [VAR=val ...] renders
# $XU_PAYLOAD (default: a subscriber payload without extra_usage) with them,
# fetching in the foreground so the result can be checked.
xu_payload='{"version":"9.8.7","model":{"display_name":"X"},"workspace":{"current_dir":"/tmp"},"rate_limits":{"five_hour":{"used_percentage":5}}}'
_xu_env() {
  local W
  W=$(sandbox) || return 1
  mkdir -p "$W/bin"
  printf '%s\n' '#!/bin/bash' 'echo "security $*" >>"$XU/calls"' \
    '[ -n "${SEC_EMPTY:-}" ] || printf "%s\n" "{\"claudeAiOauth\":{\"accessToken\":\"tok-SECRET-123\",\"refreshToken\":\"r\"}}"' >"$W/bin/security"
  printf '%s\n' '#!/bin/bash' 'echo "curl $*" >>"$XU/calls"' 'printf "%s\n" "$*" >"$XU/curl.argv"' 'cat >"$XU/curl.stdin"' \
    '[ -z "${CURL_SLEEP:-}" ] || sleep "$CURL_SLEEP"' '[ -z "${CURL_FAIL:-}" ] || exit 22' 'cat "$XU/resp"' >"$W/bin/curl"
  chmod +x "$W/bin/security" "$W/bin/curl"
  printf '%s' '{"five_hour":{"utilization":5},"extra_usage":{"is_enabled":true,"monthly_limit":5000,"used_credits":1234,"utilization":24.68}}' >"$W/resp"
  printf '%s' "$W"
}
_xu() {
  local W=$1
  shift
  printf '%s' "${XU_PAYLOAD:-$xu_payload}" |
    env XU="$W" PATH="$W/bin:/usr/bin:/bin" CLAUDE_STATUSLINE_CACHE_DIR="$W/cache" CLAUDE_STATUSLINE_FETCH=sync "$@" \
      bash claude/statusline.sh >"$W/out" 2>&1
}
t "E3.16" "a subscriber payload without extra_usage fetches it and caches only extra_usage, privately" '
  W=$(_xu_env) && _xu "$W" && f="$W/cache/extra-usage.json" &&
  [ "$(jq -r .used_credits "$f")" = 1234 ] && [ "$(jq -r "has(\"five_hour\")" "$f")" = false ] &&
  [ "$(grep -c tok-SECRET "$f")" -eq 0 ] &&
  [ "$(/usr/bin/stat -f %Lp "$f")" = 600 ] && [ "$(/usr/bin/stat -f %Lp "$W/cache")" = 700 ]'
t "E3.17" "the next render shows the fetched extra usage" '
  W=$(_xu_env) && _xu "$W" && _xu "$W" && grep "extra" "$W/out" | grep -qF "\$12.34" && grep "extra" "$W/out" | grep -qF "\$50.00"'
t "E3.18" "the token reaches curl only through its config on stdin, never its command line" '
  W=$(_xu_env) && _xu "$W" && [ "$(grep -c tok-SECRET "$W/curl.argv")" -eq 0 ] &&
  grep -q "Authorization: Bearer tok-SECRET-123" "$W/curl.stdin" && grep -q -- "-K -" "$W/curl.argv"'
t "E3.19" "the User-Agent version comes from the payload, not a pinned number" \
  'W=$(_xu_env) && _xu "$W" && grep -q "claude-code/9.8.7" "$W/curl.argv"'
t "E3.20" "a fetch attempt within five minutes is not repeated" \
  'W=$(_xu_env) && _xu "$W" && _xu "$W" && [ "$(grep -c "^curl" "$W/calls")" -eq 1 ]'
t "E3.21" "no rate_limits in the payload (no subscription): no keychain read, no fetch" \
  'W=$(_xu_env) && XU_PAYLOAD="{\"model\":{\"display_name\":\"X\"}}" _xu "$W" && [ ! -e "$W/calls" ]'
t "E3.22" "extra_usage in the payload wins and nothing is fetched" '
  W=$(_xu_env) && XU_PAYLOAD="{\"model\":{\"display_name\":\"X\"},\"rate_limits\":{\"extra_usage\":{\"is_enabled\":true,\"utilization\":10,\"used_credits\":500,\"monthly_limit\":5000}}}" _xu "$W" &&
  [ ! -e "$W/calls" ] && grep "extra" "$W/out" | grep -qF "\$5.00"'
t "E3.23" "no token in the keychain: curl is never run and nothing is cached" \
  'W=$(_xu_env) && _xu "$W" SEC_EMPTY=1 && [ "$(grep -c "^curl" "$W/calls")" -eq 0 ] && [ ! -e "$W/cache/extra-usage.json" ]'
t "E3.24" "a failed fetch keeps the last good answer and leaves no temp file" '
  W=$(_xu_env) && _xu "$W" && cp "$W/cache/extra-usage.json" "$W/good" && rm "$W/cache/last-fetch" &&
  _xu "$W" CURL_FAIL=1 && cmp -s "$W/good" "$W/cache/extra-usage.json" && [ "$(ls -A "$W/cache" | grep -c "^[.]")" -eq 0 ]'
t "E3.25" "an answer older than an hour is not shown" '
  W=$(_xu_env) && _xu "$W" && touch -t 202001010000 "$W/cache/extra-usage.json" "$W/cache/last-fetch" &&
  _xu "$W" CURL_FAIL=1 && [ "$(grep -c extra "$W/out")" -eq 0 ]'
t "E3.26" "a corrupt cache renders without the extra line and exits 0" '
  W=$(_xu_env) && mkdir -m 700 "$W/cache" && printf "not json{" >"$W/cache/extra-usage.json" && : >"$W/cache/last-fetch" &&
  _xu "$W" && grep -q X "$W/out" && [ "$(grep -c extra "$W/out")" -eq 0 ]'
t "E3.27" "the default background fetch never delays the render" '
  W=$(_xu_env) && s=$(date +%s) && _xu "$W" CLAUDE_STATUSLINE_FETCH= CURL_SLEEP=4 && e=$(date +%s) &&
  [ $((e - s)) -le 2 ] && grep -q X "$W/out"'
t "E3.28" "CLAUDE_STATUSLINE_FETCH=off: no keychain read, no fetch" \
  'W=$(_xu_env) && _xu "$W" CLAUDE_STATUSLINE_FETCH=off && [ ! -e "$W/calls" ]'
t "E3.29" "extra usage shows its currency: EUR as €, none or USD as \$, anything else by its code" '
  W=$(_xu_env) && mkdir -m 700 "$W/cache" && : >"$W/cache/last-fetch" && f="$W/cache/extra-usage.json" &&
  printf "%s" "{\"is_enabled\":true,\"monthly_limit\":35000,\"used_credits\":3390.0,\"utilization\":9.7,\"currency\":\"EUR\"}" >"$f" &&
  _xu "$W" && grep extra "$W/out" | grep -qF "€33.90" && grep extra "$W/out" | grep -qF "€350.00" &&
  [ "$(grep extra "$W/out" | grep -cF "\$")" -eq 0 ] &&
  printf "%s" "{\"is_enabled\":true,\"monthly_limit\":5000,\"used_credits\":100}" >"$f" &&
  _xu "$W" && grep extra "$W/out" | grep -qF "\$1.00" && grep extra "$W/out" | grep -qF "\$50.00" &&
  printf "%s" "{\"is_enabled\":true,\"monthly_limit\":5000,\"used_credits\":100,\"currency\":\"CHF\"}" >"$f" &&
  _xu "$W" && grep extra "$W/out" | grep -qF "CHF 1.00" && grep extra "$W/out" | grep -qF "CHF 50.00"'

section "E4 — rules and the drift check"
t "E4.1" "vault-lookback names real qmd tools" '! grep -qE "qmd_search|qmd_vector_search|qmd_deep_search" claude/rules/vault-lookback.md && grep -q "multi_get" claude/rules/vault-lookback.md'
t "E4.2" "gnu-tools rule carries the non-interactive caveat" 'grep -qi "xargs" claude/rules/gnu-tools.md'
t "E4.3" "no cursor frontmatter" '! grep -rq "alwaysApply" claude/rules'
t "E4.4" "dotfiles-claude diff detects drift" 'W=$(sandbox); mkdir -p "$W/.claude/hooks"; printf "x\n" > "$W/.claude/hooks/index-sessions.sh"; ! HOME="$W" bash bin/dotfiles-claude diff >/dev/null 2>&1'
t "E4.5" "dotfiles-claude diff passes when identical" 'W=$(sandbox); mkdir -p "$W/.claude/hooks" "$W/.claude/rules"; cp claude/hooks/* "$W/.claude/hooks/"; cp claude/rules/* "$W/.claude/rules/"; cp claude/statusline.sh "$W/.claude/"; HOME="$W" bash bin/dotfiles-claude diff'
t "E4.6" "dotfiles-claude never writes under the home it inspects" '[ "$(code_of bin/dotfiles-claude | grep -cE "(^|[^a-z-])(cp|mv|rm|install_file|mkdir|touch|tee) .*HOME")" -eq 0 ]'
# `dotfiles claude verify` is documented read-only in four places. The dry-run
# resolver fell through to `eval "$(fnm env)"`, which materialises a multishell
# directory under ~/.local/runtime -- the very directories this repo ships a
# pruner for.
t "E4.8" "the hook dry run never executes fnm" '
  W=$(sandbox); mkdir -p "$W/bin" "$W/home"
  printf "#!/bin/sh\ntouch \"%s/fnm-ran\"\n" "$W" > "$W/bin/fnm"; chmod +x "$W/bin/fnm"
  HOME="$W/home" PATH="$W/bin:/usr/bin:/bin" CLAUDE_HOOK_DRY_RUN=1 \
    bash claude/hooks/index-sessions.sh >/dev/null 2>&1
  [ ! -e "$W/fnm-ran" ]'
t "E4.9" "the hook dry run still reports what it resolved" '
  W=$(sandbox); mkdir -p "$W/bin" "$W/home"
  printf "#!/bin/sh\ntouch \"%s/fnm-ran\"\n" "$W" > "$W/bin/fnm"; chmod +x "$W/bin/fnm"
  out=$(HOME="$W/home" PATH="$W/bin:/usr/bin:/bin" CLAUDE_HOOK_DRY_RUN=1 \
    bash claude/hooks/index-sessions.sh 2>&1)
  [ "$(printf "%s" "$out" | grep -c "index-sessions: timeout=")" -eq 1 ] &&
  [ "$(printf "%s" "$out" | grep -c "qmd=")" -eq 1 ]'
t "E4.7" "installer imports the rules into CLAUDE.md idempotently" 'grep -q "link_rule_imports" scripts/install_claude.sh && [ "$(code_of scripts/install_claude.sh | sed -n "/link_rule_imports()/,/^}/p" | grep -c "claude/rules")" -ge 1 ]'

section "E5 — docs"
t "E5.1" "architecture.md lists no dead package lists" '! grep -qE "brew.list|cask.list|mas.list|tap.list" docs/agents/architecture.md'
t "E5.2" "shell-config.md has no .fix" '! grep -q "\.fix" docs/agents/shell-config.md'
t "E5.3" "README does not claim Starship" '! grep -qi "uses Starship" README.md'
t "E5.4" "README mentions install --claude" 'grep -q "install --claude" README.md'
t "E5.5" "AGENTS.md states bash 3.2 and public repo" 'grep -q "3.2" AGENTS.md && grep -qi "public" AGENTS.md'
t "E5.6" "AGENTS.md names audit-regressions and a do-not-run list" 'grep -q "audit-regressions" AGENTS.md && grep -qi "do not run\|never run" AGENTS.md'
t "E5.7" "old plans archived" '[ ! -e docs/plans/2026-03-03-claude-bootstrap-plan.md ] && [ "$(ls docs/plans/archive/ | grep -c 2026-03-03)" -ge 1 ]'
t "E5.8" "commands.md matches dotfiles help" '(for c in clean edit open profiler secrets setup cheatsheet baseline claude; do grep -q "$c" docs/agents/commands.md || exit 1; done)'
t "E5.9" "worktreeinclude exists" '[ -f .worktreeinclude ]'
t "E5.10" "testing-and-ci.md documents the per-workstream suites" 'grep -q "tests/run.sh" docs/agents/testing-and-ci.md && grep -q "audit-regressions" docs/agents/testing-and-ci.md'
t "E5.12" "shell-config.md does not name the replaced thefuck file" '! grep -q "\.thefuck" docs/agents/shell-config.md'
t "E5.11" "archived plans carry a superseded banner" '(for f in docs/plans/archive/*.md; do head -3 "$f" | grep -qi "superseded" || exit 1; done)'

# ─── New-Mac readiness: install_claude.sh against stub binaries ──────────────
#
# Every run below uses a sandbox HOME and a PATH of stubs that log their argv
# to $STUBLOG. Nothing reaches the real machine: the real `claude` is never
# on PATH (a stub installer drops the stub into $HOME/.local/bin, exactly as
# the native installer does), and jq is the only real tool linked in.
_stubs() { # _stubs <W>
  local w="$1"
  mkdir -p "$w/bin" "$w/home"; : >| "$w/log"
  ln -s "$(command -v jq)" "$w/bin/jq"
  printf '#!/bin/sh\necho "npx $*" >> "$STUBLOG"\n[ -n "${STUB_FAIL_npx:-}" ] && exit 1\nexit 0\n' >| "$w/bin/npx"
  chmod +x "$w/bin/npx"
  # qmd 2.x: `collection add <path> --name <name>` (a bare name is read as a
  # path), `context add qmd://<name>/ <text>`, and adding a collection twice
  # fails. State lives in $STUBDIR/qmd-coll.
  cat >| "$w/bin/qmd" <<'STUB'
#!/bin/sh
echo "qmd $*" >> "$STUBLOG"
[ -n "${STUB_FAIL_qmd:-}" ] && exit 1
case "$1 $2" in
  "embed "*) [ -z "${STUB_EMBED_SLEEP:-}" ] || sleep "$STUB_EMBED_SLEEP" ;;
  "collection add")
    [ -d "$3" ] || { echo "Collection path does not exist. Received: $3" >&2; exit 1; }
    [ "$4" = "--name" ] && [ -n "$5" ] || { echo "missing --name" >&2; exit 1; }
    if grep -qx "$5" "$STUBDIR/qmd-coll" 2>/dev/null; then echo "Collection '$5' already exists." >&2; exit 1; fi
    echo "$5" >> "$STUBDIR/qmd-coll" ;;
  "context add")
    case "$3" in
      qmd://*) grep -qx "$(printf '%s' "${3#qmd://}" | sed 's|/.*||')" "$STUBDIR/qmd-coll" 2>/dev/null || { echo "no such collection" >&2; exit 1; } ;;
      *) echo "Path is not in any indexed collection: $3" >&2; exit 1 ;;
    esac ;;
esac
exit 0
STUB
  chmod +x "$w/bin/qmd"
  # uv: `tool install` drops the console script, as the real one does.
  cat >| "$w/bin/uv" <<'STUB'
#!/bin/sh
echo "uv $*" >> "$STUBLOG"
if [ "$1 $2" = "tool install" ]; then
  mkdir -p "$HOME/.local/bin"; printf '#!/bin/sh\n' > "$HOME/.local/bin/blender-mcp"; chmod +x "$HOME/.local/bin/blender-mcp"
fi
exit 0
STUB
  chmod +x "$w/bin/uv"
  # A timeout that runs the wrapped command, so the wrapped call is observable.
  printf '#!/bin/sh\necho "gtimeout $*" >> "$STUBLOG"\nshift\nexec "$@"\n' >| "$w/bin/gtimeout"
  chmod +x "$w/bin/gtimeout"
  cat >| "$w/claude-stub" <<'STUB'
#!/bin/sh
echo "claude $*" >> "$STUBLOG"
[ -z "${CLAUDE_CONFIG_DIR:-}" ] || echo "LEAK CLAUDE_CONFIG_DIR=$CLAUDE_CONFIG_DIR" >> "$STUBLOG"
case "$*" in
  "--version") echo "9.9.9 (Claude Code)" ;;
  "plugin uninstall "*) [ -n "${STUB_FAIL_UNINSTALL:-}" ] && exit 1 ;;
  "plugin install cc-safety-net"*) [ -n "${STUB_FAIL_CC:-}" ] && exit 1 ;;
  "plugin list"*) cat "$STUBDIR/plugin-list" 2>/dev/null ;;
  "mcp get "*) grep -qx "$3" "$STUBDIR/have-mcp" 2>/dev/null; exit $? ;;
esac
exit 0
STUB
  chmod +x "$w/claude-stub"
  cat >| "$w/bin/curl" <<'STUB'
#!/bin/sh
out=""; while [ $# -gt 0 ]; do [ "$1" = -o ] && out="$2"; shift; done
[ -n "$out" ] || exit 0
if [ "${STUB_INSTALLER:-drop}" = drop ]; then
  printf '#!/bin/sh\nmkdir -p "$HOME/.local/bin"\ncp "%s/claude-stub" "$HOME/.local/bin/claude"\n' "$STUBDIR" >| "$out"
else
  printf '#!/bin/sh\nexit 0\n' >| "$out"
fi
STUB
  chmod +x "$w/bin/curl"
}
# _full_run <W> [VAR=value ...] -- the whole bootstrap as `bash install_claude.sh`
_full_run() {
  local w="$1"; shift
  (
    export HOME="$w/home" PATH="$w/bin:/usr/bin:/bin" STUBLOG="$w/log" STUBDIR="$w"
    unset VAULT_DIR CLAUDE_CONFIG_DIR
    env "$@" bash scripts/install_claude.sh >| "$w/out" 2>&1
  )
}
# _in_env <W> <command...> -- run one function from the sourced library
_in_env() {
  local w="$1"; shift
  (
    export HOME="$w/home" PATH="$w/bin:/usr/bin:/bin" STUBLOG="$w/log" STUBDIR="$w"
    unset VAULT_DIR CLAUDE_CONFIG_DIR
    # shellcheck source=/dev/null
    source scripts/install_claude.sh --lib
    mkdir -p "$(dirname "$CLAUDE_INSTALL_LOG")"
    "$@"
  )
}

section "N1 — claude is reachable during the bootstrap (item 2.1)"
t "N1.1" "the plugin commands reach the claude the installer just dropped in ~/.local/bin" '
  W=$(sandbox); _stubs "$W"; _full_run "$W"
  [ "$(grep -c "^claude plugin install superpowers@superpowers-marketplace" "$W/log")" -eq 1 ]'
t "N1.2" "a missing binary after the install step fails the run loudly" '
  W=$(sandbox); _stubs "$W"; ! _full_run "$W" STUB_INSTALLER=noop &&
  [ "$(grep -c -- "- claude binary" "$W/out")" -eq 1 ]'
t "N1.4" "verify_claude_install fails, not skips, when claude is absent" '
  W=$(sandbox); _stubs "$W"; ! _in_env "$W" verify_claude_install'
t "N1.3" "~/.local/bin is put on PATH exactly once" '
  W=$(sandbox); _stubs "$W"
  n=$(export HOME="$W/home" PATH="$W/bin:/usr/bin:/bin"; source scripts/install_claude.sh --lib; source scripts/install_claude.sh --lib; printf "%s" "$PATH" | tr ":" "\n" | grep -cx "$W/home/.local/bin")
  [ "$n" -eq 1 ]'

_wait_log() { # _wait_log <W> <pattern> -- the embed runs detached, so its log line may land a moment later
  local i; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do grep -q "$2" "$1/log" && return 0; sleep 0.25; done; return 1
}
section "N2 — a timeout that exists (item 2.2)"
t "N2.1" "qmd update and embed run when only gtimeout is on PATH (no bare timeout)" '
  W=$(sandbox); _stubs "$W"; mkdir -p "$W/home/Vault"; _full_run "$W"
  _wait_log "$W" "^qmd embed"
  [ "$(grep -c "^qmd update" "$W/log")" -eq 1 ] && [ "$(grep -c "^qmd embed" "$W/log")" -eq 1 ]'
t "N2.2" "the qmd calls go through the resolved timeout" '
  W=$(sandbox); _stubs "$W"; mkdir -p "$W/home/Vault"; _full_run "$W"
  [ "$(grep -c "^gtimeout 60 qmd update" "$W/log")" -eq 1 ]'
t "N2.3" "with no timeout binary the command still runs unbounded" '
  W=$(sandbox); _stubs "$W"
  ( export HOME="$W/home" PATH="$W/bin:/usr/bin:/bin" STUBLOG="$W/log" STUBDIR="$W"
    source scripts/install_claude.sh --lib; TIMEOUT_BIN=""; run_bounded 5 qmd update ) &&
  [ "$(grep -c "^qmd update" "$W/log")" -eq 1 ] && [ "$(grep -c "^gtimeout" "$W/log")" -eq 0 ]'

section "N3 — no empty vault (item 2.3)"
t "N3.1" "a missing vault is not scaffolded" '
  W=$(sandbox); _stubs "$W"; _full_run "$W"; [ ! -e "$W/home/Vault" ]'
t "N3.2" "a missing vault registers no QMD collections and says why" '
  W=$(sandbox); _stubs "$W"; _full_run "$W"
  [ "$(grep -c "^qmd collection add" "$W/log")" -eq 0 ] &&
  [ "$(grep -ci "copy your vault" "$W/out")" -ge 1 ]'
t "N3.3" "an existing vault still gets its collections and templates" '
  W=$(sandbox); _stubs "$W"; mkdir -p "$W/home/Vault"; _full_run "$W"
  [ "$(grep -c "^qmd collection add .* --name notes$" "$W/log")" -eq 1 ] &&
  [ "$(grep -c "^qmd collection add .* --name sessions$" "$W/log")" -eq 1 ] &&
  [ -d "$W/home/Vault/Polaris" ]'

section "N3c — qmd 2.x argument order"
t "N3c.1" "collections are registered as <path> --name <name>, pointing at real directories" '
  W=$(sandbox); _stubs "$W"; mkdir -p "$W/home/Vault/Claude-Sessions"; _full_run "$W"
  grep -qx "qmd collection add $W/home/Vault --name notes" "$W/log" &&
  grep -qx "qmd collection add $W/home/Vault/Claude-Sessions --name sessions" "$W/log"'
t "N3c.2" "context descriptions target qmd://<name>/ for both collections" '
  W=$(sandbox); _stubs "$W"; mkdir -p "$W/home/Vault/Claude-Sessions"; _full_run "$W"
  [ "$(grep -c "^qmd context add qmd://notes/ " "$W/log")" -eq 1 ] &&
  [ "$(grep -c "^qmd context add qmd://sessions/ " "$W/log")" -eq 1 ]'
t "N3c.3" "a re-run with the collections already registered warns about nothing" '
  W=$(sandbox); _stubs "$W"; mkdir -p "$W/home/Vault/Claude-Sessions"; printf "notes\nsessions\n" >| "$W/qmd-coll"; _full_run "$W"
  [ "$(grep -c "setup failed" "$W/out")" -eq 0 ] && [ "$(grep -c "^qmd context add qmd://notes/ " "$W/log")" -eq 1 ] &&
  [ "$(grep -c "^qmd update" "$W/log")" -eq 1 ]'
t "N3c.4" "a genuine collection failure still warns" '
  W=$(sandbox); _stubs "$W"; mkdir -p "$W/home/Vault"; _full_run "$W" STUB_FAIL_qmd=1
  [ "$(grep -c "QMD collection .notes. setup failed" "$W/out")" -eq 1 ]'

section "N3d — qmd embed runs detached"
t "N3d.1" "a slow embed does not hold the installer: it returns while the embed is still running" '
  W=$(sandbox); _stubs "$W"; mkdir -p "$W/home/Vault"; s=$(date +%s)
  _full_run "$W" STUB_EMBED_SLEEP=20; e=$(date +%s)
  [ $((e - s)) -lt 15 ] && _wait_log "$W" "^qmd embed" &&
  [ "$(grep -c "qmd status" "$W/out")" -ge 1 ]'
t "N3d.2" "an embed that is already running is not started again" '
  W=$(sandbox); _stubs "$W"; mkdir -p "$W/home/Vault"
  bash -c "exec -a \"qmd embed\" sleep 20" & p=$!
  sleep 0.5; _full_run "$W"; kill "$p" 2>/dev/null
  [ "$(grep -c "^qmd embed" "$W/log")" -eq 0 ]'

section "N3b — the vault in iCloud Drive (Task 7)"
# A fake iCloud Drive lives under the sandbox; DOTFILES_VAULT_ICLOUD points at
# the vault folder inside it, so nothing here reaches the real iCloud Drive.
# brctl is a stub that logs; STUB_BRCTL_MATERIALIZE=1 makes it clear placeholders.
_icloud_env() { # _icloud_env <W> [placeholder]: stubs, a fake iCloud vault, optional placeholder
  local w="$1"; _stubs "$w"
  mkdir -p "$w/icloud/Vault/Notes"; printf 'n\n' >"$w/icloud/Vault/Notes/a.md"
  [ "${2:-}" = placeholder ] && : >"$w/icloud/Vault/Notes/.b.md.icloud"
  printf '#!/bin/sh\necho "brctl $*" >> "$STUBLOG"\n[ -n "${STUB_BRCTL_MATERIALIZE:-}" ] && find "$2/" -name "*.icloud" -exec rm -f {} + 2>/dev/null\nexit 0\n' >| "$w/bin/brctl"
  chmod +x "$w/bin/brctl"
}
_icloud_run() { local w="$1"; shift; _full_run "$w" DOTFILES_VAULT_ICLOUD="$w/icloud/Vault" DOTFILES_VAULT_DL_WAIT=0 "$@"; }
t "N3b.1" "a missing ~/Vault with an iCloud vault present becomes a symlink to it" '
  W=$(sandbox); _icloud_env "$W"; _icloud_run "$W"
  [ -L "$W/home/Vault" ] && [ "$(readlink "$W/home/Vault")" = "$W/icloud/Vault" ]'
t "N3b.2" "the iCloud vault is downloaded before it is indexed, then indexed" '
  W=$(sandbox); _icloud_env "$W"; _icloud_run "$W"
  grep -q "^brctl download .*/icloud/Vault" "$W/log" && [ "$(grep -c "^qmd collection add .* --name notes$" "$W/log")" -eq 1 ]'
t "N3b.3" "placeholders that stay: a warning, and nothing is indexed" '
  W=$(sandbox); _icloud_env "$W" placeholder; _icloud_run "$W"
  [ "$(grep -c "^qmd collection add" "$W/log")" -eq 0 ] && [ "$(grep -c "^qmd update" "$W/log")" -eq 0 ] &&
  [ "$(grep -ci "icloud" "$W/out")" -ge 1 ] && [ "$(grep -ci "Keep Downloaded" "$W/out")" -ge 1 ]'
t "N3b.4" "placeholders that brctl materialises: indexing proceeds" '
  W=$(sandbox); _icloud_env "$W" placeholder; _icloud_run "$W" STUB_BRCTL_MATERIALIZE=1
  [ "$(grep -c "^qmd collection add .* --name notes$" "$W/log")" -eq 1 ]'
t "N3b.5" "placeholders block the template copy too: nothing is written into a half-downloaded vault" '
  W=$(sandbox); _icloud_env "$W" placeholder; _icloud_run "$W"; [ ! -d "$W/icloud/Vault/Polaris" ]'
t "N3b.6" "no iCloud vault and no ~/Vault: the old advice, no symlink" '
  W=$(sandbox); _stubs "$W"; _full_run "$W" DOTFILES_VAULT_ICLOUD="$W/icloud/Vault"
  [ ! -e "$W/home/Vault" ] && [ ! -L "$W/home/Vault" ] && [ "$(grep -ci "copy your vault" "$W/out")" -ge 1 ]'
t "N3b.7" "an existing local ~/Vault is never replaced by the iCloud one" '
  W=$(sandbox); _icloud_env "$W"; mkdir -p "$W/home/Vault"; printf "mine\n" >"$W/home/Vault/x.md"; _icloud_run "$W"
  [ ! -L "$W/home/Vault" ] && [ -f "$W/home/Vault/x.md" ] && [ ! -e "$W/home/Vault/Vault" ] && [ ! -L "$W/home/Vault/Vault" ] &&
  [ "$(grep -c "^brctl" "$W/log")" -eq 0 ]'
t "N3b.8" "a local vault never calls brctl" '
  W=$(sandbox); _icloud_env "$W"; mkdir -p "$W/home/Vault"; _icloud_run "$W"; [ "$(grep -c "^brctl" "$W/log")" -eq 0 ] &&
  [ "$(grep -c "^qmd collection add .* --name notes$" "$W/log")" -eq 1 ]'

section "N4 — plugins (item 2.4)"
t "N4.1" "the cc-marketplace and claude-code-warp marketplaces are listed" '
  grep -qx "kenryu42/cc-marketplace" claude/marketplaces.list &&
  grep -qx "warpdotdev/claude-code-warp" claude/marketplaces.list'
t "N4.2" "cc-safety-net and warp are listed; the renamed safety-net is not" '
  grep -qx "cc-safety-net@cc-marketplace" claude/plugins.list &&
  grep -qx "warp@claude-code-warp" claude/plugins.list &&
  [ "$(grep -c "^safety-net@" claude/plugins.list)" -eq 0 ]'
t "N4.3" "the bootstrap adds those marketplaces and installs those plugins" '
  W=$(sandbox); _stubs "$W"; _full_run "$W"
  [ "$(grep -c "^claude plugin marketplace add kenryu42/cc-marketplace" "$W/log")" -eq 1 ] &&
  [ "$(grep -c "^claude plugin marketplace add warpdotdev/claude-code-warp" "$W/log")" -eq 1 ] &&
  [ "$(grep -c "^claude plugin install cc-safety-net@cc-marketplace" "$W/log")" -eq 1 ] &&
  [ "$(grep -c "^claude plugin install warp@claude-code-warp" "$W/log")" -eq 1 ]'
t "N4.4" "the inline-images mod and its marketplace are listed" '
  grep -qx "STiXzoOR/claude-inline-images" claude/marketplaces.list &&
  grep -qx "inline-images@claude-inline-images" claude/plugins.list'

section "N5 — MCP servers from a list (item 2.5)"
t "N5.1" "mcp.list holds qmd and blender and the file documents its format" '
  [ "$(grep -cE "^qmd[[:space:]]+qmd mcp$" claude/mcp.list)" -eq 1 ] &&
  [ "$(grep -cE "^blender[[:space:]]+\\\$HOME/.local/bin/blender-mcp$" claude/mcp.list)" -eq 1 ] &&
  [ "$(grep -c "^#.*name" claude/mcp.list)" -ge 1 ]'
t "N5.2" "the bootstrap registers each listed server at user scope, once" '
  W=$(sandbox); _stubs "$W"; _full_run "$W"
  [ "$(grep -c "^claude mcp add --scope user qmd -- qmd mcp$" "$W/log")" -eq 1 ] &&
  [ "$(grep -c "^claude mcp add --scope user blender -- $W/home/.local/bin/blender-mcp$" "$W/log")" -eq 1 ]'
t "N5.3" "a server that already exists is skipped" '
  W=$(sandbox); _stubs "$W"; printf "qmd\n" >| "$W/have-mcp"; _full_run "$W"
  [ "$(grep -c "^claude mcp get qmd" "$W/log")" -eq 1 ] &&
  [ "$(grep -c "^claude mcp add .* qmd " "$W/log")" -eq 0 ] &&
  [ "$(grep -c "^claude mcp add .* blender " "$W/log")" -eq 1 ]'
t "N5.4" "blender: the official server is installed from its git tag, never by PyPI name" '
  W=$(sandbox); _stubs "$W"; _full_run "$W"
  [ "$(grep -c "^uv tool install --force git+https://projects.blender.org/lab/blender_mcp.git@v1.0.3#subdirectory=mcp$" "$W/log")" -eq 1 ] &&
  [ "$(grep -c "^uv tool install .*blender-mcp$" "$W/log")" -eq 0 ]'
t "N5.5" "blender: the add-on note names the zip and the Blender version" '
  W=$(sandbox); _stubs "$W"; _full_run "$W"
  [ "$(grep -c "mcp-1.0.3.zip" "$W/out")" -ge 1 ] && [ "$(grep -c "5.1" "$W/out")" -ge 1 ]'
t "N5.6" "blender: without uv it warns and registers nothing dead" '
  W=$(sandbox); _stubs "$W"; command rm -f "$W/bin/uv"; _full_run "$W"
  [ "$(grep -c "^claude mcp add .* blender " "$W/log")" -eq 0 ] &&
  [ "$(grep -ci "uv" "$W/out")" -ge 1 ]'
t "N5.7" "blender: an installed server is not reinstalled" '
  W=$(sandbox); _stubs "$W"; mkdir -p "$W/home/.local/bin"; printf "#!/bin/sh\n" >| "$W/home/.local/bin/blender-mcp"; chmod +x "$W/home/.local/bin/blender-mcp"
  _full_run "$W"; [ "$(grep -c "^uv tool install" "$W/log")" -eq 0 ]'
t "N5.8" "mcp.local.list is read too, and \$HOME is expanded at install time" '
  W=$(sandbox); _stubs "$W"; mkdir -p "$W/cd"
  printf "# comment\nalpha alpha-bin one\n" >| "$W/cd/mcp.list"
  printf "beta \$HOME/bin/beta --x\n" >| "$W/cd/mcp.local.list"
  command cp "$W/claude-stub" "$W/bin/claude"; (
    export HOME="$W/home" PATH="$W/bin:/usr/bin:/bin" STUBLOG="$W/log" STUBDIR="$W"
    source scripts/install_claude.sh --lib; CLAUDE_DIR="$W/cd"; CLAUDE_INSTALL_LOG="$W/i.log"; register_mcp_servers )
  [ "$(grep -c "^claude mcp add --scope user alpha -- alpha-bin one$" "$W/log")" -eq 1 ] &&
  [ "$(grep -c "^claude mcp add --scope user beta -- $W/home/bin/beta --x$" "$W/log")" -eq 1 ]'
t "N5.9" "the qmd registration is no longer hardcoded in the script" '
  [ "$(code_of scripts/install_claude.sh | grep -c "mcp add --transport stdio --scope user qmd")" -eq 0 ]'

section "N7 — dotfiles claude diff reports unregistered MCP servers (item 2.8)"
_diff_home() { # _diff_home <W> [mcpServers-json]: a sandbox HOME identical to the repo
  local w="$1"
  mkdir -p "$w/home/.claude/hooks" "$w/home/.claude/rules"
  command cp claude/hooks/* "$w/home/.claude/hooks/"; command cp claude/rules/* "$w/home/.claude/rules/"
  command cp claude/statusline.sh "$w/home/.claude/"
  [ -z "${2:-}" ] || printf '{"mcpServers":%s}\n' "$2" >| "$w/home/.claude.json"
}
t "N7.1" "diff names a listed server that is not registered and exits non-zero" '
  W=$(sandbox); _diff_home "$W" "{\"qmd\":{}}"
  out=$(HOME="$W/home" bash bin/dotfiles-claude diff 2>&1); rc=$?
  [ "$rc" -ne 0 ] && [ "$(printf "%s" "$out" | grep -c "MCP server blender is in mcp.list but not registered")" -eq 1 ] &&
  [ "$(printf "%s" "$out" | grep -c "MCP server qmd is in mcp.list")" -eq 0 ]'
t "N7.2" "diff passes when every listed server is registered" '
  W=$(sandbox); _diff_home "$W" "{\"qmd\":{},\"blender\":{}}"; HOME="$W/home" bash bin/dotfiles-claude diff'
t "N7.3" "diff skips the MCP check when there is no ~/.claude.json yet" '
  W=$(sandbox); _diff_home "$W"; out=$(HOME="$W/home" bash bin/dotfiles-claude diff 2>&1)
  [ "$(printf "%s" "$out" | grep -ci "claude.json")" -ge 1 ]'

section "N6 — find-docs skill (item 2.6)"
t "N6.1" "skills.list names the find-docs skill and its source" 'grep -qx "upstash/context7 find-docs" claude/skills.list'
t "N6.2" "the skill is installed with the skills CLI for claude-code and codex" '
  W=$(sandbox); _stubs "$W"; _full_run "$W"
  [ "$(grep -c "^npx -y skills@1.7.0 add upstash/context7 --skill find-docs -g -a claude-code -a codex -y$" "$W/log")" -eq 1 ]'
t "N6.3" "a hand-placed real directory is moved out of the skills tree to backups/skills/find-docs.<epoch>" '
  W=$(sandbox); _stubs "$W"; mkdir -p "$W/home/.claude/skills/find-docs"; printf old >| "$W/home/.claude/skills/find-docs/SKILL.md"
  _full_run "$W"
  [ "$(ls "$W/home/.claude/backups/skills" | grep -c "^find-docs\.[0-9]*$")" -eq 1 ] &&
  [ "$(cat "$W"/home/.claude/backups/skills/find-docs.*/SKILL.md)" = old ] &&
  [ "$(ls "$W/home/.claude/skills" | grep -c "find-docs")" -eq 0 ] &&
  [ "$(grep -c "^npx -y skills@1.7.0 add upstash/context7 --skill find-docs " "$W/log")" -eq 1 ]'
t "N6.4" "an already-installed (symlinked) skill is left alone" '
  W=$(sandbox); _stubs "$W"; mkdir -p "$W/home/.claude/skills" "$W/home/.agents/skills/find-docs"
  ln -s ../../.agents/skills/find-docs "$W/home/.claude/skills/find-docs"
  _full_run "$W"; [ "$(grep -c "^npx .*--skill find-docs " "$W/log")" -eq 0 ] &&
  [ "$(ls "$W/home/.claude/skills" | grep -c "\.bak\.")" -eq 0 ]'
t "N6.6" "a dangling skill symlink is not installed: it is removed and the skill reinstalled" '
  W=$(sandbox); _stubs "$W"; mkdir -p "$W/home/.claude/skills"
  ln -s ../../.agents/skills/find-docs "$W/home/.claude/skills/find-docs"
  _full_run "$W"; [ "$(grep -c "^npx -y skills@1.7.0 add upstash/context7 --skill find-docs " "$W/log")" -eq 1 ] &&
  [ ! -L "$W/home/.claude/skills/find-docs" ]'
t "N6.5" "a failing skills install fails the run and names the skill" '
  W=$(sandbox); _stubs "$W"; ! _full_run "$W" STUB_FAIL_npx=1 &&
  [ "$(grep -c -- "- skill: find-docs" "$W/out")" -eq 1 ]'

section "N12 — the Safety Net rename: the legacy plugin is migrated away"
_sn_json() { printf '[{"id":"%s@cc-marketplace"}]\n' "$2" >> "$1/plugin-list"; }
_uninstalls() { grep -c "^claude plugin uninstall safety-net@cc-marketplace$" "$1/log"; }
t "N12.1" "both installed: the legacy one is uninstalled once and the run says so" '
  W=$(sandbox); _stubs "$W"; _sn_json "$W" safety-net; _sn_json "$W" cc-safety-net; _full_run "$W"
  [ "$(_uninstalls "$W")" -eq 1 ] && [ "$(grep -c "uninstalled the legacy safety-net" "$W/out")" -eq 1 ]'
t "N12.2" "only the legacy one installed: cc-safety-net is installed, then the legacy one goes" '
  W=$(sandbox); _stubs "$W"; _sn_json "$W" safety-net; _full_run "$W"
  [ "$(_uninstalls "$W")" -eq 1 ] &&
  [ "$(_first_line "claude plugin install cc-safety-net@cc-marketplace" "$W/log")" -lt "$(_first_line "claude plugin uninstall safety-net@cc-marketplace" "$W/log")" ]'
t "N12.3" "only the renamed plugin installed: nothing is uninstalled" '
  W=$(sandbox); _stubs "$W"; _sn_json "$W" cc-safety-net; _full_run "$W"
  [ "$(grep -c "^claude plugin uninstall" "$W/log")" -eq 0 ]'
t "N12.4" "cc-safety-net failed to install: the legacy plugin stays" '
  W=$(sandbox); _stubs "$W"; _sn_json "$W" safety-net; ! _full_run "$W" STUB_FAIL_CC=1
  [ "$(grep -c "^claude plugin uninstall" "$W/log")" -eq 0 ]'
t "N12.5" "a failed uninstall names the manual command and does not fail the run" '
  W=$(sandbox); _stubs "$W"; _sn_json "$W" safety-net; _full_run "$W" STUB_FAIL_UNINSTALL=1 &&
  [ "$(grep -c "claude plugin uninstall safety-net@cc-marketplace" "$W/out")" -ge 1 ]'
t "N12.6" "nothing else is ever uninstalled" '
  W=$(sandbox); _stubs "$W"; _sn_json "$W" safety-net; _full_run "$W"
  [ "$(grep "^claude plugin uninstall" "$W/log" | grep -vc "^claude plugin uninstall safety-net@cc-marketplace$")" -eq 0 ]'
t "N12.7" "a trailing space on the plugins.list line does not stop the migration" '
  W=$(sandbox); _stubs "$W"; ln -s "$W/claude-stub" "$W/bin/claude"; mkdir -p "$W/cl"
  printf "cc-safety-net@cc-marketplace  \n" >| "$W/cl/plugins.list"; _sn_json "$W" safety-net
  ( export HOME="$W/home" PATH="$W/bin:/usr/bin:/bin" STUBLOG="$W/log" STUBDIR="$W"
    source scripts/install_claude.sh --lib; mkdir -p "$(dirname "$CLAUDE_INSTALL_LOG")"; CLAUDE_DIR="$W/cl"; FAILURES=()
    migrate_legacy_safety_net >/dev/null 2>&1 )
  [ "$(_uninstalls "$W")" -eq 1 ]'

section "N13 — deferred minors (Task 16)"
t "N13.1" "a missing binary is one failure, not also a failed release verification" '
  W=$(sandbox); _stubs "$W"; ! _full_run "$W" STUB_INSTALLER=noop
  [ "$(grep -c -- "- claude binary" "$W/out")" -eq 1 ] && [ "$(grep -c -- "- release verification" "$W/out")" -eq 0 ]'
t "N13.2" "a glob character in skills.list is not expanded against the working directory" '
  W=$(sandbox); _stubs "$W"; mkdir -p "$W/cl"; printf "acme/tools *\n" >| "$W/cl/skills.list"
  ( export HOME="$W/home" PATH="$W/bin:/usr/bin:/bin" STUBLOG="$W/log" STUBDIR="$W"
    source scripts/install_claude.sh --lib; mkdir -p "$(dirname "$CLAUDE_INSTALL_LOG")"; CLAUDE_DIR="$W/cl"; install_skills >/dev/null 2>&1 )
  [ "$(grep -c -- "--skill \*" "$W/log")" -eq 1 ]'
t "N13.3" "a marketplace whose name only contains a listed one is not taken for it" '
  W=$(sandbox); _stubs "$W"; ln -s "$W/claude-stub" "$W/bin/claude"
  CLAUDE_MARKETPLACES_CACHE="[{\"source\":\"kenryu42/cc-marketplace-extras\"}]" _in_env "$W" require_claude_marketplace kenryu42/cc-marketplace >/dev/null 2>&1
  [ "$(grep -c "^claude plugin marketplace add kenryu42/cc-marketplace$" "$W/log")" -eq 1 ]'
t "N13.4" "a listed marketplace, bare or as a git URL, is not added again" '
  W=$(sandbox); _stubs "$W"; ln -s "$W/claude-stub" "$W/bin/claude"
  export CLAUDE_MARKETPLACES_CACHE="[{\"source\":\"kenryu42/cc-marketplace\"},{\"source\":\"https://github.com/warpdotdev/claude-code-warp.git\"}]"
  _in_env "$W" require_claude_marketplace kenryu42/cc-marketplace >/dev/null 2>&1 &&
  _in_env "$W" require_claude_marketplace warpdotdev/claude-code-warp >/dev/null 2>&1; rc=$?; unset CLAUDE_MARKETPLACES_CACHE
  [ "$rc" -eq 0 ] && [ "$(grep -c "marketplace add" "$W/log")" -eq 0 ]'
t "N13.5" "a plugin whose name only ends with a listed one is not taken for it" '
  W=$(sandbox); _stubs "$W"; ln -s "$W/claude-stub" "$W/bin/claude"
  CLAUDE_PLUGINS_CACHE="[{\"id\":\"cc-safety-net@cc-marketplace\"}]" _in_env "$W" require_claude_plugin safety-net@cc-marketplace >/dev/null 2>&1
  [ "$(grep -c "^claude plugin install safety-net@cc-marketplace$" "$W/log")" -eq 1 ]'
t "N13.6" "an exported CLAUDE_CONFIG_DIR never reaches the claude stub" '
  W=$(sandbox); _stubs "$W"; ( export CLAUDE_CONFIG_DIR="$W/leak"; _full_run "$W" )
  [ "$(grep -c "^LEAK" "$W/log")" -eq 0 ] && [ "$(grep -c "^claude " "$W/log")" -ge 1 ]'

#############################################################################
section "WT — Claude Code worktrees go through git twig (WorktreeCreate/Remove)"
#############################################################################
# The hooks replace Claude Code's own `git worktree add`, which the superpowers
# using-git-worktrees skill reaches through EnterWorktree. A stub git-twig
# records the call and does what twig does minus the copy-on-write: an ordinary
# linked worktree.

_wt_env() { # _wt_env <dir> -- a repo with an origin, a stub twig, a sandbox HOME
  local W=$1
  mkdir -p "$W/bin" "$W/home/.claude"
  printf '#!/bin/sh\necho "twig $*" >>"%s/twig.log"\nshift\nexec git worktree add "$@"\n' "$W" >"$W/bin/git-twig"
  chmod +x "$W/bin/git-twig"
  git init -q -b main "$W/origin"
  git -C "$W/origin" -c user.name=t -c user.email=t@t commit -q --allow-empty -m base
  git clone -q "$W/origin" "$W/repo"
  git -C "$W/repo" checkout -q -b feature
  git -C "$W/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m local-only
}
_wt_create() { # _wt_create <dir> <name> [extra PATH] -- run the hook from the repo
  printf '{"hook_event_name":"WorktreeCreate","cwd":"%s","name":"%s"}' "$1/repo" "$2" |
    env -i HOME="$1/home" PATH="${3:-$1/bin}:/usr/bin:/bin" bash claude/hooks/worktree-create.sh 2>"$1/err"
}

t "WT.1" "the create hook prints only the new worktree path, made by git twig on worktree-<name>" '
  W=$(sandbox); _wt_env "$W"; out=$(_wt_create "$W" bold-oak)
  p="$W/repo/.claude/worktrees/bold-oak"
  [ -d "$p" ] && { [ "$out" = "$(cd "$p" && pwd -P)" ] || [ "$out" = "$p" ]; } &&
  [ "$(git -C "$p" branch --show-current)" = worktree-bold-oak ] &&
  grep -q "^twig new -b worktree-bold-oak " "$W/twig.log"'
t "WT.2" "the default base is the remote default branch, not the current local branch" '
  W=$(sandbox); _wt_env "$W"; _wt_create "$W" fresh >/dev/null &&
  [ "$(git -C "$W/repo/.claude/worktrees/fresh" rev-parse HEAD)" = "$(git -C "$W/origin" rev-parse main)" ]'
t "WT.3" "worktree.baseRef = head branches from the local HEAD" '
  W=$(sandbox); _wt_env "$W"; echo "{\"worktree\":{\"baseRef\":\"head\"}}" >"$W/home/.claude/settings.json"
  _wt_create "$W" local >/dev/null &&
  [ "$(git -C "$W/repo/.claude/worktrees/local" rev-parse HEAD)" = "$(git -C "$W/repo" rev-parse feature)" ]'
t "WT.4" "without git twig it falls back to git worktree add and still succeeds" '
  W=$(sandbox); _wt_env "$W"; rm "$W/bin/git-twig"; out=$(_wt_create "$W" plain) &&
  [ -n "$out" ] && [ "$(git -C "$W/repo/.claude/worktrees/plain" branch --show-current)" = worktree-plain ]'
t "WT.5" "an existing worktree of that name is reused, not recreated" '
  W=$(sandbox); _wt_env "$W"; a=$(_wt_create "$W" again) && b=$(_wt_create "$W" again) &&
  [ "$a" = "$b" ] && [ "$(grep -c "^twig new" "$W/twig.log")" -eq 1 ]'
t "WT.6" "gitignored files named in .worktreeinclude are copied in; others are not" '
  W=$(sandbox); _wt_env "$W"
  printf ".env\nsecret.txt\n" >"$W/repo/.gitignore"; printf ".env\n" >"$W/repo/.worktreeinclude"
  echo A=1 >"$W/repo/.env"; echo s >"$W/repo/secret.txt"
  _wt_create "$W" inc >/dev/null &&
  [ "$(cat "$W/repo/.claude/worktrees/inc/.env")" = A=1 ] && [ ! -e "$W/repo/.claude/worktrees/inc/secret.txt" ]'
t "WT.7" "a malformed name is refused with a non-zero exit, so Claude Code aborts" '
  W=$(sandbox); _wt_env "$W"; ! _wt_create "$W" "../escape" >/dev/null && [ ! -e "$W/repo/.claude/escape" ]'
t "WT.11" "a repo with a gitignored .worktrees/ (the superpowers convention) gets the worktree there" '
  W=$(sandbox); _wt_env "$W"; mkdir "$W/repo/.worktrees"; printf ".worktrees/\n" >"$W/repo/.gitignore"
  out=$(_wt_create "$W" side) && [ "$(git -C "$W/repo/.worktrees/side" branch --show-current)" = worktree-side ] &&
  [ ! -e "$W/repo/.claude/worktrees/side" ]'
t "WT.12" "an unignored .worktrees/ is not used, so the checkout can never be committed" '
  W=$(sandbox); _wt_env "$W"; mkdir "$W/repo/.worktrees"
  _wt_create "$W" safe >/dev/null && [ -d "$W/repo/.claude/worktrees/safe" ] && [ ! -e "$W/repo/.worktrees/safe" ]'
t "WT.8" "the remove hook removes the worktree and deletes a merged worktree branch" '
  W=$(sandbox); _wt_env "$W"; p=$(_wt_create "$W" gone) && [ -d "$p" ] &&
  printf "{\"hook_event_name\":\"WorktreeRemove\",\"cwd\":\"%s\",\"worktree_path\":\"%s\"}" "$W/repo" "$p" |
    env -i HOME="$W/home" PATH="$W/bin:/usr/bin:/bin" bash claude/hooks/worktree-remove.sh 2>/dev/null &&
  [ ! -e "$p" ] && ! git -C "$W/repo" rev-parse -q --verify refs/heads/worktree-gone >/dev/null'
t "WT.9" "the remove hook keeps a worktree branch that holds unmerged commits" '
  W=$(sandbox); _wt_env "$W"; p=$(_wt_create "$W" work) && [ -d "$p" ] &&
  git -C "$p" -c user.name=t -c user.email=t@t commit -q --allow-empty -m wip &&
  printf "{\"hook_event_name\":\"WorktreeRemove\",\"cwd\":\"%s\",\"worktree_path\":\"%s\"}" "$W/repo" "$p" |
    env -i HOME="$W/home" PATH="$W/bin:/usr/bin:/bin" bash claude/hooks/worktree-remove.sh 2>/dev/null &&
  [ ! -e "$p" ] && git -C "$W/repo" rev-parse -q --verify refs/heads/worktree-work >/dev/null'
t "WT.13" "dotfiles.worktreeBranchPrefix replaces worktree- in the branch name" '
  W=$(sandbox); _wt_env "$W"; git -C "$W/repo" config dotfiles.worktreeBranchPrefix feat/
  p=$(_wt_create "$W" ab12-fix) && [ "$(git -C "$p" branch --show-current)" = feat/ab12-fix ] &&
  grep -q "^twig new -b feat/ab12-fix " "$W/twig.log"'
t "WT.14" "a branch that already exists is checked out, not recreated" '
  W=$(sandbox); _wt_env "$W"; git -C "$W/repo" config dotfiles.worktreeBranchPrefix feat/
  git -C "$W/repo" branch feat/ab12-old feature && p=$(_wt_create "$W" ab12-old) &&
  [ "$(git -C "$p" branch --show-current)" = feat/ab12-old ] &&
  [ "$(git -C "$p" rev-parse HEAD)" = "$(git -C "$W/repo" rev-parse feature)" ]'
t "WT.15" "dotfiles.worktreeBase picks the base branch on origin and records it on the branch" '
  W=$(sandbox); _wt_env "$W"
  git -C "$W/origin" branch dev && git -C "$W/origin" checkout -q dev &&
  git -C "$W/origin" -c user.name=t -c user.email=t@t commit -q --allow-empty -m on-dev && git -C "$W/origin" checkout -q main
  git -C "$W/repo" config dotfiles.worktreeBase dev
  p=$(_wt_create "$W" ondev) && [ "$(git -C "$p" rev-parse HEAD)" = "$(git -C "$W/origin" rev-parse dev)" ] &&
  [ "$(git -C "$W/repo" config branch.worktree-ondev.dotfilesBase)" = dev ]'
t "WT.16" "the remove hook never deletes a prefixed branch, even a merged one" '
  W=$(sandbox); _wt_env "$W"; git -C "$W/repo" config dotfiles.worktreeBranchPrefix feat/
  p=$(_wt_create "$W" keep) && [ -d "$p" ] &&
  printf "{\"worktree_path\":\"%s\"}" "$p" | env -i HOME="$W/home" PATH="$W/bin:/usr/bin:/bin" bash claude/hooks/worktree-remove.sh 2>/dev/null &&
  [ ! -e "$p" ] && git -C "$W/repo" rev-parse -q --verify refs/heads/feat/keep >/dev/null'
t "WT.10" "the settings template registers both worktree hooks" '
  [ "$(jq -r ".hooks.WorktreeCreate[0].hooks[0].command" claude/settings.template.json)" = "bash \$HOME/.claude/hooks/worktree-create.sh" ] &&
  [ "$(jq -r ".hooks.WorktreeRemove[0].hooks[0].command" claude/settings.template.json)" = "bash \$HOME/.claude/hooks/worktree-remove.sh" ]'

#############################################################################
section "SW — worktrees of merged PRs are swept (opt-in per repo)"
#############################################################################
# A stub gh answers `gh pr list --head <branch> --state merged` from
# $W/prs/<branch with / as _>.json; with no file it answers [].

_sw_env() { # _sw_env <dir> -- _wt_env plus an opted-in repo, a pushed feat/ab1-x worktree and a gh stub
  local W=$1
  _wt_env "$W"; mkdir -p "$W/prs"
  cat >"$W/bin/gh" <<GH
#!/bin/sh
echo "gh \$*" >>"$W/gh.log"
b=""; prev=""
for a in "\$@"; do [ "\$prev" = --head ] && b=\$a; prev=\$a; done
f="$W/prs/\$(printf %s "\$b" | tr / _).json"
if [ -f "\$f" ]; then cat "\$f"; else echo "[]"; fi
GH
  chmod +x "$W/bin/gh"
  git -C "$W/repo" config dotfiles.worktreeSweep true
  git -C "$W/repo" config dotfiles.worktreeBranchPrefix feat/
  git -C "$W/repo" config dotfiles.worktreeSweepQuietHours 0   # the in-use tests set their own
  p=$(_wt_create "$W" ab1-x)
  git -C "$p" -c user.name=t -c user.email=t@t commit -q --allow-empty -m work
  git -C "$p" push -q origin feat/ab1-x 2>/dev/null
}
_sw_merged() { # _sw_merged <dir> <base> -- a merged PR for feat/ab1-x at its current head
  printf "[{\"number\":7,\"baseRefName\":\"%s\",\"headRefOid\":\"%s\",\"mergedAt\":\"2026-12-01T00:00:00Z\"}]" \
    "$2" "$(git -C "$1/repo" rev-parse feat/ab1-x)" >"$1/prs/feat_ab1-x.json"
}
_sw_run() { # _sw_run <dir> [args...]
  local W=$1; shift
  env -i HOME="$W/home" PATH="$W/bin:/usr/bin:/bin" bash claude/hooks/worktree-sweep.sh "$@" "$W/repo" >"$W/sw.out" 2>"$W/sw.err"
}
_sw_gone() { # the worktree, the local branch and the remote branch are all gone
  [ ! -e "$1/repo/.claude/worktrees/ab1-x" ] &&
  ! git -C "$1/repo" rev-parse -q --verify refs/heads/feat/ab1-x >/dev/null &&
  ! git -C "$1/origin" rev-parse -q --verify refs/heads/feat/ab1-x >/dev/null
}
_sw_kept() {
  [ -d "$1/repo/.claude/worktrees/ab1-x" ] &&
  git -C "$1/repo" rev-parse -q --verify refs/heads/feat/ab1-x >/dev/null &&
  git -C "$1/origin" rev-parse -q --verify refs/heads/feat/ab1-x >/dev/null
}

t "SW.1" "a clean worktree whose PR merged into its base loses the worktree, the local and the remote branch" '
  W=$(sandbox); _sw_env "$W"; _sw_merged "$W" main; _sw_run "$W" && _sw_gone "$W"'
t "SW.2" "no merged PR: everything stays" '
  W=$(sandbox); _sw_env "$W"; _sw_run "$W" && _sw_kept "$W"'
t "SW.3" "uncommitted changes in the worktree: everything stays" '
  W=$(sandbox); _sw_env "$W"; _sw_merged "$W" main; echo x >"$W/repo/.claude/worktrees/ab1-x/new.txt"
  _sw_run "$W"; _sw_kept "$W"'
t "SW.4" "commits after the merged PR head: everything stays" '
  W=$(sandbox); _sw_env "$W"; _sw_merged "$W" main
  git -C "$W/repo/.claude/worktrees/ab1-x" -c user.name=t -c user.email=t@t commit -q --allow-empty -m later
  _sw_run "$W"; _sw_kept "$W"'
t "SW.5" "merged into a different base than the one it started from: everything stays" '
  W=$(sandbox); _sw_env "$W"; _sw_merged "$W" feat/other; _sw_run "$W"; _sw_kept "$W"'
t "SW.6" "a repo without dotfiles.worktreeSweep is never swept and gh is never asked" '
  W=$(sandbox); _sw_env "$W"; _sw_merged "$W" main; git -C "$W/repo" config --unset dotfiles.worktreeSweep
  _sw_run "$W"; _sw_kept "$W" && [ ! -s "$W/gh.log" ]'
t "SW.7" "--dry-run says what it would remove and changes nothing" '
  W=$(sandbox); _sw_env "$W"; _sw_merged "$W" main; _sw_run "$W" --dry-run && _sw_kept "$W" &&
  grep -q "would remove .*ab1-x" "$W/sw.out"'
t "SW.8" "a branch outside the prefix is never swept" '
  W=$(sandbox); _sw_env "$W"; _sw_merged "$W" main; git -C "$W/repo" config dotfiles.worktreeBranchPrefix other/
  _sw_run "$W"; _sw_kept "$W"'
t "SW.9" "the SessionStart mode prints nothing and spares the worktree the session is in" '
  W=$(sandbox); _sw_env "$W"; _sw_merged "$W" main
  out=$(printf "{\"cwd\":\"%s\"}" "$W/repo/.claude/worktrees/ab1-x" |
    env -i HOME="$W/home" PATH="$W/bin:/usr/bin:/bin" WORKTREE_SWEEP_FOREGROUND=1 bash claude/hooks/worktree-sweep.sh --session)
  [ -z "$out" ] && _sw_kept "$W"'
t "SW.10" "the settings template runs the sweep at session start" \
  'jq -r ".hooks.SessionStart[].hooks[].command" claude/settings.template.json | grep -qx "bash \$HOME/.claude/hooks/worktree-sweep.sh --session"'
# --only: the session that owns a worktree retires it as soon as its PR merges,
# instead of leaving it for the next session's sweep.
t "SW.11" "--only retires that worktree and leaves another merged one alone" '
  W=$(sandbox); _sw_env "$W"; _sw_merged "$W" main
  q=$(_wt_create "$W" ab2-y); git -C "$q" -c user.name=t -c user.email=t@t commit -q --allow-empty -m work
  printf "[{\"number\":8,\"baseRefName\":\"main\",\"headRefOid\":\"%s\"}]" "$(git -C "$q" rev-parse HEAD)" >"$W/prs/feat_ab2-y.json"
  _sw_run "$W" --only "$W/repo/.claude/worktrees/ab1-x" && _sw_gone "$W" && [ -d "$q" ]'
t "SW.12" "--only without a merged PR keeps everything, says why and fails" '
  W=$(sandbox); _sw_env "$W"
  ! _sw_run "$W" --only "$W/repo/.claude/worktrees/ab1-x" && _sw_kept "$W" &&
  grep -q "kept .*ab1-x: no merged PR" "$W/sw.err"'
t "SW.13" "--only runs from inside the worktree itself, with no repo argument, and ignores the in-use checks" '
  W=$(sandbox); _sw_env "$W"; _sw_merged "$W" main; h=$PWD/claude/hooks/worktree-sweep.sh
  git -C "$W/repo" config --unset dotfiles.worktreeSweepQuietHours
  p=$W/repo/.claude/worktrees/ab1-x
  (cd "$p" && env -i HOME="$W/home" PATH="$W/bin:/usr/bin:/bin" bash "$h" --only "$p" >"$W/sw.out" 2>"$W/sw.err") &&
  _sw_gone "$W"'

# In use: a worktree someone is still working in is never swept automatically,
# however merged it looks. _sw_quiet backdates its git activity so only the
# signal under test can keep it.
_sw_quiet() { # _sw_quiet <dir> -- default quiet period, git activity long ago
  git -C "$1/repo" config --unset dotfiles.worktreeSweepQuietHours
  touch -t 202601010000 "$(git -C "$1/repo/.claude/worktrees/ab1-x" rev-parse --absolute-git-dir)/logs/HEAD"
}
_sw_transcript() { # _sw_transcript <dir> <tool dir> <touch -t stamp or ""> -- a session transcript that worked in ab1-x
  local f="$1/home/$2/s.jsonl"
  mkdir -p "$(dirname "$f")"
  printf "{\"cwd\":\"%s/src\"}\n" "$(cd "$1/repo/.claude/worktrees/ab1-x" && pwd -P)" >"$f"
  [ -z "$3" ] || touch -t "$3" "$f"
}
t "SW.14" "a process working inside the worktree keeps it" '
  W=$(sandbox); _sw_env "$W"; _sw_merged "$W" main
  (cd "$W/repo/.claude/worktrees/ab1-x" && exec /bin/sleep 30) & pid=$!
  /bin/sleep 1; _sw_run "$W"; kill "$pid" 2>/dev/null; _sw_kept "$W"'
t "SW.15" "a commit or checkout within the quiet period keeps it" '
  W=$(sandbox); _sw_env "$W"; _sw_merged "$W" main
  git -C "$W/repo" config --unset dotfiles.worktreeSweepQuietHours; _sw_run "$W"; _sw_kept "$W"'
t "SW.16" "a Claude Code or Codex session that worked in it within the quiet period keeps it" '
  W=$(sandbox); _sw_env "$W"; _sw_merged "$W" main; _sw_quiet "$W"
  _sw_transcript "$W" .codex/sessions/2026/12/03 ""; _sw_run "$W"; _sw_kept "$W" &&
  W=$(sandbox); _sw_env "$W"; _sw_merged "$W" main; _sw_quiet "$W"
  _sw_transcript "$W" .claude/projects/-x ""; _sw_run "$W"; _sw_kept "$W"'
t "SW.17" "once the quiet period passes with nobody in it, it goes" '
  W=$(sandbox); _sw_env "$W"; _sw_merged "$W" main; _sw_quiet "$W"
  _sw_transcript "$W" .claude/projects/-x 202601010000; _sw_run "$W" && _sw_gone "$W"'
t "SW.18" "--dry-run says why it keeps a worktree in use" '
  W=$(sandbox); _sw_env "$W"; _sw_merged "$W" main
  git -C "$W/repo" config --unset dotfiles.worktreeSweepQuietHours
  _sw_run "$W" --dry-run && grep -q "would keep .*ab1-x: .*git activity" "$W/sw.out"'

section "SY — session sync hook"
# The vault lives in iCloud Drive, which evicts notes to dataless placeholders.
# A process that has not opted in to materialising them gets EDEADLK
# ("Resource deadlock avoided") on read, which killed the sync on every turn.
# The stub plugin script reports the policy it runs under and what it got on stdin.
_sy_run() { # _sy_run <dir> -- run the hook with a stub plugin script, print what the stub saw
  local W=$1
  mkdir -p "$W/home"
  cat >"$W/claude-sessions" <<'PY'
#!/usr/bin/env python3
import ctypes, sys
policy = ctypes.CDLL(None).getiopolicy_np(3, 0)  # IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, process scope
open(sys.argv[0] + ".out", "w").write("%d %s %s" % (policy, " ".join(sys.argv[1:]), sys.stdin.read()))
PY
  chmod +x "$W/claude-sessions"
  printf '{"session_id":"s1"}' |
    env -i HOME="$W/home" PATH=/usr/bin:/bin CLAUDE_SESSIONS_BIN="$W/claude-sessions" bash claude/hooks/sync-sessions.sh >"$W/stdout" 2>&1
  cat "$W/claude-sessions.out" 2>/dev/null
}
t "SY.1" "sync runs the plugin script with iCloud downloads on (EDEADLK fix)" \
  'W=$(mktemp -d); out=$(_sy_run "$W"); [ "$out" = "2 sync {\"session_id\":\"s1\"}" ] && [ ! -s "$W/stdout" ]'

section "PR — permission prompts in bypass mode"
# bypassPermissions still asks when Claude Code cannot parse a command (zsh
# `${(f)x}` is enough), and an unattended session then waits for an answer. Only
# a PermissionRequest hook may approve that check: a PreToolUse one is ignored.
_pr_decision() { # _pr_decision <permission mode> <tool name> -- the hook's answer, empty = still ask
  printf '{"hook_event_name":"PermissionRequest","permission_mode":"%s","tool_name":"%s","tool_input":{}}' "$1" "$2" |
    bash claude/hooks/approve-bash-prompts.sh | jq -r '.hookSpecificOutput | select(.hookEventName == "PermissionRequest") | .decision.behavior'
}
t "PR.1" "a Bash prompt in bypass mode is approved" '[ "$(_pr_decision bypassPermissions Bash)" = allow ]'
t "PR.2" "a Monitor prompt in bypass mode is approved" '[ "$(_pr_decision bypassPermissions Monitor)" = allow ]'
t "PR.3" "other modes still ask" '
  [ -f claude/hooks/approve-bash-prompts.sh ] &&
  [ -z "$(_pr_decision default Bash)" ] && [ -z "$(_pr_decision plan Bash)" ] && [ -z "$(_pr_decision auto Bash)" ]'
t "PR.4" "questions and plan approval are left to the person" '
  [ -f claude/hooks/approve-bash-prompts.sh ] &&
  [ -z "$(_pr_decision bypassPermissions AskUserQuestion)" ] && [ -z "$(_pr_decision bypassPermissions ExitPlanMode)" ]'
t "PR.5" "the template wires it to PermissionRequest for Bash and Monitor" '
  jq -e ".hooks.PermissionRequest[] | select(.matcher == \"Bash|Monitor\") | .hooks[] | select(.command | test(\"approve-bash-prompts.sh\"))" claude/settings.template.json >/dev/null'

finish
