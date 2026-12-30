# Brewforge CI

Reusable workflows and composite actions shared by the Brewforge taps:
`homebrew-chinese`, `homebrew-more`, `homebrew-extras`.

What the taps accept — and how a package request is decided — is
[CASK-POLICY.md](CASK-POLICY.md). It applies to all three taps.

The taps keep only a caller that names the triggers; everything that decides
what a check does lives here, so fixing a bug in the bump scripts or the merge
logic is one change instead of three.

## What a tap calls

| Reusable workflow | Job check name | Composite action behind it |
| --- | --- | --- |
| `.github/workflows/tap-validate.yml` | `validate / Validate` | `actions/tap-setup`, `actions/detect-changes` |
| `.github/workflows/tap-automerge.yml` | `automerge / Auto merge PRs` | `actions/automerge` |
| `.github/workflows/tap-bump.yml` | `schedule / prepare`, `discover-linux`, `discover-macos`, `merge`, `publish`, `issues` | `actions/tap-setup`, `actions/bump` (`list`, `discover`, `merge`, `publish`, `issue`) |
| `.github/workflows/tap-rerun-unacquired.yml` | `rerun-unacquired / Re-run runs that never got a runner` | — |

Two things to know about the reference:

- `uses:` refers to another repository, so it must be a full
  `Brewforge/.github/...@v1` reference. Nothing here can be addressed as
  `./actions/...` from a reusable workflow: relative paths resolve against the
  **caller's** checkout, not against this repository.
- The scripts sit inside the composite actions and are addressed with
  `${{ github.action_path }}`, so the code that runs and the ref the caller pins
  (`@v1`) are the same thing, with no second checkout to keep in sync.

## Caller: validation

```yaml
name: validate

on:
  pull_request:
  workflow_dispatch:

concurrency:
  group: ${{ github.workflow }}-${{ github.head_ref || github.ref_name }}
  cancel-in-progress: true

permissions:
  contents: read

jobs:
  validate:
    uses: Brewforge/.github/.github/workflows/tap-validate.yml@v1
    with:
      tap: brewforge/chinese
    secrets: inherit
```

`tap-validate` runs, in order: `actions/detect-changes` over the diff;
tap-wide `brew readall` / offline `brew audit`;
`brew style` over the whole tap (or only the touched entries, see
`style-whole-tap`); the online audit over the entries the pull request touched;
`brew fetch` for every touched entry; optionally install + `brew test`.

| Input | Default | Meaning |
| --- | --- | --- |
| `tap` | — | Required. Tap name as brew sees it, `brewforge/chinese`. |
| `strict` | `false` | Audit changed entries with `--strict`. |
| `offline-audit` | `""` | Entries whose upstream is not reachable from a hosted runner; they get the offline audit and their download check is skipped too (a fetch that cannot finish would only eat the job timeout). |
| `style-whole-tap` | `true` | `brew style` over the whole tap. A tap whose tree still carries offenses sets this false and styles only the touched entries, until a cleanup pass makes the tree pass. `readall` and the tap-wide audit run either way. |
| `install-and-test` | `false` | Install every touched entry whose download metadata moved, plus `brew test` for formulae. |

## Caller: automerge

```yaml
name: automerge

on:
  schedule:
    - cron: "0 6 * * *"
  workflow_run:
    workflows: ["validate"]
    types: [completed]
  workflow_dispatch:

concurrency:
  group: ${{ github.workflow }}
  cancel-in-progress: false

permissions:
  contents: write
  pull-requests: write

jobs:
  auto-merge-prs:
    uses: Brewforge/.github/.github/workflows/tap-automerge.yml@v1
    secrets: inherit
```

Merges only `CLEAN` / `HAS_HOOKS` / `UNSTABLE` pull requests authored by
`allowed-authors`, re-reads the merge state right before each merge, updates a
`BEHIND` branch instead of giving up on it, and passes `--match-head-commit`.
The `workflow_run` trigger is what makes a merge happen when validation finishes
instead of whenever GitHub feels like running the cron.

## Caller: scheduled bump

```yaml
name: schedule

on:
  schedule:
    - cron: "17 2,5,8,11,14,17,20,23 * * *"
  workflow_dispatch:

concurrency:
  group: ${{ github.head_ref || github.ref_name }}

permissions:
  contents: write
  issues: write
  pull-requests: write

jobs:
  bump:
    uses: Brewforge/.github/.github/workflows/tap-bump.yml@v1
    with:
      tap: brewforge/chinese
      assignee: Oscaner
      label: bump失败
      offline-audit: cajviewer capcut-cn flowus lceda-pro
    secrets: inherit
```

The caller runs every 3 hours and keeps the UTC 02 round, which lands after the
mainland mirrors' daily sync. The minute differs per tap (17 for Chinese, 27
for extras, 37 for more) and stays off the hour, where GitHub queues or drops
scheduled runs under load.

