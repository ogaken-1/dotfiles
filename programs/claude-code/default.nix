{
  pkgs,
  config,
  lib,
  ...
}:
let
  slide-to-pdf = pkgs.callPackage ../../pkgs/slide-to-pdf/package.nix { };
  # pstack (Lauren Tan) from cursor/plugins; the Claude Code build lives under harness/pstack/claude-code.
  pstack-src = pkgs.fetchFromGitHub {
    owner = "cursor";
    repo = "plugins";
    rev = "0dda7b576f7bc64af8285d29e6367c33b88c887b";
    hash = "sha256-eZeqDhextYIkNYd1DnD9a0Jtbr/JKTj3yx6ccSyutIY=";
  };
  # pstack skills the model may invoke through the Skill tool.
  pstackModelInvocable = [ "poteto-mode" ];
  # Upstream marks almost every pstack skill disable-model-invocation. Only the entry point
  # is opened to the model; poteto-mode reaches the other skills by Reading ../<name>/SKILL.md,
  # so the plugin tree is copied whole. Fails when the flag line is gone, to surface upstream changes.
  pstack-plugin =
    pstackModelInvocable
    |> map (name: ''
      f="$out/skills/${name}/SKILL.md"
      cp "$f" orig
      # Only within the frontmatter (line 1 is its opening ---).
      sed -i '2,/^---$/{/^disable-model-invocation: true$/d}' "$f"
      if cmp -s orig "$f"; then
        echo "pstack: no disable-model-invocation line in the frontmatter of $f" >&2
        exit 1
      fi
    '')
    |> lib.concatStrings
    |> (script: pkgs.runCommand "pstack-plugin" { } ''
      cp -r ${pstack-src}/harness/pstack/claude-code $out
      chmod -R u+w $out
      ${script}
    '');
  # GoogleChrome/modern-web-guidance; only its modern-web-guidance skill is deployed.
  modern-web-guidance-src = pkgs.fetchFromGitHub {
    owner = "GoogleChrome";
    repo = "modern-web-guidance";
    rev = "4dd968349e54ca45a05dd5c818fb035c9054b022";
    hash = "sha256-bqsUEI1yaGy1sd8DBJzG5cOv4Yv0RSYac6e9egqYFJU=";
  };
in
{
  imports = [ ../../pkgs/eunomia/hm-module.nix ];
  options.programs.claude-code.statusLineSubscribers = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    description = "Commands that receive each statusLine JSON on stdin. They run in the background, and their output is discarded.";
  };
  config = lib.mkMerge [
    (import ./settings.nix { inherit pkgs config lib; })
    (import ./mcp-servers.nix { inherit pkgs config; })
    {
      nixpkgs.config.allowUnfree = true;
      programs.claude-code.enable = true;
      programs.claude-code.eunomia = {
        enable = true;
        src = ./src;
        platform = "claude-code-2.1.317";
        pluginSkills.pstack = pstackModelInvocable;
      };
      programs.claude-code.skills = {
        slide-generating = ./skills/slide-generating;
        modern-web-guidance = "${modern-web-guidance-src}/skills/modern-web-guidance";
      };
      programs.claude-code.plugins.pstack = pstack-plugin;
      home.sessionVariables.CLAUDE_CODE_DISABLE_BACKGROUND_TASKS = "1";
      # claudeが起動時にマーケットプレイス更新のためにssh git@github.comすることを禁止したい。
      # sshキーによるアクセスだと非公開リポジトリにもアクセスできてしまうこと、sshキー指定してないので
      # agentが保持している鍵を1つ1つgithubに投げてしまうことが問題
      # workaround: https://github.com/anthropics/claude-code/issues/21108#issuecomment-4107383369
      home.sessionVariables.DISABLE_AUTOUPDATER = "1";
      home.packages = [
        slide-to-pdf
      ];
    }
  ];
}
