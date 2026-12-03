{ pkgs }:
pkgs.runCommand "herdr-ci-watch-test"
  {
    nativeBuildInputs = [
      pkgs.ruby
      pkgs.git
      pkgs.coreutils
      pkgs.bash
      pkgs.gnugrep
    ];
  }
  ''
    ruby ${../.}/tests/ci-watch-test.rb
    touch $out
  ''
