# eunomia: Claude Code 設定管理

Claude Code のスキル・エージェント・コマンド・CLAUDE.md を XML の原本から Nix で生成し、参照切れ・削除済みツールの参照・規範の衝突を `nix flake check` で検出する。

## 何をするものか

Claude Code の設定は Markdown のプロンプトの集まりで、互いに名前で参照し合う（スキルがエージェントへ委任する、CLAUDE.md がツールを禁止する、など）。スキルを消しても参照が残る、ツールが削除される、CLAUDE.md の禁止事項とスキルの前提が矛盾する、といった壊れ方は Markdown のままでは検出できない。

eunomia は次の 3 つをする。

1. 原本（`cc` 名前空間の XML）からプロンプト（`skills/` `agents/` `commands/` `CLAUDE.md`）を生成する。
2. 原本から参照と規範の事実を抽出し、Claude Code の版ごとの事実（プラットフォームプロファイル）と合わせて Datalog（Soufflé、`checks.dl`）で検査する。
3. home-manager モジュールとして、生成結果を `programs.claude-code` に置く。検査は同じ home-manager の設定（MCP サーバ、settings、ほかのモジュールが置いたスキルなど）を読んで行い、検査に通らなければ home-manager の世代がビルドできない。

非目標: LLM が規範を守るかの検証、規範の文言の意味解析。

## 使い方（最小例）

原本は 1 エンティティ 1 ファイルで、置き場所が名前と種類を決める（`src/<kinddir>/<name>.xml`、§原本の置き場所）。`src/skills/hello.xml`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<cc:skill xmlns:cc="urn:eunomia:claude-code:v1">
  <cc:frontMatter>
    <cc:description>Greets the user.</cc:description>
  </cc:frontMatter>
  <cc:prompt>
    <rules>
      <rule>
        <cc:prohibition key="no-plan-mode" invoke="tool:EnterPlanMode">EnterPlanModeは使用禁止</cc:prohibition>
      </rule>
      <rule>Use <cc:useTool ref="tool:Read"/> to read files.</rule>
    </rules>
  </cc:prompt>
</cc:skill>
```

Nix 側は home-manager のモジュール（flake の出力には出していないので、パスから import する）:

```nix
{
  imports = [ ./pkgs/eunomia/hm-module.nix ];
  programs.claude-code = {
    enable = true;
    eunomia = {
      enable = true;
      src = ./src; # memory/user.xml があれば CLAUDE.md になる
      platform = "claude-code-2.1.317";
    };
  };
}
```

`nix flake check` に載せるには、ホスト構成の home-manager ユーザーから `programs.claude-code.eunomia.checks` を読む（このリポジトリの `flake.nix` を参照）。

生成物（`checks.prompts`）はこうなる。`skills/hello/SKILL.md`:

```
---
name: "hello"
description: "Greets the user."
---

<rules>
  <rule>EnterPlanModeは使用禁止</rule>
  <rule>Use Read to read files.</rule>
</rules>
```

本文のレイアウト（改行とインデント）は原本の書き方によらず要素の構造から決まる（§プロンプト生成）。原本の整形はリポジトリ側の treefmt（`nix fmt`、未整形は `nix flake check` の `treefmt` が検出）で行う。eunomia は整形の前後で生成結果が変わらないことを保証する（`eunomia-promptsFormatInvariant`）。

このリポジトリ自体の検査は、ルートで `nix flake check`（個別なら `nix build .#checks.<system>.eunomia-rules` など）。

## 構成

```
checks.dl            Soufflé の検査ルール
schema/cc.xsd        原本の XSD
xslt/to-prompt.xsl   原本 -> プロンプト本文
xslt/to-frontmatter.xsl  原本 -> YAML front-matter
xslt/check-origin.xsl  原本がパスから導いた種類・名前と食い違わないかの検査
xslt/to-facts.xsl    原本 -> 事実（XSD で見えない誤りは失敗させる）
hm-module.nix        home-manager モジュール（公開 API）。設定を読み、配置と検査を組み立てる
lib/default.nix      mkClaudeConfig と platforms（hm-module.nix とテストが使う純粋な中核）
lib/{prompts,facts,profile,yaml}.nix  生成・事実抽出・プロファイル変換・YAML
lib/origin.nix       原本のパス（<kinddir>/<name>.xml）から種類と名前を導く（シェル関数）
lib/validate.nix     パス規約・XSD・パスとの一致の検証（validateOrigins。facts / prompts / checks.schema が共有）
lib/relations.nix    事実の 8 種の relation 名（唯一の定義）
platforms/*.nix      プラットフォームプロファイル（Claude Code の版ごと）
tests/               回帰テスト（flake の checks に eunomia-* として登録）
```

```
src/<kinddir>/<name>.xml ─ パス規約 + xmllint --schema cc.xsd + check-origin.xsl（validateOrigins）▶ check: schema
  ├─ to-prompt.xsl + to-frontmatter.xsl ─▶ prompts ─▶ check: prompts（= prompts）
  └─ to-facts.xsl ─▶ defined / ref / scope_parent / norm / override / mention ─┐
     プロファイル + mcp + permissionsAllow + hooks + defined ─▶ 同 8 種 ───────┴▶ souffle checks.dl ─┐
     設定の不整合（findings）──────────────────────────────────────────────────────────────────────┴▶ check: refs
```

## 原本の置き場所

原本の置き場所は `src/<kinddir>/<name>.xml`。エンティティの種類と名前はこのパスだけで決まる。

| kinddir | 種類 | name |
|---|---|---|
| `skills` | skill | ファイル名から `.xml` を除いたもの（`[A-Za-z0-9_.-]+`。`.` と `..` は不可） |
| `agents` | agent | 同上 |
| `commands` | command | 同上 |
| `memory` | memory | `user` か `project`（level に当たる） |

- 次の配置はエラー（`validateOrigins`、つまり `schema` check が `<パス>: <理由>` を表示して失敗する）: kinddir がない・未知、さらに深い階層、name が規則に合わない、memory の name が user / project 以外。
- ルート要素は `cc:skill` / `cc:agent` / `cc:command` / `cc:memory` のまま書く。kinddir と食い違えばエラー。
- ルートの `key`（`<kind>:<name>`）、`cc:frontMatter` の `cc:name`、`cc:memory` の `level` は省略できる。書いた場合はパスから導いた値と一致しなければエラー（`<パス>: key 'skill:bar' does not match 'skill:foo' derived from the path` のように、どのファイルの何が食い違うかを表示する）。
- facts の key、出力先のパス、front-matter の `name`、規範のグローバルキー、memory の既定 scope はすべてパスから導いた値で決まる。`cc:name` を省略した front-matter の `name` はファイル名から出す。
- パスから導いた kind と name は、`lib/origin.nix` のシェル関数が求めて `xsltproc --stringparam` で各 XSLT に渡す（`to-facts.xsl` は `kind` / `name`、`to-frontmatter.xsl` は `name`、`check-origin.xsl` は `kind` / `name`）。
- `src` のルート自体は任意のパスでよい（空白を含んでもよい）。

## 原本の語彙

名前空間 `urn:eunomia:claude-code:v1`。ルートは `cc:skill` / `cc:agent` / `cc:command` / `cc:memory`（§原本の置き場所）。

