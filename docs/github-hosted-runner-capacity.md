# GitHub-hosted macOS runner 容量耗尽与 `The job was not acquired by Runner`

调研日期：2026-12-25（访问视角为境外 VPN）。检索对象是 GitHub 当前状态、公开 issue / community
discussion、GitHub docs / changelog / status 历史、`actions/runner` 和 `actions/runner-images`。
每条结论后标来源与日期；二手来源单独标明；无法确认的写在「未确认事项」。

本仓库背景数据（来自本次调研前的实测与 `Brewforge/.github` 提交 `d8a046b`）：

- 三个 tap 的每日 `bump` 与 PR `validate` 都跑在 `macos-latest`（当前映射到 `macos-26` arm64）。
- 近 12 次 schedule 中，`bump` 因 `job was not acquired by Runner of type hosted even after
  multiple attempts`（`steps=0`、job 一步没跑）整轮失败的次数为 chinese 3、extras 1、more 4；
  `validate` 在同一窗口为 chinese 1、extras 3、more 1。
- 缓解措施：`bump` 已改到 `macos-15-intel`（实测 20 秒拿到 runner，此前 arm64 排队 15 分钟仍失败），
  `validate` 仍在 `macos-latest`。

## 结论摘要

1. **这是 2026-11 起广泛存在的 GitHub 侧容量问题，不是本仓库的工作流缺陷。** 精确搜索该注解能在
   几十个公开仓库命中，`actions/runner#4833`（2026-11-02 开）、`actions/runner-images#15291`
   （2026-11-10 开，GitHub `CONTRIBUTOR` 两次答复）、community discussion `#211885`
   （2026-11-02 开、2026-12-13 由 GitHub 的 `nebuk89` 给出 accepted answer）是三个主贴。12 月的
   量化报告显示命中率在 12 月升到约 13%（10 月 28 日起 1%，11 月 2%，12 月 1–22 日 13%）。
   官方承认容量不足；2027 年 1 月加 Mac 容量是「计划」，并预计 1–2 月在 public repos 大致恢复。
2. **机制是 hosted runner 的分配（acquisition）阶段失败，不是构建或测试失败。** job 停留在队列约
   15 分钟后被自动取消（Azure Pipelines 为 45 分钟），元数据为 `conclusion=cancelled`、
   `runner_id=0`、空 `runner_name`、`steps=[]`，整次 run 记为 `failure`。`timeout-minutes` 只计算
   job 在 runner 上运行的时间，无法延长排队；hosted runner 没有文档化的可配置排队超时。
   该短语出自 GitHub 服务端调度器（开源 `actions/runner` 源码中检索不到）。
3. **受影响面以 macOS arm64 为主，不是所有 hosted runner。** 已知受影响标签为 `macos-latest`
   （= `macos-26` arm64）、`macos-15`、`macos-26`、`xcode-27`；Intel 的 `macos-15-intel` 官方称
   「occasionally」也会遇到，社区也有报告。`macos-26-intel` 未检索到公开失败报告，但这不等于免疫。
   Linux / Windows 不受该容量提示影响；付费的 larger macOS runners 压力较小，但 macOS 并发上限
   与 standard 共享（Free/Pro/Team 每账户 5，Enterprise 50）。
4. **没有原生的 label failover 或自动重试。** `runs-on` 数组是「所有 label 都要匹配」（AND），
   不是候选池（OR）；job 根本没启动，所以任何写在 steps 里的 retry action 都进不去。社区的主流做法
   是在默认分支加一个 `workflow_run` 触发的工作流：检查本次 attempt 的 job 是否是「0 step +
   空 runner + 带该注解」，确认后才 `gh run rerun --failed`，并限制尝试次数（常见 3–5 次）。
   GitHub staff 同时提醒：重跑并不保证一次成功（社区观测到 4–7 次才拿到机器）。
5. **我们当前的拆分策略合理，但 Intel 不是长期方案，`validate` 值得加有界自动重跑。** `bump`
   只做下载、算 sha 与 git 操作，不需要 arm64，放 Intel 合理；不过 `macos-15-intel` 将在
   2027-08-02 进入弃用、2027-11-29 退役，继任者是已 GA 的 `macos-26-intel`，应在那之前迁移。
   `validate` 的 `brew fetch` / 在线 audit 只验证 runner 自身架构，保留 arm64 对 Apple Silicon
   用户有价值，不建议为了避排队整体挪到 Intel；更划算的是加一个有界自动重跑，覆盖手动重跑场景。

## 现象与普遍程度

### 公开问题与时间线

