#!/usr/bin/env bash
#
# tests/apps.sh -- bin/dotfiles-apps: app-settings backup with mackup in copy
# mode (Task 6 of the 2026-09-29 new-Mac readiness work).
#
# HERMETIC. Every run uses a sandbox HOME (with XDG_CONFIG_HOME inside it,
# because mackup refuses one outside $HOME), a sandbox stand-in for iCloud
# Drive (DOTFILES_APPS_STORE), and stubs on PATH for mackup, pgrep, killall,
# brctl, scutil and plutil that log their argv. Nothing here touches the real
# HOME, the real iCloud Drive, cfprefsd or launchd. A real mackup is used only
# for the read-only `check` of the shipped allowlist, and only when installed.
# shellcheck disable=SC2016
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# APPS_ONLY="H R": run only the tests whose id starts with one of these.
if [ -n "${APPS_ONLY:-}" ]; then
  eval "$(declare -f t | sed '1s/^t /_t_real /')"
  t() { local p; for p in $APPS_ONLY; do case "$1" in "$p"*) _t_real "$@"; return ;; esac; done; }
fi

APPS=bin/dotfiles-apps

# Real mackup is only used for the read-only `check` of the shipped allowlist.
# Without it those two tests pass vacuously, so say so out loud.
HAVE_PLUTIL=0
[ -x /usr/bin/plutil ] && HAVE_PLUTIL=1
[ "$HAVE_PLUTIL" -eq 1 ] || printf '%sSKIP%s H26 needs the real /usr/bin/plutil\n' "$RED" "$RESET"
# The real mackup is slow to start (Python) and reads a real install, so tests
# that run it are opt-in: DOTFILES_TEST_REAL_MACKUP=1.
HAVE_MACKUP=0
if [ "${DOTFILES_TEST_REAL_MACKUP:-}" != 1 ]; then
  printf '%sSKIP%s tests that run the real mackup (G2.16, C12): set DOTFILES_TEST_REAL_MACKUP=1 to include them\n' "$RED" "$RESET"
elif [ -x /opt/homebrew/bin/mackup ]; then
  HAVE_MACKUP=1
else
  printf '%sSKIP%s tests that need a real mackup (G2.16, C12): /opt/homebrew/bin/mackup is not installed\n' "$RED" "$RESET"
fi
PLIST_OK='<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>k</key><string>v</string></dict></plist>'

# shared_stubs: the stub binaries, written once per run into $SHARED_STUBS and
# symlinked into every sandbox. macOS scans an executable the first time it is
# run, about a second each; a fresh copy of six stubs per test made this suite
# take over ten minutes. A symlink to an already-run file is not scanned again.
SHARED_STUBS="$_sandbox_root/shared-stubs"
shared_stubs() {
  [ -x "$SHARED_STUBS/plutil" ] && return 0
  mkdir -p "$SHARED_STUBS" || return 1
  cp tests/fixtures/mackup-stub "$SHARED_STUBS/mackup"
  printf '#!/bin/sh\necho "pgrep $*" >>"$STUB_LOG"\n[ "$1" = "-x" ] && [ -f "$STUB_RUNNING" ] && grep -Fxq -- "$2" "$STUB_RUNNING"\n' >"$SHARED_STUBS/pgrep"
  printf '#!/bin/sh\necho "killall $*" >>"$STUB_LOG"\n' >"$SHARED_STUBS/killall"
  printf '#!/bin/sh\necho "brctl $*" >>"$STUB_LOG"\n[ "${STUB_BRCTL_MATERIALIZE:-}" = 1 ] && find "$2" -name "*.icloud" -exec rm -f {} + 2>/dev/null\nexit 0\n' >"$SHARED_STUBS/brctl"
  printf '#!/bin/sh\nprintf "%%s\\n" "${STUB_HOSTNAME:-My Mac_mini.local}"\n' >"$SHARED_STUBS/scutil"
  printf '#!/bin/sh\necho "plutil $*" >>"$STUB_LOG"\n[ -n "${STUB_PLUTIL_LAX:-}" ] && [ -s "$2" ] && exit 0\n[ -s "$2" ] && grep -q "<plist" "$2"\n' >"$SHARED_STUBS/plutil"
  chmod +x "$SHARED_STUBS/"*
}

# mkenv <W>: a sandbox HOME, stubs, fixture app definitions and a fixture
# allowlist (alpha, beta). Everything the tool reads or writes lives under W.
mkenv() {
  local w="$1" h="$1/home"
  mkdir -p "$h/Library/Preferences" "$h/Library/Application Support/Beta" \
    "$h/.config" "$w/stubs" "$w/defs" "$w/cfg" "$w/icloud"
  printf '%s\n' "$PLIST_OK" >"$h/Library/Preferences/com.example.alpha.plist"
  printf '{"a":1}\n' >"$h/Library/Application Support/Beta/settings.json"
  local n
  shared_stubs
  for n in mackup pgrep killall brctl scutil plutil; do ln -s "$SHARED_STUBS/$n" "$w/stubs/$n"; done
  add_app "$w" alpha "Library/Preferences/com.example.alpha.plist"
  add_app "$w" beta "Library/Application Support/Beta"
  set_allow "$w" alpha beta
}

# add_app <W> <name> <relative path>...: a fixture app definition.
add_app() {
  local w="$1" name="$2"; shift 2
  { printf '[application]\nname = %s\n\n[configuration_files]\n' "$name"; printf '%s\n' "$@"; } >"$w/defs/$name.cfg"
}

# set_allow <W> <app>...: the fixture allowlist plus a process mapping for each.
set_allow() {
  local w="$1" a; shift
  { printf '[storage]\nengine = file_system\npath = x\ndirectory = Mackup\n\n[applications_to_sync]\n'; printf '%s\n' "$@"; } >"$w/cfg/mackup.cfg"
  : >"$w/cfg/processes.list"
  for a in "$@"; do printf '%s|%sProc\n' "$a" "$a" >>"$w/cfg/processes.list"; done
}

# run_apps <args>: run the tool against the sandbox in $W. $APPS_ENV adds
# VAR=value pairs (no spaces) and $APPS_DF points DOTFILES_DIR elsewhere.
run_apps() {
  # shellcheck disable=SC2086
  env -i HOME="$W/home" XDG_CONFIG_HOME="$W/home/.config" PATH="$W/stubs:/usr/bin:/bin" \
    DOTFILES_DIR="${APPS_DF:-$ROOT_DIR}" DOTFILES_APPS_STORE="$W/icloud" \
    DOTFILES_MACHINE_NAME=macA DOTFILES_APPS_CFG="$W/cfg/mackup.cfg" \
    DOTFILES_APPS_DL_WAIT=0 DOTFILES_APPS_DL_POLL=0 DOTFILES_JEV_LOCAL_ZSH="$W/no-local.zsh" STUB_LOG="$W/log" STUB_DEFS="$W/defs" STUB_RUNNING="$W/running" \
    ${APPS_ENV:-} bash "$ROOT_DIR/$APPS" "$@"
}

# refused <pattern> <args>: the tool exits non-zero AND says <pattern>. A bare
# `! run_apps ...` also passes when the script is missing or crashes.
refused() {
  local pat="$1" out rc; shift
  out=$(run_apps "$@" 2>&1); rc=$?
  [ "$rc" -ne 0 ] && [ "$(printf '%s\n' "$out" | grep -c -- "$pat")" -ge 1 ]
}

# newenv: a fresh sandbox with the fixture environment; prints its path.
newenv() { local w; w=$(sandbox) || return 1; mkenv "$w"; printf '%s' "$w"; }

#############################################################################
section "G1 -- the shipped allowlist (config/mackup)"
#############################################################################
CFG=config/mackup/mackup.cfg
allow_of() { awk '/^\[/ { s = ($0 == "[applications_to_sync]"); next } s && NF && $0 !~ /^#/ { print }' "$CFG"; }

t "G1.1" "file_system engine, staging path relative to HOME" \
  '[ "$(sed -n "s/^engine *= *//p" $CFG)" = file_system ] &&
   p=$(sed -n "s/^path *= *//p" $CFG) && [ -n "$p" ] && [ "${p#/}" = "$p" ] && [ "${p#~}" = "$p" ]'
t "G1.2" "allowlist is not empty (an empty one makes mackup sync every app)" \
  '[ "$(allow_of | wc -l | tr -d " ")" -ge 1 ]'
t "G1.3" "every allowlisted app has a process mapping for the restore guard" \
  '(for a in $(allow_of); do grep -q "^$a|" config/mackup/processes.list || exit 1; done)'
t "G1.4" "every custom definition has a name and a configuration_files section" \
  '(for f in config/mackup/applications/*.cfg; do
     grep -q "^\[application\]" "$f" && grep -q "^name = " "$f" && grep -q "^\[configuration_files\]" "$f" || exit 1
   done)'
t "G1.5" "Shottr has a definition for its preferences plist" \
  'grep -q "^Library/Preferences/cc.ffitch.shottr.plist$" config/mackup/applications/shottr.cfg'
t "G1.6" "no definition or config carries an absolute home path" \
  '[ "$(grep -rl "/Users/" config/mackup | wc -l | tr -d " ")" -eq 0 ]'
t "G1.7" "the proxyman definition copies preferences only (certificates stay local)" \
  'body=$(code_of config/mackup/applications/proxyman-setapp.cfg); [ "$(printf "%s\n" "$body" | grep -c "Application Support")" -eq 0 ]'

#############################################################################
section "G2 -- overlap guard (dotfiles-apps check)"
#############################################################################
t "G2.1" "the fixture allowlist passes" \
  'W=$(newenv); run_apps check'
t "G2.2" "an app covering a stowed runcom file fails, naming app and path" \
  'W=$(newenv); add_app "$W" zshapp ".zshrc"; set_allow "$W" alpha zshapp
   out=$(run_apps check 2>&1); rc=$?
   [ "$rc" -ne 0 ] && printf "%s\n" "$out" | grep -q "zshapp" && printf "%s\n" "$out" | grep -q "\.zshrc"'
t "G2.3" "an app covering a stowed config/ directory fails" \
  'W=$(newenv); add_app "$W" gitapp ".config/git/config"; set_allow "$W" alpha gitapp
   out=$(run_apps check 2>&1); rc=$?
   [ "$rc" -ne 0 ] && printf "%s\n" "$out" | grep -q "gitapp"'
t "G2.4" "an app covering a parent of a stowed path fails too" \
  'W=$(newenv); add_app "$W" cfgapp ".config"; set_allow "$W" alpha cfgapp
   refused OVERLAP check'
t "G2.5" "an app covering a claude/ target fails" \
  'W=$(newenv); add_app "$W" claudeapp ".claude/settings.json"; set_allow "$W" alpha claudeapp
   refused OVERLAP check'
t "G2.6" "an app covering a codex/ target fails" \
  'W=$(newenv); add_app "$W" codexapp ".codex/config.toml"; set_allow "$W" alpha codexapp
   refused OVERLAP check'
t "G2.7" "an app covering a vscode, claude/ or codex/ target fails (no defaults script re-applies them)" \
  'W=$(newenv); rc=0
   for p in "Library/Application Support/Code/User/settings.json" ".claude/settings.json" ".codex/config.toml"; do
     add_app "$W" appsapp "$p"; set_allow "$W" alpha appsapp
     refused OVERLAP check || rc=1
   done; [ "$rc" -eq 0 ]'
