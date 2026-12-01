# Helper scripts for the herdr dashboard (plain function, not a module).
{
  config,
  pkgs,
}:
let
  herdr = config.programs.herdr.package;

  # Shared preamble: never fail, only act inside a herdr pane.
  guard = ''
    set +e
    [ "''${HERDR_ENV:-}" = "1" ] || exit 0
    [ -n "''${HERDR_PANE_ID:-}" ] || exit 0
  '';

  # Reads Claude Code's statusLine JSON on stdin and reports model/context/cost/lines to the pane.
  meter = pkgs.writeShellApplication {
    name = "herdr-claude-meter";
    runtimeInputs = [
      pkgs.jq
      pkgs.coreutils
      herdr
    ];
    text = ''
      input=$(cat)
      ${guard}
      export LC_ALL=C

      # One field per line: model, pct (floored, empty when null), cost (empty when null), added, removed.
      mapfile -t f < <(
        printf '%s' "$input" | jq -r '
          (.model.display_name // ""),
          (.context_window.used_percentage | if type == "number" then (. | floor | tostring) else "" end),
          (.cost.total_cost_usd | if type == "number" then tostring else "" end),
          ((.cost.total_lines_added // 0) | floor | tostring),
          ((.cost.total_lines_removed // 0) | floor | tostring)
        ' 2>/dev/null
      )
      [ "''${#f[@]}" -eq 5 ] || exit 0
      model=''${f[0]} pct=''${f[1]} cost=''${f[2]} added=''${f[3]} removed=''${f[4]}

      args=(pane report-metadata --source herdr:claude-meter --agent claude)

      if [ -n "$model" ]; then args+=(--token "model=$model"); else args+=(--clear-token model); fi

      if [ -n "$pct" ]; then
        filled=$((pct / 10))
        [ "$filled" -le 10 ] || filled=10
        bar=""
        for i in 1 2 3 4 5 6 7 8 9 10; do
          if [ "$i" -le "$filled" ]; then bar+="▰"; else bar+="▱"; fi
        done
        args+=(--token "ctx=$bar $pct%")
      else
        args+=(--clear-token ctx)
      fi

      if [ -n "$cost" ]; then
        args+=(--token "cost=$(printf '$%.2f' "$cost")")
      else
        args+=(--clear-token cost)
      fi

      if [ "$added" != 0 ] || [ "$removed" != 0 ]; then
        args+=(--token "lines=+$added -$removed")
      else
        args+=(--clear-token lines)
      fi

      args+=("$HERDR_PANE_ID")
      herdr "''${args[@]}" >/dev/null 2>&1
      exit 0
    '';
  };

  # Async Claude Code hook: tracks running subagents (state files) and background tasks.
  activity = pkgs.writeShellApplication {
    name = "herdr-claude-activity";
    runtimeInputs = [
      pkgs.jq
      pkgs.coreutils
      herdr
    ];
    text = ''
      input=$(cat)
      ${guard}

      mapfile -t f < <(
        printf '%s' "$input" | jq -r '
          (.hook_event_name // ""),
          (.session_id // ""),
          (.agent_id // ""),
          (if (.background_tasks | type) == "array"
            then ([.background_tasks[] | select((.status // "") | test("^(running|pending)$"))] | length | tostring)
            else "" end)
        ' 2>/dev/null
      )
      [ "''${#f[@]}" -eq 4 ] || exit 0
      event=''${f[0]} sid=''${f[1]} agent_id=''${f[2]} bg=''${f[3]}

      [ -n "$sid" ] || exit 0
      # Ids become path components: refuse anything that could escape the state dir.
      case "$sid$agent_id" in */* | *..*) exit 0 ;; esac

      dir=''${XDG_RUNTIME_DIR:-$HOME/.cache}/herdr-claude/$sid
      agents=$dir/agents

      case "$event" in
        SubagentStart)
          [ -n "$agent_id" ] || exit 0
          mkdir -p "$agents" && touch "$agents/$agent_id"
          ;;
        SubagentStop)
          [ -n "$agent_id" ] && rm -f "$agents/$agent_id"
          ;;
        SessionStart)
          # Hooks also run inside subagents; only the main session resets state.
          [ -z "$agent_id" ] || exit 0
          rm -rf "$dir"
          ;;
        SessionEnd)
          rm -rf "$dir"
          ;;
        Stop) ;;
        *) exit 0 ;;
      esac

      args=(pane report-metadata --source herdr:claude-activity --agent claude --seq "$(date +%s%N)")

      if [ "$event" = SessionEnd ] || [ "$event" = SessionStart ]; then
        args+=(--clear-token subagents --clear-token bg)
      else
        n=0
        if [ -d "$agents" ]; then n=$(find "$agents" -type f | wc -l); fi
        if [ "$n" -gt 0 ]; then args+=(--token "subagents=⧉ $n"); else args+=(--clear-token subagents); fi

        # background_tasks is only reported on Stop / SubagentStop.
        if [ -n "$bg" ]; then
          if [ "$bg" -gt 0 ]; then args+=(--token "bg=⚙ $bg"); else args+=(--clear-token bg); fi
        fi
      fi

      args+=("$HERDR_PANE_ID")
      herdr "''${args[@]}" >/dev/null 2>&1
      exit 0
    '';
  };

  # Reports the cwd repo's diff stat to the pane's workspace. Launched in the background from fish.
  workspaceGit = pkgs.writeShellApplication {
    name = "herdr-workspace-git";
    runtimeInputs = [
      pkgs.jq
      pkgs.git
      pkgs.coreutils
      pkgs.gnugrep
      herdr
    ];
    text = ''
      ${guard}

      # Throttle: at most one run per pane every 2 seconds.
      stamp_dir=''${XDG_RUNTIME_DIR:-$HOME/.cache}/herdr-workspace-git
      mkdir -p "$stamp_dir" || exit 0
      stamp=$stamp_dir/''${HERDR_PANE_ID//[^A-Za-z0-9_-]/_}
      now=$(date +%s)
      last=$(cat "$stamp" 2>/dev/null)
      case "$last" in "" | *[!0-9]*) last=0 ;; esac
      [ $((now - last)) -ge 2 ] || exit 0
      printf '%s' "$now" > "$stamp"

      ws=$(herdr pane get "$HERDR_PANE_ID" 2>/dev/null | jq -r '.result.pane.workspace_id // empty' 2>/dev/null)
      [ -n "$ws" ] || exit 0

      args=(workspace report-metadata --source herdr:git)
      if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        export GIT_OPTIONAL_LOCKS=0
        stat=$(git diff --shortstat HEAD 2>/dev/null)
        changed=$(printf '%s' "$stat" | grep -oE '[0-9]+ files? changed' | grep -oE '^[0-9]+')
        added=$(printf '%s' "$stat" | grep -oE '[0-9]+ insertions?' | grep -oE '^[0-9]+')
        removed=$(printf '%s' "$stat" | grep -oE '[0-9]+ deletions?' | grep -oE '^[0-9]+')
        untracked=$(git ls-files --others --exclude-standard 2>/dev/null | wc -l)
        changed=''${changed:-0} added=''${added:-0} removed=''${removed:-0}

        if [ "$added" -gt 0 ] || [ "$removed" -gt 0 ]; then
          args+=(--token "diff=+$added -$removed")
        else
          args+=(--clear-token diff)
        fi

        files=""
        if [ "$changed" -gt 0 ]; then files="$changed files"; fi
        if [ "$untracked" -gt 0 ]; then files="''${files:+$files }?$untracked"; fi
        if [ -n "$files" ]; then args+=(--token "files=$files"); else args+=(--clear-token files); fi
      else
        args+=(--clear-token diff --clear-token files)
      fi

      args+=("$ws")
      herdr "''${args[@]}" >/dev/null 2>&1
      exit 0
    '';
  };

  # Toggles a right-hand side panel (lazygit, magit, ...) next to the active pane.
  # Usage: herdr-side-panel <name> <command...>. The panel is the pane labelled "side:<name>" in the active tab.
  sidePanel = pkgs.writeShellApplication {
    name = "herdr-side-panel";
    runtimeInputs = [
      pkgs.jq
      pkgs.coreutils
      pkgs.gawk
      herdr
    ];
    text = ''
      set +e
      [ "''${HERDR_ACTIVE_PANE_ID:-}" ] || exit 0
      [ $# -ge 2 ] || exit 0
      name=$1
      shift
      label="side:$name"
      active=$HERDR_ACTIVE_PANE_ID

      tab=''${HERDR_ACTIVE_TAB_ID:-}
      if [ -z "$tab" ]; then
        tab=$(herdr pane get "$active" 2>/dev/null | jq -r '.result.pane.tab_id // empty' 2>/dev/null)
      fi
      [ -n "$tab" ] || exit 0

      # Panes of this tab whose label starts with "side:" (tab-separated: id, label).
      panes=$(
        herdr pane list 2>/dev/null | jq -r --arg tab "$tab" '
          .result.panes[]? | select(.tab_id == $tab and ((.label // "") | startswith("side:")))
          | [.pane_id, .label] | @tsv
        ' 2>/dev/null
      )
      existing=$(printf '%s\n' "$panes" | awk -F'\t' -v l="$label" '$2 == l { print $1; exit }')

      # Focus a pane by walking the active pane's neighbours.
      focus_pane() {
        for dir in right left down up; do
          n=$(herdr pane neighbor --pane "$active" --direction "$dir" 2>/dev/null | jq -r '.result.neighbor.neighbor_pane_id // empty' 2>/dev/null)
          if [ "$n" = "$1" ]; then
            herdr pane focus --pane "$active" --direction "$dir" >/dev/null 2>&1
            return 0
          fi
        done
        return 1
      }

      if [ -n "$existing" ]; then
        if [ "$existing" = "$active" ]; then
          herdr pane close "$existing" >/dev/null 2>&1
        else
          focus_pane "$existing"
        fi
        exit 0
      fi

      # Only one side panel at a time.
      printf '%s\n' "$panes" | while IFS=$'\t' read -r id _; do
        [ -z "$id" ] || herdr pane close "$id" >/dev/null 2>&1
      done

      # ratio is the share kept by the original pane, so 0.6 gives the new pane 40%.
      new=$(
        herdr pane split "$active" --direction right --ratio 0.6 --cwd "''${HERDR_ACTIVE_PANE_CWD:-$PWD}" --focus 2>/dev/null \
          | jq -r '.result.pane.pane_id // empty' 2>/dev/null
      )
      [ -n "$new" ] || exit 0
      herdr pane rename "$new" "$label" >/dev/null 2>&1

      # Type the command into the pane's fish shell; exec makes the pane close when the program exits.
      # Arguments are single-quoted in fish syntax (only \\ and \' are special inside).
      cmd="exec"
      for arg in "$@"; do
        esc=''${arg//\\/\\\\}
        esc=''${esc//\'/\\\'}
        cmd+=" '$esc'"
      done
      herdr pane run "$new" "$cmd" >/dev/null 2>&1
      exit 0
    '';
  };

  agentsSummary = pkgs.writeShellApplication {
    name = "herdr-agents-summary";
    runtimeInputs = [
      pkgs.jq
      herdr
    ];
    text = ''
      herdr api snapshot 2>/dev/null | jq -r '
        [.result.snapshot.agents[]? | select(.agent != null)] as $a
        | [
            ($a | map(select(.agent_status == "working")) | length) as $n | if $n > 0 then "⏵\($n)" else empty end,
            ($a | map(select(.agent_status == "blocked")) | length) as $n | if $n > 0 then "⏸\($n)" else empty end,
            ($a | map(select(.agent_status == "done")) | length) as $n | if $n > 0 then "✓\($n)" else empty end
          ]
        | join(" ")
      ' 2>/dev/null || true
    '';
  };

  sysload = pkgs.writeShellApplication {
    name = "herdr-sysload";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
    ];
    text =
      if pkgs.stdenv.hostPlatform.isDarwin then
        ''
          load=$(/usr/sbin/sysctl -n vm.loadavg | awk '{ print $2 }')
          echo "load $load"
        ''
      else
        ''
          read -r load _ < /proc/loadavg
          mem=$(awk '/^MemTotal:/ { t = $2 } /^MemAvailable:/ { a = $2 } END { if (t > 0) printf "%d", (t - a) * 100 / t }' /proc/meminfo)
          echo "load $load · mem $mem%"
        '';
  };
in
{
  inherit
    meter
    activity
    workspaceGit
    agentsSummary
    sysload
    sidePanel
    ;
}
