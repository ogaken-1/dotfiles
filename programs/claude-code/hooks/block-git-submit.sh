#!/usr/bin/env bash
# Used as a PreToolUse hook for the Bash tool (applies to the main session and sub-agents).
# Input: JSON on stdin with tool_input.command field
# Exit 0: allow, Exit 2: block

COMMAND=$(jq -r '.tool_input.command // empty')

if [ -z "$COMMAND" ]; then
  exit 0
fi

git_re='(^|[^[:alnum:]_./-])git([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+(commit|push|merge|rebase|cherry-pick|revert|am)([[:space:]]|$)'
gh_re='(^|[^[:alnum:]_./-])gh[[:space:]]+pr[[:space:]]+(create|merge)([[:space:]]|$)'
glab_re='(^|[^[:alnum:]_./-])glab[[:space:]]+mr[[:space:]]+(create|merge)([[:space:]]|$)'

if echo "$COMMAND" | grep -qE "$git_re|$gh_re|$glab_re"; then
  echo 'コミット・push・PR作成などの提出作業はユーザーが行います。エージェントは実行しないでください（git add などのステージングは可）。' >&2
  exit 2
fi

exit 0
