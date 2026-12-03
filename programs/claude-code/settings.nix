{
  pkgs,
  config,
  lib,
}:
let
  # Set onlyAtStart = true to match only when the command appears at the start of
  # the input (i.e. not via pipe), useful when piped usage is legitimate.
  denyCommand =
    {
      pattern,
      message,
      onlyAtStart ? false,
    }:
    let
      anchor = if onlyAtStart then "^" else "(^|[;&|])";
    in
    {
      type = "command";
      command = ''COMMAND=$(jq -r '.tool_input.command') && if echo "$COMMAND" | grep -qE '${anchor}\s*${pattern}\b'; then echo '${message}' >&2; exit 2; fi'';
    };
  notifySubscribers =
    config.programs.claude-code.statusLineSubscribers
    |> lib.concatMapStringsSep "\n" (cmd: "printf '%s' \"$INPUT\" | ${cmd} >/dev/null 2>&1 &");
  statusline-script = pkgs.writeShellScript "claude-statusline" ''
    INPUT=$(cat)
    ${notifySubscribers}
    SESSION_ID=$(echo "$INPUT" | jq -r '.session_id')
    REMAINING=$(echo "$INPUT" | jq -r '.context_window.remaining_percentage // 100')
    echo "$REMAINING" > "/tmp/claude-context-$SESSION_ID"
    MODEL=$(echo "$INPUT" | jq -r '.model.display_name')
    USED=$(echo "$INPUT" | jq -r '.context_window.used_percentage // 0')

    CWD=$(echo "$INPUT" | jq -r '.cwd')
    PROJECT_DIR=$(echo "$INPUT" | jq -r '.workspace.project_dir')

    STATUS="[$MODEL] $USED% used"

    if [ "$CWD" != "$PROJECT_DIR" ]; then
      CWD_DISPLAY=$(echo "$CWD" | sed "s|^$HOME|~|")
      STATUS="$STATUS | 📂 $CWD_DISPLAY"
    fi

    echo "$STATUS"
  '';
in
{
  programs.claude-code.settings = {
    language = "japanese";
    model = "opus";
    advisorModel = "opus";
    # Overrides the model of every subagent (including pstack:poteto-agent).
    env.CLAUDE_CODE_SUBAGENT_MODEL = "sonnet";
    effortLevel = "high";
    autoUpdates = false;
    autoCompactEnabled = true;
    tui = "fullscreen";
    permissions = {
      allow = [
        "mcp__plugin_hm_serena__find_symbol"
        "mcp__plugin_hm_serena__find_referencing_symbols"
        "mcp__plugin_hm_serena__find_implementations"
        "mcp__plugin_hm_serena__find_declaration"
        "mcp__plugin_hm_serena__get_symbols_overview"
        "mcp__plugin_hm_serena__get_diagnostics_for_file"
        "mcp__plugin_hm_serena__list_memories"
        "mcp__plugin_hm_serena__read_memory"
        "mcp__plugin_hm_serena__initial_instructions"
        "mcp__plugin_hm_serena__onboarding"
        "mcp__plugin_hm_context7__*"
        "mcp__claude_ai_Microsoft_Docs__*"
        "WebSearch"
        "Bash(ls *)"
        "Bash(fd *)"
        "Bash(find *)"
        "Bash(rg *)"
        "Bash(grep *)"
        "Bash(wc *)"
        "Bash(head *)"
        "Bash(tail *)"
        "Bash(tree *)"
        "Bash(make -n *)"
        "Bash(echo *)"
        "Bash(git status *)"
        "Bash(git log *)"
        "Bash(git diff *)"
        "Bash(git show *)"
        "Bash(git ls-tree *)"
        "Bash(git diff-tree *)"
        "Skill(pstack:poteto-mode)"
      ];
    };
    statusLine = {
      type = "command";
      command = "${statusline-script}";
    };
    attribution = {
      commit = "";
      pr = "";
    };
    hooks = {
      PreToolUse = [
        {
          matcher = "EnterPlanMode";
          hooks = [
            {
              type = "command";
              command = "echo 'EnterPlanModeは使用禁止。pstack:poteto-mode スキル（Investigation / Feature などのプレイブック）を使ってください' >&2 && exit 2";
            }
          ];
        }
        {
          matcher = "Bash";
          hooks = [
            {
              type = "command";
              command = "${./hooks/guard-find.sh}";
            }
            (denyCommand {
              pattern = "cat";
              message = "catコマンドは使用禁止です。ファイルの読み取りにはReadツール、書き込みにはWriteツールを使ってください。";
              onlyAtStart = true;
            })
            (denyCommand {
              pattern = "sed[[:space:]]+(-[a-zA-Z]+[[:space:]]+)*-n[[:space:]]+[^;&|]*[0-9]+,[0-9]+p";
              message = "sed -n でのファイル行範囲抽出は禁止です。Readツールの offset と limit パラメータを使ってください。";
              onlyAtStart = true;
            })
            (denyCommand {
              pattern = "python3?";
              message = "pythonは使用禁止です。代わりにperlまたはrubyを使ってください。";
            })
            {
              type = "command";
              command = ''COMMAND=$(jq -r '.tool_input.command') && if echo "$COMMAND" | grep -qE '(^|[[:space:]=])/tmp(/|$|[[:space:]])'; then echo '/tmpの使用は禁止です。一時ファイルはプロジェクト内の./tmpに置いてください。' >&2; exit 2; fi'';
            }
            {
              type = "command";
              command = "${./hooks/block-git-submit.sh}";
            }
          ];
        }
      ];
    };
  };
}