| Input | Default | Meaning |
| --- | --- | --- |
| `tap` | — | Required. Tap name as brew sees it, `brewforge/chinese`. |
| `assignee` | `Oscaner` | Who newly opened tracking issues are assigned to. |
| `label` | `bump失败` | Label marking the tracking issues. |
| `offline-audit` | `""` | Same list as the validate caller's `offline-audit`: entries whose upstream a hosted runner cannot reach. They take the `brew bump-cask-pr --no-audit` bypass. |

The shared workflow runs one pipeline per tap:

- `prepare` lists the tap's casks and formulae and splits casks by livecheck
  strategy. Casks whose livecheck declares `strategy :extract_plist` need a
  macOS host and go on the macOS leg; every other cask and every formula runs
  on Linux. The `extract_plist` split is decided by the shared bump action
  scanning each cask's `livecheck` block (`actions/bump/scripts/list-entries.sh`),
  not by a handwritten list — do not maintain an exception list by hand.
- `discover-linux` and `discover-macos` run `brew livecheck` over their leg's
  entries and bump each outdated entry, recording a proposal, a cooldown, a
  throttle or a failure per entry. An entry whose livecheck reports
  `status: error` is retried once before it counts as a failure — a hosted
  runner's cross-border connect timeout is transient (the same entry is ok on
  the next run). Each leg skips when its list is empty. The
  macOS leg runs on `macos-26-intel`: GitHub's hosted macOS arm64 pool is the
  capacity-constrained one, and `extract_plist` only needs a macOS host, not
  arm64. Intel is not immune, which is why the runner watchdog below watches
  this workflow too.
- `merge` combines the leg artifacts into `bumps.json`, the discovery status
  and the publish matrix entries.
- `publish` runs one matrix job per proposal, each opening its pull request;
  one failing entry does not stop the rest.
- `issues` always runs after discovery and publish and reconciles the
  `bump失败` tracking issues from whatever artifacts exist: an entry that fails
  keeps one open issue assigned to `assignee` with label `label`, closed
  automatically once livecheck resolves again (including the `skip` case,
  which is a decision, not a flake).

## Caller: runner watchdog

GitHub's hosted macOS arm64 capacity shortage fails a job after ~15 minutes
without executing a single step (`The job was not acquired by Runner of type
hosted even after multiple attempts`). Nothing inside the run can retry that:
no step ever ran, and an event triggered by `GITHUB_TOKEN` does not create a new
`workflow_run`. So the caller schedules a watchdog tick and the shared workflow
decides what to re-run.

```yaml
name: rerun-unacquired

on:
  schedule:
    - cron: "7,27,47 * * * *"
  workflow_dispatch:

concurrency:
  group: ${{ github.workflow }}
  cancel-in-progress: false

permissions:
  actions: write
  checks: read
  contents: read

jobs:
  rerun:
    uses: Brewforge/.github/.github/workflows/tap-rerun-unacquired.yml@v1
    with:
      workflows: validate schedule
```

A run is re-run only when **every** unsuccessful job in it has zero steps,
`runner_id: 0` and the scheduler's annotation; a job that actually executed
steps failed on its own merits and is left alone. `max-attempts` (default 3,
the original run counting as attempt 1) and `lookback-hours` (default 6) bound
how much it can do. The cron is off the hour on purpose — GitHub's `schedule`
docs say top-of-hour is the highest-load moment.

## Secrets

All three workflows take the bot's `HOMEBREW_GITHUB_API_TOKEN` through
`secrets: inherit` (declare it as a repository secret in each tap). Automerge and
bump fall back to the job's own token when it is missing, which is enough for
merging but cannot push bump branches as the bot.

## Changing this

Callers pin `@v1`, a moving major tag. Landing a change here does not reach the
taps until that tag moves, which is the point: the three taps share one
implementation, but not every commit to it.

Releasing, in order:

```bash
git tag -f -a v1 -m "v1: <what changed>" && git push -f origin v1
```

- Move the tag only after the tap a change is riskiest for has tried it, by
  pointing that one caller at `@main` for a single pull request.
- Every change here runs in three repositories at once, so a tag is a release
  decision rather than a push side effect.

`v1` is a moving major tag, so there is no version number to bump and Dependabot
has nothing to do with it: it never sees a change. That is the trade this
repository makes -- a fix lands in one place and reaches the taps together.

### Pinning one tap to one release

When a tap has to stop moving (a formula that a shared change would break, a
migration in progress), move the mutable tag aside and cut an immutable one:

```bash
git tag -a v1.2.0 -m "v1.2.0: <what changed>" && git push origin v1.2.0
git tag -f -a v1 -m "v1: <what changed>" && git push -f origin v1
```

Then point that caller at `@v1.2.0` instead of `@v1`. Dependabot's
`github-actions` ecosystem updates `owner/repo/path@ref` references, so the pin
becomes a normal dependency: it proposes `@v1.3.0` when that tag exists, the
tap's own `validate` runs on it, and the bump is a reviewed pull request instead
of a silent rollout. Note that Dependabot cannot read another repository's
configuration -- it lives in each tap and only ever edits that tap's files.