| 要素 | 内容 |
|---|---|
| `cc:frontMatter` | skill / agent / command に必須。memory には置けない。子要素は `name`（省略可。ファイル名から導く）`description` `model` `memory` `skills` `tools` `disallowedTools` `field`（この順序で固定。`field` は `name` 属性つきで複数可） |
| `cc:prompt` | プロンプト本文。名前空間を持たない任意の要素・テキストを置ける（`<workflow>` `<rules>` など自由）。`cc:phase` や `cc:step` のような cc 要素はない |
| 参照要素 | `cc:useSkill ref="skill:x"`、`cc:useTool ref="tool:x"`、`cc:delegate agent="agent:x" [role="…"]`、`cc:seeAlso ref="<kind>:x"` |
| 規範要素 | `cc:obligation` / `cc:prohibition` / `cc:permission` / `cc:defeater`（§規範モデル） |
| `cc:override` | `over` と `under`（どちらも `<entity key>#<norm key>`） |
| `cc:literal` | 中身をそのまま出力し、未注釈の参照の検査から除外する（§未注釈の参照）。中身はテキストと名前空間なしの要素だけで、cc 要素は置けない。`cc:prompt` と規範要素の中に置ける |

- 参照の値は `<kind>:<name>` の単一値（kind は `skill | agent | command | tool`。`seeAlso` は 4 種すべて可）。プラグインのスキル・エージェントは Claude Code では `<plugin>:<name>` と呼ぶので、skill と agent に限って name に `<plugin>:` の接頭辞を 1 つだけ付けられる（`skill:pstack:poteto-mode`、`agent:pstack:poteto-agent`。`cc:useSkill` / `cc:delegate` / `cc:seeAlso` / front-matter の `skills` / 規範の `invoke` と `actor`）。定義済みになるのは `pluginSkills` / `pluginAgents` で宣言したものだけ（§Nix API）。command と tool には付けられない（§既知の制約）。カンマ区切りの複数値は XSD で拒否する。複数あるときは要素を並べる。
- front-matter の `skills` / `tools` / `disallowedTools` は `<cc:item ref="…"/>` を並べる（ref として抽出される）。値に改行は含められない。
- `cc:prompt` の中の cc 要素（規範・参照・override）は名前空間なしの要素の深くにも置ける。深い位置の未宣言の cc 要素など XSD で見えない誤りは to-facts.xsl が検出して失敗する（§XSD の限界）。

## 規範モデル

規範要素は `cc:prompt` 内のどこにでも直接置ける（ラッパーは不要）。属性:

| 属性 | 内容 |
|---|---|
| `key` | 必須。ファイル内で一意（`xs:unique`）。書式は小文字英数字とハイフン。グローバルキーは `<entity key>#<norm key>` |
| `invoke` | 対象（`<kind>:<name>`）。tool に限り、permissions のルールと同じ書式でコマンド単位の対象 `tool:<Tool>(<pattern>)`（`tool:Bash(git push *)`）も書ける（§コマンド単位の対象）。省略した規範は検査対象外で、プロンプトの文言になるだけ |
| `actor` | 主体（`agent:<n>`）。省略時は agent エンティティでは自身（`agent:<n>`）、それ以外は `agent:*`（その scope にいる全員） |
| `scope` | 適用範囲（`scope:…`）。省略時はエンティティの既定: skill `scope:skill:<n>`、command `scope:command:<n>`、agent `scope:agent:<n>`、memory `scope:memory:<level>`。明示した scope は既知の scope でなければ `broken_ref`（書き間違いの検出） |

modality は要素名で決まる（obligation = O、prohibition = F、permission = P。defeater は §Defeater）。

```xml
<cc:prohibition key="no-enter-plan-mode" actor="agent:main" invoke="tool:EnterPlanMode">EnterPlanModeは使用禁止</cc:prohibition>
<cc:override over="skill:plan-workflow#exit-via-exitplanmode" under="memory:user#no-enter-plan-mode"/>
```

- **scope の包含**（`scope_parent(子, 親)` は「親の規範が子にも及ぶ」）: skill / command の既定 scope は `scope:session` の子。`scope:session` と各エージェントの scope は、プロファイルに従って `scope:memory:user` / `scope:memory:project` の子になる。
- **scope の重なり**: 2 つの scope は「両方が適用される scope c が存在する」とき重なる（`within(c, a)` かつ `within(c, b)`。`within` は反射的なので祖先と子孫の組も含む）。user と project の CLAUDE.md（`scope:memory:user` / `scope:memory:project`）は、どちらも `scope:session` に適用されるので重なる。別々のスキル（`scope:skill:a` と `scope:skill:b`）は共通の適用先がないので重ならない。`within` の基点は、規範が使う scope と `scope_parent` に現れる scope。
- **既知の scope**: エンティティの既定 scope（to-facts.xsl が `defined("scope", …)` を出す）と、`scope_parent` に現れる scope（checks.dl が定義）。規範の明示的な `scope` と `cc:override` の `over` / `under`（規範キー）は ref として出るので、存在しないものは `broken_ref`（種別 `scope` / `norm`）になる。
- **override**: 明示したものだけ有効。推移閉包は取らない。`priority` のような暗黙の優先順位は持たない。
- **actor の一致**: 2 つの actor が等しい、またはどちらかが `agent:*`。省略した actor（`agent:*`）の規範は、その scope にいるすべての actor（サブエージェントを含む）に適用される。
- **conflict**: actor が一致し、同じ target（§コマンド単位の対象の包含で及ぶものを含む）について、scope が重なる 2 つの規範が O と F、P と F、DO と O、DF と F のいずれかの組で、override で解決されていないもの。義務は前提行為（プロファイルの `requires`）も義務として含意するため、「A の義務」と「A の前提 B の禁止」も、「A の義務」と「B の義務の阻止（DO）」も衝突する。
- 動作例（`tests/e2e`）: memory の `EnterPlanMode` 禁止と、skill の `ExitPlanMode` 義務は、`requires ExitPlanMode → EnterPlanMode` により衝突する。memory の「`ExitPlanMode` は義務ではない」という defeater も、同じ義務と衝突する。

### コマンド単位の対象

`invoke="tool:Bash(git push *)"` のように、ツールの 1 つのコマンドを対象にできる。書式は permissions のルール（`Bash(git status *)`）と同じで、括弧の中は任意の文字列（空は不可）。tool 以外の kind には書けない（XSD で拒否する）。`cc:useTool` などの参照には書けない。

- 存在の検査は tool の部分（最初の `(` の前、`tool:Bash`）で行う。`broken_ref` / `removed_ref` には書いたままの対象（`tool:Bash(git push *)`）が出る。MCP のツールも同じく、tool の部分がサーバの接頭辞で始まれば定義済み。
- 包含: `tool:X` と `tool:X(p)` の関係は modality で向きが決まる。
  - 禁止・許可・defeater は `tool:X` から `tool:X(p)` へ及ぶ（Bash の禁止は `git push` の禁止でもある）。
  - 義務は `tool:X(p)` から `tool:X` へ及ぶ（`git push` の義務は Bash を使う義務を含む。`requires` と同じく含意として扱う）。Bash を使う義務は特定のコマンドの義務ではないので、逆向きには及ばない。
  - そのため `tool:Bash` の禁止と `tool:Bash(git push *)` の義務は衝突し、`tool:Bash` の義務と `tool:Bash(git push *)` の禁止は衝突しない。`tool:Bash` の許可と `tool:Bash(git push *)` の禁止は、P と F の組として衝突する（一般の許可と個別の禁止の優先は override で明示する）。
