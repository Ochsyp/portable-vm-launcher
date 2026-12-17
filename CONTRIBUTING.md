# Contributing

portable-vm-launcher starts a VM from a USB stick in VMware Workstation or VirtualBox, and one
maintainer runs it. It follows the repository standard (`.github/standard/README.md`).

<!-- standard:begin workflow -->
## Workflow

Every change reaches `main` through a pull request that the maintainer reviews and merges. This
holds for the maintainer too.

1. Branch from an up-to-date `main`: `phase/<n>-<slug>` for a phase of the plan, or `fix/`,
   `feat/`, `docs/` or `chore/` plus a short slug.
2. Write commit messages and the pull request title as Conventional Commits (`feat:`, `fix:`,
   `docs:`, `chore:`, `ci:`, `test:`, `refactor:`).
3. Add a line under `## [Unreleased]` in `CHANGELOG.md`. Three kinds of pull request add none
   there:

   | Pull request | Where its change is listed |
   |---|---|
   | a release, `chore/release-X.Y.Z` | it moves the lines into the new version |
   | the fix of a draft release, `fix/release-X.Y.Z-<slug>` | its line goes into that version's section |
   | a Dependabot update | the next release pull request sums it up |

4. Run the checks in Checks below, and fix what they find.
5. Push the branch and open a pull request against `main`. Before every `gh pr create` and
   `gh pr edit`, run `.github/standard/bin/pr-text` on the title and the body. It refuses
   denylist terms and rule pack hits, and never prints them.
6. Start the next phase only after the pull request is merged.

One pull request holds one change.

The maintainer works on this repository only on a machine with the maintainer's git
configuration, never in a hosted environment such as a codespace or a cloud workspace. Guard rails
below says what that configuration does, and what any other clone of this repository needs, such
as one made from a local path.

An outside contributor's pull request is reviewed in the browser and through CI. Hooks run from
the checked-out tree with the maintainer's credentials, even during a fetch, so:

- never check out a fork's pull request branch in a clone with the hooks on;
- clone a fork only with `git clone <fork URL>` or `gh repo clone <fork> <folder> --no-upstream`,
  into a scratch folder, and never add a remote for this repository there.
<!-- standard:end workflow -->

<!-- standard:begin guard-rails -->
## Guard rails

GitHub's ruleset on `main` blocks direct pushes, force pushes and its deletion, and the merge
of a pull request whose `all-passed` or `scan` check failed.

The hooks in `.githooks/` guard every commit and push. They refuse:

- **`pre-commit`**, and `pre-merge-commit` for a merge:
  - a commit while `main` or `master` is checked out;
  - a changed copy of the standard, or a staged file above `MAX_BLOB_KB`;
  - staged content, path names, author or committer that hold a denylist term or a rule pack hit.
- **`commit-msg`:** such a term or hit in the message.
- **`pre-push`:**
  - a push to `main` or `master`;
  - every tag push except a `v*` tag under `RELEASE_KIND=legacy`;
  - a branch or tag name with a term or hit;
  - a term or hit in what the pushed commits bring in, which covers rebase, cherry-pick and `am`
    too;
  - a line that the branch adds to `CHANGELOG.md` in a form CI would refuse. A branch without its
    line still goes through, and CI asks for it;
  - under `DOC_CHECK=fail`, a `doc-check` finding that the pushed branch brings;
  - what this repository's own `ci/pre-push` refuses, where there is one.

Two sources say what is private:

- **The denylists** hold names that must never be committed. They never leave the maintainer's
  machine.
- **The rule packs** in `.githooks/rules/` hold patterns: private addresses, local host names,
  MAC addresses, home paths and e-mail addresses. Disk and VM identifiers count where the config
  turns on their packs.

A refusal names the file, the line and the kind of finding, never the value.

The maintainer's git configuration turns the hooks on and loads the denylists for every clone of
this repository's GitHub URL. In any other clone of this repository, such as one made from a
local path, the hooks are off. Turn them on once, right after cloning:

```sh
git config core.hooksPath .githooks
```

Without the maintainer's configuration they may find no denylist; then they say so and run only
the rule packs. Never use `--no-verify`.
<!-- standard:end guard-rails -->

<!-- standard:begin standard -->
## The repository standard

Some files here are copies from repo-standard, the standard that these repositories share:

- the files that `.github/standard/MANIFEST` lists;
- each block between `standard:begin` and `standard:end` markers, such as this one.

Never edit them here. A change to them takes this way:

```mermaid
flowchart LR
  A["Change merged<br>in repo-standard"] --> B["Release vX.Y.Z<br>published"]
  B --> C["Sync: a pull request<br>from chore/standard-X.Y.Z"]
  C --> D["CI checks the copies<br>against the MANIFEST"]
  D --> E["Maintainer reviews<br>and merges"]
```

