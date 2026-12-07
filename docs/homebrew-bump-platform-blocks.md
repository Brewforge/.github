# Homebrew `bump` 与写在 `on_*` 块里的 `url`

这份笔记存在的原因：`homebrew-more/Formula/openresearch-cli.rb` 的 4 组 `url`/`sha256`
写在 `on_macos`/`on_linux` → `on_arm`/`on_intel` 块里，每日 bump 报
`##[error]Could not find 'url' stanza!`（[Brewforge/homebrew-more#198](https://github.com/Brewforge/homebrew-more/issues/198)）。
下面回答「官方怎么处理这种 formula」——依据只有本地 Homebrew 源码、`gh api` 读到的
Homebrew 仓库原文、`docs.brew.sh`；每条结论后面标 `文件:行号` 或 URL，无法确认的写在「未确认事项」。

- 本地 brew：`7.0.19-93-g50a6743`（源码 `/opt/homebrew/Library/Homebrew`）
- `homebrew-core` 采样：`git clone --depth=1 --filter=blob:none --sparse`，commit `5513429`，`Formula/**/*.rb` 共 8762 个文件

## 结论

1. **官方不支持，而且这不是 bug 而是设计边界**：`brew bump-formula-pr` 改 `url`/`sha256` 走的是
   `FormulaAST#replace_stable_stanza_value`，它只在**平台无关的顶层子节点**里按名字找 stanza
   （`utils/ast.rb:383-385` → `utils/ast.rb:806-811` → `utils/ast.rb:831-838`）。找不到就
   `raise "Could not find '#{name}' stanza!"`。所有旗标都不改变这条路径（见下节逐条核对）。
2. **homebrew-core 里这种 shape 是 0 个**：8762 个 formula 文件全部拥有平台无关的顶层 `url`
   （扫描结果 `NO_TOP_LEVEL_URL=0`）。`url` 确实出现在 `on_*` 块里的 117 个文件全部是
   `patch`（26）或 `resource`（91）——即 **core 靠「不允许这种形状」回避问题，而不是靠某个新特性**。
3. **不存在「单一 url + 多架构 `sha256`」这条 escape hatch**：`sha256 arm:, intel:` 是 **cask**
   DSL（`cask/dsl.rb:521`）；formula 的 `Resource#sha256(val)` 只接受 String（`resource.rb:269`、
   `checksum.rb:12-14`），在顶层写多值会直接 `undefined method 'downcase' for an instance of Hash`
   （已实测）。formula 的多架构只能落进 `on_*` 块 → 回到结论 1。真正带作用域的 stanza 编辑
   （`within:`）和 `--version-arm=` 这类旗标**只在 cask 侧实现**
   （`utils/ast.rb:1049-1057`、`utils/ast.rb:1175-1191`、`dev-cmd/bump-cask-pr.rb:46-52`，合并于 PR #24111）。
4. **官方替代做法是「保持可 bump 的形状」+「排除出 autobump 转人工」**：把平台差异放进
   `depends_on`/`resource`/`patch`（cookbook 明确列出的允许项），需要人工的用
   `no_autobump! because:` 或 `livecheck do skip "…" end` 移出 autobump 名单
   （`tap.rb:1372-1402`、`docs.brew.sh/Autobump`）。注意 `no_autobump!` **只允许 official tap**
   （`formula.rb:5215-5222`，在 `brewforge/*` 里实测 `TapFormulaUnreadableError`），
   所以第三方 tap 的官方出口只有 `livecheck do skip "…" end`，或自己的 CI 名单。本仓库先做过
   一个 CI 名单（PR `Brewforge/.github#8` 的 `manual-bump`），**已否决并关闭**：把人工条目静默
   计数既不比 `skip` 干净，也没换来真正的信号。
5. **官方对「这种 formula 该怎么写」的答案是：不要这么写。** Formula Cookbook「Handling
   different system configurations」只把 **dependencies / resources / patches / conflicts /
   deprecations / `keg_only`** 列为可嵌套进 `on_*` 的组件，`url`/`sha256` 不在其中；官方术语表也
   把 formula 定义为「从上游源码构建」、cask 定义为「安装上游编译并签名的二进制」。所以按官方分类，
   「按平台预编译的多工件」属于 **cask** 形态，而 cask 侧 `sha256 arm:, intel:` 与按平台 bump
   （PR #24111）都是一等公民。想留在 formula 侧，只有「单一顶层 url（源码或统一工件）」一条路。

## 官方机制（`文件:行号`）

### 1. AST：只认平台无关的顶层子节点

```ruby
# utils/ast.rb:105      attr_reader :children   ← "Top-level nodes in the formula body."
# utils/ast.rb:124       children = body_children(class_node.body)
# utils/ast.rb:356-362   stanzas(name) = matching_stanzas(children, name, type:)   ← 只有顶层
# utils/ast.rb:831-838   stable_children = body_children(stable.body) 或 children
# utils/ast.rb:806-811   stable_stanza(name) = matching_stanzas(stable_children, name).first
#                        raise "Could not find '#{name}' stanza!" if … blank?
```

`children` / `stable_children` 给出的是一串 `SendNode`（`url`、`sha256`…）与 `BlockNode`
（`on_macos`、`on_linux`、`def install`…）。写在块里的 `url` 是**块的孙节点**，`matching_stanzas`
只对当层数组做 `select`，不下钻。

`FormulaAST` 没有任何 `within:` 概念；`stanzas` 就是 `matching_stanzas(children, …)`
（`utils/ast.rb:359-362`）。对照 **CaskAST**：`stanzas(name, within:)` 会先挑出块再取块内节点
（`utils/ast.rb:1175-1191`），`replace_stanza_value(name, old, new, within:)` 支持作用域替换、
还能替换 hash 里的单值（`utils/ast.rb:1049-1075`），`blank_bump_values!` 会把 hash 各值一起清空
（`utils/ast.rb:1004-1012`）。这套能力 formula 侧没有。

### 2. 写入：`url`、`sha256` 都是「替换第一个参数」，hash 会被压成单值

```ruby
# utils/ast.rb:383-385  replace_stable_stanza_value(name, value) = replace_stanza_value(stable_stanza(name), value)
# utils/ast.rb:840-846  replace_stanza_value: argument = stanza_node.first_argument
#                       tree_rewriter.replace(argument.source_range, ruby_literal(value))   # value.inspect
```

即：`sha256 arm: "…", intel: "…"` 这种 hash 参数会被整体替换成一个字符串字面量（若它真能在
formula 里存在的话——实际不能，见结论 3）。

### 3. `bump-formula-pr` 的调用点（三条路都落在同一处）

```ruby
# dev-cmd/bump-formula-pr.rb:382-383  replace_stable_stanza_value(:url, new_url); (:sha256, new_hash)
# dev-cmd/bump-formula-pr.rb:389-392  tag/revision 形态同样是 replace_stable_stanza_value(:url, …)
# dev-cmd/bump-formula-pr.rb:398-404  version stanza 同样走 stable_stanza?
# dev-cmd/bump-formula-pr.rb:347-375  `--version=` 用 update_url 从 old_url 派生新 url、下载算 sha，
#                                     然后仍落到 382 行——`old_url` 本身取自 Formula#stable.url（能正确解析块内值）
```

关键事实：`Formula` 层**能**读到块里的 url（`brew info` / `Formula#stable.url` 正常返回
`…-darwin-arm64.tar.gz`），瞎的只有 AST 编辑器。所以这不是「不支持定义」，而是「不支持自动改写」。

### 4. 各旗标能否绕过（逐条核对 `cmd_args`）

`dev-cmd/bump-formula-pr.rb:30-113` 全部选项：

| 选项 | 对块内 url 有没有用 | 依据 |
| --- | --- | --- |
| `--url=` / `--sha256=` | 否，只是喂给同一次 AST 替换 | `bump-formula-pr.rb:316-320`（两者都给时 `new_url_hash=true`）→ `:379-383` |
| `--version=` | 否，先派生 url 再走同一处 | `:347-375` → `:382`；实测见下 |
| `--write-pr-to=` | 否，只改「生成 PR 的时机」，不碰 AST | `:229-237`（写 JSON 后 `return`，见 `:271` 的 restore） |
| `--write-only` | 否，同上，只是不做 Git 动作 | `:46-49` |
| `--bump-synced=` | 否，隐藏旗标，只扩展「顺便 bump 哪些 formula」 | `:110-111`、`:180-204` |
| `--tag=` / `--revision=` | 否 | `:388-392` |
| `--mirror`/`--force`/`--python-*` | 否，与 stable url 无关 | `:76-108` |

`brew bump`（`dev-cmd/bump.rb`）只是转调，旗标更无关系：

```ruby
# dev-cmd/bump.rb:81-82   --no-autobump: "Ignore formulae/casks in autobump list (official repositories only)"
# dev-cmd/bump.rb:117     conflicts "--tap", "--no-autobump"
# dev-cmd/bump.rb:151-157 --no-autobump 只在与 --auto 同时用于「排除名单」的减法
# dev-cmd/bump.rb:635-665 bump_pr_args = ["bump-formula-pr", full_name, *version_args, "--no-browse", …]; system …
```

`--no-autobump` 的语义是「**忽略** autobump 名单，连名单外的也检查」，既不是跳过某个 formula，
也管不到 AST。`--write-pr-to`（`bump.rb:104-106`）是「只产出 JSON，另一步发布」，同样管不到 AST。

另外一处值得知道：formulae 只模拟 `arm` 一个架构
（`dev-cmd/bump.rb:279-283`，注释原文 "When blocks are absent, arch is not relevant. For consistency,
we simulate the arm architecture."，循环见 `:335`）。也就是说即使 bump 能写块内 url，`brew bump`
对 linux/intel 的版本变化也不会感知——平台维度只在 cask 侧被完整枚举（`:301` 起）。

### 5. autobump 名单怎么来的

```ruby
# tap.rb:1372-1402  official tap 读 API JSON 的 p["autobump"]（并跳过 skip_livecheck/disabled）；
#                    非 official tap 退化为读 .github/autobump.txt（tap.rb:36 常量）
# tap.rb:1407-1410  allow_bump? = ENV["HOMEBREW_TEST_BOT_AUTOBUMP"].present? || !official? || autobump.exclude?(name)
# formula.rb:5215-5222 no_autobump!(because:)：caller 落在非 official tap 时 raise
# autobump/dsl.rb:18-19 autobump? = no_autobump_message.nil?
# autobump_constants.rb:13-21 NO_AUTOBUMP_REASONS_LIST（:incompatible_version_format / :bumped_by_upstream / :extract_plist / :latest_version）
```

名单里**没有任何 AST 形态检查**：一个 url 只在 `on_*` 块里的 formula 会被照常列入 autobump，
然后每 3 小时失败一次。core 的 autobump 工作流正是如此跑（`brew bump --prepare-prs=bumps.json` +
`HOMEBREW_TEST_BOT_AUTOBUMP: 1`，见 `.github/workflows/autobump.yml`）。

## homebrew-core 现状（查询命令与结果）

### A. 全量扫描：0 个「顶层没有 url」的 formula

```bash
git clone --depth=1 --filter=blob:none --sparse https://github.com/Homebrew/homebrew-core.git /tmp/core-sparse
cd /tmp/core-sparse && git sparse-checkout set Formula     # 8762 个 Formula/**/*.rb
```

```ruby
# /tmp/scan_core.rb —— 用 bump 自己的判定函数
require "utils/ast"
Dir.glob("/tmp/core-sparse/Formula/*/*.rb").each do |path|
  ast = Utils::AST::FormulaAST.new(File.read(path))
  puts File.basename(path, ".rb") unless ast.stable_stanza?(:url)   # ← 与 replace_stable_stanza_value 同一查找
end
```

```text
$ brew ruby /tmp/scan_core.rb | head -1
TOTAL=8762 NO_TOP_LEVEL_URL=0 PARSE_ERRORS=0
```

`stable_stanza?(:url)`（`utils/ast.rb:393-395`）与 `stable_stanza(:url)`（`:806-811`）用的是同一个
`matching_stanzas(stable_children, …)`，所以「`stable_stanza?` 为真」等价于「bump 能改」。

### B. `url` 出现在 `on_*` 块里的文件：全是 `patch` / `resource`

```ruby
# /tmp/scan_core3.rb —— 找出每个 url SendNode 的祖先 block 链
# blocks & [:on_arm,:on_intel,:on_macos,:on_linux,:on_system] 非空才统计，再按 patch/resource 分类
```

```text
$ brew ruby /tmp/scan_core3.rb
resource=91 :: abricate angular-cli ansible@10 ansible@12 auditwheel biber …
other=1     :: bic
patch=26    :: bic ctags curlcpp cvs dvd+rw-tools dynomite …
```

- `resource=91`：块内的 bootstrap 二进制，例如 `Formula/r/rust.rb:16-19`（`rustc-bootstrap` 的
  `on_macos → on_arm → url/sha256`）。这类块**也被 bump 明确标注为未支持**：
  `dev-cmd/bump-formula-pr.rb:813-816`，原文 `# TODO: Add support for resource URLs with options and
  resources inside `on_os` or `on_arch` blocks.`（这是官方代码里对同一限制最直白的承认）。
- `patch=26`：`patch do … on_macos do url … end end`，例如 `Formula/n/netcat.rb:32-34`。
  patch 的 url 不参与 stable spec 的 bump。
- `other=1` 的 `Formula/b/bic.rb:8-14` 是最有意思的一个：**顶层 `url` 也存在**（在 `stable do` 里），
  只在 `on_macos → on_arm` 里再覆盖一份 url/sha256。按代码推断，bump 只会改顶层那一对，
  块内覆盖会静默停在旧版本；它目前没有 `livecheck` 也没有 `no_autobump!`，属于潜在坑
  （1.0.0 是唯一发布，尚未触发）——**这一点是代码推断，未见实际坏 PR**。

### C. 排除机制的措辞惯例（真实的 core 例证）

```text
$ grep -rh 'no_autobump! because:' Formula/**/*.rb | sort | uniq -c | sort -rn | head
  87 no_autobump! because: :incompatible_version_format
  38 no_autobump! because: :bumped_by_upstream
   8 no_autobump! because: "`update-python-resources` cannot determine dependencies"
   5 no_autobump! because: "macOS resources cannot be updated on linux CI"
   1 no_autobump! because: "new version should be added as a new resource"
```

（共 141 个文件用到 `no_autobump!`；`grep -rl` 计数。）

`no_autobump! because: "macOS resources cannot be updated on linux CI"` 正是「工具做不到」类的理由，
实例：`Formula/r/rapid-mlx.rb`、`Formula/d/dvr-scan.rb`、`Formula/e/esphome.rb`、`Formula/k/kimi-cli.rb`、
`Formula/k/keeper-commander.rb`。

`livecheck do skip "…" end`（63 个文件，`grep` 近似计数）的措辞惯例是**一句话说明为什么不能自动检查**：

```text
25 skip "No longer developed or maintained"
 4 skip "No version information available to check"
 2 skip "versioned formula is pinned to specific version"
 1 skip "Qt 5.15.19 is the final release"
 1 skip "Skip until new release with compatible version"
```

官方对 `skip` 的说明与「写法唯一」要求：`docs.brew.sh/Brew-Livecheck`（"The `skip` method takes a
string containing a very brief reason for skipping"）、`docs.brew.sh/Autobump`（三种排除方式：
`deprecate!`/`disable!`、`livecheck do … skip`、`no_autobump!`）。

### D. core 的 autobump 实际调用

```yaml
# Homebrew/homebrew-core/.github/workflows/autobump.yml
- cron: "45 1-23/3 * * *"
env: { HOMEBREW_TEST_BOT_AUTOBUMP: 1 }
run: brew bump --prepare-prs=bumps.json
```

即 `HOMEBREW_TEST_BOT_AUTOBUMP` 让 `allow_bump?` 直接放行（`tap.rb:1407-1410`），名单来自 API JSON。

### E. cask 侧才是多平台/多架构的官方解法（PR #24111）

`Homebrew/brew#24111`「Support bumping cask versions per platform」（2026-09-29 合并）改的文件全部是
cask 侧：`bump_version_parser.rb`、`bump-cask-pr.rb`、`bump.rb`、`bump-cask-pr` 的 rbi 与测试、completions、
`docs/Manpage.md`、`manpages/brew.1` —— **没有 `utils/ast.rb` 的 formula 路径，也没有 `bump-formula-pr.rb`**。
PR 正文的动机也印证了症状同源：「Resolving versions by architecture alone can apply one platform's value
to another, and lead automated bumps to fail by trying to fetch nonexistent artifacts.」

## 官方对写法的建议（原文）

Formula Cookbook，「Handling different system configurations」：

> Often, formulae need different **dependencies, resources, patches, conflicts, deprecations or
> `keg_only` statuses** on different OSes and architectures. In these cases, the components can be
> nested inside `on_macos`, `on_linux`, `on_arm` or `on_intel` blocks.

——`url` / `sha256` **不在这个列表里**，所以「把 url 写进 `on_*` 块」本身就不是官方推荐的写法，
不是「官方支持但我们没用对」。

官方术语表（Homebrew Terminology）对两种包定义的分界：

> formula: "Homebrew package definition that **builds from upstream sources**"
> cask: "Homebrew package definition that **installs pre-compiled binaries built and signed by upstream**"

按平台预编译、每平台一个工件 → 术语表里属于 **cask**。cask 侧的对等能力齐全：`sha256 arm:, intel:`
（`cask/dsl.rb:521`）、`--version-arm/--version-intel`（`dev-cmd/bump-cask-pr.rb:46-52`）、按平台解析版本
（PR #24111，2026-09-29 合并）。也就是说同一件事在 cask 里是一等公民、在 formula 里不支持。

留在 formula 侧的官方形态只有一个：**单一顶层 `url` + 单一 `sha256`**（源码 tarball，或上游发布的
统一工件），平台差异用 `depends_on` / `patch` / `resource` 表达 —— core 的 8762 个 formula 全是这个形状。

## 我们的可选方案（含风险与代价）

| 方案 | 做法 | 代价 | 风险 |
| --- | --- | --- | --- |
| **A. 块内 4 组 url + CI 侧人工名单** | 在 tap 的 caller 里点名该条目，livecheck 之后短路 | 每次发版人工作业 | **已否决**（PR `Brewforge/.github#8` 关闭）：静默计数不产生信号，反而不如 `livecheck do skip` 干净 |
| **A′. 块内 4 组 url + `livecheck do skip "…" end`** | 条目自己声明「无法自动检查」，官方 Autobump 文档承认的排除方式之一 | 不再有任何新版本信号 | 只在「人一定会跟」的条目上可接受 |
| **B. 脚本自己改 4 组 url/sha** | 对 `openresearch-cli` 单独一条 updater：读 `version` → 拼 4 个 GitHub release 资源 → 校验 sha → 原地改块内 `url`/`sha256` → 与现有 PR 流程同路 | 新增一条只服务 1 个 formula 的代码路径；要处理 upstream 命名变化 | 正则/Ripper 改写易伤到别的块；漏改一组会产出「一半新一半旧」的 PR（比现在更危险）；仍需 CI 下载 4 个工件 |
| **C. 只保留一个平台的 url** | 删掉 `on_*`，`url`/`sha256` 回到顶层，bump 立刻可用 | 丢失其它 3 个平台 | 不可接受（产品面缩水） |
| **D. 让 upstream 提供平台无关的统一工件**（core 的做法） | 上游发单一 tarball，或改为源码构建 | 依赖 upstream 或自建构建 | 最"正"，周期最长；core 的 8762 个 formula 全走这条路 |
| **E. 给 brew 提 PR，把 `within:` 作用域搬到 FormulaAST** | 参照 `CaskAST#stanzas(name, within:)`（`utils/ast.rb:1175-1191`）与 `bump-cask-pr.rb` 的多值替换 | 上游评审成本，无法短期受益 | 官方至今只做 cask（PR #24111 范围），formula 侧无排期 |

对 `openresearch-cli` 的建议：**继续 A**。它的 `version "0.2.32"` 已经显式写在顶层，
`livecheck` 也正常，落后状态对人是可见的；把「为什么不能自动 bump」写进 tap 的维护说明即可。
只有当同一形状的 formula 变成 3 个以上时，再考虑 B（并把它做成通用 updater，而不是一次性脚本）。

## 未确认事项

- **没有找到官方 issue/PR 把「url 写在 `on_*` 块里」显式写成 unsupported**。GitHub 检索命中的都是
  间接材料（如 PR #24111 的 cask 动机、`bump-formula-pr.rb:813-816` 的 resource TODO）。
  上述「不支持」的判断依据是代码与文档，不是某条官方声明。
- `--write-pr-to` 是否被 brew 维护者推荐给第三方 tap 使用（它现在的用途是 core autobump 的
  `--prepare-prs` 两阶段流程，见 `bump-formula-pr.rb:229-237`）；官方文档只描述行为，未表达推荐。
- `Formula/b/bic.rb` 的混合 shape 是否真的产出过「块内 url 停在旧版」的坏 PR——未查 PR 历史验证。
- `brew bump` 对 formulae 只模拟 `arm`（`bump.rb:279-283`）导致 linux/intel 版本变化不可见，
  这一点是代码推断，未做实验验证（我们的块内 url 会先撞 AST 错误，轮不到这个差异）。

## 实验记录（可复现，均在 `/tmp` 与本地非 official tap 内，无任何推送）

本地 tap：`/opt/homebrew/Library/Taps/bfhomebrew/homebrew-t`（remote 指向不存在的
`https://github.com/Brewforge/homebrew-t.git`，`brew trust` 后使用；全程 `--write-only --no-audit`，
不产生 commit、不推送）。

1. 复刻 `openresearch-cli` 的形状（4 组块内 url/sha）：
   `brew bump-formula-pr bfhomebrew/t/blockurl --url=… --sha256=… --write-only` →
   `Error: Could not find 'url' stanza!`（与 CI 报错一致）
   顶层节点实测：`send:desc, send:homepage, send:version, send:license, block:on_macos, block:on_linux,
   def:install` —— **TOP_LEVEL_URL_SENDS=0**。
2. 我们 CI 的真实调用形态 `--version=1.3.0`（不带 `--url`）：url 派生成功、下载成功、
   sha 算出为 `c21ec3fe…`，然后同样死在 `Error: Could not find 'url' stanza!`。
   → 换旗标无用。
3. `url` 在顶层、`sha256` 在 `on_arm`/`on_intel` 里：
   `brew bump-formula-pr … --url=… --sha256=… --write-only` → `Error: Could not find 'sha256' stanza!`
   → AST 对 stable spec 的每个 stanza 都是同一套顶层查找。
4. 顶层 `sha256 arm: "…", intel: "…"`（俗称的多架构 sha256）：
   `brew info --json=v2 bfhomebrew/t/singlesha` → `Error: … undefined method 'downcase' for an instance
   of Hash`，栈 `checksum.rb:13 in Checksum#initialize ← resource.rb:270 in Resource#sha256`。
   → **formula 根本不接受多值 sha256**，这条路不存在。
5. 对照组（顶层单 url + 单 sha256）：`--write-only` 正常改写 url+sha，`git status` 只有工作区改动、
   无新 commit，证明实验环境不会污染任何仓库。

## 参考来源

本地源码（`/opt/homebrew/Library/Homebrew`，7.0.19-93-g50a6743）：

- `utils/ast.rb:23-31`（`body_children`）、`:105`/`:124`（`children` = 顶层节点）、`:356-362`（`stanzas` 只扫顶层）
- `utils/ast.rb:383-385`（`replace_stable_stanza_value`）、`:393-395`（`stable_stanza?`）、`:806-811`（`stable_stanza` + raise）、`:831-838`（`stable_children`）、`:840-846`（`replace_stanza_value`：整体替换第一个参数）
- `utils/ast.rb:949`（`class CaskAST`）、`:1004-1012`（`blank_bump_values!`）、`:1049-1075`（`replace_stanza_value(name, old, new, within:)`）、`:1175-1191`（`stanzas(name, within:)`）——cask 才有的作用域能力
- `dev-cmd/bump-formula-pr.rb:30-113`（完整选项）、`:316-320`（`new_url_hash` 判定）、`:347-375`（`--version` 派生 url）、`:376-404`（写回）、`:813-816`（resource 在 on_* 块的 TODO）
- `dev-cmd/bump.rb:66-121`（完整选项）、`:104-106`（`--write-pr-to` 说明）、`:151-157`（`--no-autobump` 减法）、`:279-283`/`:335`（formulae 只模拟 arm）、`:635-665`（转调 `bump-formula-pr`）
- `tap.rb:36`（`.github/autobump.txt`）、`:1372-1402`（`autobump` 名单）、`:1407-1410`（`allow_bump?`）
- `formula.rb:5215-5222`（`no_autobump!` 仅 official tap）、`autobump/dsl.rb:18-19`、`autobump_constants.rb:13-21`
- `resource.rb:269-271`（`sha256(val)` 只接受 String）、`checksum.rb:12-14`（`hexdigest.downcase`）
- `cask/dsl.rb:521`（`sha256(arg = nil, arm:, intel:, …)`）、`dev-cmd/bump-cask-pr.rb:46-52`（`--version-arm/intel/linux-arm/linux-intel`）、`:366-383`（`cask_stanza_scope` 多 checksum 处理）

Homebrew 仓库（`gh api` 读原文）：

- Homebrew/brew PR #24111「Support bumping cask versions per platform」：https://github.com/Homebrew/brew/pull/24111
- Homebrew/brew PR #24782「Prepare formula bump PRs for later publication」：https://github.com/Homebrew/brew/pull/24782
- Homebrew/brew PR #24923「Use Ruby syntax for source edits and audits」：https://github.com/Homebrew/brew/pull/24923
- Homebrew/brew issue #22251「bump-cask-pr: AST refactor regresses general-version casks with on_system_blocks」：https://github.com/Homebrew/brew/issues/22251
- Homebrew/homebrew-core `.github/workflows/autobump.yml`：https://github.com/Homebrew/homebrew-core/blob/main/.github/workflows/autobump.yml
- homebrew-core 采样（commit `5513429`）：`Formula/r/rust.rb:16-19`、`Formula/b/bic.rb:8-14`、`Formula/n/netcat.rb:32-34`、`Formula/r/rapid-mlx.rb`、`Formula/e/esphome.rb`

文档：

- Formula Cookbook：https://docs.brew.sh/Formula-Cookbook （"Handling different system configurations" 列出的可嵌套项是 dependencies / resources / patches / conflicts / deprecations / `keg_only`，**不含 url/sha256**；"Updating formulae" 明确 `brew bump-formula-pr` 负责更新 url 与 sha256）
- Autobump：https://docs.brew.sh/Autobump
- brew livecheck：https://docs.brew.sh/Brew-Livecheck （`skip` 措辞）
- Manpage（`bump-formula-pr` / `bump` 选项原文）：https://docs.brew.sh/Manpage

本仓库：

- `Brewforge/.github#8`（未合并）：`.github/workflows/tap-bump.yml` 的 `manual-bump` 输入、
  `actions/bump/scripts/bump-common.sh` 的 `bump_is_manual` 短路
- `homebrew-more/Formula/openresearch-cli.rb`（现状：4 组块内 url/sha + 顶层显式 `version`）
- Brewforge/homebrew-more#198（本次报错记录）
