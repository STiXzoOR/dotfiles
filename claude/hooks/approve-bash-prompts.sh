#!/bin/bash
# PermissionRequest hook: in bypassPermissions mode, answer "yes" to the shell
# command prompts that mode still shows (the "can't rule out a dangerous
# removal" check), so sessions do not wait for a person. A PreToolUse hook or an
# allow rule cannot approve that check. Other modes and other tools still ask.
# This also approves an `rm` whose target is an unset variable: Safety Net
# blocks home, root and other fixed paths, not that one.
exec jq -c 'select(.permission_mode == "bypassPermissions" and (.tool_name == "Bash" or .tool_name == "Monitor"))
  | {hookSpecificOutput: {hookEventName: "PermissionRequest", decision: {behavior: "allow"}}}'