1. The change is merged in repo-standard, which publishes it in a release `vX.Y.Z`.
2. The maintainer makes a branch `chore/standard-X.Y.Z` from an up-to-date `main`. A sync writes
   that release's copies and blocks into it, for one pull request.
3. CI fails when a copy or block differs from the MANIFEST, or changes on a branch other than
   `chore/standard-*`.
4. The maintainer reviews and merges the pull request.

Some changes need a branch of their own kind:

| A pull request that | comes from |
|---|---|
| switches `VISIBILITY` or `SEAL`, or moves off `RELEASE_KIND=legacy` | a `chore/standard-*` branch, since it changes blocks or copies |
| loosens a check by rule 10 in `.github/standard/README.md`, such as a switch to `RELEASE_KIND=legacy` | a `chore/privacy-*` branch, in a pull request of its own |

When a private repository goes public, it does so in this order:

1. A pull request sets `VISIBILITY=public`, and a sync writes the public block texts into it.
2. The maintainer switches the repository to public on GitHub, and turns on the security settings
   and the ruleset that those texts promise.
3. A new commit on that branch reruns its checks. A rerun from the Actions page keeps the old
   private flag.
4. That pull request merges before anything else. Until it does, `main` says private while GitHub
   says public, and both CI on `main` and the maintainer's audit fail.
<!-- standard:end standard -->

## Checks

Run these from the top of a clone before every push, one at a time. Stop at the first that fails,
and fix it before the next one.

1. The tests in Windows PowerShell 5.1:

   ```text
   powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-checks.ps1
   ```

2. The tests in PowerShell 7:

   ```text
   pwsh -NoProfile -File .\tests\run-checks.ps1
   ```

3. The privacy scan of the tracked files:

   ```text
   sh .githooks/privacy-scan --tracked
   ```

4. The standard's own check:

   ```text
   sh .github/standard/bin/standard-check --local
   ```

- `tests\run-checks.ps1` runs PSScriptAnalyzer and the Pester tests with the versions that
  `.github/standard/bin/install-tools` pins.
- In PowerShell 7 on Windows it uses the pinned modules that are installed for Windows PowerShell,
  so one install serves both.
- When a pinned module is installed nowhere, it stops and prints the one `Install-Module` line
  that installs it for the current user.
- Locally a test may skip, as one does while a VM runs on the PC. CI runs every test and fails on a
  skipped one (`-FailOnSkip`).
- `bats .github/standard/tests/FILE.bats` runs a suite of the standard, one file at a time; on
  Windows in Git Bash.

CI runs the standard's checks and three stages of this repository:

| Stage | Script | What it runs |
|---|---|---|
| `lint` | `ci/lint.ps1` | the analyzer, in Windows PowerShell 5.1 on Windows |
| `test` | `ci/test.ps1` | every test, in Windows PowerShell 5.1 and in PowerShell 7 on Windows |
| `system` | `ci/system` | the tests not tagged `WindowsOnly`, in PowerShell 7 on Linux |

Some tags limit where a test runs:

- `DesktopOnly` and `CoreOnly` hold the cases of one edition of PowerShell; each edition leaves
  out the other's.
- `LoopDisk` tests reach past the mocks with test disks made from image files. They run only in
  `ci/system`, which makes the disks with `sudo` for `losetup`, `mount` and `umount` and nothing
  else. The tests refuse to run outside GitHub Actions.
- `LinuxOnly` tests read the running Linux, so they run only on Linux; in CI that is `ci/system`.

`tools\Find-PrivateData.ps1 -History` looks for the values of the real settings file and the
denylists in git's index and the whole history. Run it by hand now and then, and before a release:

```text
powershell -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Find-PrivateData.ps1 -History
```

## Test data

Never commit any of these; keep copies of a stick's files outside the repository:

- a real `settings.psd1`, `launcher.log` or `launcher-*.log`;
- a real `.vmx`, `.vbox`, `VirtualBox.xml` or descriptor;
- a `LauncherData` folder or anything from one;
- any value read from a real disk or VM.

A copy of a stick's `LauncherData\settings.psd1` in the clone is gitignored and only feeds
`tools\Find-PrivateData.ps1`.

Examples and fixtures use made-up values. The config turns on the `base`, `disk` and `vm` packs,
with no exemption and no accepted finding. So:

- synthetic values use the ranges the packs exempt: `5ca1ab1e` at the start of a UUID, `example-`,
  `*.invalid`, `192.0.2.x` and `Synthetic` disk names;
- a private-looking value in a test is built from fragments at run time;
- code, docs and messages use neutral names ("the VM", "the guest"), never the name of a real VM
  or guest system. Real names belong only in `VmDisplayName` and `GuestName` in the stick's
  settings;
- a value with no recognisable shape, such as a disk signature or such a name, belongs in the
  maintainer's denylist too (Guard rails), never in a file of the repository.

The Pester tests build the stick's files in TestDrive and mock the module's `Invoke-Pvm*` adapters.
`tests\run-checks.ps1` sets `PVM_TEST=1`, so an adapter that a test did not mock throws instead of
reading the PC.

