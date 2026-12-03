#!/usr/bin/env bash
#
# Shared SSH setup helpers.
#
# Sourced by bin/dotfiles (sub_install_ssh). bin/dotfiles-setup no longer has
# its own copy of this logic: it delegates the whole step through
# `run_cli "SSH key" install --ssh`, so the two cannot drift apart. They did
# drift once, when the wizard generated passphrase-less keys and never wrote
# ~/.ssh/config, which meant no UseKeychain and a passphrase prompt in every
# new shell.

# Ensure ~/.ssh/config carries the Host * block that lets ssh take the key
# passphrase from the macOS Keychain instead of asking for it every time.
#
# Idempotent: if the block is already there this is a no-op. Any pre-existing
# config is backed up first and the block is appended, never overwritten, so
# custom Host entries survive.
dotfiles_ensure_ssh_config() {
  local ssh_dir="$HOME/.ssh"
  local ssh_config="$ssh_dir/config"

  mkdir -p "$ssh_dir"
  chmod 700 "$ssh_dir"

  # Look for the block this function actually writes, not for an IdentityFile
  # line. Someone whose config already names that key inside a specific
  # `Host github.com` stanza would otherwise never get the global `Host *`
  # block with UseKeychain, which is the whole point of the function.
  if grep -q "^Host \*" "$ssh_config" 2>/dev/null &&
    grep -q "UseKeychain" "$ssh_config" 2>/dev/null; then
    return 0
  fi

  if [[ -f "$ssh_config" ]]; then
    cp "$ssh_config" "$ssh_config.backup.$(date +%Y%m%d%H%M%S)"
  else
    # zsh with `setopt noclobber` refuses to create a missing file via `>>`,
    # so make sure it exists before appending.
    touch "$ssh_config"
  fi

  cat >>"$ssh_config" <<'SSH_EOF'

Host *
  AddKeysToAgent yes
  UseKeychain yes
  IdentityFile ~/.ssh/id_ed25519
SSH_EOF

  chmod 600 "$ssh_config"
}

# Make ssh prefer post-quantum key exchange.
#
# macOS's /etc/ssh/crypto.conf (pulled in by ssh_config.d/100-macos.conf) says
# `KexAlgorithms ^ecdh-sha2-nistp256`, which moves classical ECDH to the front
# of the client's list, and the client's first match is what gets negotiated.
# ssh keeps the first value it reads for a keyword and reads ~/.ssh/config
# before /etc/ssh, so one line here, outside any Host block, wins. The `^`
# keeps the classical algorithms as fallbacks for servers without ML-KEM or
# sntrup.
#
# Written at the very top. An `Include ~/.ssh/config.private` that
# dotfiles_ensure_ssh_include later puts above it is fine: ssh restores the
# Host context when an included file ends. Idempotent, and an owner's own
# KexAlgorithms line anywhere in the file is left alone.
dotfiles_ensure_ssh_kex() {
  local ssh_dir="$HOME/.ssh"
  local ssh_config="$ssh_dir/config"
  local line='KexAlgorithms ^mlkem768x25519-sha256,sntrup761x25519-sha512@openssh.com'
  local tmp

  mkdir -p "$ssh_dir"
  chmod 700 "$ssh_dir"

  if grep -qiE '^[[:space:]]*KexAlgorithms[[:space:]]' "$ssh_config" 2>/dev/null; then
    return 0
  fi

  if [[ -f "$ssh_config" ]]; then
    cp "$ssh_config" "$ssh_config.backup.$(date +%Y%m%d%H%M%S)"
  fi

  tmp=$(mktemp "$ssh_dir/config.XXXXXX") || return 1
  {
    printf '%s\n\n' "$line"
    cat "$ssh_config" 2>/dev/null
  } >"$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "$ssh_config"
}

# Make the managed ~/.ssh/config include the private hosts file that
# `dotfiles private link` puts at ~/.ssh/config.private.
#
# An Include only applies to every host when it comes before the first Host or
# Match line, so it is written at the very top. Idempotent: an existing
# `Include ~/.ssh/config.private` line is left alone. A pre-existing config is
# backed up first and its content is kept, so the public `Host *` defaults
# written by dotfiles_ensure_ssh_config survive.
dotfiles_ensure_ssh_include() {
  local ssh_dir="$HOME/.ssh"
  local ssh_config="$ssh_dir/config"
  local line='Include ~/.ssh/config.private'
  local tmp

  mkdir -p "$ssh_dir"
  chmod 700 "$ssh_dir"

  if grep -qxF "$line" "$ssh_config" 2>/dev/null; then
    return 0
  fi

  if [[ -f "$ssh_config" ]]; then
    cp "$ssh_config" "$ssh_config.backup.$(date +%Y%m%d%H%M%S)"
  fi

  tmp=$(mktemp "$ssh_dir/config.XXXXXX") || return 1
  {
    printf '%s\n\n' "$line"
    cat "$ssh_config" 2>/dev/null
  } >"$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "$ssh_config"
}
