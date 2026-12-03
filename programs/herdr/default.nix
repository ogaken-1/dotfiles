{
  config,
  lib,
  pkgs,
  ...
}:
let
  scripts = import ./scripts.nix { inherit config pkgs; };

  # Tokyo Night palette.
  c = {
    red = "#f7768e";
    green = "#9ece6a";
    yellow = "#e0af68";
    blue = "#7aa2f7";
    magenta = "#bb9af7";
    cyan = "#7dcfff";
    comment = "#565f89";
  };

  # Colors the state label: blocked/done stand out, idle recedes.
  # `contains` because state_text may carry a display label.
  stateText = {
    token = "state_text";
    rules = [
      {
        contains = "blocked";
        ignore_case = true;
        fg = c.red;
        bold = true;
      }
      {
        contains = "done";
        ignore_case = true;
        fg = c.green;
        bold = true;
      }
      {
        contains = "working";
        ignore_case = true;
        fg = c.yellow;
      }
      {
        contains = "idle";
        ignore_case = true;
        dim = true;
      }
    ];
  };
  dimLocation = [
    {
      token = "workspace";
      dim = true;
    }
    {
      token = "tab";
      dim = true;
    }
  ];
  fg = color: name: {
    token = name;
    fg = color;
  };
  ctx = {
    token = "$ctx";
    fg = c.green;
    rules = [
      {
        starts_with = "▰▰▰▰▰▰▰▰";
        fg = c.red;
      }
      {
        starts_with = "▰▰▰▰▰";
        fg = c.yellow;
      }
    ];
  };

  # Shell port of herdr's official Claude Code integration hook (which needs python3).
  # Reports the Claude session id to the herdr pane so herdr can restore the session.
  hookScript = pkgs.writeShellApplication {
    name = "herdr-claude-session-hook";
    runtimeInputs = [
      pkgs.jq
      pkgs.coreutils
      config.programs.herdr.package
    ];
    text = ''
      # Always consume stdin, even when we bail out early.
      input=$(cat || true)

      [ "''${HERDR_ENV:-}" = "1" ] || exit 0
      [ -n "''${HERDR_PANE_ID:-}" ] || exit 0
      [ -n "''${HERDR_SOCKET_PATH:-}" ] || exit 0
      [ -z "''${CURSOR_VERSION:-}" ] || exit 0

      # Only the main session's SessionStart event is relevant (no sub-agent id).
      fields=$(
        printf '%s' "$input" | jq -r '
          if (type == "object")
            and (.hook_event_name == "SessionStart")
            and ((.agent_id // "") == "")
            and ((.session_id | type) == "string" and .session_id != "")
          then [.session_id, (.transcript_path // ""), (.source // "")] | map(tostring) | join("\u001f")
          else empty end
        ' 2>/dev/null
      ) || exit 0
      [ -n "$fields" ] || exit 0

      IFS=$'\x1f' read -r sid transcript_path source <<< "$fields"
      [ -n "$sid" ] || exit 0

      args=(
        pane report-agent-session
        --source herdr:claude
        --agent claude
        --seq "$(date +%s%N)"
        --agent-session-id "$sid"
      )
      [ -z "$transcript_path" ] || args+=(--agent-session-path "$transcript_path")
      [ -z "$source" ] || args+=(--session-start-source "$source")
      args+=("$HERDR_PANE_ID")

      herdr "''${args[@]}" >/dev/null 2>&1 || true
    '';
  };
in
{
  imports = [ ./ci-watch.nix ];

  programs.claude-code.statusLineSubscribers = [ (lib.getExe scripts.meter) ];

  programs.herdr = {
    enable = true;
    settings = {
      onboarding = false;
      keys = {
        prefix = "ctrl+q";
        workspace_picker = "prefix+s";
        settings = "prefix+shift+s";
        command = [
          {
            key = "ctrl+alt+g";
            type = "shell";
            command = "${lib.getExe scripts.sidePanel} lazygit lazygit";
            description = "toggle lazygit side panel";
          }
          {
            key = "ctrl+alt+e";
            type = "shell";
            command = "${lib.getExe scripts.sidePanel} magit emacs -nw -f magit-status";
            description = "toggle magit side panel";
          }
        ];
      };
      theme.name = "terminal";
      ui = {
        window_title = "{workspace} / {tab}";
        prompt_new_tab_name = false;
        show_agent_labels_on_pane_borders = true;
        agent_panel_sort = "priority";
        sidebar_width = 32;
        sidebar_max_width = 44;
        toast = {
          delivery = "herdr";
          herdr.position = "bottom-right";
        };
        tab_bar_position = "bottom";
        tab_bar_right = [
          { type = "zoom"; }
          {
            type = "command";
            command = lib.getExe scripts.agentsSummary;
            interval_seconds = 2;
            timeout_seconds = 2;
          }
          {
            type = "command";
            command = lib.getExe scripts.sysload;
            interval_seconds = 5;
            timeout_seconds = 2;
          }
          {
            type = "datetime";
            format = "%m/%d(%a) %H:%M";
          }
        ];
        tab_bar_right_separator = " │ ";
        sidebar = {
          spaces.rows = [
            [
              "state_icon"
              {
                token = "workspace";
                bold = true;
              }
              stateText
            ]
            [
              (fg c.blue "branch")
              "git_status"
              (fg c.yellow "$diff")
              (fg c.comment "$files")
            ]
          ];
          agents = {
            row_gap = 1;
            rows = [
              [
                "state_icon"
                {
                  token = "agent";
                  bold = true;
                }
                stateText
              ]
              dimLocation
            ];
            rows_by_agent.claude = [
              [
                "state_icon"
                {
                  token = "agent";
                  bold = true;
                }
                stateText
                (fg c.magenta "$model")
              ]
              [ "terminal_title_stripped" ]
              [
                ctx
                (fg c.comment "$cost")
              ]
              [
                (fg c.cyan "$subagents")
                (fg c.blue "$bg")
                (fg c.comment "$lines")
              ]
              dimLocation
            ];
          };
        };
      };
    };
  };

  # Report the cwd repo's diff stat to the workspace row; fully detached so the prompt never waits.
  programs.fish.functions.herdr_workspace_git = {
    onEvent = "fish_prompt";
    body = ''
      test -n "$HERDR_PANE_ID"; or return
      command ${lib.getExe scripts.workspaceGit} </dev/null >/dev/null 2>&1 &
      disown 2>/dev/null
    '';
  };

  programs.claude-code.settings.hooks =
    let
      activityHook = {
        type = "command";
        command = lib.getExe scripts.activity;
        async = true;
        timeout = 10;
      };
    in
    {
      SessionStart = [
        {
          matcher = "^(startup|resume|clear|compact|fork)$";
          hooks = [
            {
              type = "command";
              command = lib.getExe hookScript;
              timeout = 10;
            }
            activityHook
          ];
        }
      ];
      SubagentStart = [ { hooks = [ activityHook ]; } ];
      SubagentStop = [ { hooks = [ activityHook ]; } ];
      Stop = [ { hooks = [ activityHook ]; } ];
      SessionEnd = [ { hooks = [ activityHook ]; } ];
    };
}