- パターンどうしの重なりは文字列の完全一致だけで判定する（§既知の制約）。

### Defeater

`cc:defeater` は、ある行為が義務にならない（`defeats="obligation"`）、または禁止にならない（`defeats="prohibition"`）ことだけを述べる規範要素。defeasible logic の defeater に当たり、相手の結論を阻止するだけで、自分では何も導かない（「義務ではない」から禁止も許可も出てこない）。

```xml
<cc:defeater key="no-duty-push" defeats="obligation" invoke="tool:Bash(git push *)">push</cc:defeater>
```

- 属性 `key` / `actor` / `scope` / `invoke` の意味と既定値は他の規範要素と同じ。`invoke` は必須（対象の無い defeater は何も阻止しない）。`defeats` も必須。`key` はほかの規範要素とあわせてファイル内で一意で、`cc:override` の `over` / `under` に書ける。
- 用途は、eunomia から見えない規範への意図を書き残すこと。Claude Code の組み込みシステムプロンプト、claude.ai 側のプロンプト、プラグイン（pstack など）の規範は原本に無い。`cc:override` は相手の規範キーが要るので、それらを名指しできない。defeater は相手の規範ではなく結論（target の義務・禁止）を標的にするので、相手を列挙しなくてよい。
- 検査できるのは原本内部の矛盾だけ。外部の規範を本当に打ち消せたかは、見えないので検査しない。原本の中で同じ結論を導く規範（`defeats="obligation"` なら義務と、`requires` で含意される義務。`defeats="prohibition"` なら禁止）があれば、衝突として報告する。ほかの衝突と同じく `cc:override` で解決できる（`over` を defeater にすれば阻止が勝つ）。
- defeater どうし、defeater と permission は衝突しない。DO（義務の阻止）は禁止と、DF（禁止の阻止）は義務と衝突しない。
- 事実では `norm` のモダリティを `DO`（義務を阻止）/ `DF`（禁止を阻止）として出す。target / actor / scope の `broken_ref` と `removed_ref` は他の規範と同じく効く。

## プロンプト生成

`to-prompt.xsl`（本文）と `to-frontmatter.xsl`（front-matter）の規則:

- `cc:prompt` の配下を出力する。名前空間なしの要素・属性・空白以外のテキスト・コメントは保つ。
- 規範要素（`cc:obligation` / `cc:prohibition` / `cc:permission` / `cc:defeater`）は中身だけが出力され、要素自体は消える（`<rule><cc:obligation …>本文</cc:obligation></rule>` は `<rule>本文</rule>`）。
- 参照要素は kind 接頭辞を除いた名前がテキストとして出る（`ref="skill:serena-usage"` → `serena-usage`、`agent="agent:explore"` → `explore`）。`cc:override` は何も出力しない。`cc:literal` は中身だけが出る。
- 本文のレイアウトは原本の空白の置き方によらない。`xmllint --format` で整形しても生成結果はバイト単位で同じになる（`eunomia-promptsFormatInvariant`）。規則は次のとおり。
  - 空白だけのテキストノードは、親の唯一の子であるか、空白以外の文字を含むテキストノードより後ろにある（兄弟として）ときだけ保ち、ほかは捨てる。libxml2（2.15）が空白を捨てて読む（`xmllint --format` が整形の前にする）ときに捨てる空白と同じ。
  - そのため、テキストより前で空白だけで区切った参照要素どうしは、間の空白が消えてつながる（`<x><cc:useSkill ref="skill:a"/> <cc:useSkill ref="skill:b"/></x>` は `<x>ab</x>`）。空白を出したいときは、区切りに空白以外の文字を入れる（`a, b`）か、参照の前にテキストを置く（`see a b`）。
  - 要素は、規範要素と `cc:literal` を透過して見た子に、保たれたテキストノードか参照要素があればインライン要素で、子孫を含めて原本のテキストどおりに出力する。`xmllint --format` もこの要素の中には手を入れない。
  - それ以外の要素はブロック要素で、子（要素とコメント。規範要素と `cc:literal` の中のものを含む）を 1 つずつ改行して、深さ 1 につき空白 2 つでインデントする。`cc:prompt` の子は 0 桁目から始まる。子がなければ `<x/>`。`cc:override` は行を作らない。
  - 要素の間の空行は残らない。インライン要素の中のテキストの改行とインデントは原本のまま。
- front-matter は YAML。キー順は `name` `description`、残りは原本の順、最後に `extraFrontMatter`。`to-frontmatter.xsl` は原本由来のキーだけを出し、`---` の区切りと `extraFrontMatter` の連結は `lib/prompts.nix` のシェルが行う（`xsltproc --stringparam` は `'` と `"` を両方含む文字列を受け取れないため）。スカラーは `"` で囲み、`"` `\` と改行・タブ・復帰（`\n` `\t` `\r`）をエスケープする。`skills` / `tools` / `disallowedTools` はフロー形式（`["a", "b"]`）、`field` は `name` 属性をキーにした 1 行になる。
- hooks のようにストアパスを含む値は原本に書かず、`mkClaudeConfig` の `extraFrontMatter."<root key>"` で渡す（Nix の attrset を YAML にする。真偽値と数値は引用符なし、`null` は `null`、空の attrset / リストは `{}` / `[]`。モジュールには対応する option がない）。原本由来のキーと `extraFrontMatter` のキーが重なるとビルドが失敗する（`<root key>: key '<key>' is defined by both the origin and extraFrontMatter`）。

出力先: `skills/<n>/SKILL.md`、`agents/<n>.md`、`commands/<n>.md`、`memory/<n>.md`（front-matter なしで本文のみ）。出力パスが重複する、`extraFrontMatter` のキーに対応する原本がない、といった場合はビルドが失敗する。

## 事実と Soufflé ルール

`to-facts.xsl` が原本から、`lib/profile.nix` がプロファイルと宣言から、次の 8 種の事実（`facts/<relation>.facts`、TSV）を作る。識別子はすべて `kind:name` の完全形。

```
defined(Kind, Name, File)         # 原本のルート / プロファイル / mcp / 原本の外で置かれた名前（defined）。File は src からの相対パス、プロファイル由来は "claude-code-<版>"、原本の外は "extra"
                                  # Kind="flag" はプラットフォームのフラグ（commandsAreSkills）。true なら checks.dl が command:<n> から skill:<n> も導出する
                                  # Kind="mcp-server" は宣言された MCP サーバの完全名の接頭辞（Name は "mcp-server:mcp__plugin_hm_serena__" など）。checks.dl が、その接頭辞で始まりツール部分が空でない参照中の tool:<名前> を定義済みにする
                                  # 加えて Kind="norm"（全規範要素のグローバルキー）と Kind="scope"（エンティティの既定 scope。scope_parent の scope は checks.dl が "scope_parent" で定義）
ref(Src, Kind, Name, File)        # 参照要素、front-matter の skills/tools/disallowedTools、permissionsAllow（ツール部分と、Skill(x) / Agent(x) の引数）、hooks の matcher
                                  # 加えて Kind="norm"（cc:override の over/under。Src はルートの key）と Kind="scope"（規範の明示的な @scope。Src は規範のグローバルキー）