## Tests on the stick

A pull request that changes the launcher is checked on the stick before it is merged. Behaviour
that needs a real raw disk is tried on scratch VMs and a VHDX test disk first, and on the stick
only after that. The first part of each stick check is `tools\Compare-StickDryRun.ps1`, which
deploys the clone between two dry runs and compares them. [docs/stick-tests.md](docs/stick-tests.md)
gives the order, the rules and how to read the result.

<!-- standard:begin releasing -->
## Releasing

GitHub Actions builds each release, and only the maintainer publishes it, in the browser.

```mermaid
flowchart TD
  A["Pull request chore/release-X.Y.Z<br>with release-prepare's changes"] --> B["Maintainer reviews<br>and squash-merges it"]
  B --> C["release workflow: checks, build,<br>draft release vX.Y.Z"]
  C --> D{"Is the draft right?"}
  D -->|no| E["Fix pull request<br>fix/release-X.Y.Z-slug, rerun"]
  E --> C
  D -->|yes| F["Maintainer publishes it;<br>GitHub creates the tag"]
  F --> G["verify job checks<br>the published release"]
```

1. On a branch `chore/release-X.Y.Z` from an up-to-date `main`, run
   `.github/standard/bin/release-prepare X.Y.Z`. It writes `VERSION`, the `VERSION_COPY` files
   and the `CHANGELOG.md` section with its links. It prints the pull request's body, which names
   the dependency updates since the last release. Commit, push and open the pull request with
   that body. CI checks the version, the date and the links.

   For a zip, tar or stack release, the dry run of the `release` workflow builds it twice and
   compares the builds. It runs on every pull request that touches the release files:
   `VERSION`, `.gitattributes`, the config, the `release` and `image` workflows,
   `.github/standard/bin/release-*`, the `lib.bash` and `conf` they use, or `ci/release-*`.
2. The maintainer reviews and squash-merges it. The push to `main` that changes `VERSION` runs
   the `release` workflow on that commit:
   - the checks of `ci`;
   - the build;
   - an attestation, in a public repository;
   - a draft release `vX.Y.Z` of that commit.
3. The maintainer checks the draft: notes, assets, target commit, image digest. For a zip, tar or
   stack release, `gh release download` puts the draft's assets into a folder `DIR`. Then
   `.github/standard/bin/release-build --compare DIR`, run at the target commit, compares them
   with a local build, file by file. Then the maintainer clicks **Publish release**, and GitHub
   creates the tag and the immutable release. The `verify` job then checks the published release,
   and the maintainer looks for it to pass.
4. To fix a draft, merge a pull request from `fix/release-X.Y.Z-<slug>`; its `CHANGELOG.md` line
   goes into `## [X.Y.Z]`. Then run the `release` workflow on `main` (Actions, release, Run
   workflow). Merge nothing else until the draft is published: CI says so on every pull request
   while a release waits.
5. Never delete a published release. Tick **Set as a pre-release** on a bad one instead, so that
   clients and updaters ignore it, and ship X.Y.Z+1. For a container image, the tick also moves
   `latest` back.

No one creates a release tag by hand, and no script or automation publishes a release, or edits
or deletes a published one.
<!-- standard:end releasing -->

## Release contract

A release `vX.Y.Z` holds `SHA256SUMS` and the standard's generic archive,
`portable-vm-launcher-X.Y.Z.zip`. The archive is the tree at the tag in a folder
`portable-vm-launcher-X.Y.Z/`, with the release manifest `portable-vm-launcher-release.json` added:
name, version, tag and commit.

| The zip | Files |
|---|---|
| holds | the launcher (`src/`, `Start VM.cmd`, `Start VM.desktop`), the other tools, the example settings and the documents |
| leaves out, as the standard's development files | `.github/`, `.githooks/`, `ci/`, `tests/`, `CONTRIBUTING.md`, `docs/writing.md`, and the editor and git files |
| leaves out, as this repository's clone-only files | `PSScriptAnalyzerSettings.psd1`, `docs/stick-tests.md`, `tools\Compare-StickDryRun.ps1` and `tools\Find-PrivateData.ps1` |

`.gitattributes` marks the left-out files `export-ignore`. `ci/release-check` fails the build when
the zip:

- lacks one of the files it must hold;
- holds a file that works only in a clone;
- has a `VERSION` other than the release's;
- holds a tool that does not run from it.

For the last point it unpacks the zip into an empty folder and runs the tools there in pwsh. Each
must load its files and stop at a `-Target` folder that does not exist. A user tool may load only
files the zip holds; what the stick tools share is in `tools\StickTools.ps1`. `tests\Repo.Tests.ps1`
runs the same calls on the files the zip would hold, in each pull request.

What a deploy writes into the stick's `Launcher\VERSION` is in
[The deploy](docs/install-and-update.md#the-deploy).