| 来源（一手） | 日期 | 状态 | 内容要点 |
| --- | --- | --- | --- |
| [actions/runner#4833](https://github.com/actions/runner/issues/4833) | 2026-11-02 | open，39 条评论 | 标题即「Hosted macOS jobs never acquire a runner and cancel after 15 minutes」。`macos-26` / `macos-15` 复现，`runner_name: ""`、0 step、约 15 分钟后取消；多位用户 +1，并附 `Internal server error` 及 correlation ID。 |
| [community discussion #211885](https://github.com/orgs/community/discussions/211885) | 2026-11-02 | answered（2026-12-13） | 82 upvotes、54 条回复。帖名 `macos-latest ARM64 jobs cancelled with zero steps after hosted-runner acquisition failures`；2026-12-13 GitHub 的 `nebuk89` 给出 accepted answer（见下）。 |
| [actions/runner-images#15291](https://github.com/actions/runner-images/issues/15291) | 2026-11-10 | open，39 条评论 | 最权威的官方答复线程。2026-11-12 与 2026-11-20 两次 GitHub `CONTRIBUTOR`（`v-davit-ioramashvili`）回复；社区持续追加到 2026-12-24。 |
| [actions/runner-images#11881](https://github.com/actions/runner-images/issues/11881) | 2025-03-25 | closed | 「MacOS runner does not pick up job」，排队 1h16m+。说明这不是 2026 年才有的问题，只是 2026-11 起集中爆发。 |
| [microsoft/aspire#15615](https://github.com/microsoft/aspire/issues/15615) | 2026-03-26 | closed | 「macOS runner scarcity is delaying rolling builds for hours」。2026 年上半年的同类记录。 |
| [uutils/coreutils#15105](https://github.com/uutils/coreutils/issues/15105) | 2026-10-05 | open | 「macOS CI jobs experience excessive queuing」。 |
| [diffplug/dormouse#2415](https://github.com/diffplug/dormouse/issues/2415) | 2026-12-15 | open | `macos-latest` 自 12-14 起至少 8 次把 main 弄红，全部 0 step。 |
| [community discussion #215182](https://github.com/orgs/community/discussions/215182) | 2026-12-09 | open | 请求 `githubstatus.com` 增加按 label 的可用性指示；发起人是受影响的社区成员。 |

### 官方回应的原话与时间

- **2026-11-12，`actions/runner-images#15291`（`v-davit-ioramashvili`，`CONTRIBUTOR`）**：
  > "In these jobs a macOS arm64 machine is assigned but never comes online, so the job is
  > re-queued and cancelled after 15 minutes. Your `timeout-minutes` doesn't cause this.
  > It's intermittent on the hosting side and not caused by the image: the same image runs
  > normally for other jobs, and Intel macOS jobs in the same runs aren't affected."
  > "Until it's fixed, re-running the cancelled job usually gets a working machine."
  （[来源](https://github.com/actions/runner-images/issues/15291#issuecomment-6828064085)）

- **2026-11-20，同一 issue 的更正与补充**：
  > "These jobs are cancelled because no machine becomes available in time. This is a capacity
  > issue with the macOS hosted runners, not a problem with the images. We've seen it on arm64
  > `macos-15` and `macos-26`, and occasionally on `macos-15-intel` too."
  > "A correction to my earlier comment: re-running doesn't reliably help. As @christophercurrie
  > saw, it can take several attempts. The cancel after 15 minutes (45 on Azure Pipelines) is
  > automatic, so you don't need to cancel anything yourself."
  > "There's no status page for individual runner labels; wider incidents are posted on
  > https://www.githubstatus.com. We don't have an ETA yet…"
  （[来源](https://github.com/actions/runner-images/issues/15291#issuecomment-7035028373)）

- **2026-12-13，community `#211885` 的 accepted answer（`nebuk89`）**：
  > "usage has grown 'a lot' and we are … seeing capacity peaks which means we have longer queue
  > times for the Mac runners which *can* result in jobs being cancelled."
  > "We are bringing on more Mac capacity in January (current plan, but plans are only plans until
  > they happen). This won't be enough 'in one shot' to solve this, but over Jan-Feb we should see
  > service return to normal in public repos (roughly)."
  > "you *can* go up to the larger MacOS runners which are paid and this would work … The larger
  > machines are a different SKU (M2 or larger Intel MacOS machines) which just have less pressure
  > right now, as such they are the ones that have some headroom."
  > 并提到多云计算是获取更多 Mac 容量的路径，指向 2026-10-28 的 changelog。
  （[来源](https://github.com/orgs/community/discussions/211885#discussioncomment-20363545)）

  注意：2026-10-28 的 changelog
  [GitHub Actions adds multi-cloud compute](https://github.blog/changelog/2026-10-28-github-actions-adds-multi-cloud-compute-to-improve-reliability/)
  写的是「eligible Linux jobs may run on AWS」，范围是 standard 2/4-core Linux 及兼容 larger runner，
  **当前并不包含 macOS**；staff 的表述是它是「path to getting more Mac capacity」，不能当作 macOS
  已扩容。

- **2026-10-01 changelog
  [macOS 14 runner image retirement](https://github.blog/changelog/2026-10-01-github-actions-macos-14-runner-image-retirement/)**：
  原文提示 "During the lead-up to retirement, GitHub may reduce macOS 14 runner capacity, which could
  result in longer queue times for jobs that continue to use these labels."，`macos-14` 于
  2026-11-02 退役。时间上与 11 月初的容量紧张吻合；社区有人归因于 macOS 14 退役把负载推给 15/26，
  但 GitHub 没有正式确认这条因果（见「未确认事项」）。

### 量化程度

- `actions/runner-images#15291` 中 `doronz88` 于 2026-12-22 给出的跨三个公开仓库统计：
  > October (from the 28th): 453 macOS jobs, 5 never got a runner (1%)；
  > November: 1,196 / 19 (2%)；December (to the 22nd): 696 / 93 (13%)。
  （[评论](https://github.com/actions/runner-images/issues/15291)）
- 同线程里 `caseylwayne`（2026-12-15）：5 次 attempt 全部无 runner；`mo-lin-yuan`：同一 commit
  连续 4 次 attempt 无 runner，第 4 次才成功；`gentslava`（2026-12-17）：第 4 次成功；
  `kolkov`（2026-12-18）：Free 计划 org 单次 run 有 12 个 macOS job，而对 macOS 并发上限是 5，
  矩阵末尾常规性等 15 分钟以上被取消。
- 本仓库自己的三 tap 数据（近 12 次）：`bump` 共 8/36 次、`validate` 共 5/36 次因容量失败。
- 二手 / 未逐条核实：Hacker News 帖子
  [Tell HN: GitHub's hosted macOS runners are out of capacity](https://www.hacker-news.news/post/50851154)
  （2026-12-11）称发帖团队「上周 46% 的 macOS job 被取消」。

### GitHub status 与 changelog

- 截至 2026-12-25 查看 [githubstatus.com 历史 API](https://www.githubstatus.com/api/v2/incidents.json)
  中 2026-10-30 至 2026-12-25 的全部 incident：有多次 Actions 相关事件（12-02、12-04、12-07、
  12-16 Docker 等），但**没有一条**把 hosted macOS runner 容量列为 incident。近邻时间的事件是
  12-07 Actions 延迟、12-04 11.85% workflow start delay、12-02 事件未处理导致 workflow 未启动，
  这些会叠加「跑不起来」的观感，与「job was not acquired」的容量注解是两回事。
- staff 明确说没有按 label 的 status 页（2026-11-20 评论）；社区已开 feature request `#215182`。
- 没有检索到专门为此次 macOS 容量问题发布的 changelog；官方公开表态集中在上面两个 issue /
  discussion 的回复里。

## 机制

### 注解的含义与 job 状态

`The job was not acquired by Runner of type hosted even after multiple attempts` 表示 GitHub 的
调度服务反复尝试把 job 分配给一台 hosted 机器，都没成功，最终放弃。配套的 notice 是：

`Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times.`

受影响 job 的形态（多个来源一致，例如 `#15291` 多条评论、`#4833`、社区复现）：

| 字段 | 值 |
| --- | --- |
| job `conclusion` | `cancelled`（有些记录同时带 `failure` 注解） |
| 整次 run `conclusion` | `failure` |
| `runner_id` / `runner_name` | `0` / 空字符串 |
| `steps` | `[]`（没有任何 checkout、没有日志） |
| 排队时长 | 约 15 分钟（Azure Pipelines 45 分钟；不同报告 15m01s–15m15s） |
| check run annotations | 上述 failure 注解 + capacity notice（部分还带 `Internal server error. Correlation ID: …`） |

`#15291` 中 staff 的描述有两个版本：先说「machine is assigned but never comes online，于是
re-queued，15 分钟后取消」，后在 2026-11-20 更正为「no machine becomes available in time」。
两者都指向分配阶段，对使用者的含义相同：没有机器可用，不是镜像、workflow 或代码的问题。

### `after multiple attempts` 从哪来

- 它不是 `actions/runner`（runner 客户端）产生的。2026-12-16 的 `actions/runner` `main`
  （`55f52e5`）源码中检索不到这句话；调度、排队的重试发生在 GitHub 的闭源服务端。
- 官方文档没有定义这句注解的精确算法（重试次数、退避、15 分钟的出处）。目前可确认的只有
  staff 的两条表述与多个独立复现（15 分钟自动取消、Azure 45 分钟）。
- **没有任何 workflow 配置能延长这个窗口**：`timeout-minutes` 限制的是 job 在 runner 上运行的时间，
  排队期不计入；GitHub docs 的 limits 表只给 hosted runner 列出 `Job execution time` 6 小时、
  `Workflow run time` 35 天、`Re-run` 50 次，**没有 hosted runner 的排队超时项**；排队超时 24 小时
  只写在 self-hosted runners 文档里（"If the job remains queued for more than 24 hours, the job
  will fail."）。参见
  [Actions limits](https://docs.github.com/en/actions/reference/limits)、
  [Self-hosted runners reference](https://docs.github.com/en/actions/reference/runners/self-hosted-runners)。

### 什么条件会触发

1. **容量不足（主因）**：GitHub 自己确认 "capacity peaks"；12 月显著恶化。docs 在 hosted runners
   页面也加了一条 note：
   > "During periods of high demand, jobs that run on macOS runners may take longer to start.
   > GitHub monitors macOS usage and plans capacity to meet demand over time."
   （[GitHub-hosted runners reference](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)）
2. **账户级 macOS 并发上限**：Free / Pro / Team 每账户最多 5 个并发 macOS job，Enterprise 50；
   **standard 与 larger runner 共享这个上限**，GitHub Support 可以调高。一个 run 内 macOS job 多、
   或多条分支/多个仓库同时跑时，尾部 job 会排队，极端情况下撞上 15 分钟窗口。见
   [Actions limits](https://docs.github.com/en/actions/reference/limits) 与
   `#15291` 中 `kolkov` / `wfview#189` 的分析。
3. **正在退役的镜像容量被主动缩减**：macOS 14 在 2026-11-02 退役前被提示 "may reduce macOS 14
   runner capacity"（见上）。继续使用 `macos-14` 会更容易排队；`macos-14` 于 11-02 退役后则不再可用。
4. **label 不匹配是另一类问题**：self-hosted / 不存在或未注册的 label 会让 job 一直排队直到 24 小时
   超时（文档只对 self-hosted 明确写了 24 小时）；`macos-*` 标签本身有效时，触发的是容量注解而不是
   label 错误。没有证据表明本仓库的 label 写错。
5. **与 `schedule` 的延迟/丢弃是两套机制**：docs 对 `schedule` 的说明是
   > "The `schedule` event can be delayed during periods of high loads of GitHub Actions workflow
   > runs. High load times include the start of every hour. If the load is sufficiently high
   > enough, some queued jobs may be dropped. To decrease the chance of delay, schedule your
   > workflow to run at a different time of the hour."
   （[Events that trigger workflows](https://docs.github.com/en/actions/reference/events-that-trigger-workflows#schedule)，
   [Troubleshooting workflows](https://docs.github.com/en/actions/how-tos/troubleshoot-workflows)）
   这解释了本仓库 02:00 UTC 的 schedule 为什么会被延迟数小时，但它不会产生
   `job was not acquired` 注解，也不会让真正的 job 变成 `steps=[]`（后者发生在 runner 分配阶段）。

## 受影响标签与现状映射

标签映射以 2026-12-25 抓取的
[actions/runner-images README](https://github.com/actions/runner-images)
和
[GitHub-hosted runners reference](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)
为准：

| 标签 | 实际镜像 / 架构 | 规格 | 本次容量问题中的报告 | 备注 |
| --- | --- | --- | --- | --- |
| `macos-latest` | macOS 26 Arm64（= `macos-26`） | standard 3 vCPU M1, 7 GB | **大量** | `-latest` 自 2026-06-15 起迁移到 macOS 26，7-15 完成（[changelog 2026-05-14](https://github.blog/changelog/2026-05-14-github-actions-upcoming-image-migrations/)、[issue #14167](https://github.com/actions/runner-images/issues/14167)） |
| `macos-26` | macOS 26 Arm64 | standard 3 vCPU | **大量** | 2026-02-26 GA（[changelog](https://github.blog/changelog/2026-02-26-macos-26-is-now-generally-available-for-github-hosted-runners/)、[issue #13739](https://github.com/actions/runner-images/issues/13739)） |
| `macos-15` | macOS 15 Arm64 | standard 3 vCPU | **大量** | staff 明确点名 `macos-15` 与 `macos-26` 受影响；计划 2027-08-02 弃用、2027-11-29 退役（[issue #15456](https://github.com/actions/runner-images/issues/15456)） |
| `xcode-27` | Xcode 27 Arm64 | standard | **有报告** | 2026-12 多条 `xcode-27` 无 runner 报告（`#15291` 中 `caseylwayne`、`gentslava`、`DBMaps`） |
| `macos-15-intel` | macOS 15 x64（Intel） | standard 4 vCPU, 14 GB | **偶发** | staff 2026-11-20 称 "occasionally on `macos-15-intel` too"；社区有报告（`wf-group/wfview#189`，2026-11-18）；[issue #15456](https://github.com/actions/runner-images/issues/15456) 给出弃用 2027-08-02、退役 2027-11-29 |
| `macos-26-intel` | macOS 26 x64（Intel） | standard 4 vCPU, 14 GB | **本次检索未发现公开报告（≠ 免疫，未确认）** | 2026-02-26 GA，与 `macos-26` 同批宣布（[issue #13739](https://github.com/actions/runner-images/issues/13739)） |
| `macos-26-large` / `macos-26-xlarge` | macOS 26 larger（`-large` x64，`-xlarge` arm64） | 付费 larger runner | 压力较小（staff 说法） | larger runners 仅 Team / Enterprise 组织可用，macOS 并发上限仍与 standard 共享 |
| `macos-15-large` / `macos-15-xlarge` | macOS 15 larger（`-large` x64，`-xlarge` arm64） | 付费 larger runner | 压力较小（staff 说法） | 随 `macos-15` 一同在 2027-11-29 退役（[issue #15456](https://github.com/actions/runner-images/issues/15456)） |
| `macos-14*` | macOS 14 | — | 2026-11-02 已退役 | 退役前容量即被缩减 |

几个要点：

- 官方近期的叙事是**arm64 承载了主要压力**，但 Intel 池不是「零风险」，尤其当同一 run 里叠加多个
  macOS job 时（`wfview#189` 的例子：两条分支并发、每次 run 要 2 个 Intel runner，一下午 5 次失败）。
- 历史上 `macos-15-intel` 曾被介绍为「2027 年 8 月前最后一个 x86_64 镜像」（[issue #13045](https://github.com/actions/runner-images/issues/13045)，
  2025-09-19）；2026-02 macOS 26 GA 引入了 `macos-26-intel`，之后
  [#15456](https://github.com/actions/runner-images/issues/15456)（2026-12-03）给出 `macos-15`（Intel
  与 arm64）的确切退役日：**deprecation 2027-08-02，retirement 2027-11-29**。所以 Intel 可以继续用，
  但主线继任者是 `macos-26-intel`。
- Linux / Windows hosted runner 不受这条 macOS 容量 notice 影响（`#15291` 中多位报告者提到同一 run 里
  Linux/Windows 正常完成）；larger Linux 已在 2026-10-28 起部分走多云计算（AWS + Azure）。

## 社区 / 官方做法（最佳实践）

### 官方文档与表态

| 方向 | 官方说法 | 来源 |
| --- | --- | --- |
| 重试 | 可以重跑被取消的 job，但 "re-running doesn't reliably help"，可能完成一次要 4–7 次 attempt；没有内置自动重试 | `#15291` staff 2026-11-20；`#15291` 用户复现 |
| 超时 | 不能延长 15 分钟 acquisition 窗口；`timeout-minutes` 只算运行期；hosted runner 排队没有可配置超时 | `#15291` 2026-11-12 staff；docs limits 表 |
| 付费 larger runners | 可以缓解，官方明说 larger 机器（M2 或更大的 Intel）"just have less pressure"，但不是官方首选 | community `#211885` accepted answer |
| 增加容量 | 计划 2027 年 1 月加 Mac 容量，1–2 月在 public repos 大致恢复；多云计算是长期路径（目前仅 Linux） | community `#211885`；changelog 2026-10-28 |
| 减少 macOS 负载 | macOS 并发上限 Free/Pro/Team 5、Enterprise 50，可向 Support 申请提升；文档建议关注高需求期 | [Actions limits](https://docs.github.com/en/actions/reference/limits) |
| runner groups | 2026-06-25 起 macOS runner 可加入 runner group、可禁用标准 label；作用是访问控制/并发治理，不增加容量 | [changelog 2026-06-25](https://github.blog/changelog/2026-06-25-more-control-over-your-github-hosted-runners/)（Team / Enterprise） |
| self-hosted | 文档支持自建 Mac runner；不解决本次 hosted 容量问题，但可作兜底 | [Self-hosted runners reference](https://docs.github.com/en/actions/reference/runners/self-hosted-runners) |
| 自动重跑 | 官方没有提供内建机制；staff 与其他用户给出的建议都是外部 Linux job 触发 rerun | `#15291` 2026-11-28 评论 |

### 「job 未启动」的自动重试：社区的实际做法

由于 job 一个 step 都没跑，重试只能发生在 **run 之外**。检索到的实现几乎都遵循同一模式：

1. 用 `workflow_run: { workflows: [...], types: [completed] }` 在工作流结束后触发一个
   `runs-on: ubuntu-latest` 的轻量 job（默认分支上的 workflow 文件，使用 base repo 的 token，
   因此对 fork 的 PR 也有效，且不会执行 PR 代码）。
2. 通过 `gh api repos/.../actions/runs/{id}/attempts/{attempt}/jobs` 读该次 attempt 的 job，
   用 `gh api repos/.../check-runs/{job_id}/annotations` 读注解。
3. 只有「失败/取消的 job 全部满足 `steps==0`、`runner_id==0`、注解精确等于
   `The job was not acquired by Runner of type hosted even after multiple attempts`」时才重跑；
   任何真正跑过 step 的失败都不碰，避免掩盖真实缺陷。
4. 用 `run_attempt < N`（或从 `created_at` 起的时间上限）限次，然后
   `gh run rerun <run_id> --failed`。
5. 需要权限 `actions: write`（重跑）以及读 checks（`checks: read`）。

代表性实现：

| 仓库 / 链接 | 日期 | 机制与边界 |
| --- | --- | --- |
| [autotrace/autotrace#520](https://github.com/autotrace/autotrace/issues/520) / [PR #521](https://github.com/autotrace/autotrace/pull/521) | 2026-12-09 | `workflow_run` + `gh run rerun --failed`；判定未获取 runner 的条件是 `runner_name` 空且 `steps` 为 0；`run_attempt < 3`。PR 说明 `timeout-minutes` 不算排队。 |
| [EKGF/grapharch#149](https://github.com/EKGF/grapharch/pull/149) | 2026-11-27 | 面向 release 的重跑工作流；要求注解文字精确匹配、全部失败 job 都未启动、attempt < 4、只看 main；并有"GITHUB_TOKEN 重跑可能不再触发 workflow_run"的自我保留。 |
| [NormB/sipnab `rerun-not-acquired.yml`](https://github.com/NormB/sipnab/blob/main/.github/workflows/rerun-not-acquired.yml) + `scripts/rerun-not-acquired.py` | 2026-11 起 | 规则最完整：精确注解 + 0 step + 6 小时时间上限 + 25 attempts 上限；会把下游聚合 job（因上游未启动而失败）区分开；脚本对 API 查询有重试。 |
| [LoopKit/LoopWorkspace#628](https://github.com/LoopKit/LoopWorkspace/pull/628) | 2026-12-14 / 合并 12-18 | 不重跑，而是在 run summary 里解释「缺机器」并建议避开美国工作时间；说明很多人第一反应是怀疑 secrets/配置。 |
| [Hub-Tansky/RoboViolence2 ADR 0041](https://github.com/Hub-Tansky/RoboViolence2/blob/main/docs/decisions/0041-macos-ci-runner-not-acquired-retry.md) | 2026-10-29 | 更早的成文决策：10-27 至 10-29 两次 job 被取消 23 次后改为 `workflow_run` 有界重跑。 |
| [cesiumlang/zfls#200](https://github.com/cesiumlang/zfls/issues/200) | 2026-11-17 | `workflow_run` 触发，最多重跑 3 次；仅当全部失败 job 带该注解。 |
| [parsanol/parsanol-ruby#741](https://github.com/parsanol/parsanol-ruby/issues/741) | 2026-12-25 | 新开的同类 issue：为 macOS 容量取消的 job 加自动重跑。 |
| [ZirekHQ/dengjen#641](https://github.com/ZirekHQ/dengjen/pull/641)、[erallm/erallm#23](https://github.com/erallm/erallm/pull/23)、[kmoneil/zigvet#355](https://github.com/kmoneil/zigvet/pull/355) | 2026-12 | 同类 `workflow_run` + 注解判定 + 次数上限的更多样例。 |

另外两种已被采用、但不解决「0 step 取消」本身的思路：

- **减少 macOS job 数量**：FreeTube 把 x64 与 arm64 两个 macOS 构建合到同一个 macOS runner 上运行
  （"[PR #10283](https://github.com/FreeTubeApp/FreeTube/pull/10283)，2026-12-17/合并 12-18），代价是单
  job 时间略长，但一次分配成功就能完成两个产物。对于矩阵里多个 macOS 任务是有效的降需求手段。
- **让 macOS 检查不再把主流程变红 / 降级为可选**：部分项目（如 `#15291` 评论里的 `Fell-x27`）把
  Libre/Release 中的 macOS 产物变为可选，或只在手动/标签触发（`Oldes` 的 `if:` 方案），以换取
  Linux/Windows 不被容量拖累。对 tap 的 `validate` 这种做法会降低把关强度，需谨慎。

需要注意的坑：

- **`GITHUB_TOKEN` 触发的 run 不会再次产生 `workflow_run` 事件**（docs："events triggered by the
  `GITHUB_TOKEN` will not create a new workflow run"，`workflow_dispatch` 与
  `repository_dispatch` 除外）。因此如果用 `GITHUB_TOKEN` 调 `gh run rerun`，第一次自动重跑可以用，
  但这次重跑完成时是否再触发同一个 `workflow_run` 工作流没有官方说明（EKGF PR 把它标为
  uncertain）。想要链式重试，通常用 PAT / GitHub App token（`actions: write`），或改成定时
  watchdog 扫描最近失败的 run。参见
  [Triggering a workflow](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/trigger-a-workflow)。
- GitHub 单次 run 最多 50 次 re-run（[Actions limits](https://docs.github.com/en/actions/reference/limits)），
  社区会依「15 分钟 × 次数」估算上限（如 NormB 的 6 小时/25 次、EKGF 的 4 次）；不要写成无限重跑。
- **fork 的 `workflow_run` 安全性**：工作流取默认分支的版本、用 base repo 的身份，因此不能把
  PR 的代码 checkout 进来执行（只用 API 读取该 run 的 job/annotation 即可）。

### 关于「用 Intel 标签规避 arm64 排队」

- **官方没有给出「Intel 更空」的数据或推荐**。唯一直接表态是 staff 2026-11-20 的
  "occasionally on `macos-15-intel` too"；另有 2026-11-12 的第一版说法 "Intel macOS jobs in the
  same runs aren't affected"。两者合并看：Intel 受影响频率低，但非零。
- **社区经验**：`wf-group/wfview#189`（2026-11-18）观察到 Fork 上两条分支并发、每次 run 要 2 个
  `macos-15-intel` 时，一下午 5 次无 runner；作者推测 Intel 池容量小于 arm64，并明确说这是推断。
  `#15291` 2026-11-28 的评论也建议在 release tag 上加 `macos-15-intel` 矩阵项，说 "that pool seems
  to be hit less often"（个人经验）。`#211885` 里有「换 `macos-15` 就好了」的帖子，但立刻有人回复
  换到 `macos-15` 后同样失败，属于运气。
- 本仓库自己的单点实测是 `macos-15-intel` 20 秒拿到 runner、此前 arm64 排队 15 分钟仍失败。
  这只是我们的一段数据，不能当成 Intel 池长期稳定的保证。
- 架构无关的 job（下载、算 sha、git/gh 操作）挪到 Intel 是合理的降低风险的押注；但 `macos-15-intel`
  已进入退役倒计时，长期要迁到 `macos-26-intel` 或回到 arm64。

### 有没有 `runs-on` 的 failover / fallback

- **没有原生 failover**。docs 明确：
  > "If you specify an array of strings or variables, your workflow will execute on any runner that
  > matches **all** of the specified `runs-on` values."
  （[Choosing the runner for a job](https://docs.github.com/en/actions/how-tos/write-workflows/choose-where-workflows-run/choose-the-runner-for-a-job)）
  所以 `runs-on: [macos-15, macos-26]` 不是「任一可用即可」，而是要求同一台 runner 同时带两个
  hosted label，实际只会排队等不到。
- 社区里的 fallback 方案（如 picker job 查询 self-hosted runners API，输出 label 给下游
  `fromJSON`）**只对 self-hosted 有效**；GitHub 没有公开查询 hosted 某个 label 当前是否有空闲机器的
  API，也没有「先试 arm64，失败自动换 Intel」的语法。已有 feature request 也停在「需要手动/外部
  编排」：`actions/runner#1969`（2022 年，自动从 self-hosted 切 hosted）以及
  [community #20019](https://github.com/orgs/community/discussions/20019)。
- 因此「label failover」在实践上等价于：先由 ubuntu picker job 按时间/静态策略选 label（只能基于
  时间或自建 runner 状态），失败后由外部重跑逻辑改用另一个 label 重新 dispatch。对两三个 tap 来说，
  这比直接换 Intel 复杂得多。

### 定时任务（`schedule`）与容量

- 官方对 `schedule` 的限制写在 Events 文档（见上文 quote）：高负载时延迟，极端时 queued jobs 可能被
  dropped；建议避开整点（`start of every hour`）。本仓库 `cron: "0 2 * * *"` 正好在整点。
- 社区观测（二手/经验）：`LoopKit` PR 称主要在美国工作时间（8am–6pm ET）发生；`#15291` 中
  `DanielNoord` 说北美醒来后 CI 基本别想过。本仓库 02:00 UTC 对应美东前一日 21:00、美西 18:00，
  属于美国晚间；是否比别的时段更差没有官方数据。
- GitHub status 在 12 月还有几次与 Actions 启动相关的 incident（12-02 事件未处理、12-04 启动延迟、
  12-07 Pages/Actions 降级），它们会造成 schedule 或 workflow 启动延迟，但不是 `job was not
  acquired`；两者都发生时需要看具体注解区分。

## 对我们的建议

### 1. 维持 `bump` 在 Intel，但把标签迁到 `macos-26-intel`

- `bump` 只做 `brew livecheck` / 下载 / 校验 sha / git push / `gh issue`，不依赖 arm64 运行环境；
  在 arm64 池不稳的情况下放 Intel 是合理且低风险的（[tap-bump.yml](https://github.com/Brewforge/.github/blob/main/.github/workflows/tap-bump.yml)
  当前注释也写了这一点）。
- `macos-15-intel` 的官方时间表是 **2027-08-02 开始 deprecation、2027-11-29 retirement**
  （`#15456`），且退役前同样可能被缩减容量；继任 `macos-26-intel` 已在 2026-02-26 GA。
  建议在 2027 年 deprecation 之前把 `bump` 改到 `macos-26-intel`（现在改也完全可行；注意当前
  `tap-bump.yml` 注释写的是「listed through August 2027」，严格说退休日是 11-29，措辞可在下次
  编辑时顺手修正）。
- 继续记录 `bump` 的 `not acquired` 计数：Intel 不是免疫，如果 Intel 也出现连续失败，再考虑
  bump 的自动重跑（bump 是 schedule 单 job，重跑成本低）。

### 2. `validate` 保留 `macos-latest`（arm64），加一个有界自动重跑

不建议把 `validate` 整体挪到 Intel：`tap-validate.yml` 的说明和步骤注释都写明只验证 runner 自身
架构（"Only the runner's own architecture is verified (macos-latest = arm64)"），而 tap 的用户主要是
Apple Silicon；挪到 Intel 后 `brew fetch`/在线 audit/安装测试验证的是 x86_64 产物，等于把把关对象
换成少数 Intel 用户。容量问题应该用「容错」而不是「换架构」解决。

自动重跑工作流的复杂度与收益评估：

- **收益**：近 12 次里三个 tap 的 `validate` 容量失败共 5 次（占 ~14%），全部会变成社区 PR 上的红色
  必需检查，需要人工重跑；加上可能有 fork/外部 PR 的失败未计入。一个自动重跑工作流可以把这些
  「未启动」失败在约 15–30 分钟内自愈，消除人工介入，也避免把容量问题误读成 PR 缺陷。
- **复杂度**：低到中。每个 tap 仓需要一个本地 workflow 文件（`workflow_run` 不能跨仓触发，只能
  在 PR 所在仓触发）；可以把判定/重跑逻辑放进 `Brewforge/.github` 的 reusable workflow 或脚本，
  三个 caller 各 10 行左右。核心逻辑：
  - 触发：`on: workflow_run: { workflows: [validate], types: [completed] }`；`if` 过滤
    `conclusion == 'failure'`（`cancelled` 也可能是人工取消，按注解区分）且 `run_attempt < 3`
    （或 4，依据 `#15291` 中最多 4–7 次才成功的观测；建议至少允许 2 次自动重跑）。
  - 运行在 `ubuntu-latest`，`permissions: { actions: write, checks: read, contents: read }`；
    只读 `gh api` 的 run/job/annotation，不 checkout PR 代码。
  - 判定：读 `repos/$REPO/actions/runs/$RUN/attempts/$ATTEMPT/jobs`，对失败/取消的 job 确认
    `steps` 为空、`runner_id == 0`、`runner_name` 为空，并且
    `repos/$REPO/check-runs/$JOB/annotations` 中存在精确的 `not acquired` 消息；只要有任何 job
    跑过 step 或失败原因不同，就不重跑。
  - 动作：`gh run rerun "$RUN" --failed`（注意确认这是该 run 最新的 attempt，避免和人工重跑叠加）。
  - 令牌：`GITHUB_TOKEN` 可以发起第一次重跑，但 `GITHUB_TOKEN` 触发的事件不会创建新 workflow run，
    链式重跑可能就此停住（未确认 rerun 是否受同一限制）。若希望链式 2 次以上，使用现有的
    `HOMEBREW_GITHUB_API_TOKEN`（确认它对三个 tap 仓有 `Actions: write` 与 `Checks: read` 的细粒度
    权限），或在 budgets 内改为每 15–20 分钟跑一次的 schedule watchdog 扫描最近失败的 validate。
  - 额外保护：在 `validate` 只有一个 job 时判定很干净；若未来把它拆成矩阵或加聚合 job，
    需要沿用 NormB/sipnab 的做法，把「因上游未启动而失败的聚合 job」排除出真实失败。
- **结论**：值得做。建议先以「最多 2 次自动重跑、只用 `HOMEBREW_GITHUB_API_TOKEN`、仅 PR 的
  validate、只在精确注解 + 0 step 时触发」的最小版本落地，观察一两个月；如果重试次数仍不够
  （社区有 4 次以上才成功的案例），再加 attempt 上限或在 issue 里提示人工重跑。

### 3. 其他更简单的动作

- **把 cron 从整点挪开**：`cron: "17 2 * * *"`（或类似偏移）成本为零，符合官方「避开每小时开头」
  的建议，降低 `schedule` 被延迟或丢弃的概率；不改变镜像源同步关系（仍然在 02:00 UTC 附近）。
- **不要为 `bump` 加第二个 cron 来「重试」**：schedule 的同组 concurrency 不取消旧 run，第二次
  schedule 可能和第一次排队/执行重叠，造成重复 PR 或 branch 冲突；更干净的是同一 run 内的自动重跑，
  或维持现在 bump 在 Intel 的可用性。
- **控制账户级 macOS 并发**：Free/Pro/Team 整个组织只有 5 个并发 macOS job，且与 larger 共享。
  当前 `validate` 已按 `workflow + ref` 设置 `cancel-in-progress: true`，但多个 tap/多个 PR 同时
  跑仍可能接近上限。如果后续出现「非容量注解、只是排队久」的情况，优先收敛 macOS job 数量
  （例如把 x64/arm64 任务合并到同一 runner，或把非 macOS 步骤留在 ubuntu），而不是加大超时。
- **不要改 `timeout-minutes` 来应对排队**：它不影响 acquisition 窗口（staff 与多个 PR 已验证），
  当前 `bump` 60 分钟、`validate` 30 分钟只对运行阶段有意义。
- **观察官方扩容**：2027 年 1–2 月计划增加 Mac 容量，届时重新评估 `validate` 是否还需要自动重跑；
  自动重跑本身成本低、风险可控，保留也无害。若未来需要更高可用性且组织是 Team/Enterprise，可评估
  付费 larger macOS runners（官方称其压力较小），但注意 macOS 并发上限仍共享，且 larger 仅
  Team/Enterprise 可用。
- **本仓库已有的局部重跑逻辑**：`actions/bump/scripts/bump-common.sh` 的
  `bump_existing_pr_state` 在每日 bump 发现已有 PR 的 validate 失败且 `steps=0` 时会
  `gh run rerun`；这只能覆盖「bump 当天发现」的已有 PR，覆盖不了社区 PR 的即时红色检查，不能替代
  上面的 `workflow_run` 自动重跑。

## 未确认事项

- `after multiple attempts` 的内部算法：重试次数、间隔、15 分钟阈值的确切实现。开源
  `actions/runner` 中不存在这句话；官方文档没有定义，只有 staff 的
  「15 分钟自动取消 / Azure 45 分钟」表述。
- `GITHUB_TOKEN` 调 `gh run rerun` 之后，新的 attempt 完成时是否触发 `workflow_run`：官方文档只
  笼统说 `GITHUB_TOKEN` 触发的事件不创建新 workflow run；EKGF PR 把它列为 uncertain。链式重跑
  前需要用 PAT/GitHub App 或实验确认。
- `macos-26-intel` 的实际失败率：本次检索没有找到公开报告，但这只表示「未观察到」，并且 Intel 池
  容量本身没有公开数据/API；`macos-15-intel` 的 20 秒成功只是我们的一次观测。
- 2026-11 的容量骤降是否直接由 `macos-14` 退役 + 用户迁移到 15/26 造成：时间线吻合，社区有人
  猜测，GitHub 未正式归因。
- 账户或仓库属性（fork、公开/私有、付费计划）是否影响分配概率：社区有人怀疑 public fork 更容易
  失败（`#15291` 中 `kleisauke`），也有上游仓库报告失败；没有官方确认。2026-11-20 的 staff 回复
  没有回答账户级调度条件的问题。
- `schedule` 具体时段与 macOS 分配成功率的关系：只有社区经验（美国工作时间更差）与文档的「避开
  整点」建议，没有按小时的公开数据；本仓库 02:00 UTC（美东 21:00 / 美西 18:00）是否更优未验证。
- 2027 年 1 月扩容的执行情况与 1–2 月「大致恢复」的时间表：官方自己加了 "plans are only plans
  until they happen"。

## 参考来源

### 一手来源

- GitHub Docs
  - Actions limits（macOS 并发 5/50、与 larger 共享、re-run 50 次、执行 6 小时、35 天、self-hosted 排队 24 小时）：
    https://docs.github.com/en/actions/reference/limits
  - GitHub-hosted runners reference（标签表、高需求提示、arm64 macOS 限制）：
    https://docs.github.com/en/actions/reference/runners/github-hosted-runners
  - Self-hosted runners reference（24 小时排队超时）：
    https://docs.github.com/en/actions/reference/runners/self-hosted-runners
  - Choosing the runner for a job（`runs-on` 数组是 AND）：
    https://docs.github.com/en/actions/how-tos/write-workflows/choose-where-workflows-run/choose-the-runner-for-a-job
  - Events that trigger workflows（`schedule` 延迟/丢弃建议避开整点）：
    https://docs.github.com/en/actions/reference/events-that-trigger-workflows#schedule
  - Troubleshooting workflows（scheduled workflow 延迟）：
    https://docs.github.com/en/actions/how-tos/troubleshoot-workflows
  - Triggering a workflow（`GITHUB_TOKEN` 触发的事件不创建新 run）：
    https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/trigger-a-workflow
  - Larger runners reference：
    https://docs.github.com/en/actions/reference/runners/larger-runners

- GitHub Changelog / Blog
  - 2026-10-28 GitHub Actions adds multi-cloud compute to improve reliability：
    https://github.blog/changelog/2026-10-28-github-actions-adds-multi-cloud-compute-to-improve-reliability/
  - 2026-10-01 GitHub Actions: macOS 14 runner image retirement：
    https://github.blog/changelog/2026-10-01-github-actions-macos-14-runner-image-retirement/
  - 2026-05-14 GitHub Actions: Upcoming image migrations（`macos-latest` → macOS 26）：
    https://github.blog/changelog/2026-05-14-github-actions-upcoming-image-migrations/
  - 2026-02-26 macOS 26 is now generally available（`macos-26-intel` 等标签）：
    https://github.blog/changelog/2026-02-26-macos-26-is-now-generally-available-for-github-hosted-runners/
  - 2026-06-25 More control over your GitHub-hosted runners（macOS runner groups）：
    https://github.blog/changelog/2026-06-25-more-control-over-your-github-hosted-runners/

- actions/runner-images / actions/runner 仓库（一手 issue，含官方 contributor 回复）
  - actions/runner#4833（2026-11-02，open）：
    https://github.com/actions/runner/issues/4833
  - actions/runner-images#15291（2026-11-10，open；staff 回复 2026-11-12、2026-11-20）：
    https://github.com/actions/runner-images/issues/15291
  - actions/runner-images#11881（2025-03-25，closed，早期同类报告）：
    https://github.com/actions/runner-images/issues/11881
  - actions/runner-images#13045（2025-09-19，`macos-15-intel` 引入）：
    https://github.com/actions/runner-images/issues/13045
  - actions/runner-images#13739（2026-02-26，macOS 26 GA，`macos-26-intel`）：
    https://github.com/actions/runner-images/issues/13739
  - actions/runner-images#14167（2026-05-27，`macos-latest` 迁移到 macOS 26）：
    https://github.com/actions/runner-images/issues/14167
  - actions/runner-images#15456（2026-12-03，macOS 15 弃用 2027-08-02 / 退役 2027-11-29）：
    https://github.com/actions/runner-images/issues/15456
  - actions/runner-images README（标签映射，2026-12-25 抓取）：
    https://github.com/actions/runner-images
  - actions/runner 源码（`main` `55f52e5`，未检索到该注解）：
    https://github.com/actions/runner

- GitHub Community Discussions
  - #211885（2026-11-02，answered 2026-12-13，`nebuk89` 答复）：
    https://github.com/orgs/community/discussions/211885#discussioncomment-20363545
  - #215182（2026-12-09，按 label 展示 hosted runner 可用性的 feature request）：
    https://github.com/orgs/community/discussions/215182
  - #20019（self-hosted 自动 fallback 的 feature request）：
    https://github.com/orgs/community/discussions/20019

- GitHub Status
  - 历史 incident API（本次核对 2026-10-30 至 2026-12-25，无 macOS 容量专项 incident）：
    https://www.githubstatus.com/api/v2/incidents.json
  - 公开历史页：https://www.githubstatus.com/history

- 其他仓库中的一手复现与实现（issue / PR / workflow 文件）
  - 自动重跑实现：
    https://github.com/autotrace/autotrace/pull/521 ，
    https://github.com/EKGF/grapharch/pull/149 ，
    https://github.com/NormB/sipnab/blob/main/.github/workflows/rerun-not-acquired.yml ，
    https://github.com/cesiumlang/zfls/issues/200 ，
    https://github.com/Hub-Tansky/RoboViolence2/blob/main/docs/decisions/0041-macos-ci-runner-not-acquired-retry.md ，
    https://github.com/parsanol/parsanol-ruby/issues/741 ，
    https://github.com/ZirekHQ/dengjen/pull/641 ，
    https://github.com/erallm/erallm/pull/23 ，
    https://github.com/kmoneil/zigvet/pull/355
  - 影响与规避：
    https://github.com/LoopKit/LoopWorkspace/pull/628 （US 工作时间、无 runner 说明），
    https://github.com/FreeTubeApp/FreeTube/pull/10283 （x64+arm64 合到同一 runner），
    https://github.com/wf-group/wfview/issues/189 （`macos-15-intel` 并发与 5 次失败），
    https://github.com/microsoft/aspire/issues/15615 （2026-03 macOS 排队），
    https://github.com/uutils/coreutils/issues/15105 （2026-10 排队），
    https://github.com/diffplug/dormouse/issues/2415 （2026-12 `macos-latest` 反复 0 step），
    https://github.com/kollaborai/homebrew-tap/issues/12 （另一个 Homebrew tap 的同类报告）

### 二手来源（仅作辅助，未作为结论依据）

- DEV Community, "macOS jobs stuck behind capacity constraints on GitHub Actions: what the notice
  means and what you can do" (2026-12-09)：
  https://dev.to/sachinwarp/macos-jobs-stuck-behind-capacity-constraints-on-github-actions-what-the-notice-means-and-what-4f9f
- Hacker News, "Tell HN: GitHub's hosted macOS runners are out of capacity" (2026-12-11，镜像页)：
  https://www.hacker-news.news/post/50851154
- WarpBuild, "Why Are My macOS GitHub Actions Jobs Queued for Capacity Constraints?"：
  https://www.warpbuild.com/answers/why-are-macos-github-actions-jobs-queued-for-capacity