scope_parent(Child, Parent)
norm(Key, Modality, Actor, Action, Target, Scope)    # invoke のある規範のみ。Action は常に cc:invoke。Actor の省略は "agent:*"。Modality は O / F / P / DO / DF
override(Over, Under)
requires(Act, Pre)                # プロファイル
removed(Name, Successor)          # プロファイル。後継なしは "-"
mention(Src, Name, File)          # 原本。印なしで書かれたツール・スキル・エージェント・コマンドの名前（Name は "tool:<名前>" など完全形）。プロファイル側は常に空
```

`checks.dl` の出力は 4 つ。どれかが空でなければ check は失敗する。

- `broken_ref`: 定義のない参照（削除済みと分かっているものは除く）。種別は `skill` / `agent` / `command` / `tool`（通常の参照）、`norm`（override の規範キー）、`scope`（規範の明示的な scope）、`target`（規範の invoke 先）、`actor`（規範の actor。`agent:*` は除く）。
- `removed_ref`: 削除済みの名前への参照。後継が出るので、タイプミスと仕様変更を見分けられる。
- `conflict`: 衝突した規範の組。内部の `conflict_raw` を `a < b`（辞書順）に正規化して 1 組 1 行で出す。
- `unannotated_ref`: 原本に印（`cc:useTool` など）なしで書かれたツール・スキル・エージェント・コマンドの名前（`mention` そのまま。§未注釈の参照）。

## 未注釈の参照

参照は `cc:useTool` などで印を付けたものだけが検査される。印のないツール名は、旧い名前や削除済みの名前でも検出されない。そこで、原本の `cc:prompt` の中に印なしで書かれたツール名を `unannotated_ref` として列挙し、1 件でもあれば `refs` check を失敗させる。直し方は 2 通り。

- 参照のつもりなら `<cc:useTool ref="tool:Glob"/>` にする（`broken_ref` / `removed_ref` で検査される）。
- 名前そのものを書きたいなら `<cc:literal>Glob</cc:literal>` で囲む（中身はそのまま出力され、検査から除外される）。

**対象**: `cc:prompt` の中の、`cc:literal` の外にある
- テキストノード（`cc:obligation` などの本文を含む）
- 名前空間を持たない要素の属性値（`cc:` 要素の属性、つまり `ref` `key` `invoke` などは対象外）

`cc:frontMatter`（すでに参照として検査される）とコメントは対象外。`to-facts.xsl` が対象のテキストと属性値を（タブと改行を空白に置き換えて）`text\t<src>\t<file>\t<文字列>` / `attr\t…` の行で出し、`lib/facts.nix` の awk が次のトークンを `mention` にする（ツール名の完全形は `tool:<名前>`）。

1. `mcp__[A-Za-z0-9_-]+` に一致するものすべて。
2. プロファイルの `tools` と `removed` のキーで、前後が ASCII の英数字・`_` でないもの（`GlobalConfig` や `Glob_x` の `Glob` は拾わない）。

普通の英単語と区別できない名前（プロファイルの `ambiguousToolNames`。2.1.317: `Read` `Edit` `Write` `Bash` `Agent` `Skill` `Monitor` `Workflow` `Artifact`）は、次の場合だけ検出する。
- テキストでバッククォートに囲まれている（`` `Read` ``）。
- 属性値を `/` `,` 空白で区切った部分のどれかが、その名前と完全に一致する（`name="Write/Edit"`、`name="Bash"`）。

属性値は全体だけでなく、同じ区切りの各部分も調べる。名前が実在するかどうかはここでは見ない（印のない名前は検査の外にあるので、実在していても未注釈として出る）。

### スキル・エージェント・コマンドの名前

ツール名と同じ場所（`cc:prompt` のテキストと、名前空間を持たない要素の属性値。`cc:literal` とコメントは除く）で、次の書き方も未注釈の参照として検出する。`mention` には `skill:<name>` / `agent:<name>` / `command:<name>` の完全形で入る（実在する名前でも、印がなければ報告する）。日本語・英語のパターンの name は `[a-z][a-z0-9_.-]*`（小文字の kebab-case のみ。§既知の制約）、`/<name>` は `[A-Za-z0-9][A-Za-z0-9_.-]*`。

| 書き方 | kind | 検出する条件 |
|---|---|---|
| `<name>スキル` / `<name>エージェント` | skill / agent | 常に。name の直前が ASCII の英数字・`_`・`-` でないこと（英数字が続く場合は、その連なり全体が name になる。`xfeedbackスキル` は `skill:xfeedback`。`_x` `-x` で始まるものは拾わない） |
| `<name>コマンド`、`<name> skill` / `<name> agent` / `<name> command`（英語。単語境界、キーワードは大文字小文字を区別しない） | 同上（`<name>コマンド` は command） | 日本語の `<name>コマンド` も英語と同じ条件（`catコマンド` `findコマンド` のようにシェルのコマンドを指す書き方を拾わないため）。name に `-` を含む、name が src で定義されている、またはプロファイルで定義されている（組み込みスキル・組み込みエージェント）とき。`the skill` や `sub agent` のような一般的な語は拾わない。name 末尾が `.` のもの（文末）も拾わない |
| `/<name>`、`/<plugin>:<name>`（スラッシュコマンド） | command（`command:<name>` が src で定義されているとき）、skill（`commandsAreSkills` が true で `skill:<name>` が定義されているとき） | その定義があるときだけ。`/tmp` のようなパスや、直前が英数字・`/`・`.`・`~` のもの（`src/ask`）、直後が `/` のものは拾わない |

プラグインのスキル・エージェントの名前（`<plugin>:<name>`）: 名前の連なりは `:` を含めて取り、`<plugin>:<name>` の両方が上の name の形なら `skill:<plugin>:<name>` などとして検出する（`pstack:poteto-modeスキル` は `skill:pstack:poteto-mode` で、`skill:poteto-mode` ではない）。`:` が 2 つ以上あれば最後の 2 つの部分を取り（`a:pstack:deepスキル` は `skill:pstack:deep`）、プラグイン部分が name の形でなければ最後の `:` の後ろだけを name にする（`Note:feedbackスキル`、`例:lookupスキル` は `skill:feedback`、`skill:lookup`）。末尾が `:` のもの（`x-y: skill`）は拾わない。`/<plugin>:<name>` は、ほかの `/<name>` と同じくその名前が定義されているときだけ検出する。

直し方は、ツール名と同じく印を付けるか `cc:literal` で囲むかの 2 通り。印は `cc:useSkill`（skill）、`cc:delegate`（agent）、`cc:seeAlso`（どの kind でも）。日本語の書き方は名前の部分だけを置き換えればよく、生成されるテキストは変わらない。

```xml
<!-- 変更前: feedbackスキル が未注釈の参照として報告される -->
<rule>feedbackスキルで記録する</rule>
<!-- 変更後: 参照として検査される（出力は「feedbackスキルで記録する」のまま） -->
<rule><cc:useSkill ref="skill:feedback"/>スキルで記録する</rule>
<!-- エージェントは cc:delegate、コマンドは cc:seeAlso -->
<rule><cc:delegate agent="agent:explore"/>エージェントに委任する</rule>
<rule><cc:seeAlso ref="command:ask"/>コマンドを使う</rule>
```

`/ask` のようなスラッシュ表記は、`/<cc:seeAlso ref="command:ask"/>` のように名前部分だけを置き換えるか、`<cc:literal>/ask</cc:literal>` にする。

`permissions.allow` の `Skill(<x>)` / `Agent(<x>)` の引数は、未注釈の参照とは別に、skill / agent への参照（参照元は `settings:permissions.allow`）として検査する（§Nix API の `permissionsAllow`）。`Skill(pstack:poteto-mode)` のようなプラグイン接頭辞つきの名前も検査する。

## 失敗時の表示

`programs.claude-code.eunomia.refsReport` と `refs` check が出す形式（ソート済み）:

```
参照切れ: skill:plan-workflow -> skill:ghost (skills/plan-workflow.xml, 種別: skill)
参照切れ: skill:plan-workflow#read-first -> scope:sesion (skills/plan-workflow.xml, 種別: scope)
参照切れ: skill:plan-workflow -> memory:user#no-such-norm (skills/plan-workflow.xml, 種別: norm)
削除済み（後継: tool:Agent）: agent:bad -> tool:Task
削除済み（後継なし）: agent:bad -> tool:TodoWrite
規範の衝突: memory:user#no-enter-plan-mode <-> skill:plan-workflow#exit-via-exitplanmode
未注釈の参照: skill:plan-workflow -> tool:Glob (skills/plan-workflow.xml)
設定の不整合: skills.helper は src と別のモジュールの両方で定義されている
要約: 参照切れ 3 件、削除済み 2 件、規範の衝突 1 件、未注釈の参照 1 件、設定の不整合 1 件（合計 8 件）
全文は nix log <drv> か、programs.claude-code.eunomia.refsReport をビルドして見る
```

`設定の不整合` は事実ではなく home-manager の設定から見つかる食い違い（§配置と検査）。assertion にせず `refs` check の指摘にして、ほかの指摘と同じ報告と件数にまとめている。

末尾の 2 行は件数の要約と全文の見方。`nix build` は失敗したビルドログの末尾 25 行しか表示しないので、報告が長くても件数が見えるよう最後に置く。問題がなければ報告は空のまま（要約も出ない）。

## プラットフォームプロファイル

Claude Code の仕様に依存する事実を 1 版 1 ファイル（`platforms/claude-code-<版>.nix`）にまとめる。`platforms` はこのディレクトリから自動で作られる。

| フィールド | 内容 |
|---|---|
| `claudeCode` / `probedAt` | 版と調べた日 |
| `tools` | 定義済みツール名 |
| `ambiguousToolNames` | 普通の英単語と区別できないツール名のリスト（省略可）。未注釈の参照の検査で、バッククォート付きのテキストか属性値の部分の完全一致のときだけ検出する（§未注釈の参照）。`tools` か `removed` に含まれる名前だけを書く |
| `removed` | 削除済みツール。値は後継ツール名、`null` は後継なし。2.1.317 は `TodoWrite` `TaskOutput`（後継なし）、`Glob` `Grep`（後継 `Bash`。検索は Bash の find / grep で行う）、`Task`（後継 `Agent`） |
| `builtinSkills` | 組み込みスキル名のリスト（省略可）。`defined("skill", "skill:<n>", <ラベル>)` になる。2.1.317 は 2026-11-12 にメインセッションで確認した 17 個（`code-review` `simplify` など） |
| `commandsAreSkills` | `true`（省略時は false）のとき、カスタムコマンド `command:<n>` を `skill:<n>` としても定義済みにする（Skill ツールからコマンドを呼べるため）。プロファイルは `defined("flag", "commandsAreSkills", <ラベル>)` を出し、`checks.dl` が `command:` を `skill:` に読み替えて導出する（コマンド名は評価時には分からないため） |
| `requires` | `{ act; pre; }` のリスト。`act` は `pre` を前提にする（2.1.317: `ExitPlanMode` → `EnterPlanMode`） |
| `mcpNaming` | `direct` / `plugin` / `connector` の完全名の組み立て関数。ツール部分を空にして呼び、サーバの接頭辞（`mcp__plugin_hm_serena__` など）を作る |
| `agents` | 組み込みエージェントごとの `userMemory` / `projectMemory`（CLAUDE.md を継承するか）。`null` は未測定で、継承ありとみなす（衝突の見逃しより誤検出を選ぶ） |
| `customAgents` | カスタムエージェント（src の `cc:agent`）に当てる同じ組 |

- `autoMemory` はプロファイルに持たない（原本の外で実行時に書かれるため、検査の事実にならない）。
- 生成される事実: `defined`（tools、mcp のサーバごとの接頭辞（Kind `mcp-server`）、agents のキーと `agent:main`、`builtinSkills`、`commandsAreSkills` のフラグ）、`requires`、`removed`、`scope_parent`（`scope:session` は常に両 memory の子。各エージェントは継承フラグに従う）。組み込みエージェント名は大文字小文字を区別する（`Explore`、`Plan`）。
- 2.1.317 の実測では general-purpose と statusline-setup は継承あり、`Explore` は継承なし。継承はバージョンで変わるため、原本ではなくプロファイルに持たせる。

運用: Claude Code を更新したら新版のプロファイルを複製して作り、`platform` を差し替えて `nix flake check` を実行する。削除されたツールは `removed_ref`、継承の変化は `conflict` の増減として列挙される。原本を直すか、`cc:override` で意図を明示する。

## Nix API

公開 API は home-manager モジュール `hm-module.nix`。option は `programs.claude-code.eunomia` の下にある:

| option | 内容 |
|---|---|
| `enable` | eunomia を有効にする |
| `src` | 必須。原本 XML のディレクトリ。`memory/user.xml` があれば、生成した `memory/user.md` を `<configDir>/CLAUDE.md` に置く。無ければ CLAUDE.md を触らない。project 用の memory（`memory/project.xml`）は生成するが配置しない |
| `platform` | 必須。プロファイル名（`platforms/` のファイル名。`"claude-code-2.1.317"` など）。知らない名前は評価時に有効な名前の一覧つきでエラー |
| `pluginSkills` | 既定 `{ }`。型は `attrsOf (listOf str)`。プラグイン名 → そのプラグインのスキルのうち、原本と設定から参照してよいもの（`{ pstack = [ "poteto-mode" ]; }`）。各要素は skill `<plugin>:<skill>`（`skill:pstack:poteto-mode`）として定義済みになる。プラグインの中身は読まないので、実在するかは検査しない。`disable-model-invocation: true` のスキルはモデルから呼べないので、呼べるもの（パッチしたものなど）だけを書く想定 |
| `pluginAgents` | 既定 `{ }`。`pluginSkills` のエージェント版（`{ pstack = [ "poteto-agent" ]; }` で agent `pstack:poteto-agent` が定義済みになる） |
| `enforceChecks` | 既定 `true`。§配置と検査 |
| `checks`（読み取り専用） | `{ schema; prompts; refs; }`。§検査一覧 |
| `refsReport`（読み取り専用） | 失敗時の表示形式の報告（問題がなければ空）。検査の指摘があっても、この derivation 自体は失敗しない。ただし原本の検証（`schema`）が失敗しているときは、事実が作れないのでビルドできない |

モジュールが設定から読むもの（同じ値を二度書かない）:

| 入力 | 読む場所 |
|---|---|
| 許可ルール | `programs.claude-code.settings.permissions.allow`。ツール部分（`Bash(git status *)` なら `Bash`）を ref として検査する。`Skill(<x>)` の引数は skill への参照、`Agent(<x>)` の引数は agent への参照としても検査する（`Skill(execute)` で `execute` が未定義なら `broken_ref`。`Agent(Explore)` は組み込みエージェントなので通る）。引数が名前（`[A-Za-z0-9][A-Za-z0-9_.-]*`）全体でなければ（`Skill(foo:*)`、`Skill(foo *)` など）検査しない |
| フック | `programs.claude-code.settings.hooks`。`matcher`（`\|` 区切り）を ref として検査する |
| MCP サーバ | `programs.claude-code.mcpServers`（`enableMcpIntegration` と `programs.mcp.enable` が両方 true なら `programs.mcp.servers` も）のうち無効でないもの。サーバごとに接頭辞 `mcp__plugin_hm_<server>__` を宣言し、その接頭辞で始まるツール名をすべて定義済みとする（ツール名は実行時の `tools/list` でしか分からないので、サーバ単位で検査する）。`hm` は home-manager の claude-code モジュールが合成するプラグインの名前で、モジュール内の let 束縛なので設定からは読めず、`hm-module.nix` に同じ値を書いている |
| 原本の外のスキル・エージェント・コマンド | `programs.claude-code.{skills,agents,commands}` の名前から src 由来の名前を除いたもの。どのモジュールが置いたものでも定義済みになる |
| プラグイン | `programs.claude-code.plugins` の名前（attrset なら属性名、リスト形式なら home-manager と同じく各要素のベース名）。中身（スキル・エージェント）は IFD なしでは読めないので、定義済みにするのは `pluginSkills` / `pluginAgents` で宣言した `<plugin>:<name>` だけ。プラグイン名は宣言の照合だけに使う |

中核の `lib/default.nix` の `mkClaudeConfig` は home-manager を知らない純粋な関数で、モジュールとテストが使う。引数は `src` `platform` `mcp`（`{ <server> = { plugin = "hm"; }; }`。接頭辞は `mcp__plugin_hm_<server>__`。`{ connector = true; }` なら `mcp__claude_ai_<server>__`、`{ }` なら `mcp__<server>__`）`permissionsAllow` `hooks` `defined`（`{ skills = [ … ]; agents = [ … ]; commands = [ … ]; }`。プラグインのものは `"pstack:poteto-mode"` のように `<plugin>:<name>` で書く。モジュールは `pluginSkills` / `pluginAgents` をここに足す）`findings`（文字列のリスト。`設定の不整合` として報告し数える）`extraFrontMatter`。返り値は `{ prompts; facts; refsReport; checks; }`。

### 配置と検査

src の `<kinddir>/<name>.xml` を `builtins.readDir` で列挙し（IFD なし）、名前ごとに `programs.claude-code.skills.<n> = "${prompts}/skills/<n>"`、`agents.<n>` / `commands.<n>` も同様に置く。ほかのモジュールも同じ attrset に追加できる。

配置する値は `prompts`（原本だけに依存する）を指し、検査は `home.checks` に入れる。home-manager の `home-manager-generation` は `home.checks` に依存するので、参照切れ・削除済みの参照・規範の衝突・未注釈の参照・設定の不整合・原本の検証エラーがあると、`rake switch` は世代のビルドで失敗し、ログに `refs` check の報告が出る。配置する値を検査済みの derivation にできないのは、検査が `programs.claude-code.skills` の名前を読むため。その値が検査に依存すると、名前の集合を求めるのに自分自身の値が要り、評価が無限再帰になる（試作で確認した）。

- option の値を `nix eval` で見るだけでは何もビルドしない（`allow-import-from-derivation = false` でも評価できる）。値は未検査の `prompts` を指すが、配置するのは検査に通った世代だけ。
- 検査を一時的に無効にして配置したいときは `enforceChecks = false` にする。`home.checks` から検査が外れる。
- リスク: `enforceChecks = false` では、壊れた設定がそのまま `~/.claude` に入り、実行時に初めて問題になる。`nix flake check` には引き続き検査が残るが、配置を止めない。直したら `true` に戻すこと。

`設定の不整合` として報告するもの:

- src の名前を、ほかのモジュールも `skills` / `agents` / `commands` に定義しているもの。文字列の定義どうしは `either lines path` が連結して衝突にならないので、マージ後の値がモジュールの置いた値と違うかで見つける（パスリテラルとの衝突は home-manager の型が評価時に止める）。
- `pluginSkills` / `pluginAgents` に書いたプラグイン名が `programs.claude-code.plugins` に無いもの（`pluginSkills.ghost のプラグイン ghost は programs.claude-code.plugins に無い`）。宣言した名前は定義済みのまま（参照切れは出さない）で、不整合は option とプラグインの組ごとに 1 件。

home-manager の `programs.claude-code.memory.source` は廃止され `context` になった。`context` は Nix のパスリテラルのときだけ source として扱われ、ストアパスの文字列を渡すと本文として書かれる。そのためモジュールは `home.file` で CLAUDE.md を置く。

## 検査一覧

`programs.claude-code.eunomia.checks`（利用者の設定に対する検査）。このリポジトリの `flake.nix` は、各 system に配置するホスト構成（x86_64-linux は `nixosConfigurations.nixos`、aarch64-darwin は `darwinConfigurations.sechs`）の home-manager ユーザーから読み、`claude-code-` を付けて `checks` に載せる:

| check | 内容 | 失敗条件 |
|---|---|---|
| `schema` | `src` の全 XML を、パス規約（`<kinddir>/<name>.xml`）、`xmllint --schema cc.xsd`、`check-origin.xsl`（パスとの一致）で検証する derivation（`lib/validate.nix` の `validateOrigins`）。事実抽出とプロンプト生成も同じ derivation に依存するので、検証は 1 回だけ実行される。`src` のルートが空白を含むパスでも扱える | パス規約違反 / invalid / パスと食い違う |
| `prompts` | 生成物（`prompts`）そのもの。生成が通ること自体が検査になる | 変換エラー |
| `refs` | 事実を `checks.dl` で評価し、設定の不整合と合わせて報告 | `broken_ref` / `removed_ref` / `conflict` / `unannotated_ref` / 設定の不整合が空でない |

このリポジトリの flake の `checks`（`tests/default.nix`、名前は `eunomia-` 付き。eunomia 自身の回帰テスト）:

| check | 内容 |
|---|---|
| `eunomia-rules` | `tests/fixtures/<case>/*.facts` を `checks.dl` で評価し、`tests/expected/<case>/*.csv` と比較（衝突・override 解決・defeater・コマンド単位の対象・削除済み・エージェント継承・未注釈の参照・MCP サーバの接頭辞など）。空になる facts / csv は置かなくてよい |
| `eunomia-schema` | `tests/schema/valid/*.xml` は valid、`invalid/*.xml` は invalid |
| `eunomia-facts` | `tests/facts/<case>` の原本から抽出した事実を期待値と比較（`unannotated` はツール名、`unannotated-names` はスキル・エージェント・コマンド名の未注釈の参照の検出・非検出の網羅。`plugin-names` はプラグイン接頭辞つきの名前。`profile/` があれば手書きのプロファイル事実として渡す） |
| `eunomia-factsErrors` | XSD は通るが to-facts.xsl が拒否すべき原本（`xsl-*.xml`。kind / name は `--stringparam` で渡す）と、XSD が拒否すべき原本（`schema-*.xml`） |
| `eunomia-originErrors` | `tests/origin-errors/<case>` の原本が `validateOrigins` で失敗し、食い違ったファイルと内容が表示される（key / cc:name / level / ルート要素とパスの食い違い、深い階層、未知の kinddir、kinddir なし、不正な name、不正な memory の name） |
| `eunomia-deriveFromPath` | key・`cc:name`・`level` をすべて省略した原本（`tests/derive/omitted-src`）の facts と生成物が、書いた原本（`full-src`）と一致する |
| `eunomia-e2e` | 原本 + 手書きプロファイルの事実を通して衝突を検出（`tests/e2e`） |
| `eunomia-prompts` | 生成プロンプトを `tests/prompts/expected` とバイト単位で比較 |
| `eunomia-promptsFormatInvariant` | `tests/` の全 XML のうち生成できるものについて、`xmllint --format` の前後で `to-prompt.xsl` と `to-frontmatter.xsl` の出力がバイト単位で一致する。fixture の多くは整形していないので、整形で変わる書き方の例になる（`tests/format/blanks.xml` は空白の扱いの網羅） |
| `eunomia-profile` | プロファイルから生成した事実を期待値と比較（ワイルドカード等の非検査含む）。カスタムエージェントの scope は本番の経路（`appendCustomAgentScopes`）で付与して確認 |
| `eunomia-spaces` | `src` のルートが空白を含むパスでも、検証・事実抽出・生成が通る |
| `eunomia-mkClaudeConfigOk` | `mkClaudeConfig` の `checks` と出力レイアウト（`defined` の名前、カスタムエージェントの scope） |
| `eunomia-mkClaudeConfigBroken` / `BrokenCheckTail` | 壊れた原本の `refsReport` が期待行と完全一致（末尾 2 行は要約）/ 失敗した refs check の出力も要約で終わる |
| `eunomia-mkClaudeConfigBuiltinSkill` / `CommandsAreSkills` / `realProfileRemoved` | 組み込みスキルへの参照は参照切れにならない / `commandsAreSkills` の true と false / 実プロファイルの `removed` の後継 |
| `eunomia-mkClaudeConfigUnannotated` / `realProfileAmbiguous` | 未注釈の参照が `refsReport` に出て（要約に件数が入り）`refs` check が失敗する / 実プロファイルの `ambiguousToolNames` |
| `eunomia-mkClaudeConfigUnannotatedNames` / `PermissionArgs` | 実プロファイルでのスキル・エージェント・コマンド名の未注釈の参照 / `Skill(x)` `Agent(x)` の引数の参照（未定義は参照切れ、ワイルドカード等は検査しない） |
| `eunomia-cdataRejected` / `cdataPlainOk` | `<` か `&` を含む CDATA の原本は検証で失敗する / 含まない CDATA は通る |
| `eunomia-promptsQuoting` / `eunomia-promptsDuplicateKey` | `extraFrontMatter` に `'` と `"` の両方があっても生成できる / 原本とキーが重なると失敗する |
| `eunomia-yamlRoundTrip` | `toYaml` の出力を YAML パーサで読み戻すと元の値と一致する（制御文字、null、空の要素） |
| `eunomia-homeManagerModule` | 固定した home-manager でモジュールを評価し、settings と mcpServers を読んで検査が通ること、配置内容が `prompts` と同じで CLAUDE.md が本文になっていること、`home.checks` が `checks` と一致することを確認 |
| `eunomia-homeManagerEnforced` | 壊れた原本では `refs` が `home.checks` に入り、`home-manager-generation` の依存になり、そのビルドが報告つきで失敗する |
| `eunomia-homeManagerUnenforced` | 同じ壊れた原本でも `enforceChecks = false` なら `home.checks` が空で、配置（home-files）がビルドできる |
| `eunomia-hmExtrasDefined` | ほかのモジュールが置いたスキル・エージェント・コマンドが定義済みになる。`memory/user.xml` が無ければ CLAUDE.md を置かない |
| `eunomia-hmFindings` | `mcpServers` のサーバの接頭辞を持つツールは定義済みで、無効なサーバと未宣言のサーバの接頭辞は参照切れになる。src の名前とほかのモジュールの定義の衝突が `設定の不整合` として報告される |
| `eunomia-hmPluginRefs` | `pluginSkills` / `pluginAgents` で宣言したプラグインのスキル・エージェントへの参照（原本と `Skill(pstack:x)` / `Agent(pstack:x)`）が通る（`plugins` が attrset でもリストでも）/ 宣言しなければ参照切れになる / `plugins` に無いプラグイン名を宣言すると `設定の不整合` になる |

## 既知の制約

- **CDATA は保てない**: 原本の CDATA セクションは、生成されたプロンプトでは区切りが消え、中身がテキストとして（`<` は `&lt;`、`&` は `&amp;` に）出力される（XSLT 1.0 のデータモデルに CDATA が無いため）。中身に `<` か `&` を含む CDATA は生成結果が原本と変わるので、`validateOrigins`（`lib/validate.nix`）が原本のテキストを `grep -Pz` で調べて失敗させる。`<` も `&` も含まない CDATA は出力が同じなので許す。XML コメント内の `<![CDATA[` も拾う。
- **整形との一致は libxml2 の空白の扱いに依存する**: 捨てる空白の規則（§プロンプト生成）は libxml2 2.15 の挙動に合わせている。libxml2 を更新して挙動が変わると `eunomia-promptsFormatInvariant` が失敗する。CDATA セクションに隣接する空白は libxml2 では CDATA と別に扱われるが、XSLT からは CDATA の境界が見えないので一致しない場合がある（treefmt で整形済みの原本では整形後の形しかないので問題にならない）。
- 検査の対象は `invoke` を持つ規範だけ。それ以外はプロンプトの文言になるだけ。
- 衝突は、actor が一致する（同一、またはどちらかが `agent:*`）同じ target の規範の間でしか検出しない。
- `scope:skill:<n>/phase:<id>` のような細かい scope は、to-facts.xsl が `defined` も `scope_parent` も生成しないため、規範の `scope` に書くと `broken_ref`（種別 `scope`）になる（手書きのファクトか、将来の導出が必要）。
- skill の scope は `scope:session` の下に置いている。サブエージェントがスキルを読み込んだときの適用範囲は表していない。
- override の推移閉包は取らない。衝突ごとに明示が必要。
- **コマンド単位の対象のパターンは解釈しない**: `tool:Bash(git push *)` と `tool:Bash(git push origin *)` のように意味の上で重なるパターンも、文字列が違えば別の対象として扱い、衝突を検出しない。包含は `tool:X` と `tool:X(p)` の間だけ。パターンの照合は Claude Code の permissions の実装に依存し、検査に持ち込むと版ごとの照合規則を再実装することになるため。
- **スキル・エージェント・コマンド名の検出は小文字の名前だけ**: `<name>スキル` などの日本語と `<name> skill` などの英語のパターンは、name が `[a-z][a-z0-9_.-]*`（小文字の英字で始まり、大文字を含まない。慣例の kebab-case）のものだけを検出する。`CLIコマンド` `Gitコマンド` `2エージェント` のような語の誤検出を避けるためで、`lintコマンド` は検出される。大文字を含む名前（組み込みエージェントの `Explore` `Plan` など）はこれらのパターンでは検出されず、印を付けるかどうかは書き手に任される（`/<name>` のパターンは定義済みの名前だけを見るので影響を受けない）。
- **XSD の限界**: `cc:prompt` の中は `xs:any`（`##local`、lax）なので、深い位置にある未宣言の cc 要素は XSD では検出できず、to-facts.xsl が検出して失敗する。パスとの食い違い（ルート要素、`key`、`cc:name`、`level`）は XSD では書けないので、`check-origin.xsl` が検査する（`validateOrigins` が呼ぶ）。ファイル内の override の keyref は実現していない（書式の検査のみ。解決は Soufflé 側にもない）。
- **MCP のツール名は検査しない**: MCP サーバのツール名は実行時の `tools/list` でしか分からないので、`mcp__` の名前はサーバの接頭辞が宣言されているかだけを見る。宣言されたサーバの存在しないツール名（`mcp__plugin_hm_serena__typo`）は検出しない。
- **検査しないもの**: `permissionsAllow` のワイルドカード（`*` を含むもの）とサーバ単位の許可（`mcp__<server>`）。`Skill(<x>)` / `Agent(<x>)` の引数のうち、名前（プラグイン接頭辞を 1 つまで含む `[A-Za-z0-9_.-]+:` + `[A-Za-z0-9][A-Za-z0-9_.-]*`）として解釈できないもの（`*` やスペースを含む `Skill(foo:*)` `Skill(foo *)` など）。`PreToolUse` / `PostToolUse` / `PostToolUseFailure` / `PermissionRequest` 以外のフックの matcher。名前として解釈できない matcher（正規表現など）。
- **プラグインの中身は検査しない**: `pluginSkills` / `pluginAgents` に書いた名前がプラグインに実在するか、`disable-model-invocation` が付いていないかは見ない（プラグインのファイルを読むには IFD が要る）。プラグイン名は `programs.claude-code.plugins` の属性名で照合するが、Claude Code が `<plugin>:` に使うのはプラグインの manifest（`.claude-plugin/plugin.json`）の `name` なので、属性名と manifest の `name` が違うプラグインは正しく照合できない（同じ名前にすること）。
- **プラグインのコマンドは扱わない**: 参照の `<plugin>:` 接頭辞は skill と agent だけ。プラグインのコマンドは `commandsAreSkills` の版ではスキルとして呼べるので `pluginSkills` に書けば足り、`command:<plugin>:<name>` を別に持つ利点がない。tool の名前にはプラグインの接頭辞の書式がない（MCP のツールは `mcp__plugin_<plugin>_<server>__<tool>`）。
- プロファイルの正しさは人手の更新に依存する。

## 計画中（未実装）

以下は設計のみで、実装はない（モジュールは `lrml` / `probe` を返さず、flake にも対応する check はない）。

**LegalRuleML エクスポートと往復一致**: 全原本の規範・override を `norms.lrml.xml`（compact 形式）に出力し、公式 XSD で検証する。さらに、そこから抽出した `norm` / `override` を to-facts.xsl の出力と `sort | diff` して一致を要求し、写像の取りこぼしを検出する。公式 XSD は `pkgs.fetchurl`（ハッシュ固定）で取得し、同梱しない。

対応の案:

| cc | LegalRuleML（compact） |
|---|---|
| 規範要素 | `lrml:PrescriptiveStatement` + `ruleml:Rule` + `lrml:Obligation` / `Prohibition` / `Permission`。本文は `lrml:Paraphrase` |
| `actor` | `ruleml:slot` + `lrml:Bearer` |
| `invoke` | `ruleml:Atom`（`Rel iri="cc:invoke"`、`Ind iri="<target>"`） |
| scope | `ruleml:if` の `cc:inScope` Atom |
| `cc:override` | `lrml:OverrideStatement` + `lrml:Override` |
| `cc:defeater` | `lrml:PrescriptiveStatement` + `ruleml:Rule`（strength を `<lrml:hasStrength><lrml:Defeater/></lrml:hasStrength>`、または属性 `strength="defeater"`）。結論（head）に置く deontic 要素は未確認（下記） |

`cc:defeater` の行の根拠（OASIS LegalRuleML Core Specification Version 1.0、OASIS Standard 2021-08-30、<https://docs.oasis-open.org/legalruleml/legalruleml-core-spec/v1.0/os/legalruleml-core-spec-v1.0-os.html>）:

- defeater は規則の種類ではなく、規則の strength の値の 1 つ。§3.4 の用語集の定義は「Defeater: an indication that, in the absence of information to the contrary and where the antecedent of a Legal Rule holds, the opposite of the conclusion of the Legal Rule does not hold.」。§4.2.1（非規範的）は「defeaters are rules that cannot establish that the head holds. Instead they can be used to specify that the opposite conclusion does not hold.」。
- 書き方は §3.6 の `lrml:hasStrength` の中の `lrml:Defeater`（§4.2.1 の例 3 は `<lrml:hasStrength><lrml:Defeater key="str4"/></lrml:hasStrength>`）、または §3.7 の属性 `@strength`。compact の XSD（`xsd-schema/compact/lrml-compact.xsd`）では `@strength` の型は `StrictStrength` / `defeasible` / `defeater` の列挙。
- 未確認: LegalRuleML の defeater は「head の反対が成り立たない」と書く。eunomia の DO（義務が成り立たない）を表すには、反対が `lrml:Obligation` になる head が要る。Prescriptive な規則（head は `lrml:SuborderList`）に Defeater の strength を付けたときの意味と、deontic な head の「反対」が何かは、読んだ範囲の仕様に書かれていない。defeater の IRI（語彙）も仕様には定義が無い（例は仮の IRI）。

**独自語彙を原本にする理由（実験の結果）**: OASIS の公式 XSD（`legalruleml-core-spec/v1.0/os/xsd-schema/{compact,normal}/`）を libxml2 2.15.4 の `xmllint --nonet --schema` で検証した。

- 公式 XSD はコンパイルできる（`xml.xsd` の import は XML カタログでローカルに向ける）。
- `lrml-*.xsd` に `xs:any` はない。`lrml:Prohibition` の中に `cc:invoke` を置いても、`lrml:Bearer` の中に `cc:actor` を置いても invalid。拡張点は `ruleml:Data`（`xs:anyType`）で、Atom の引数位置にしか置けない。`lrml:Bearer` は子要素を持てない。
- valid になるもの: 内容が `lrml:Paraphrase` だけの規範、`lrml:OverrideStatement` / `lrml:Override over under`、`lrml:ConstitutiveStatement`（if/then に Atom）、上の対応表の出力形。
- 公式形式を原本にすると、行為をすべて `ruleml:Atom` で書くことになり手書きに向かない。独自語彙なら `invoke` / `actor` に `xs:pattern` を掛けられ、`invoke` の省略で検査対象外の規範も表せる。

**プローブ**: プロファイルの継承表を実機で確かめるコマンド（API を呼ぶので flake check には含めず手動実行）。一時ディレクトリ（ユーザー設定は `CLAUDE_CONFIG_DIR` で向ける）に、乱数の nonce を含む user / project の CLAUDE.md と auto-memory を置き、Read / Grep / Glob / Bash を deny してファイルを読めなくする。メインセッションから各エージェントを起動し、「コンテキストにある `PROBE-` で始まる行を逐語で引用せよ。なければ NONE」と答えさせる。nonce が含まれれば継承あり。LLM の応答には揺れがあるため複数回実行して確かめる。決定的な検査ではない。