t "G2.7b" "an apps/ target that macos/defaults-<app>.sh COPIES (warp, vlc, terminal) passes with an info line" \
  'W=$(newenv); rc=0
   for p in ".warp/settings.toml" "Library/Preferences/org.videolan.vlc/vlcrc" "Library/Preferences/com.apple.Terminal.plist"; do
     add_app "$W" appsapp "$p"; set_allow "$W" alpha appsapp
     out=$(run_apps check 2>&1) && ! printf "%s\n" "$out" | grep -q OVERLAP && printf "%s\n" "$out" | grep -q "^info: appsapp" || rc=1
   done; [ "$rc" -eq 0 ]'
t "G2.7c" "an apps/ target that macos/defaults-<app>.sh SYMLINKS into the repo (gitkraken, xcode, vscode) is a hard failure" \
  'W=$(newenv); rc=0
   for p in ".gitkraken/profiles" ".gitkraken/themes/nord-dark.jsonc" "Library/Developer/Xcode/UserData/FontAndColorThemes/Nord.xccolortheme" "Library/Application Support/Code/User/settings.json"; do
     add_app "$W" appsapp "$p"; set_allow "$W" alpha appsapp
     refused OVERLAP check || rc=1
   done; [ "$rc" -eq 0 ]'
# A restored CodexBar plist carries the other Mac's iCloud Sync device id, so two
# Macs would sync as one; apps/codexbar and CodexBar's own sync own it instead.
t "G2.7g" "an app covering the CodexBar preferences or config is a hard failure (apps/codexbar owns them)" \
  'W=$(newenv); rc=0
   for p in "Library/Preferences/com.steipete.codexbar.plist" ".config/codexbar/config.json" ".codexbar/config.json"; do
     add_app "$W" appsapp "$p"; set_allow "$W" alpha appsapp
     refused OVERLAP check || rc=1
   done; [ "$rc" -eq 0 ]'
# mkdf <W> <empty>: a DOTFILES_DIR fixture whose runcom/config/macos are the
# real ones except the named one, which is an empty directory.
mkdf() {
  local w="$1" x d
  mkdir -p "$w/df/apps"
  for d in gitkraken terminal vlc vscode warp xcode; do mkdir -p "$w/df/apps/$d"; done
  for x in runcom config macos claude codex; do
    if [ "$x" = "$2" ]; then mkdir -p "$w/df/$x"; else ln -s "$ROOT_DIR/$x" "$w/df/$x"; fi
  done
}
mkdf_macos() { mkdf "$1" macos; cp -R "$ROOT_DIR/macos/." "$1/df/macos/"; }
t "G2.7d" "an apps/ target whose defaults script has no copy marker is hard, even if it links through a variable" \
  'W=$(newenv); mkdf_macos "$W"; printf "%s\n" "LN=ln" "\$LN -sf src dst" >>"$W/df/macos/defaults-vlc.sh"
   sed -i.bak "/dotfiles-apps: copies/d" "$W/df/macos/defaults-vlc.sh"
   add_app "$W" vapp "Library/Preferences/org.videolan.vlc/vlcrc"; set_allow "$W" alpha vapp
   APPS_DF="$W/df" refused OVERLAP check'
t "G2.7e" "a copy marker plus an ln anywhere in the script fails the check" \
  'W=$(newenv); mkdf_macos "$W"; printf "%s\n" "/bin/ln -sf src dst" >>"$W/df/macos/defaults-vlc.sh"
   grep -q "dotfiles-apps: copies" "$W/df/macos/defaults-vlc.sh" &&
   add_app "$W" vapp "Library/Preferences/org.videolan.vlc/vlcrc"; set_allow "$W" alpha vapp
   APPS_DF="$W/df" refused "marker" check'
t "G2.7f" "only terminal, vlc and warp carry the copy marker" \
  '[ "$(grep -l "dotfiles-apps: copies" macos/defaults-*.sh | tr "\n" " ")" = "macos/defaults-terminal.sh macos/defaults-vlc.sh macos/defaults-warp.sh " ]'
t "G2.8" "an app whose plist is a domain macos/defaults*.sh writes passes, with one info line naming app and domain" \
  'W=$(newenv); add_app "$W" domapp "Library/Preferences/com.apple.dock.plist" "Library/Preferences/com.apple.dock.extra.plist"; set_allow "$W" alpha domapp
   out=$(run_apps check 2>&1); rc=$?
   [ "$rc" -eq 0 ] && ! printf "%s\n" "$out" | grep -q OVERLAP &&
   [ "$(printf "%s\n" "$out" | grep -c "domapp")" -eq 1 ] && printf "%s\n" "$out" | grep "domapp" | grep -q "com.apple.dock"'
t "G2.9" "domain matching is case-insensitive (COM.APPLE.DOCK.plist vs com.apple.dock)" \
  'W=$(newenv); add_app "$W" termapp "Library/Preferences/COM.APPLE.DOCK.plist"; set_allow "$W" alpha termapp
   out=$(run_apps check 2>&1); rc=$?
       [ "$rc" -eq 0 ] && printf "%s\n" "$out" | grep -q "termapp"'
t "G2.10" "the global domain plist overlap is allowed and reported" \
  'W=$(newenv); add_app "$W" globapp "Library/Preferences/.GlobalPreferences.plist"; set_allow "$W" alpha globapp
   out=$(run_apps check 2>&1); rc=$?
   [ "$rc" -eq 0 ] && printf "%s\n" "$out" | grep -q "globapp"'
t "G2.8b" "a stowed-path overlap still fails when the same app also overlaps a domain" \
  'W=$(newenv); add_app "$W" mixapp "Library/Preferences/com.apple.dock.plist" ".zshrc"; set_allow "$W" alpha mixapp
   refused OVERLAP check'
t "G2.8c" "an app with no domain overlap prints no info line" \
  'W=$(newenv); out=$(run_apps check 2>&1); ! printf "%s\n" "$out" | grep -q "configure --defaults"'
t "G2.11" "an apps/ directory with no entry in the maintained target list fails" \
  'W=$(newenv); mkdir -p "$W/df/apps/newthing"
   for d in runcom config macos claude codex bin; do ln -s "$ROOT_DIR/$d" "$W/df/$d"; done
   mkdir -p "$W/df/apps"; for d in gitkraken terminal vlc vscode warp xcode; do mkdir -p "$W/df/apps/$d"; done
   out=$(APPS_DF="$W/df" run_apps check 2>&1); rc=$?
   [ "$rc" -ne 0 ] && printf "%s\n" "$out" | grep -q "newthing"'
t "G2.12" "the real apps/ layout is fully mapped (control for G2.11)" \
  'W=$(newenv); run_apps check'
t "G2.13" "an allowlist with no entries is refused" \
  'W=$(newenv); set_allow "$W"; refused "empty" check'
t "G2.14" "an unknown app is refused" \
  'W=$(newenv); set_allow "$W" alpha nosuchapp; refused "unknown app" check'
t "G2.15" "an allowlisted app without a process mapping is refused" \
  'W=$(newenv); grep -v "^beta|" "$W/cfg/processes.list" >"$W/cfg/p2" && mv "$W/cfg/p2" "$W/cfg/processes.list"
   out=$(run_apps check 2>&1); rc=$?
   [ "$rc" -ne 0 ] && printf "%s\n" "$out" | grep -q beta'
t "G2.15b" "a CLI-only app marked app|- passes check and restore never asks pgrep about it" \
  'W=$(newenv); add_app "$W" cliapp "Library/Application Support/cliapp"; set_allow "$W" alpha cliapp
   printf "cliapp|-\n" >|"$W/cfg/processes.list"; printf "alpha|alphaProc\n" >>"$W/cfg/processes.list"
   run_apps check && run_apps backup && run_apps restore && ! grep -q "pgrep -x -" "$W/log"'
t "G1.8" "app|- is used only by the CLI-only apps" \
  '[ "$(grep "|-$" config/mackup/processes.list | cut -d"|" -f1 | sort | tr "\n" " ")" = "aws-settings fish mkcert ngrok opencode quicklook zoxide " ]'
t "G1.9" "brave is not allowlisted (Secure Preferences HMAC resets a partial restore)" \
  '! allow_of | grep -qx brave'
t "G1.10" "definitions list no OOBE, no aws sso or cache, no transmission blocklists or stats" \
  'paths_of() { awk "/^\\[/ { s = (\$0 == \"[configuration_files]\"); next } s && NF && \$0 !~ /^#/ { print }" "$@"; }
   [ "$(paths_of config/mackup/applications/*.cfg | grep -ci OOBE)" -eq 0 ] &&
   [ "$(paths_of config/mackup/applications/aws-settings.cfg | grep -Eci "sso|cache")" -eq 0 ] &&
   [ "$(paths_of config/mackup/applications/transmission-settings.cfg | grep -Eci "blocklist|stats")" -eq 0 ] &&
   ! allow_of | grep -Eqx "illustrator|photoshop|aws|transmission"'
