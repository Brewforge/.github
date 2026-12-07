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
| `.github/workflows/tap-bump.yml` | `schedule / Bump` | `actions/tap-setup`, `actions/bump` |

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
| `offline-audit` | `""` | Entries whose upstream is mainland-China-only; they get the offline audit because no hosted runner can reach them. |
| `style-whole-tap` | `true` | `brew style` over the whole tap. A tap whose tree still carries offenses sets this false and styles only the touched entries, until a cleanup pass makes the tree pass. `readall` and the tap-wide audit run either way. |
| `install-and-test` | `false` | Install every touched entry whose download metadata moved, plus `brew test` for formulae. |

| Input | Default | Meaning |
| --- | --- | --- |
| `tap` | — | Required. Tap name as brew sees it, `brewforge/chinese`. |
| `assignee` | `Oscaner` | Who newly opened failure issues are assigned to. |
| `label` | `bump失败` | Label marking the tracking issues. |
| `manual-bump` | `""` | Entries bumped by hand. `brew bump-*-pr` can only rewrite a stanza it finds by name, so a formula whose urls live in `on_macos` / `on_linux` blocks fails with `Could not find 'url' stanza!` — and one that could rewrite them would still leave the other platforms behind. These entries are livechecked as usual, so a new version stays visible, but no pull request is opened and no failure issue is filed. |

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
    uses: Brewforge/.github/.github/workflows/tap-bump.yml@v1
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
