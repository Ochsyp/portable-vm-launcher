# Security policy

portable-vm-launcher has a single maintainer. It runs from a USB stick and starts a VM on the
stick's raw disk. On Windows it runs with administrator rights. On Linux it runs as the user, and
asks for the administrator password once per plug-in for access to the stick's disk.

<!-- standard:begin reporting -->
## Reporting a vulnerability

Report a vulnerability through GitHub's private vulnerability reporting: the **Security** tab,
then **Report a vulnerability**. Do not open a public issue.
<!-- standard:end reporting -->

Never paste a real `settings.psd1`, `launcher.log`, `launcher-*.log`, `.vmx`, `.vbox` or
`VirtualBox.xml` into issues or pull requests: they identify one stick and the PCs it was used on.

## Trust model

- **The stick must be trusted and under your physical control.** The launcher runs from it as
  administrator on Windows, and on Linux as the user who gives it the administrator password. So
  whoever can write to the stick decides what runs with those rights on each PC it is plugged
  into.
- **The launcher checks no signature or hash of its own files.** Only a check stored on each PC
  could, and a later version may add one. The execution policy does not change this, since anyone
  who can change the script can change `Start VM.cmd` as well.
- **The VM gets only the configured stick.** At each start through the launcher, the VM gets only
  a disk whose MBR signature, size, 512-byte sectors and Data partition position match the
  settings. It never gets the PC's own Windows disk.
  [Checks before a start](docs/how-it-works.md#checks-before-a-start) describes these checks.
- **Keep host integration off.** Raw-disk VMs need the hypervisor to run elevated. Shared folders,
  drag and drop and shared clipboards then act on the host with administrator rights, so keep them
  off for this VM.

## Known exposure

- Write access to the stick, which the trust model describes, is accepted as an exposure.
- Any program on the PC, under any account, can create or hold the launcher's lock
  (`Global\PortableVM-Launcher`). So it can keep the launcher from starting the VM, but it cannot
  make the launcher start anything.
- The guest can write the stick's boot area, the MBR and the gap before the first partition, in
  both programs; see [Boot area](docs/how-it-works.md#boot-area).
- While the VM runs, the launcher keeps running in the background, hidden; on Windows with the
  administrator rights it was given. It needs them to point the disk file away from the stick when
  the VM ends.
  - In that time it only reads the process list and, at the end, writes that disk file and its
    copies.
  - Task Manager lists it as Windows PowerShell. Ending it there leaves the disk file pointed at
    the stick until the next start.

## Network

The launcher and its tools make no network connection. They run local programs only: VMware
Workstation, VirtualBox and its `VBoxManage`, and the system's own commands.

## Data that stays private

- `LauncherData\settings.psd1` holds the stick's disk signature, size and partition layout, the
  VM's UUID and the names of the VM and the guest.
- `LauncherData\logs\launcher.log`, and the `launcher-<date>-<time>.log` files it moves aside, also
  hold disk numbers, install paths, process IDs, error details with paths, and times of use.
- `LauncherData\backups` holds copies of VM files.
- All of `LauncherData` is gitignored. Only `examples\settings.example.psd1`, with placeholders, is
  committed.
- The launcher reads the settings as data: it parses the file and accepts only plain values, so
  nothing in it runs.
- The VM folders hold UUIDs, MAC addresses and host details, and stay on the stick.
- The stick-check tool prints and saves kinds of log lines, counts and the deploy's own lines,
  never a raw log line. A run with `-AlsoVirtualBox` keeps a copy of the settings in its run folder
  below `%LOCALAPPDATA%\PortableVM\stick-checks`, on the PC and outside the repository.
- The stick's identifying values are in the maintainer's denylist, which the hooks read: its disk
  signature and sizes, and the VMs' UUIDs and names. CONTRIBUTING's "Checks" says how to look for
  them in git's whole history.

## What the tests guard

The tests mock every read of the PC. `tests\Repo.Tests.ps1` also checks the source code itself:

| Code | May only |
|---|---|
| every source | call a Storage command that reads, and no CIM or WMI method |
| the inventory tool | call nothing that writes |
| the module | write files through its safe write or move the log aside, and delete only the copies that safe write makes |
| the deploy tool | write files through that safe write, and delete only the earlier launcher copy that [Install and update](docs/install-and-update.md) describes |
| the stick-check tool, `tools\Compare-StickDryRun.ps1` | change the stick only through the deploy tool and, with `-AlsoVirtualBox`, the safe write of the settings |
| the read-only check, `tools\Test-StickState.ps1` | read: it writes, moves, deletes and starts nothing |

The stick-check tool writes its own files only below its output folder on the PC.

<!-- standard:begin automated-checks -->
## Automated checks

- **Secret scan.** The `secret-scan` workflow runs gitleaks and this repository's rule packs over
  the commits of each pull request and each push to `main`. It scans the whole history every
  Monday and when run by hand.
  - Gitleaks (MIT) is pinned by version and SHA-256, and always runs with its default rules.
  - Positive controls run first, so a scanner that finds nothing fails.
  - Findings are redacted.
  - GitHub's secret scanning and push protection are on as well.
  - GitHub turns the Monday run off after 60 days without activity in this repository; the
    maintainer's audit, below, reports it.
- **Hooks.** The hooks in `.githooks/` check every commit and push on the maintainer's machine.
  They check content, path names, messages, ref names and identities against the rule packs and
  a denylist that never leaves that machine.
- **Audit.** The maintainer regularly audits every repository of the standard on GitHub, and
  checks what reached it, pull request texts and release notes included.
- **CI and releases.** The `ci` workflow runs the tests and checks the standard's copies, the
  privacy rules over the tree, the version, the changelog and the pull request. The `release`
  workflow builds, attests and drafts each release, and verifies it once it is published.
- **Dependencies.** Dependabot watches the ecosystems in `.github/dependabot.yml`, with security
  updates on.

If a secret is ever committed, rotate it first, then remove it from the history.
<!-- standard:end automated-checks -->
