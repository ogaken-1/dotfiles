{
  config,
  lib,
  pkgs,
  ...
}:
let
  herdr = config.programs.herdr.package;
  gh = config.programs.gh.package;

  watcher = pkgs.writers.writeRubyBin "ci-watch" {
    makeWrapperArgs = [
      "--prefix"
      "PATH"
      ":"
      (lib.makeBinPath [
        pkgs.glab
        gh
        herdr
      ])
    ];
  } ./ci-watch.rb;

  hook = pkgs.writers.writeRubyBin "ci-watch-hook" {
    makeWrapperArgs = [
      "--prefix"
      "PATH"
      ":"
      (lib.makeBinPath [
        pkgs.git
        pkgs.glab
        gh
        pkgs.openssh
        pkgs.systemd
        pkgs.coreutils
        herdr
      ])
      "--set"
      "CI_WATCH_WATCHER"
      (lib.getExe watcher)
    ];
  } ./ci-watch-hook.rb;

  status = pkgs.writeShellApplication {
    name = "ci-watch-status";
    runtimeInputs = [
      pkgs.systemd
      pkgs.coreutils
      pkgs.gnugrep
    ];
    text = builtins.readFile ./ci-watch-status.sh;
  };
in
{
  config = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    programs.herdr.settings.ui.tab_bar_right = lib.mkBefore [
      {
        type = "command";
        command = lib.getExe status;
        interval_seconds = 5;
        timeout_seconds = 2;
      }
    ];

    programs.git.settings.hook.ci-watch = {
      event = "pre-push";
      command = lib.getExe hook;
    };
  };
}
