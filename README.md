# Brewforge CI

Reusable workflows and composite actions shared by the Brewforge taps:
`homebrew-chinese`, `homebrew-more`, `homebrew-extras`.

The taps keep only a caller that names the triggers; everything that decides
what a check does lives here, so fixing a bug in the bump scripts or the merge
logic is one change instead of three.

## What a tap calls

| Reusable workflow | Job check name | Composite action behind it |
| --- | --- | --- |
| `.github/workflows/tap-validate.yml` | `validate / Validate` | `actions/tap-setup` |
| `.github/workflows/tap-automerge.yml` | `automerge / Auto merge PRs` | `actions/automerge` |
| `.github/workflows/tap-bump.yml` | `schedule / Bump` | `actions/tap-setup`, `actions/bump` |

Two things to know about the reference:

- `uses:` refers to another repository, so it must be a full
  `Brewforge/.github/...@main` reference. Nothing here can be addressed as
  `./actions/...` from a reusable workflow: relative paths resolve against the
  **caller's** checkout, not against this repository.
- The scripts sit inside the composite actions and are addressed with
  `${{ github.action_path }}`, so the code that runs and the ref the caller pins
  (`@main`) are the same thing, with no second checkout to keep in sync.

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
    uses: Brewforge/.github/.github/workflows/tap-validate.yml@main
    with:
      tap: brewforge/chinese
    secrets: inherit
```

`tap-validate` runs, in order: tap-wide `brew readall` / offline `brew audit`;
`brew style` over the whole tap (or only the touched entries, see
`style-whole-tap`); the online audit over the entries the pull request touched;
`brew fetch` for every touched entry; optionally install + `brew test`.

| Input | Default | Meaning |
| --- | --- | --- |
| `tap` | — | Required. Tap name as brew sees it, `brewforge/chinese`. |
| `strict` | `false` | Audit changed entries with `--strict`. |
| `offline-audit` | `""` | Entries whose upstream is mainland-China-only; they get the offline audit because no hosted runner can reach them. |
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
    uses: Brewforge/.github/.github/workflows/tap-automerge.yml@main
    secrets: inherit
```

Merges only `CLEAN` / `HAS_HOOKS` / `UNSTABLE` pull requests authored by
`allowed-authors`, re-reads the merge state right before each merge, updates a
`BEHIND` branch instead of giving up on it, and passes `--match-head-commit`.
The `workflow_run` trigger is what makes a merge happen when validation finishes
instead of whenever GitHub feels like running the cron.

## Caller: daily bump

```yaml
name: schedule

on:
  schedule:
    - cron: "0 6 * * *"
  workflow_dispatch:

concurrency:
  group: ${{ github.head_ref || github.ref_name }}

permissions:
  contents: write
  issues: write
  pull-requests: write

jobs:
  bump:
    uses: Brewforge/.github/.github/workflows/tap-bump.yml@main
    with:
      tap: brewforge/chinese
    secrets: inherit
```

Both kinds run every time — casks, then formulae — and each one no-ops on a tap
that has no entries of that kind. One failing entry does not stop the rest: it
is recorded, the run keeps going, and the job fails at the end with a summary
table.

`actions/bump/scripts/bump-common.sh` holds the shared body:

- a failed `brew bump-*-pr` is recorded and the remaining entries keep going;
- `brew livecheck` failures are retried twice first, because one request with a
  15s cap cannot be told apart from a broken entry;
- an entry that cannot be bumped gets one open `bump失败` issue, assigned to
  `assignee`, closed automatically once livecheck resolves again (including the
  `skip` case, which is a decision, not a flake).

## Secrets

All three workflows take the bot's `HOMEBREW_GITHUB_API_TOKEN` through
`secrets: inherit` (declare it as a repository secret in each tap). Automerge and
bump fall back to the job's own token when it is missing, which is enough for
merging but cannot push bump branches as the bot.

## Changing this

- Pin callers to `@main` while the three taps are being unified; switch to a tag
  (`@v1`) when a change here should not reach the taps immediately.
- Every change here runs in three repositories at once. A pull request that
  touches `tap-validate.yml` should be tried on one tap before the others pick
  it up, which is what the pin is for.
- `actionlint` and `shellcheck` are the local checks:

  ```bash
  actionlint .github/workflows/*.yml
  shellcheck -x actions/*/scripts/*.sh
  ```