# Application Support/rex holds the host id and the tailnet node:
# a restored copy would make both Macs one Rex host. ~/.config/rex is stowed.
t "G1.11" "rex-settings is allowlisted and copies the Rex preferences plist, nothing else" \
  '[ "$(allow_of | grep -cx rex-settings)" -eq 1 ] &&
   [ "$(awk "/^\\[/ { s = (\$0 == \"[configuration_files]\"); next } s && NF && \$0 !~ /^#/ { print }" config/mackup/applications/rex-settings.cfg)" = "Library/Preferences/com.superlogical.rex.plist" ]'
t "G2.16" "the shipped allowlist passes against real mackup (skipped, visibly, when not installed)" \
  '[ "$HAVE_MACKUP" -eq 0 ] || {
   W=$(sandbox); mkdir -p "$W/home/.config/mackup" "$W/stubs"
   cp -R config/mackup/applications "$W/home/.config/mackup/applications"
   env -i HOME="$W/home" XDG_CONFIG_HOME="$W/home/.config" PATH="/opt/homebrew/bin:/usr/bin:/bin" \
     DOTFILES_DIR="$ROOT_DIR" DOTFILES_APPS_STORE="$W/icloud" bash "$APPS" check; }'

#############################################################################
section "H -- backup: stage, validate, publish, rotate (6.3)"
#############################################################################
snaps() { local d; for d in "$W/icloud/${1:-macA}/snapshots"/[0-9]*; do [ -e "$d" ] && basename "$d"; done; }
nsnaps() { snaps "$@" | grep -c .; }
latest_of() { command cat "$W/icloud/${1:-macA}/latest" 2>/dev/null; }
mk_snap() { mkdir -p "$W/icloud/$1/snapshots/$2/Mackup"; } # mk_snap <machine> <name>
wipe() { find "$@" -delete 2>/dev/null; }                  # remove files or trees inside the sandbox
lock_dir() { printf '%s' "$W/home/.local/state/dotfiles/mackup/lock.d"; }

t "H1" "backup publishes a snapshot holding the app files, and latest names it" \
  'W=$(newenv); run_apps backup && n=$(latest_of) && [ -n "$n" ] && [ "$(nsnaps)" -eq 1 ] &&
   cmp -s "$W/home/Library/Preferences/com.example.alpha.plist" "$W/icloud/macA/snapshots/$n/Mackup/Library/Preferences/com.example.alpha.plist" &&
   cmp -s "$W/home/Library/Application Support/Beta/settings.json" "$W/icloud/macA/snapshots/$n/Mackup/Library/Application Support/Beta/settings.json"'
t "H2" "the snapshot name is a UTC timestamp and latest is a plain file" \
  'W=$(newenv); run_apps backup && n=$(latest_of) &&
   printf "%s\n" "$n" | grep -Eq "^[0-9]{8}T[0-9]{6}Z(-[0-9]+)?$" && [ -f "$W/icloud/macA/latest" ] && [ ! -L "$W/icloud/macA/latest" ]'
t "H3" "no symlink exists anywhere in the store after a backup" \
  'W=$(newenv); run_apps backup && [ "$(find "$W/icloud" -type l | wc -l | tr -d " ")" -eq 0 ]'
t "H4" "every mackup call passes -c, and none is link" \
  'W=$(newenv); run_apps backup && grep -q " backup\$" "$W/log" &&
   [ "$(grep -E "^(-c |plutil |pgrep |killall |brctl )" -v "$W/log" | grep -c .)" -eq 0 ] && [ "$(grep -c "link" "$W/log")" -eq 0 ]'
t "H5" "an invalid plist blocks publishing and the previous snapshot is untouched" \
  'W=$(newenv); run_apps backup && before=$(latest_of) &&
   printf "garbage\n" >"$W/home/Library/Preferences/com.example.alpha.plist" &&
   refused "com.example.alpha.plist" backup && [ "$(nsnaps)" -eq 1 ] && [ "$(latest_of)" = "$before" ] &&
   grep -q "<plist" "$W/icloud/macA/snapshots/$before/Mackup/Library/Preferences/com.example.alpha.plist"'
t "H6" "a zero-byte plist blocks publishing" \
  'W=$(newenv); : >"$W/home/Library/Preferences/com.example.alpha.plist"
   refused "zero-byte plist" backup && [ "$(nsnaps)" -eq 0 ]'
t "H7" "a staged symlink is refused" \
  'W=$(newenv); APPS_ENV="STUB_PLANT_LINK=1" refused "symlink" backup && [ "$(nsnaps)" -eq 0 ]'
t "H9" "rotation keeps the newest 14 snapshots per machine" \
  'W=$(newenv); i=0; while [ $i -lt 15 ]; do mk_snap macA "20200101T0000$(printf %02d $i)Z"; i=$((i + 1)); done
   [ "$(nsnaps)" -eq 15 ] && run_apps backup && [ "$(nsnaps)" -eq 14 ] &&
   [ "$(snaps | grep -c "^2020")" -eq 13 ] && [ "$(snaps | grep -c "T000000Z\|T000001Z")" -eq 0 ]'
t "H10" "rotation never touches another machine's snapshots" \
  'W=$(newenv); mk_snap mini 20200101T000000Z; i=0; while [ $i -lt 20 ]; do mk_snap macA "20210101T0000$(printf %02d $i)Z"; i=$((i + 1)); done
   run_apps backup && [ "$(nsnaps mini)" -eq 1 ]'
t "H11" "two Macs back up into their own folders and never overwrite each other" \
  'W=$(newenv); run_apps backup && a=$(latest_of macA) &&
   printf "changed\n" >"$W/home/Library/Application Support/Beta/settings.json" &&
   APPS_ENV="DOTFILES_MACHINE_NAME=mini" run_apps backup && b=$(latest_of mini) &&
   [ "$(latest_of macA)" = "$a" ] && [ "$(nsnaps macA)" -eq 1 ] && [ "$(nsnaps mini)" -eq 1 ] &&
   grep -q ":1" "$W/icloud/macA/snapshots/$a/Mackup/Library/Application Support/Beta/settings.json" &&
   grep -q changed "$W/icloud/mini/snapshots/$b/Mackup/Library/Application Support/Beta/settings.json"'
t "H12" "the machine folder falls back to the sanitised LocalHostName" \
  'W=$(newenv); APPS_ENV="DOTFILES_MACHINE_NAME=" run_apps backup && [ -d "$W/icloud/My-Mac-mini-local/snapshots" ]'
t "H13" "a fresh lock refuses a concurrent run" \
  'W=$(newenv); mkdir -p "$(lock_dir)"; refused "lock" backup && [ "$(nsnaps)" -eq 0 ]'
t "H14" "a lock older than an hour is stale and is taken over" \
  'W=$(newenv); mkdir -p "$(lock_dir)"; touch -t 202001010000 "$(lock_dir)"
   run_apps backup && [ "$(nsnaps)" -eq 1 ]'
t "H15" "the lock is released after success and after failure" \
  'W=$(newenv); run_apps backup && [ ! -e "$(lock_dir)" ] &&
   printf "garbage\n" >"$W/home/Library/Preferences/com.example.alpha.plist"; run_apps backup; [ ! -e "$(lock_dir)" ]'
t "H16" "no temp snapshot is left behind after a successful backup" \
  'W=$(newenv); run_apps backup && [ "$(ls -A "$W/icloud/macA/snapshots" | grep -c "^[.]tmp")" -eq 0 ]'
t "H17" "a backup with nothing to back up refuses instead of publishing an empty snapshot" \
  'W=$(newenv); wipe "$W/home/Library/Preferences/com.example.alpha.plist" "$W/home/Library/Application Support/Beta"
   refused "nothing to back up" backup && [ "$(nsnaps)" -eq 0 ]'
t "H18" "staging is cleared between runs: a file deleted locally leaves the next snapshot" \
  'W=$(newenv); run_apps backup && wipe "$W/home/Library/Application Support/Beta" && sleep 1 && run_apps backup &&
   n=$(latest_of) && [ ! -e "$W/icloud/macA/snapshots/$n/Mackup/Library/Application Support/Beta" ]'
t "H19" "backup refuses on an overlap and publishes nothing" \
  'W=$(newenv); add_app "$W" zshapp ".zshrc"; set_allow "$W" alpha zshapp
   refused OVERLAP backup && [ "$(nsnaps)" -eq 0 ]'
t "H20" "without iCloud Drive (default store) backup refuses and creates nothing" \
  'W=$(newenv); APPS_ENV="DOTFILES_APPS_STORE=" refused "iCloud Drive is not" backup &&
   [ ! -e "$W/home/Library/Mobile Documents" ]'
t "H21" "--scheduled prints nothing on success and logs to ~/Library/Logs/dotfiles-apps.log" \
  'W=$(newenv); out=$(run_apps backup --scheduled 2>&1); rc=$?
   [ "$rc" -eq 0 ] && [ -z "$out" ] && [ -s "$W/home/Library/Logs/dotfiles-apps.log" ] && [ "$(nsnaps)" -eq 1 ]'
t "H22" "--scheduled failure is logged and exits non-zero" \
  'W=$(newenv); printf "garbage\n" >"$W/home/Library/Preferences/com.example.alpha.plist"
   out=$(run_apps backup --scheduled 2>&1); rc=$?
   [ "$rc" -ne 0 ] && grep -q "com.example.alpha.plist" "$W/home/Library/Logs/dotfiles-apps.log"'
t "H23" "the wrapper checks plists with plutil -lint" \
  'W=$(newenv); run_apps backup && grep -q "^plutil -lint" "$W/log"'

# The real plutil -lint accepts a file holding just the word "garbage": it
# parses as an old-style ASCII plist string. STUB_PLUTIL_LAX mimics that.
t "H25" "text that plutil -lint accepts but that is not an XML or binary plist is refused" \
  'W=$(newenv); printf "garbage\n" >"$W/home/Library/Preferences/com.example.alpha.plist"
   APPS_ENV="STUB_PLUTIL_LAX=1" refused "com.example.alpha.plist" backup && [ "$(nsnaps)" -eq 0 ]'
t "H26" "the same refusal with the real plutil (skipped, visibly, when it is not installed)" \
  '[ "$HAVE_PLUTIL" -eq 0 ] || {
   W=$(newenv); command rm -f "$W/stubs/plutil"; printf "garbage\n" >"$W/home/Library/Preferences/com.example.alpha.plist"
   refused "com.example.alpha.plist" backup && [ "$(nsnaps)" -eq 0 ]; }'
t "H24" "a failed copy into the store publishes nothing and keeps latest" \
  'W=$(newenv); run_apps backup && before=$(latest_of) && chmod 555 "$W/icloud/macA/snapshots"
   refused "nothing was published" backup; rc=$?; chmod 755 "$W/icloud/macA/snapshots"
   [ "$rc" -eq 0 ] && [ "$(latest_of)" = "$before" ] && [ "$(nsnaps)" -eq 1 ]'

#############################################################################
section "S -- never symlink mode (6.5)"
#############################################################################
t "S1" "backup refuses when a covered path is a symlink into the storage folder" \
  'W=$(newenv); ln -sf "$W/icloud/Mackup/Library/Preferences/com.example.alpha.plist" "$W/home/Library/Preferences/com.example.alpha.plist.new" &&
   mv "$W/home/Library/Preferences/com.example.alpha.plist.new" "$W/home/Library/Preferences/com.example.alpha.plist"
   out=$(run_apps backup 2>&1); rc=$?
   [ "$rc" -ne 0 ] && printf "%s\n" "$out" | grep -q "symlink" && printf "%s\n" "$out" | grep -q "com.example.alpha.plist" && [ "$(nsnaps)" -eq 0 ]'
t "S2" "the refusal happens before mackup is asked to copy anything" \
  'W=$(newenv); ln -sf "$W/icloud/Mackup/x" "$W/home/Library/Preferences/com.example.alpha.plist.new" &&
   mv "$W/home/Library/Preferences/com.example.alpha.plist.new" "$W/home/Library/Preferences/com.example.alpha.plist"
   refused symlink backup && [ "$(grep -c " backup\$\| restore\$" "$W/log" 2>/dev/null)" -eq 0 ]'
t "S3" "a symlink inside a covered directory pointing into storage is refused too" \
  'W=$(newenv); ln -s "$W/icloud/Mackup/y" "$W/home/Library/Application Support/Beta/link"
   refused symlink backup'
t "S4" "a symlink elsewhere (not into storage) does not trip the guard" \
  'W=$(newenv); printf "x\n" >"$W/other"; ln -s "$W/other" "$W/home/Library/Application Support/Beta/ok"
   run_apps backup'
t "S5" "the refusal tells how to fix it" \
  'W=$(newenv); ln -sf "$W/icloud/Mackup/x" "$W/home/Library/Preferences/com.example.alpha.plist.new" &&
   mv "$W/home/Library/Preferences/com.example.alpha.plist.new" "$W/home/Library/Preferences/com.example.alpha.plist"
   out=$(run_apps backup 2>&1); printf "%s\n" "$out" | grep -qi "cp -R"'
t "S6" "the wrapper never calls mackup link (code)" \
  '[ "$(code_of bin/dotfiles-apps | grep -cE "run_mackup +link|mackup .* link")" -eq 0 ]'

#############################################################################
section "R -- restore: download, verify, rescue, apply, flush (6.4)"
#############################################################################
PLIST_THIRD='<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>k</key><string>third</string></dict></plist>'
PLIST_ALT='<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>k</key><string>changed</string></dict></plist>'
alpha_plist() { printf '%s' "$W/home/Library/Preferences/com.example.alpha.plist"; }
chg() { printf '%s\n' "${1:-$PLIST_ALT}" >"$(alpha_plist)"; }
rescue_dirs() { local d; for d in "$W/home/.local/state/dotfiles/mackup/Mackup/rescue"/[0-9]*; do [ -e "$d" ] && printf '%s\n' "$d"; done; }
mackup_calls() { grep -c " $1\$" "$W/log"; }

t "R1" "restore puts the snapshot back, then flushes cfprefsd after mackup restore" \
  'W=$(newenv); orig=$(command cat "$(alpha_plist)"); run_apps backup && chg && run_apps restore &&
   [ "$(command cat "$(alpha_plist)")" = "$orig" ] &&
   [ "$(_first_line "killall cfprefsd" "$W/log")" -gt "$(_first_line " restore" "$W/log")" ] &&
   [ "$(_first_line " restore" "$W/log")" -gt 0 ]'
t "R2" "restore names its snapshot: an older one can be chosen explicitly" \
  'W=$(newenv); orig=$(command cat "$(alpha_plist)"); run_apps backup && first=$(latest_of) &&
   chg && run_apps backup && [ "$(latest_of)" != "$first" ] && chg "$PLIST_THIRD" &&
   run_apps restore "$first" && [ "$(command cat "$(alpha_plist)")" = "$orig" ]'
t "R3" "a placeholder blocks restore, brctl download was asked for, and nothing local changed" \
  'W=$(newenv); run_apps backup && n=$(latest_of) && : >"$W/icloud/macA/snapshots/$n/Mackup/.settings.json.icloud" && chg &&
   refused "placeholder" restore && [ "$(command cat "$(alpha_plist)")" = "$PLIST_ALT" ] &&
   grep -q "^brctl download $W/icloud/macA/snapshots/$n\$" "$W/log" && [ "$(mackup_calls restore)" -eq 0 ]'
t "R4" "once iCloud has materialised the files (brctl download) restore goes ahead" \
  'W=$(newenv); orig=$(command cat "$(alpha_plist)"); run_apps backup && n=$(latest_of) &&
   : >"$W/icloud/macA/snapshots/$n/Mackup/.settings.json.icloud" && chg &&
   APPS_ENV="STUB_BRCTL_MATERIALIZE=1" run_apps restore && [ "$(command cat "$(alpha_plist)")" = "$orig" ]'
t "R5" "a running allowlisted app blocks restore and is named; nothing changes" \
  'W=$(newenv); run_apps backup && chg && printf "alphaProc\n" >"$W/running" &&
   out=$(run_apps restore 2>&1); rc=$?
   [ "$rc" -ne 0 ] && printf "%s\n" "$out" | grep -q "alpha" && printf "%s\n" "$out" | grep -qi "quit" &&
   [ "$(command cat "$(alpha_plist)")" = "$PLIST_ALT" ] && [ "$(mackup_calls restore)" -eq 0 ] && ! grep -q "^killall" "$W/log"'
t "R6" "the running check uses pgrep -x on the mapped process name" \
  'W=$(newenv); run_apps backup && run_apps restore && grep -q "^pgrep -x alphaProc\$" "$W/log" && grep -q "^pgrep -x betaProc\$" "$W/log"'
t "R7" "the rescue copy holds the pre-restore files, locally, never in iCloud" \
  'W=$(newenv); run_apps backup && chg && run_apps restore && d=$(rescue_dirs | tail -n 1) && [ -n "$d" ] &&
   [ "$(command cat "$d/Mackup/Library/Preferences/com.example.alpha.plist")" = "$PLIST_ALT" ] &&
   [ "$(find "$W/icloud" -name "rescue*" | wc -l | tr -d " ")" -eq 0 ]'
t "R8" "undo puts the pre-restore files back" \
  'W=$(newenv); run_apps backup && chg && run_apps restore && run_apps undo &&
   [ "$(command cat "$(alpha_plist)")" = "$PLIST_ALT" ]'
t "R9" "undo takes its own rescue copy, so a second undo toggles back" \
  'W=$(newenv); orig=$(command cat "$(alpha_plist)"); run_apps backup && chg && run_apps restore && run_apps undo && run_apps undo &&
   [ "$(command cat "$(alpha_plist)")" = "$orig" ]'
t "R10" "undo with no rescue copy refuses" \
  'W=$(newenv); refused "no rescue" undo'
t "R11" "restore --from pulls the other Mac deliberately; default stays on this Mac" \
  'W=$(newenv); printf "%s\n" "$PLIST_ALT" >"$(alpha_plist)"; APPS_ENV="DOTFILES_MACHINE_NAME=mini" run_apps backup &&
   chg "$PLIST_OK" && refused "no snapshots for" restore && run_apps restore --from mini &&
   [ "$(command cat "$(alpha_plist)")" = "$PLIST_ALT" ]'
t "R12" "a snapshot or machine name that could escape the store is refused" \
  'W=$(newenv); run_apps backup && refused "invalid snapshot" restore "../x" && refused "invalid machine" restore --from "../etc"'
t "R13" "an unknown snapshot is refused" \
  'W=$(newenv); run_apps backup && refused "no such snapshot" restore 20200101T000000Z'
t "R14" "an invalid plist in the snapshot blocks restore and local files stay" \
  'W=$(newenv); run_apps backup && n=$(latest_of) && printf "garbage\n" >"$W/icloud/macA/snapshots/$n/Mackup/Library/Preferences/com.example.alpha.plist" && chg &&
   refused "not a valid plist" restore && [ "$(command cat "$(alpha_plist)")" = "$PLIST_ALT" ] && [ "$(mackup_calls restore)" -eq 0 ]'
t "R15" "a symlink inside the snapshot blocks restore" \
  'W=$(newenv); run_apps backup && n=$(latest_of) && ln -s /etc/hosts "$W/icloud/macA/snapshots/$n/Mackup/planted" &&
   refused "symlink" restore && [ "$(mackup_calls restore)" -eq 0 ]'
t "R16" "a restored path that ends up a symlink is reported, pointing at undo" \
  'W=$(newenv); run_apps backup && out=$(APPS_ENV="STUB_RESTORE_LINK=1" run_apps restore 2>&1); rc=$?
   [ "$rc" -ne 0 ] && printf "%s\n" "$out" | grep -q "symlink" && printf "%s\n" "$out" | grep -q "undo"'
t "R17" "restore refuses on an overlap" \
  'W=$(newenv); run_apps backup && add_app "$W" zshapp ".zshrc" && set_allow "$W" alpha zshapp &&
   refused OVERLAP restore && [ "$(mackup_calls restore)" -eq 0 ]'
t "R17b" "restore of an app that overlaps a defaults domain ends by printing the configure --defaults instruction" \
  'W=$(newenv); add_app "$W" domapp "Library/Preferences/com.apple.dock.plist"; set_allow "$W" alpha domapp
   mkdir -p "$W/home/Library/Preferences"; printf "%s" "$PLIST_OK" >"$W/home/Library/Preferences/com.apple.dock.plist"
   run_apps backup && out=$(run_apps restore 2>&1); rc=$?
   [ "$rc" -eq 0 ] && [ "$(printf "%s\n" "$out" | tail -n 1 | grep -c "dotfiles configure --defaults")" -eq 1 ]'
t "R17c" "restore with no defaults-domain overlap does not print the instruction" \
  'W=$(newenv); run_apps backup && out=$(run_apps restore 2>&1); rc=$?
   [ "$rc" -eq 0 ] && ! printf "%s\n" "$out" | grep -q "configure --defaults"'
t "R18" "restore refuses when a covered path is a symlink into the storage folder" \
  'W=$(newenv); run_apps backup && ln -sf "$W/icloud/Mackup/x" "$W/home/Library/Preferences/com.example.alpha.plist.new" &&
   mv "$W/home/Library/Preferences/com.example.alpha.plist.new" "$(alpha_plist)" && refused symlink restore && [ "$(mackup_calls restore)" -eq 0 ]'
t "R18b" "restore refuses when a covered path is a symlink into the dotfiles repo, naming it" \
  'W=$(newenv); run_apps backup && ln -sf "$ROOT_DIR/bin/dotfiles-apps" "$W/home/Library/Preferences/x.new" &&
   mv "$W/home/Library/Preferences/x.new" "$(alpha_plist)" && out=$(run_apps restore 2>&1); rc=$?
   [ "$rc" -ne 0 ] && printf "%s\n" "$out" | grep -q "dotfiles repo" && printf "%s\n" "$out" | grep -q "alpha.plist" && [ "$(mackup_calls restore)" -eq 0 ]'
rlink() { # rlink <W> <target> <linkpath>: replace the path with a symlink
  ln -sfn "$2" "$3.new" && mv "$3.new" "$3"
}
repo_refused() { out=$(run_apps restore 2>&1); rc=$?; [ "$rc" -ne 0 ] && printf "%s\n" "$out" | grep -q "dotfiles repo" && printf "%s\n" "$out" | grep -q "$1" && [ "$(mackup_calls restore)" -eq 0 ]; }
t "R18c" "a relative link (..) into the repo is refused" \
  'W=$(newenv); run_apps backup || exit 1
   rel=$(perl -MFile::Spec -MCwd=realpath -e "print File::Spec->abs2rel(realpath(shift), realpath(shift))" "$ROOT_DIR/bin/dotfiles-apps" "$W/home/Library/Preferences")
   rlink "$W" "$rel" "$(alpha_plist)"; repo_refused alpha.plist'
t "R18d" "a link chain ending in the repo is refused" \
  'W=$(newenv); run_apps backup || exit 1
   mkdir -p "$W/other"; ln -s "$ROOT_DIR/bin/dotfiles-apps" "$W/other/hop2"; ln -s "$W/other/hop2" "$W/other/hop1"
   rlink "$W" "$W/other/hop1" "$(alpha_plist)"; repo_refused alpha.plist'
t "R18e" "a link nested inside a covered directory is refused" \
  'W=$(newenv); add_app "$W" dirapp "Library/Application Support/dirapp"; set_allow "$W" alpha dirapp
   run_apps backup || exit 1
   mkdir -p "$W/home/Library/Application Support/dirapp/sub"; ln -s "$ROOT_DIR/bin" "$W/home/Library/Application Support/dirapp/sub/inner"
   repo_refused "sub/inner"'
t "R18f" "a covered path under a symlinked parent that resolves into the repo is refused" \
  'W=$(newenv); add_app "$W" dirapp "Library/Application Support/dirapp/dotfiles-apps"; set_allow "$W" alpha dirapp
   run_apps backup || exit 1
   ln -s "$ROOT_DIR/bin" "$W/home/Library/Application Support/dirapp"
   repo_refused "dirapp"'
t "R18g" "DOTFILES_DIR reached through a symlinked directory still matches a physical link target" \
  'W=$(newenv); ln -s "$ROOT_DIR" "$W/dflink"; run_apps backup || exit 1
   rlink "$W" "$ROOT_DIR/bin/dotfiles-apps" "$(alpha_plist)"; APPS_DF="$W/dflink" repo_refused alpha.plist'
t "R18h" "restore refuses when perl is missing (the symlink guard cannot run)" \
  'W=$(newenv); run_apps backup || exit 1
   out=$(APPS_ENV="DOTFILES_APPS_PERL=$W/no-such-perl" run_apps restore 2>&1); rc=$?
   [ "$rc" -ne 0 ] && printf "%s\n" "$out" | grep -qi "perl" && [ "$(mackup_calls restore)" -eq 0 ]'
t "R18i" "restore refuses when the private repo dir exists but cannot be resolved" \
  'W=$(newenv); run_apps backup || exit 1; ln -s "$W/privloop" "$W/privloop"
   out=$(APPS_ENV="DOTFILES_PRIVATE_DIR=$W/privloop" run_apps restore 2>&1); rc=$?
   [ "$rc" -ne 0 ] && printf "%s\n" "$out" | grep -q "privloop" && [ "$(mackup_calls restore)" -eq 0 ]'
t "R18j" "restore still runs when the private repo dir does not exist" \
  'W=$(newenv); run_apps backup || exit 1
   APPS_ENV="DOTFILES_PRIVATE_DIR=$W/no-private" run_apps restore'
t "R18k" "a link loop under a covered path is refused, naming it" \
  'W=$(newenv); add_app "$W" dirapp "Library/Application Support/dirapp"; set_allow "$W" alpha dirapp
   run_apps backup || exit 1
   mkdir -p "$W/home/Library/Application Support/dirapp"; ln -s loop "$W/home/Library/Application Support/dirapp/loop"
   out=$(run_apps restore 2>&1); rc=$?
   [ "$rc" -ne 0 ] && printf "%s\n" "$out" | grep -q "dirapp/loop" && [ "$(mackup_calls restore)" -eq 0 ]'
t "R18l" "a link whose NAME contains a newline and points into the repo is refused, not split into records" \
  'W=$(newenv); add_app "$W" dirapp "Library/Application Support/dirapp"; set_allow "$W" alpha dirapp
   run_apps backup || exit 1
   mkdir -p "$W/home/Library/Application Support/dirapp"
   ln -s "$ROOT_DIR/bin" "$W/home/Library/Application Support/dirapp/a
b"
   out=$(run_apps restore 2>&1); rc=$?
   [ "$rc" -ne 0 ] && printf "%s\n" "$out" | grep -q "dotfiles repo" && [ "$(mackup_calls restore)" -eq 0 ]'
t "R18m" "a regular file whose name contains a newline is refused (the manifest cannot list it), never silently passed" \
  'W=$(newenv); add_app "$W" dirapp "Library/Application Support/dirapp"; set_allow "$W" alpha dirapp
   run_apps backup || exit 1
   mkdir -p "$W/home/Library/Application Support/dirapp"; printf x >"$W/home/Library/Application Support/dirapp/a
b"
   run_apps restore >/dev/null 2>&1; rc=$?
   [ "$rc" -ne 0 ] && [ "$(mackup_calls restore)" -eq 0 ]'
t "R19" "restore takes the lock too" \
  'W=$(newenv); run_apps backup && mkdir -p "$(lock_dir)" && refused "lock" restore'
t "R20" "on a fresh Mac (nothing local yet) restore works and needs no rescue copy" \
  'W=$(newenv); orig=$(command cat "$(alpha_plist)"); run_apps backup && wipe "$W/home/Library/Preferences/com.example.alpha.plist" "$W/home/Library/Application Support/Beta" &&
   run_apps restore && [ "$(command cat "$(alpha_plist)")" = "$orig" ] && [ -f "$W/home/Library/Application Support/Beta/settings.json" ]'
t "R21" "restore without iCloud Drive refuses" \
  'W=$(newenv); APPS_ENV="DOTFILES_APPS_STORE=" refused "iCloud Drive is not" restore'
t "R26" "a corrupt local plist does not block restore: it is rescued as it is, then replaced" \
  'W=$(newenv); orig=$(command cat "$(alpha_plist)"); run_apps backup && printf "garbage\n" >"$(alpha_plist)" &&
   run_apps restore && [ "$(command cat "$(alpha_plist)")" = "$orig" ] &&
   d=$(rescue_dirs | tail -n 1) && [ "$(command cat "$d/Mackup/Library/Preferences/com.example.alpha.plist")" = "garbage" ]'
t "R27" "a zero-byte local plist does not block restore either" \
  'W=$(newenv); orig=$(command cat "$(alpha_plist)"); run_apps backup && : >"$(alpha_plist)" && run_apps restore && [ "$(command cat "$(alpha_plist)")" = "$orig" ]'
t "R28" "undo puts back a rescued corrupt file too (the user's own bytes)" \
  'W=$(newenv); run_apps backup && printf "garbage\n" >"$(alpha_plist)" && run_apps restore && run_apps undo &&
   [ "$(command cat "$(alpha_plist)")" = "garbage" ]'
t "R25" "a store folder that does not exist is refused and not created" \
  'W=$(newenv); APPS_ENV="DOTFILES_APPS_STORE=$W/nowhere" refused "nothing to restore from" restore && [ ! -e "$W/nowhere" ]'
t "R22" "a restore never publishes anything into the store" \
  'W=$(newenv); run_apps backup && before=$(find "$W/icloud" | wc -l | tr -d " ") && chg && run_apps restore && [ "$(find "$W/icloud" | wc -l | tr -d " ")" -eq "$before" ]'
t "R23" "list shows every machine and marks the latest snapshot" \
  'W=$(newenv); run_apps backup && APPS_ENV="DOTFILES_MACHINE_NAME=mini" run_apps backup && out=$(run_apps list 2>&1) &&
   printf "%s\n" "$out" | grep -q "macA" && printf "%s\n" "$out" | grep -q "mini" && printf "%s\n" "$out" | grep -q "$(latest_of macA).*latest"'
t "R24" "restore never calls mackup link and passes -c" \
  'W=$(newenv); run_apps backup && run_apps restore && [ "$(grep -c "link" "$W/log")" -eq 0 ] && grep -q "^-c .* -f restore\$" "$W/log"'

#############################################################################
section "F -- fix round 1: guard fails closed, legacy store, manifest, flush"
#############################################################################
t "F1" "check fails when dotfiles-baseline exits non-zero" \
  'W=$(newenv); printf "#!/bin/sh\necho boom >&2\nexit 1\n" >"$W/badbase"; chmod +x "$W/badbase"
   APPS_ENV="DOTFILES_APPS_BASELINE=$W/badbase" refused "baseline failed" check'
t "F2" "check fails when dotfiles-baseline yields no domains" \
  'W=$(newenv); printf "#!/bin/sh\nexit 0\n" >"$W/emptybase"; chmod +x "$W/emptybase"
   APPS_ENV="DOTFILES_APPS_BASELINE=$W/emptybase" refused "no defaults domains" check'
t "F3" "check fails with an empty macos/ (real baseline finds nothing)" \
  'W=$(newenv); mkdf "$W" macos; APPS_DF="$W/df" refused "defaults domains" check'
t "F4" "check fails when runcom/ owns nothing" \
  'W=$(newenv); mkdf "$W" runcom; APPS_DF="$W/df" refused "runcom" check'
t "F5" "check fails when config/ owns nothing" \
  'W=$(newenv); mkdf "$W" config; APPS_DF="$W/df" refused "config" check'
t "F5b" "control: the fixture with nothing emptied passes" \
  'W=$(newenv); mkdf "$W" none; APPS_DF="$W/df" run_apps check'
t "F5c" "backup is gated by the same failure (no snapshot)" \
  'W=$(newenv); mkdf "$W" macos; APPS_DF="$W/df" refused "defaults domains" backup && [ "$(nsnaps)" -eq 0 ]'

legacy() { mkdir -p "$W/icloud/.gitkraken" "$W/icloud/.gnupg" "$W/icloud/.ngrok" "$W/icloud/Library/Preferences" "$W/icloud/bad name/snapshots/20200101T000000Z"; printf x >"$W/icloud/Library/Preferences/a"; }
t "F6" "list ignores legacy Mackup/ entries and non-machine names" \
  'W=$(newenv); legacy; run_apps backup && out=$(run_apps list 2>&1) && printf "%s\n" "$out" | grep -q "^macA" &&
   [ "$(printf "%s\n" "$out" | grep -c "Library\|gitkraken\|gnupg\|ngrok\|bad")" -eq 0 ]'
t "F7" "restore --from a legacy folder is refused" \
  'W=$(newenv); legacy; run_apps backup && refused "no snapshots for" restore --from Library'
t "F8" "restore --from a folder name outside [A-Za-z0-9-] is refused" \
  'W=$(newenv); legacy; refused "invalid machine" restore --from "bad name"'
t "F9" "legacy entries are never modified by backup, restore or list" \
  'W=$(newenv); legacy; before=$(cd "$W/icloud" && find .gitkraken .gnupg .ngrok Library "bad name" | sort; find .gitkraken .gnupg .ngrok Library "bad name" -type f -exec cksum {} +)
   run_apps backup && run_apps list && run_apps restore && after=$(cd "$W/icloud" && find .gitkraken .gnupg .ngrok Library "bad name" | sort; find .gitkraken .gnupg .ngrok Library "bad name" -type f -exec cksum {} +) && [ "$before" = "$after" ]'

snapdir() { printf '%s' "$W/icloud/macA/snapshots/$(latest_of)"; }
t "F10" "backup writes a MANIFEST with sha256, size and path for every staged file" \
  'W=$(newenv); run_apps backup && m="$(snapdir)/MANIFEST" && [ -f "$m" ] &&
   [ "$(grep -vc "^#" "$m")" -eq 2 ] && grep -q "Library/Preferences/com.example.alpha.plist" "$m" &&
   h=$(shasum -a 256 "$W/home/Library/Preferences/com.example.alpha.plist" | cut -d" " -f1) && grep -q "^$h" "$m"'
t "F11" "restore refuses a file whose size differs (dataless or truncated), listing it" \
  'W=$(newenv); run_apps backup && chg2() { printf "x" >"$(snapdir)/Mackup/Library/Application Support/Beta/settings.json"; }; chg2
   out=$(run_apps restore 2>&1); rc=$?
   [ "$rc" -ne 0 ] && printf "%s\n" "$out" | grep -q "settings.json" && printf "%s\n" "$out" | grep -qi "manifest" && [ "$(mackup_calls restore)" -eq 0 ]'
t "F12" "restore refuses a file with the same size but a different hash" \
  'W=$(newenv); run_apps backup && printf "{\"a\":2}\n" >"$(snapdir)/Mackup/Library/Application Support/Beta/settings.json"
   refused "settings.json" restore && [ "$(mackup_calls restore)" -eq 0 ]'
t "F13" "restore refuses a file missing from the snapshot" \
  'W=$(newenv); run_apps backup && wipe "$(snapdir)/Mackup/Library/Application Support/Beta/settings.json"
   refused "is missing from the snapshot" restore && [ "$(mackup_calls restore)" -eq 0 ]'
t "F14" "a snapshot without a MANIFEST is refused" \
  'W=$(newenv); run_apps backup && wipe "$(snapdir)/MANIFEST" && refused "no MANIFEST" restore && [ "$(mackup_calls restore)" -eq 0 ]'
t "F15" "the manifest is verified against the copy before the snapshot is renamed into place" \
  'W=$(newenv); printf "#!/bin/sh\nfor a in \"\$@\"; do case \"\$a\" in *.tmp-*) echo 0000 x; exit 0 ;; esac; done\nexec /usr/bin/shasum \"\$@\"\n" >"$W/stubs/shasum"; chmod +x "$W/stubs/shasum"
   refused "nothing was published" backup && [ "$(nsnaps)" -eq 0 ]'
t "F16" "undo verifies the rescue copy's manifest too" \
  'W=$(newenv); run_apps backup && chg && run_apps restore && d=$(rescue_dirs | tail -n 1) && wipe "$d/MANIFEST" && refused "no MANIFEST" undo'
t "F17" "a failed mackup restore still flushes cfprefsd and points at undo" \
  'W=$(newenv); run_apps backup && out=$(APPS_ENV="STUB_RESTORE_FAIL=1" run_apps restore 2>&1); rc=$?
   [ "$rc" -ne 0 ] && grep -q "^killall cfprefsd" "$W/log" && printf "%s\n" "$out" | grep -q "undo" && printf "%s\n" "$out" | grep -qi "cfprefsd"'
t "F18" "a refused post-restore symlink check still flushes cfprefsd" \
  'W=$(newenv); run_apps backup && APPS_ENV="STUB_RESTORE_LINK=1" run_apps restore; grep -q "^killall cfprefsd" "$W/log"'
t "F19" "a refusal before anything was touched does not flush" \
  'W=$(newenv); run_apps backup && printf "alphaProc\n" >"$W/running"; run_apps restore; [ "$(grep -c "^killall" "$W/log")" -eq 0 ]'

mfst() { printf '%s' "$(snapdir)/MANIFEST"; }
t "F20" "the manifest opens with a header: the file count and a SHA-256 of the body" \
  'W=$(newenv); run_apps backup && m=$(mfst) && h=$(head -n 1 "$m") &&
   printf "%s\n" "$h" | grep -Eq "^# dotfiles-apps manifest v1 files=2 sha256=[0-9a-f]{64}\$" &&
   body=$(tail -n +2 "$m" | shasum -a 256 | cut -d" " -f1) && [ "${h##*sha256=}" = "$body" ]'
t "F21" "a manifest with a line cut off (fewer files than the header says) is refused" \
  'W=$(newenv); run_apps backup && m=$(mfst) && sed "\$d" "$m" >"$m.x" && command mv "$m.x" "$m"
   refused "manifest" restore && [ "$(mackup_calls restore)" -eq 0 ]'
t "F22" "a manifest with its lines reordered (same files, same count) is refused by the body SHA-256" \
  'W=$(newenv); run_apps backup && m=$(mfst) && { sed -n 1p "$m"; sed -n 3p "$m"; sed -n 2p "$m"; } >"$m.x" && command mv "$m.x" "$m"
   out=$(run_apps restore 2>&1); rc=$?
   [ "$rc" -ne 0 ] && printf "%s\n" "$out" | grep -qi "manifest" && [ "$(mackup_calls restore)" -eq 0 ]'
t "F23" "a manifest without a header (the old format) is refused" \
  'W=$(newenv); run_apps backup && m=$(mfst) && tail -n +2 "$m" >"$m.x" && command mv "$m.x" "$m"
   refused "manifest" restore && [ "$(mackup_calls restore)" -eq 0 ]'
t "F24" "a file in the snapshot that the manifest does not list is refused" \
  'W=$(newenv); run_apps backup && printf x >"$(snapdir)/Mackup/extra.txt"
   refused "extra.txt" restore && [ "$(mackup_calls restore)" -eq 0 ]'
t "F25" "an app file named MANIFEST below the root is listed and verified" \
  'W=$(newenv); printf "{}\n" >"$W/home/Library/Application Support/Beta/MANIFEST"; run_apps backup &&
   grep -q "Beta/MANIFEST\$" "$(mfst)" && [ "$(grep -vc "^#" "$(mfst)")" -eq 3 ] &&
   printf "changed\n" >"$(snapdir)/Mackup/Library/Application Support/Beta/MANIFEST" &&
   refused "Beta/MANIFEST" restore && [ "$(mackup_calls restore)" -eq 0 ]'
# A cp that, like a file iCloud swaps under us, changes the staged copy after
# copying it: same size, different content.
mk_swapping_cp() { # mk_swapping_cp <W>
  command cat >"$1/stubs/cp" <<'CPEOF'
#!/bin/sh
/bin/cp "$@" || exit $?
for a; do d=$a; done
case "$d" in
  */stage/) printf '{"a":2}\n' >"$d/Mackup/Library/Application Support/Beta/settings.json" ;;
esac
CPEOF
  chmod +x "$1/stubs/cp"
}
# A dotfiles-baseline that says something on stderr that looks like a domain
# row, then prints the real list.
mk_noisy_baseline() { # mk_noisy_baseline <file>
  { printf '#!/bin/sh\n'
    printf 'printf "STDERRNOISE\\tk\\t\\n" >&2\n'
    printf 'exec /bin/bash "%s/bin/dotfiles-baseline" list\n' "$ROOT_DIR"
  } >"$1"
  chmod +x "$1"
}
t "F26" "the staged copy is verified again before mackup restore (a change after the first check)" \
  'W=$(newenv); run_apps backup && mk_swapping_cp "$W"; chg
   out=$(run_apps restore 2>&1); rc=$?
   [ "$rc" -ne 0 ] && printf "%s\n" "$out" | grep -qi "manifest" && [ "$(mackup_calls restore)" -eq 0 ] &&
   [ "$(command cat "$(alpha_plist)")" = "$PLIST_ALT" ]'
t "F27" "dotfiles-baseline's stderr is not mixed into the domains the guard trusts" \
  'W=$(newenv); add_app "$W" noiseapp "Library/Preferences/STDERRNOISE"; set_allow "$W" alpha noiseapp
   mk_noisy_baseline "$W/noisybase"
   APPS_ENV="DOTFILES_APPS_BASELINE=$W/noisybase" run_apps check'
t "F28" "a failing dotfiles-baseline still has its stderr shown" \
  'W=$(newenv); printf "#!/bin/sh\necho boomtext >&2\nexit 1\n" >"$W/badbase"; chmod +x "$W/badbase"
   out=$(APPS_ENV="DOTFILES_APPS_BASELINE=$W/badbase" run_apps check 2>&1); printf "%s\n" "$out" | grep -q boomtext'

t "F29" "--scheduled without mackup logs one skipped line and exits 0" \
  'W=$(newenv); command rm -f "$W/stubs/mackup"
   out=$(APPS_ENV="DOTFILES_APPS_NO_BREW_PATH=1" run_apps backup --scheduled 2>&1); rc=$?
   l="$W/home/Library/Logs/dotfiles-apps.log"
   [ "$rc" -eq 0 ] && [ -z "$out" ] && [ "$(grep -c "skipped: mackup is not installed" "$l")" -eq 1 ] && [ "$(nsnaps)" -eq 0 ]'
t "F30" "--scheduled without iCloud Drive logs one skipped line and exits 0" \
  'W=$(newenv); out=$(APPS_ENV="DOTFILES_APPS_STORE=" run_apps backup --scheduled 2>&1); rc=$?
   l="$W/home/Library/Logs/dotfiles-apps.log"
   [ "$rc" -eq 0 ] && [ -z "$out" ] && [ "$(grep -c "skipped: iCloud Drive is not available" "$l")" -eq 1 ] &&
   [ ! -e "$W/home/Library/Mobile Documents" ]'
t "F31" "interactive backup without mackup still fails" \
  'W=$(newenv); command rm -f "$W/stubs/mackup"; APPS_ENV="DOTFILES_APPS_NO_BREW_PATH=1" refused "mackup" backup'

#############################################################################
section "C -- CLI routing, install flow and docs (6.6, 6.7)"
#############################################################################
t "C1" "dotfiles help lists the apps command" \
  'out=$(bash bin/dotfiles help 2>&1); printf "%s\n" "$out" | grep -q "^   apps  .*mackup"'
t "C2" "dotfiles apps passes straight through to bin/dotfiles-apps" \
  'W=$(sandbox); mkdir -p "$W/h"; out=$(HOME="$W/h" bash bin/dotfiles apps bogus 2>&1); rc=$?
   [ "$rc" -eq 2 ] && printf "%s\n" "$out" | grep -q "dotfiles-apps: unknown command"'
t "C3" "the routing line and function exist" \
  'grep -Eq "\"apps\"( [|] \"[a-z]+\")*\)" <(code_of bin/dotfiles) && grep -q "^sub_apps()" <(code_of bin/dotfiles)'
t "C4" "install --all does not back up or restore app settings (restore is deliberate)" \
  'body=$(sed -n "/^sub_install_all()/,/^}/p" <(code_of bin/dotfiles)); [ "$(printf "%s\n" "$body" | grep -c "apps")" -eq 0 ]'
t "C5" "the install summary points at apps restore" \
  'body=$(sed -n "/^sub_install()/,/^}/p" <(code_of bin/dotfiles)); printf "%s\n" "$body" | grep -q "apps restore"'
t "C6" "the daily agent is a top-level plist (installed by --launchagents), the old hourly one is gone" \
  '[ -f launchagents/com.stixzoor.dotfiles-apps-backup.plist ] && [ ! -e launchagents/disabled/com.stixzoor.mackup-auto.plist ]'
t "C7" "docs: app-settings.md exists and is in the AGENTS.md table" \
  '[ -f docs/agents/app-settings.md ] && grep -q "app-settings.md" AGENTS.md'
t "C8" "docs describe restore, undo and the ownership rule" \
  '(for w in "dotfiles apps restore" "dotfiles apps undo" "ownership rule" "copy mode" "never .mackup link."; do grep -qi -- "$w" docs/agents/app-settings.md || exit 1; done)'
t "C9" "the README no longer promises an hourly mackup backup" \
  '[ "$(grep -c "mackup auto-backup every hour" README.md)" -eq 0 ] && grep -q "dotfiles apps" README.md'
t "C10" "no tracked mackup config remains at runcom/.mackup.cfg" \
  '[ ! -e runcom/.mackup.cfg ]'
t "C11" "the wrapper sets its own PATH for launchd (/opt/homebrew/bin first)" \
  '[ "$(code_of bin/dotfiles-apps | grep -c "PATH=\"/opt/homebrew/bin:/opt/homebrew/sbin:\$PATH\"")" -ge 1 ]'
t "C12" "minimal PATH (as under launchd) still finds mackup when installed (skipped, visibly, when not installed)" \
  '[ "$HAVE_MACKUP" -eq 0 ] || {
   W=$(sandbox); mkdir -p "$W/home/.config/mackup"; cp -R config/mackup/applications "$W/home/.config/mackup/applications"
   env -i HOME="$W/home" XDG_CONFIG_HOME="$W/home/.config" PATH="/usr/bin:/bin:/usr/sbin:/sbin" DOTFILES_DIR="$ROOT_DIR" \
     DOTFILES_APPS_STORE="$W/icloud" bash "$APPS" check; }'

#############################################################################
section "K -- app backups are not scanned for credentials (owner decision)"
#############################################################################

t "K1" "a high-entropy value in an app setting is published without a refusal or a scan" \
  'W=$(newenv); tok="ghp_$(rand_chars 36 A-Za-z0-9)"
   printf "{\"a\":1,\"token\":\"%s\"}\n" "$tok" >"$W/home/Library/Application Support/Beta/settings.json"
   printf "#!/bin/sh\necho called >>\"%s\"\nexit 1\n" "$W/scan.called" >"$W/fakejev"; chmod +x "$W/fakejev"
   out=$(APPS_ENV="DOTFILES_APPS_JEV=$W/fakejev" run_apps backup 2>&1); rc=$?
   [ "$rc" -eq 0 ] && [ "$(nsnaps)" -eq 1 ] && [ -e "$W/icloud/macA/latest" ] &&
   [ ! -e "$W/scan.called" ] && [ "$(printf "%s\n" "$out" | grep -c "refusing")" -eq 0 ] &&
   [ "$(grep -rl "$tok" "$W/icloud" | wc -l | tr -d " ")" -ge 1 ]'
#############################################################################
section "L -- Task 14: Task 6 leftovers (helpers, log cap, stale-lock race) and app candidates"
#############################################################################

t "L1" "a lingering helper process of an allowlisted app blocks restore too" \
  'W=$(newenv); run_apps backup && chg && printf "alphaProc Helper\n" >"$W/running" &&
   out=$(run_apps restore 2>&1); rc=$?
   [ "$rc" -ne 0 ] && [ "$(printf "%s\n" "$out" | grep -c "alpha")" -ge 1 ] && [ "$(mackup_calls restore)" -eq 0 ]'
t "L2" "the scheduled log is rotated once it passes the cap: the old text moves to .1, the live log starts small" \
  'W=$(newenv); l="$W/home/Library/Logs/dotfiles-apps.log"; mkdir -p "$(dirname "$l")"
   i=0; while [ "$i" -lt 60 ]; do printf "OLDLINE %s padding padding padding\n" "$i"; i=$((i + 1)); done >"$l"
   APPS_ENV="DOTFILES_APPS_LOG_MAX=1000" run_apps backup --scheduled >/dev/null 2>&1 &&
   [ "$(grep -c OLDLINE "$l.1")" -eq 60 ] && [ "$(grep -c OLDLINE "$l")" -eq 0 ] && [ -s "$l" ]'
t "L3" "a log under the cap is appended to, not rotated" \
  'W=$(newenv); l="$W/home/Library/Logs/dotfiles-apps.log"; mkdir -p "$(dirname "$l")"; printf "OLDLINE\n" >"$l"
   run_apps backup --scheduled >/dev/null 2>&1 && [ "$(grep -c OLDLINE "$l")" -eq 1 ] && [ ! -e "$l.1" ] && [ "$(grep -c "backup --scheduled" "$l")" -eq 1 ]'
t "L4" "two runs racing to take over a stale lock: the loser sees the takeover marker and leaves the lock alone" \
  'W=$(newenv); mkdir -p "$(lock_dir)" "$(lock_dir).steal"; touch -t 202001010000 "$(lock_dir)"
   refused "lock" backup && [ -d "$(lock_dir)" ] && [ "$(nsnaps)" -eq 0 ]'
t "L5" "a successful takeover leaves no marker behind" \
  'W=$(newenv); mkdir -p "$(lock_dir)"; touch -t 202001010000 "$(lock_dir)"
   run_apps backup && [ "$(nsnaps)" -eq 1 ] && [ ! -e "$(lock_dir).steal" ] && [ ! -e "$(lock_dir)" ]'
t "L6" "a takeover marker that died with its run (older than 5 minutes) does not wedge the lock for good" \
  'W=$(newenv); mkdir -p "$(lock_dir)" "$(lock_dir).steal"; touch -t 202001010000 "$(lock_dir)" "$(lock_dir).steal"
   run_apps backup && [ "$(nsnaps)" -eq 1 ]'

# candidates: apps installed here that mackup supports and nobody has decided on.
# mkapps <W>: an Applications folder (DOTFILES_APPS_APPDIR) with gamma (App Store
# build, sandbox container), delta (Setapp build), alpha (already allowlisted),
# nomac (no mackup definition) and epsilon (direct download).
mkapps() {
  local w="$1" a="$1/Applications"
  mkdir -p "$a/Gamma.app/Contents/_MASReceipt" "$a/Setapp/Delta.app/Contents" "$a/Alpha.app/Contents" "$a/Nomac.app/Contents" "$a/Epsilon.app/Contents" "$w/home/Library/Containers/com.example.gamma"
  : >"$a/Gamma.app/Contents/_MASReceipt/receipt"
  add_app "$w" gamma "Library/Containers/com.example.gamma/Data/Library/Preferences/com.example.gamma.plist" "Library/Application Support/Gamma"
  add_app "$w" delta "Library/Preferences/com.example.delta.plist"
  add_app "$w" epsilon "Library/Preferences/com.example.epsilon.plist"
  printf '#!/bin/sh\ncase "$4" in *Gamma.app) printf "com.example.gamma";; *Delta.app) printf "com.example.delta";; *) printf "(null)";; esac\n' >"$w/stubs/mdls"
  chmod +x "$w/stubs/mdls"
  # CFBundleExecutable per bundle; Epsilon reports one with a shell metacharacter.
  printf '#!/bin/sh\ncase "$2" in *Gamma.app/*) printf "GammaExec";; *Delta.app/*) printf "Delta Exec";; *Epsilon.app/*) printf "Bad;Exec";; *) exit 1;; esac\n' >"$w/stubs/defaults"
  chmod +x "$w/stubs/defaults"
}
cands() { APPS_ENV="DOTFILES_APPS_APPDIR=$W/Applications DOTFILES_APPS_DECLINED=$W/declined.list ${CANDENV:-}" run_apps candidates; }

t "L7" "candidates lists installed apps mackup supports that are not allowlisted, one name<TAB>facts line each" \
  'W=$(newenv); mkapps "$W"; out=$(cands 2>&1); rc=$?
   [ "$rc" -eq 0 ] && [ "$(printf "%s\n" "$out" | cut -f1 | sort | tr "\n" " ")" = "delta epsilon gamma " ]'
t "L8" "the facts say the build kind, the sandbox container and mackup's paths (home-relative)" \
  'W=$(newenv); mkapps "$W"; out=$(cands 2>&1)
   g=$(printf "%s\n" "$out" | grep "^gamma	"); d=$(printf "%s\n" "$out" | grep "^delta	"); e=$(printf "%s\n" "$out" | grep "^epsilon	")
   [ "$(printf "%s" "$g" | grep -c "build=App Store")" -eq 1 ] && [ "$(printf "%s" "$g" | grep -c "sandbox container=yes")" -eq 1 ] &&
   [ "$(printf "%s" "$g" | grep -c "Library/Application Support/Gamma")" -eq 1 ] && [ "$(printf "%s" "$g" | grep -c "paths=2")" -eq 1 ] &&
   [ "$(printf "%s" "$d" | grep -c "build=Setapp")" -eq 1 ] && [ "$(printf "%s" "$d" | grep -c "sandbox container=no")" -eq 1 ] &&
   [ "$(printf "%s" "$e" | grep -c "build=direct")" -eq 1 ] && [ "$(printf "%s\n" "$out" | grep -c "$W")" -eq 0 ]'
t "L9" "an app the owner declined (private repo list) is not offered again" \
  'W=$(newenv); mkapps "$W"; printf "gamma\n" >"$W/declined.list"; out=$(cands 2>&1)
   [ "$(printf "%s\n" "$out" | cut -f1 | sort | tr "\n" " ")" = "delta epsilon " ]'
t "L10" "an app under [applications_to_ignore] is not offered" \
  'W=$(newenv); mkapps "$W"; printf "\n[applications_to_ignore]\ndelta\n" >>"$W/cfg/mackup.cfg"; out=$(cands 2>&1)
   [ "$(printf "%s\n" "$out" | cut -f1 | sort | tr "\n" " ")" = "epsilon gamma " ]'
t "L11" "JEV_APPS_MAX_ITEMS caps how many candidates are gathered" \
  'W=$(newenv); mkapps "$W"; out=$(CANDENV="JEV_APPS_MAX_ITEMS=2" cands 2>&1)
   [ "$(printf "%s\n" "$out" | grep -c .)" -eq 2 ]'
t "L12" "candidates writes nothing: no allowlist edit, no declined list" \
  'W=$(newenv); mkapps "$W"; b=$(shasum "$W/cfg/mackup.cfg" "$W/cfg/processes.list"); cands >/dev/null 2>&1
   [ "$(shasum "$W/cfg/mackup.cfg" "$W/cfg/processes.list")" = "$b" ] && [ ! -e "$W/declined.list" ]'
t "L13" "without mackup on PATH candidates prints nothing and succeeds" \
  'W=$(newenv); mkapps "$W"; command rm -f "$W/stubs/mackup"; out=$(APPS_ENV="DOTFILES_APPS_NO_BREW_PATH=1" cands 2>&1); rc=$?
   [ "$rc" -eq 0 ] && [ -z "$out" ]'

t "L14" "the facts carry the process name from CFBundleExecutable (code, not Jev), last on the line" \
  'W=$(newenv); mkapps "$W"; out=$(cands 2>&1)
   [ "$(printf "%s\n" "$out" | grep "^gamma	" | sed "s/.*; process=//")" = GammaExec ] &&
   [ "$(printf "%s\n" "$out" | grep "^delta	" | sed "s/.*; process=//")" = "Delta Exec" ]'
t "L15" "a process name outside the safe charset is left out of the facts" \
  'W=$(newenv); mkapps "$W"; out=$(cands 2>&1)
   [ "$(printf "%s\n" "$out" | grep "^epsilon	" | grep -c "process=")" -eq 0 ] && [ "$(printf "%s\n" "$out" | grep -c "Bad")" -eq 0 ]'
t "L16" "mackup's paths are separated by semicolons" \
  'W=$(newenv); mkapps "$W"; out=$(cands 2>&1)
   [ "$(printf "%s\n" "$out" | grep "^gamma	" | grep -c "paths=2 (Library/Containers/com.example.gamma/Data/Library/Preferences/com.example.gamma.plist; Library/Application Support/Gamma)")" -eq 1 ]'


#############################################################################
section "J -- Jev skip gate in the scheduled backup (Task 15)"
#############################################################################
# jev_gate_stub <W>: a stub dotfiles-jev that logs the argv of `skip` and answers
# $STUB_GATE.
jev_gate_stub() {
  printf '#!/bin/bash\nprintf "%%s\\n" "$*" >>"$STUB_LOG.jev"\nprintf "%%s\\n" "$STUB_GATE"\n' >"$1/jev-stub"; chmod +x "$1/jev-stub"
}
jgate() { APPS_ENV="DOTFILES_APPS_JEV=$W/jev-stub STUB_GATE=$1 DOTFILES_JEV=shadow" run_apps backup --scheduled; }
jlog() { command cat "$W/log.jev" 2>/dev/null; }

t "J1" "SKIP with nothing changed since the last snapshot: no new snapshot, one log line, exit 0" '
  W=$(newenv); jev_gate_stub "$W"; run_apps backup >/dev/null 2>&1
  out=$(jgate SKIP_low 2>&1); rc=$?
  [ "$rc" -eq 0 ] && [ "$(nsnaps)" -eq 1 ] && [ "$(jlog | grep -c "^skip apps$")" -eq 1 ] &&
  [ "$(grep -c "skipped: the Jev skip gate" "$W/home/Library/Logs/dotfiles-apps.log")" -eq 1 ]'
t "J2" "RUN publishes a snapshot as before" '
  W=$(newenv); jev_gate_stub "$W"; run_apps backup >/dev/null 2>&1
  jgate RUN_x >/dev/null 2>&1; [ "$(nsnaps)" -eq 2 ]'
t "J3" "no snapshot yet is a deterministic fact of work: --work" '
  W=$(newenv); jev_gate_stub "$W"; jgate SKIP_low >/dev/null 2>&1
  [ "$(jlog | grep -c -- "--work no snapshot")" -eq 1 ]'
t "J4" "prefs newer than the last snapshot are a deterministic fact of work: --work naming the app" '
  W=$(newenv); jev_gate_stub "$W"; run_apps backup >/dev/null 2>&1
  touch -t 203001010000 "$W/home/Library/Application Support/Beta/settings.json"
  jgate RUN_x >/dev/null 2>&1
  [ "$(jlog | grep -c -- "--work app prefs changed since the last snapshot: beta")" -eq 1 ]'
t "J5" "an interactive backup never asks the gate" '
  W=$(newenv); jev_gate_stub "$W"; APPS_ENV="DOTFILES_APPS_JEV=$W/jev-stub STUB_GATE=SKIP DOTFILES_JEV=shadow" run_apps backup >/dev/null 2>&1
  [ "$(jlog | grep -c .)" -eq 0 ] && [ "$(nsnaps)" -eq 1 ]'
t "J6" "a failing gate runs the backup (fail open)" '
  W=$(newenv); printf "#!/bin/bash\nexit 3\n" >"$W/jev-stub"; chmod +x "$W/jev-stub"; run_apps backup >/dev/null 2>&1
  APPS_ENV="DOTFILES_APPS_JEV=$W/jev-stub DOTFILES_JEV=shadow" run_apps backup --scheduled >/dev/null 2>&1; [ "$(nsnaps)" -eq 2 ]'
t "J7" "master switch off: the gate is never asked" '
  W=$(newenv); jev_gate_stub "$W"; run_apps backup >/dev/null 2>&1
  APPS_ENV="DOTFILES_APPS_JEV=$W/jev-stub STUB_GATE=SKIP DOTFILES_JEV=off" run_apps backup --scheduled >/dev/null 2>&1
  [ "$(jlog | grep -c .)" -eq 0 ] && [ "$(nsnaps)" -eq 2 ]'
t "J8" "a failing mackup in the gate is a fact of work (could not read app prefs), so the job runs" '
  W=$(newenv); jev_gate_stub "$W"; run_apps backup >/dev/null 2>&1
  printf "#!/bin/sh\nexit 1\n" >"$W/failing-mackup"; chmod +x "$W/failing-mackup"; ln -sf "$W/failing-mackup" "$W/stubs/mackup"
  jgate SKIP_low >/dev/null 2>&1
  [ "$(jlog | grep -c -- "--work could not read app prefs")" -eq 1 ]'
t "J9" "a prefs directory that cannot be searched (TCC denial) is a fact of work, not no change" '
  W=$(newenv); jev_gate_stub "$W"; run_apps backup >/dev/null 2>&1
  d="$W/home/Library/Application Support/Beta"; chmod 000 "$d"
  jgate SKIP_low >/dev/null 2>&1; chmod 755 "$d"
  [ "$(jlog | grep -c -- "--work could not read app prefs")" -eq 1 ]'
t "J10" "with readable prefs and nothing newer the gate does not claim work" '
  W=$(newenv); jev_gate_stub "$W"; run_apps backup >/dev/null 2>&1
  jgate SKIP_low >/dev/null 2>&1
  [ "$(jlog | grep -c -- "--work")" -eq 0 ] && [ "$(jlog | grep -c "^skip apps$")" -eq 1 ]'
t "J11" "candidates matches a name near the top of a mackup list larger than the pipe buffer" '
  W=$(newenv); mkapps "$W"
  { printf "#!/bin/sh\ncase \"\$*\" in *\" list\"*) echo \" - gamma\"; i=0; while [ \$i -lt 6000 ]; do echo \" - padding-app-name-\$i\"; i=\$((i + 1)); done ;; *) exec \"%s/mackup\" \"\$@\" ;; esac\n" "$SHARED_STUBS"; } >"$W/big-mackup"
  chmod +x "$W/big-mackup"; ln -sf "$W/big-mackup" "$W/stubs/mackup"
  out=$(cands 2>&1)
  [ "$(printf "%s\n" "$out" | cut -f1 | grep -c "^gamma$")" -eq 1 ]'

#############################################################################
section "K -- iCloud never syncs .DS_Store; mackup show runs once per app"
#############################################################################
# reseal <snapshot dir>: rewrite the MANIFEST header for the current body, so a
# hand-edited body still has a valid header (only the listed files differ).
reseal() {
  local m="$1/MANIFEST" body n
  body=$(tail -n +2 "$m"); n=$(printf '%s\n' "$body" | grep -c .)
  { printf '# dotfiles-apps manifest v1 files=%s sha256=%s\n' "$n" "$(printf '%s\n' "$body" | shasum -a 256 | cut -d" " -f1)"; printf '%s\n' "$body"; } >"$m.new" && mv "$m.new" "$m"
}
t "K1" "backup drops .DS_Store files in nested dirs from the snapshot and its manifest" \
  'W=$(newenv); d="$W/home/Library/Application Support/Beta"; mkdir -p "$d/Save States/GBA"; printf x >"$d/.DS_Store"; printf y >"$d/Save States/GBA/.DS_Store"
   run_apps backup && m="$(snapdir)/MANIFEST" && [ "$(grep -c "DS_Store" "$m")" -eq 0 ] && [ "$(grep -vc "^#" "$m")" -eq 2 ] &&
   [ "$(find "$(snapdir)" -name .DS_Store | wc -l | tr -d " ")" -eq 0 ] && run_apps restore'
t "K2" "a snapshot whose MANIFEST lists a .DS_Store absent from the tree still verifies" \
  'W=$(newenv); run_apps backup && s=$(snapdir) && printf "%s\t1\t%s\n" "$(printf x | shasum -a 256 | cut -d" " -f1)" "Mackup/Library/Application Support/Beta/Save States/.DS_Store" >>"$s/MANIFEST" && reseal "$s" &&
   run_apps restore'
t "K3" "a .DS_Store in the tree that the manifest does not list is ignored" \
  'W=$(newenv); run_apps backup && printf x >"$(snapdir)/Mackup/Library/Application Support/Beta/.DS_Store" && run_apps restore'
t "K4" "a real missing file is still refused when a .DS_Store is also listed" \
  'W=$(newenv); run_apps backup && s=$(snapdir) && printf "%s\t1\t%s\n" "$(printf x | shasum -a 256 | cut -d" " -f1)" "Mackup/Library/Application Support/Beta/.DS_Store" >>"$s/MANIFEST" && reseal "$s" &&
   wipe "$s/Mackup/Library/Application Support/Beta/settings.json" && refused "is missing from the snapshot" restore'
t "K5" "each of check and restore calls mackup show at most once per allowlisted app" \
  'W=$(newenv); run_apps backup && : >"$W/log" && run_apps check &&
   [ "$(grep -c " show alpha\$" "$W/log")" -eq 1 ] && [ "$(grep -c " show beta\$" "$W/log")" -eq 1 ] &&
   : >"$W/log" && run_apps restore &&
   [ "$(grep -c " show alpha\$" "$W/log")" -eq 1 ] && [ "$(grep -c " show beta\$" "$W/log")" -eq 1 ]'

#############################################################################
section "P -- partial snapshots, and a latest marker that cannot be replaced"
#############################################################################
# macOS denies (or stops on a prompt for) sandbox containers under launchd, and
# one denied app used to cost the whole backup, every day.
CPLIST="Library/Containers/com.example.boxed/Data/Library/Preferences/com.example.boxed.plist"
boxenv() { # a sandbox with a third app, boxed, whose settings are in a container
  local w; w=$(newenv) || return 1
  mkdir -p "$w/home/$(dirname "$CPLIST")"; printf '%s\n' "$PLIST_OK" >"$w/home/$CPLIST"
  add_app "$w" boxed "$CPLIST"; set_allow "$w" alpha beta boxed; printf '%s' "$w"
}
newest() { snaps "$@" | sort | tail -n 1; }
# locked <command>: run it while latest cannot be replaced (mv fails with
# "Operation not permitted", as it does for the agent in iCloud Drive).
locked() { local rc; chflags uchg "$W/icloud/macA/latest"; "$@"; rc=$?; chflags nouchg "$W/icloud/macA/latest"; return "$rc"; }

t "P1" "a denied app is named and left out, and the other apps are still published" \
  'W=$(newenv); out=$(APPS_ENV="STUB_DENY=beta" run_apps backup 2>&1); rc=$?; s="$W/icloud/macA/snapshots/$(newest)"
   [ "$rc" -eq 0 ] && [ "$(nsnaps)" -eq 1 ] && printf "%s\n" "$out" | grep -q "beta.*not permitted" &&
   [ -f "$s/Mackup/Library/Preferences/com.example.alpha.plist" ] && [ "$(command cat "$s/PARTIAL")" = beta ]'
t "P2" "when every app is denied nothing is published" \
  'W=$(newenv); set_allow "$W" alpha; APPS_ENV="STUB_DENY=alpha" refused "nothing to back up" backup && [ "$(nsnaps)" -eq 0 ]'
t "P3" "a denial while taking the rescue copy still stops the restore" \
  'W=$(newenv); run_apps backup && chg && APPS_ENV="STUB_DENY=beta" refused "nothing was restored" restore &&
   [ "$(command cat "$(alpha_plist)")" = "$PLIST_ALT" ] && [ "$(mackup_calls restore)" -eq 0 ]'
t "P4" "a scheduled run never copies an app kept in a container, and says so in the snapshot" \
  'W=$(boxenv); run_apps backup --scheduled && s="$W/icloud/macA/snapshots/$(newest)" &&
   [ ! -e "$s/Mackup/Library/Containers" ] && [ -f "$s/Mackup/Library/Preferences/com.example.alpha.plist" ] &&
   [ "$(command cat "$s/PARTIAL")" = boxed ] && grep -q "boxed" "$W/home/Library/Logs/dotfiles-apps.log"'
t "P5" "a backup by hand includes the container app and is not partial" \
  'W=$(boxenv); run_apps backup && s="$W/icloud/macA/snapshots/$(newest)" && [ -f "$s/Mackup/$CPLIST" ] && [ ! -e "$s/PARTIAL" ]'
t "P6" "a container app that is not on this Mac does not make a scheduled snapshot partial" \
  'W=$(boxenv); wipe "$W/home/Library/Containers"; run_apps backup --scheduled && [ "$(nsnaps)" -eq 1 ] && [ ! -e "$W/icloud/macA/snapshots/$(newest)/PARTIAL" ]'
t "P7" "a scheduled run with only container apps never calls mackup with an empty list (it would copy everything)" \
  'W=$(boxenv); set_allow "$W" boxed; refused "" backup --scheduled; [ "$(nsnaps)" -eq 0 ] && [ "$(mackup_calls backup)" -eq 0 ] &&
   grep -q "nothing to back up" "$W/home/Library/Logs/dotfiles-apps.log"'
t "P8" "rotation keeps the newest complete snapshot when newer partial ones fill the quota" \
  'W=$(newenv); mk_snap macA 20200101T000000Z; mk_snap macA 20200102T000000Z; i=0
   while [ $i -lt 14 ]; do mk_snap macA "20210101T0000$(printf %02d $i)Z"; echo beta >"$W/icloud/macA/snapshots/20210101T0000$(printf %02d $i)Z/PARTIAL"; i=$((i + 1)); done
   APPS_ENV="STUB_DENY=beta" run_apps backup && [ -d "$W/icloud/macA/snapshots/20200102T000000Z" ] &&
   [ ! -e "$W/icloud/macA/snapshots/20200101T000000Z" ] && [ "$(nsnaps)" -eq 15 ]'
t "P9" "restoring a partial snapshot works and names what it lacks and the newest complete one" \
  'W=$(newenv); orig=$(command cat "$(alpha_plist)"); mk_snap macA 20200101T000000Z; APPS_ENV="STUB_DENY=beta" run_apps backup && chg &&
   out=$(run_apps restore 2>&1) && [ "$(command cat "$(alpha_plist)")" = "$orig" ] &&
   printf "%s\n" "$out" | grep -q "partial.*beta" && printf "%s\n" "$out" | grep -q 20200101T000000Z'
t "P10" "list marks a partial snapshot" \
  'W=$(newenv); APPS_ENV="STUB_DENY=beta" run_apps backup && run_apps list | grep -q "partial.*beta"'
t "P11" "a latest marker that cannot be replaced is a warning: the snapshot is saved and no temp file stays" \
  'W=$(newenv); run_apps backup && sleep 1 && out=$(locked run_apps backup 2>&1); rc=$?
   [ "$rc" -eq 0 ] && [ "$(nsnaps)" -eq 2 ] && printf "%s\n" "$out" | grep -q "snapshot itself is saved" && [ ! -e "$W/icloud/macA/latest.tmp" ]'
t "P12" "with a stale latest marker restore and list still use the newest snapshot" \
  'W=$(newenv); run_apps backup && chg && sleep 1 && locked run_apps backup && chg "$PLIST_THIRD" && [ "$(latest_of)" != "$(newest)" ] &&
   run_apps list | grep -q "$(newest).*(latest" && run_apps restore && [ "$(command cat "$(alpha_plist)")" = "$PLIST_ALT" ]'

finish
