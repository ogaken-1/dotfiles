{ pkgs }:
let
  inherit (pkgs) lib;

  relations = import ./relations.nix;

  platformLabel = platform: "claude-code-${platform.claudeCode}";

  row = cols: lib.concatStringsSep "\t" cols;

  extraKinds = {
    skills = "skill";
    agents = "agent";
    commands = "command";
    tools = "tool";
    memory = "memory";
  };

  # Hook events whose matcher is a tool name. Other events (SessionStart etc.) match other things.
  toolMatcherEvents = [
    "PreToolUse"
    "PostToolUse"
    "PostToolUseFailure"
    "PermissionRequest"
  ];

  isToolName =
    s:
    builtins.match "[A-Za-z][A-Za-z0-9_-]*" s != null
    && !(lib.hasPrefix "mcp__" s && builtins.match "mcp__.+__.+" s == null);

  permissionToolName =
    rule:
    let
      m = builtins.match "([^(]*)\\(.*" rule;
    in
    lib.strings.trim (if m == null then rule else builtins.head m);

  permissionArgRef =
    rule:
    let
      m = builtins.match "(Skill|Agent)\\((([A-Za-z0-9_.-]+:)?[A-Za-z0-9][A-Za-z0-9_.-]*)\\)" (lib.strings.trim rule);
    in
    if m == null then
      null
    else
      {
        kind = if builtins.elemAt m 0 == "Skill" then "skill" else "agent";
        name = builtins.elemAt m 1;
      };

  hookMatcherNames =
    hooks:
    toolMatcherEvents
    |> lib.concatMap (event: hooks.${event} or [ ])
    |> lib.concatMap (entry: lib.splitString "|" (entry.matcher or ""))
    |> map lib.strings.trim;

  mcpServerPrefixes =
    naming: mcp:
    mcp
    |> lib.mapAttrsToList (
      server: decl:
      if decl.plugin or null != null then
        naming.plugin decl.plugin server ""
      else if decl.connector or false then
        naming.connector server ""
      else
        naming.direct server ""
    );

  linesOf = lines: lib.concatMapStrings (l: l + "\n") (lib.unique (lib.sort (a: b: a < b) lines));
in
{
  inherit relations platformLabel;

  profileFacts =
    {
      platform,
      mcp ? { },
      permissionsAllow ? [ ],
      hooks ? { },
      extraDefined ? { },
    }:
    let
      label = platformLabel platform;
      agentNames = (builtins.attrNames platform.agents) ++ [ "main" ];

      defined =
        (map (n: row [ "tool" "tool:${n}" label ]) platform.tools)
        ++ (map (p: row [ "mcp-server" "mcp-server:${p}" label ]) (mcpServerPrefixes platform.mcpNaming mcp))
        ++ (map (n: row [ "agent" "agent:${n}" label ]) agentNames)
        ++ (map (n: row [ "skill" "skill:${n}" label ]) (platform.builtinSkills or [ ]))
        ++ (lib.optional (platform.commandsAreSkills or false) (row [ "flag" "commandsAreSkills" label ]))
        ++ (
          extraDefined
          |> lib.mapAttrsToList (
            plural: names:
            let
              kind = extraKinds.${plural} or (throw "eunomia: unknown extraDefined kind '${plural}'");
            in
            map (n: row [ kind "${kind}:${n}" "extra" ]) names
          )
          |> lib.concatLists
        );

      memoryParents =
        scope: flags:
        (lib.optional flags.userMemory (row [ scope "scope:memory:user" ]))
        ++ (lib.optional flags.projectMemory (row [ scope "scope:memory:project" ]));

      scopeParent =
        (memoryParents "scope:session" {
          userMemory = true;
          projectMemory = true;
        })
        ++ (
          platform.agents
          |> lib.mapAttrsToList (n: v: memoryParents "scope:agent:${n}" v)
          |> lib.concatLists
        );

      requires = map (r: row [ "tool:${r.act}" "tool:${r.pre}" ]) platform.requires;

      removed = platform.removed |> lib.mapAttrsToList (n: succ: row [ "tool:${n}" (if succ == null then "-" else "tool:${succ}") ]);

      mkRef =
        src: names:
        names |> lib.filter isToolName |> map (n: row [ src "tool" "tool:${n}" "settings" ]);

      permissionArgRefs =
        permissionsAllow
        |> map permissionArgRef
        |> lib.filter (r: r != null)
        |> map (r: row [ "settings:permissions.allow" r.kind "${r.kind}:${r.name}" "settings" ]);

      ref =
        (mkRef "settings:permissions.allow" (map permissionToolName permissionsAllow))
        ++ permissionArgRefs
        ++ (mkRef "settings:hooks" (hookMatcherNames hooks));

      contents = {
        inherit defined requires removed ref;
        scope_parent = scopeParent;
        norm = [ ];
        override = [ ];
        mention = [ ];
      };
    in
    relations
    |> map (rel: lib.nameValuePair "${rel}.facts" (pkgs.writeText "eunomia-profile-${rel}.facts" (linesOf contents.${rel})))
    |> lib.listToAttrs
    |> pkgs.linkFarm "eunomia-profile-facts";

  appendCustomAgentScopes =
    { platform, facts }:
    let
      label = platformLabel platform;
      parents =
        (lib.optional platform.customAgents.userMemory "scope:memory:user")
        ++ (lib.optional platform.customAgents.projectMemory "scope:memory:project");
    in
    pkgs.runCommand "eunomia-facts-final" { nativeBuildInputs = [ pkgs.gawk pkgs.coreutils ]; } ''
      export LC_ALL=C
      mkdir -p $out
      for rel in ${lib.escapeShellArgs relations}; do
        cp ${facts}/$rel.facts $out/$rel.facts
        chmod u+w $out/$rel.facts
      done
      awk -F '\t' -v label=${lib.escapeShellArg label} -v parents=${lib.escapeShellArg (lib.concatStringsSep " " parents)} '
        BEGIN { n = split(parents, p, " ") }
        $1 == "agent" && $2 != "agent:main" && $3 != label {
          for (i = 1; i <= n; i++) print "scope:" $2 "\t" p[i]
        }
      ' ${facts}/defined.facts >> $out/scope_parent.facts
      sort -u $out/scope_parent.facts -o $out/scope_parent.facts
    '';
}
