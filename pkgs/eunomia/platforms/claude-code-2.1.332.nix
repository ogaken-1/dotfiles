{
  claudeCode = "2.1.332";
  probedAt = "2026-12-02";

  tools = [
    "Agent"
    "Artifact"
    "AskUserQuestion"
    "Bash"
    "Edit"
    "ListAgents"
    "Read"
    "ReportFindings"
    "ScheduleWakeup"
    "SendFeedback"
    "Skill"
    "ToolSearch"
    "Workflow"
    "Write"
    "ArtifactComments"
    "ArtifactData"
    "CronCreate"
    "CronDelete"
    "CronList"
    "DesignSync"
    "EndConversation"
    "EnterPlanMode"
    "EnterWorktree"
    "ExitPlanMode"
    "ExitWorktree"
    "ListMcpResourcesTool"
    "Monitor"
    "NotebookEdit"
    "McpTaskCheck"
    "PublishPlugin"
    "PushNotification"
    "ReadMcpResourceDirTool"
    "ReadMcpResourceTool"
    "RemoteTrigger"
    "SendMessage"
    "ShareOnboardingGuide"
    "SendToProject"
    "SendToProjectContext"
    "TaskStop"
    "WebFetch"
    "WebSearch"
    # Server tool, present only when an advisor model is set (`advisorModel` or `--advisor`).
    # Confirmed on 2026-12-02.
    "advisor"
  ];

  ambiguousToolNames = [
    "Read"
    "Edit"
    "Write"
    "Bash"
    "Agent"
    "Skill"
    "Monitor"
    "Workflow"
    "Artifact"
    "advisor"
  ];

  # Built-in skills (confirmed in the main session on 2026-12-02).
  builtinSkills = [
    "code-review"
    "simplify"
    "fewer-permission-prompts"
    "loop"
    "schedule"
    "claude-api"
    "update-config"
    "keybindings-help"
    "init"
    "ship-local"
    "steward"
    "claude-approvals"
    "security-review"
    "run"
    "plugin-authoring"
    "workflow-authoring"
    "artifact-design"
    "artifact-diagramming"
    "artifact-capabilities"
    "dataviz"
  ];

  # Custom commands (~/.claude/commands/<n>.md) can also be invoked through the Skill tool, so
  # "skill:<n>" is a valid reference to them.
  commandsAreSkills = true;

  removed = {
    TodoWrite = null;
    # Searching is done through Bash (find / grep).
    Glob = "Bash";
    Grep = "Bash";
    TaskOutput = null;
    Task = "Agent";
  };

  requires = [
    {
      act = "ExitPlanMode";
      pre = "EnterPlanMode";
    }
  ];

  mcpNaming = {
    direct = server: tool: "mcp__${server}__${tool}";
    plugin = plugin: server: tool: "mcp__plugin_${plugin}_${server}__${tool}";
    connector = name: tool: "mcp__claude_ai_${name}__${tool}";
  };

  # Context inheritance of built-in agents. Plan, claude-code-guide and claude are not measured and
  # are recorded as inheriting: a false positive is preferred over a missed conflict.
  agents =
    let
      inherits = {
        userMemory = true;
        projectMemory = true;
      };
    in
    {
      general-purpose = inherits;
      statusline-setup = inherits;
      Explore = {
        userMemory = false;
        projectMemory = false;
      };
      Plan = inherits;
      claude-code-guide = inherits;
      claude = inherits;
      web-fetch = {
        userMemory = false;
        projectMemory = false;
      };
    };

  customAgents = {
    userMemory = true;
    projectMemory = true;
  };
}
