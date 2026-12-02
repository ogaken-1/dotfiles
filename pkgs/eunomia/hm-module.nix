# eunomia as a home-manager module: generates prompts from origin XML, places them through
# programs.claude-code next to whatever other modules declare there, and checks the origins
# against that merged configuration. Deployment depends on the checks through home.checks.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  eunomia = import ./lib { inherit pkgs; };

  hm = config.programs.claude-code;
  cfg = hm.eunomia;

  kinds = [
    "skills"
    "agents"
    "commands"
  ];

  # <kinddir>/<name>.xml under src. src is a source path, so listing it is not IFD.
  srcNames = lib.genAttrs kinds (
    kinddir:
    let
      dir = cfg.src + "/${kinddir}";
    in
    if builtins.pathExists dir then
      builtins.readDir dir
      |> lib.filterAttrs (name: type: type == "regular" && lib.hasSuffix ".xml" name)
      |> builtins.attrNames
      |> map (lib.removeSuffix ".xml")
    else
      [ ]
  );

  placesMemory = builtins.pathExists (cfg.src + "/memory/user.xml");

  # Claude Code names the tools of programs.claude-code.mcpServers mcp__plugin_<p>_<server>__<tool>,
  # where <p> is the name of the plugin that the home-manager module synthesizes. That name is a let
  # binding there (generatedPluginName), so it cannot be read from config and is repeated here.
  hmPluginName = "hm";

  # Mirrors sharedMcpServers and isMcpServerEnabled of the home-manager module.
  activeServers =
    (lib.optionalAttrs (
      hm.enableMcpIntegration && config.programs.mcp.enable
    ) config.programs.mcp.servers)
    // hm.mcpServers
    |> lib.filterAttrs (_: s: (s.enabled or null) != false && (s.disabled or false) != true)
    |> builtins.attrNames;

  # Names of programs.claude-code.plugins. The list form derives each name from the base name of
  # the entry; this mirrors derivePluginName of the home-manager module (a let binding there).
  pluginNames =
    if builtins.isList hm.plugins then
      map (
        p: builtins.unsafeDiscardStringContext (lib.strings.sanitizeDerivationName (baseNameOf (toString p)))
      ) hm.plugins
    else
      builtins.attrNames hm.plugins;

  # Skills / agents of plugins are named <plugin>:<name> by Claude Code. Only the declared ones
  # (pluginSkills / pluginAgents) count as defined: the plugin contents cannot be read without IFD.
  pluginKinds = {
    skills = "pluginSkills";
    agents = "pluginAgents";
  };

  pluginEntityNames =
    kind:
    lib.optionals (pluginKinds ? ${kind}) (
      cfg.${pluginKinds.${kind}} |> lib.mapAttrsToList (plugin: map (n: "${plugin}:${n}")) |> lib.concatLists
    );

  unknownPlugins =
    builtins.attrValues pluginKinds
    |> lib.concatMap (
      opt:
      cfg.${opt}
      |> builtins.attrNames
      |> lib.filter (p: !(builtins.elem p pluginNames))
      |> map (p: "${opt}.${p} のプラグイン ${p} は programs.claude-code.plugins に無い")
    );

  placement = {
    skills = n: "${core.prompts}/skills/${n}";
    agents = n: "${core.prompts}/agents/${n}.md";
    commands = n: "${core.prompts}/commands/${n}.md";
  };

  # A second definition of a src name merges into a value that is not ours (string definitions of
  # `either lines path` concatenate instead of conflicting), so comparing finds every collision.
  collisions =
    kinds
    |> lib.concatMap (
      kind:
      srcNames.${kind}
      |> lib.filter (n: hm.${kind}.${n} != placement.${kind} n)
      |> map (n: "${kind}.${n} は src と別のモジュールの両方で定義されている")
    );

  # Placed values depend on core.prompts only, never on the facts, so reading the merged names
  # here does not recurse into the values this module defines.
  core = eunomia.mkClaudeConfig {
    inherit (cfg) src;
    platform = eunomia.platforms.${cfg.platform};
    mcp = lib.genAttrs activeServers (_: { plugin = hmPluginName; });
    permissionsAllow = hm.settings.permissions.allow or [ ];
    hooks = hm.settings.hooks or { };
    defined = lib.genAttrs kinds (
      kind: lib.subtractLists srcNames.${kind} (builtins.attrNames hm.${kind}) ++ pluginEntityNames kind
    );
    findings = collisions ++ unknownPlugins;
  };
in
{
  options.programs.claude-code.eunomia = {
    enable = lib.mkEnableOption "prompts generated and checked by eunomia";

    src = lib.mkOption {
      type = lib.types.path;
      description = "Directory of origin XML (<kinddir>/<name>.xml). memory/user.xml, when present, becomes CLAUDE.md.";
    };

    platform = lib.mkOption {
      type = lib.types.enum (builtins.attrNames eunomia.platforms);
      description = "Platform profile (pkgs/eunomia/platforms/<name>.nix) the origins are checked against.";
    };

    pluginSkills = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      default = { };
      example = { pstack = [ "poteto-mode" ]; };
      description = "Plugin name -> the skills of that plugin that origins may refer to. Each becomes the defined skill <plugin>:<skill>; a plugin name missing from programs.claude-code.plugins is reported by the refs check.";
    };

    pluginAgents = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      default = { };
      example = { pstack = [ "poteto-agent" ]; };
      description = "Plugin name -> the agents of that plugin that origins may refer to. Each becomes the defined agent <plugin>:<agent>; a plugin name missing from programs.claude-code.plugins is reported by the refs check.";
    };

    enforceChecks = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "false drops the checks from home.checks, so failing origins can still be deployed.";
    };

    checks = lib.mkOption {
      type = lib.types.attrsOf lib.types.package;
      readOnly = true;
      description = "schema, prompts and refs checks, for nix flake check.";
    };

    refsReport = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      description = "Full text of the refs check (empty when clean).";
    };
  };

  config = lib.mkIf cfg.enable {
    programs.claude-code = {
      skills = lib.genAttrs srcNames.skills placement.skills;
      agents = lib.genAttrs srcNames.agents placement.agents;
      commands = lib.genAttrs srcNames.commands placement.commands;
      eunomia = { inherit (core) checks refsReport; };
    };

    # `programs.claude-code.context` (formerly memory.source) takes a Nix path literal; a store path
    # string would be written into CLAUDE.md as text. home.file takes strings.
    home.file = lib.mkIf placesMemory {
      "${hm.configDir}/CLAUDE.md".source = "${core.prompts}/memory/user.md";
    };

    home.checks = lib.mkIf cfg.enforceChecks (builtins.attrValues core.checks);
  };
}
