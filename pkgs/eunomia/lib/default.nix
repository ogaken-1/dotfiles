{ pkgs }:
let
  inherit (pkgs) lib;
  inherit (import ./facts.nix { inherit pkgs; }) extractFacts;
  inherit (import ./prompts.nix { inherit pkgs; }) renderPrompts;
  inherit (import ./validate.nix { inherit pkgs; }) validateOrigins;
  inherit (import ./profile.nix { inherit pkgs; })
    profileFacts
    appendCustomAgentScopes
    ;

  checksDl = ../checks.dl;

  platforms =
    builtins.readDir ../platforms
    |> lib.filterAttrs (name: type: type == "regular" && lib.hasSuffix ".nix" name)
    |> lib.mapAttrs' (
      name: _: lib.nameValuePair (lib.removeSuffix ".nix" name) (import (../platforms + "/${name}"))
    );

  mkRefsReport =
    facts: findings:
    let
      findingsFile = pkgs.writeText "eunomia-findings" (lib.concatMapStrings (f: "設定の不整合: ${f}\n") findings);
    in
    pkgs.runCommand "eunomia-refs-report"
      {
        nativeBuildInputs = [
          pkgs.souffle
          pkgs.gawk
          pkgs.coreutils
        ];
      }
      ''
        export LC_ALL=C
        mkdir out
        souffle -F ${facts} -D out ${checksDl}
        {
          awk -F '\t' '{ printf "参照切れ: %s -> %s (%s, 種別: %s)\n", $1, $3, $4, $2 }' out/broken_ref.csv
          awk -F '\t' '{
            if ($3 == "-") s = "後継なし"; else s = "後継: " $3
            printf "削除済み（%s）: %s -> %s\n", s, $1, $2
          }' out/removed_ref.csv
          awk -F '\t' '{ printf "規範の衝突: %s <-> %s\n", $1, $2 }' out/conflict.csv
          awk -F '\t' '{ printf "未注釈の参照: %s -> %s (%s)\n", $1, $2, $3 }' out/unannotated_ref.csv
          cat ${findingsFile}
        } | sort > $out

        # `nix build` shows only the last 25 lines of a failed build log, so the counts and the
        # pointer to the full text come last. Nothing is appended when nothing is wrong.
        broken=$(wc -l < out/broken_ref.csv)
        removed=$(wc -l < out/removed_ref.csv)
        conflict=$(wc -l < out/conflict.csv)
        unannotated=$(wc -l < out/unannotated_ref.csv)
        mismatch=$(wc -l < ${findingsFile})
        total=$((broken + removed + conflict + unannotated + mismatch))
        if [ "$total" -gt 0 ]; then
          printf '要約: 参照切れ %d 件、削除済み %d 件、規範の衝突 %d 件、未注釈の参照 %d 件、設定の不整合 %d 件（合計 %d 件）\n' \
            "$broken" "$removed" "$conflict" "$unannotated" "$mismatch" "$total" >> $out
          echo '全文は nix log <drv> か、programs.claude-code.eunomia.refsReport をビルドして見る' >> $out
        fi
      '';

  mkClaudeConfig =
    {
      src,
      platform,
      mcp ? { },
      permissionsAllow ? [ ],
      hooks ? { },
      # Names placed by something other than src: { skills = [ ]; agents = [ ]; commands = [ ]; }.
      defined ? { },
      # Configuration mismatches found by the caller, reported and counted by the refs check.
      findings ? [ ],
      extraFrontMatter ? { },
    }:
    let
      prompts = renderPrompts { inherit src extraFrontMatter; };

      facts = appendCustomAgentScopes {
        inherit platform;
        facts = extractFacts {
          inherit src;
          toolNames = platform.tools ++ builtins.attrNames platform.removed;
          ambiguousToolNames = platform.ambiguousToolNames or [ ];
          extraFacts = profileFacts {
            inherit
              platform
              mcp
              permissionsAllow
              hooks
              ;
            extraDefined = defined;
          };
        };
      };

      refsReport = mkRefsReport facts findings;
    in
    {
      inherit prompts facts refsReport;

      checks = {
        schema = validateOrigins { inherit src; };

        inherit prompts;

        refs = pkgs.runCommand "eunomia-refs-check" { } ''
          if [ -s ${refsReport} ]; then
            echo "eunomia: reference/conflict check failed:" >&2
            while IFS= read -r line; do echo "  $line" >&2; done < ${refsReport}
            exit 1
          fi
          touch $out
        '';
      };
    };
in
{
  inherit mkClaudeConfig platforms;
}
