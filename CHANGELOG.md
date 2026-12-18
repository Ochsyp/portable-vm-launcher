# Changelog

All notable changes to this project are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).
Each version is the GitHub release `vX.Y.Z`.

## [Unreleased]

### Fixed

- The settings tool no longer stops at a stick that was started on Linux. It leaves out the
  VirtualBox home that such a start makes beside the settings' one, so `-Compare` and a new setup
  need no `-VirtualBoxHome` there.
- `-VMwareVmx`, `-VirtualBoxVbox` and `-VirtualBoxHome` take a full path below the stick folder as
  well as one from it. When the tool finds no such file or folder, it says what form the value
  takes.

### Added

- The README has a short repository layout, one line per folder. To make room, where the
  read-only check looks for the stick folder moved to the reference.

### Changed

- Repository standard 2.2.2: the copies and blocks of this release.

## [1.1.0] - 2026-12-18

Setting up and updating a stick now works from Linux alone. The deploy and the settings tool run
on Linux, and the README gives the Linux commands for its steps. When Linux opens the stick's Data
partition read-only, the launcher and the settings tool also say what to do without a Windows PC.
To get this on a stick, unpack this release and repeat the README's Set up a stick steps 2 to 5,
on Windows or on Linux. The settings stay as they are.

### Added

- The deploy runs on Linux too, so a stick can be updated without a Windows PC. It keeps its
  checks there, refuses root, and forces the stick folder onto the disk; see
  [The deploy](docs/install-and-update.md#the-deploy). `-MigrateSettings` stays on Windows.
- The settings tool runs on Linux too, so a new stick can be set up without a Windows PC. It
  refuses root and the PC's own system disk there; see [Settings](docs/reference.md#settings).

### Changed

- The README names what the launcher needs on Linux, Linux 5.15 and util-linux 2.38 among them,
  in place of "a Debian-based Linux". It gives the Linux commands for every step of Set up a stick.
- The fix for host I/O cache in the README's table of stops works on Linux too.
- A rename that the deploy makes stops at once when the new name is taken, with that cause, also on
  Linux.
- When Linux opened the stick's Data partition read-only, the launcher and the settings tool say
  what to do without a Windows PC too; see
  [A read-only Data partition](docs/reference.md#a-read-only-data-partition).

## [1.0.2] - 2026-12-17

A small release. On Linux a start now checks the stick again after the administrator password,
so a stick pulled out while the password window was open stops the start before any write. The
documents are shorter, with the details on three new pages in `docs/`. To get the fix on a stick,
update it as the README's Set up a stick says: unpack this release and repeat its steps 2 to 5
on Windows. The settings stay as they are.

### Changed

- Repository standard 2.2.1: the copies and blocks of this release.
- The README is short and in the standard's order; the details moved to three new pages in
  `docs/`: how it works, a reference, and install and update.
- The log's note on the unused `ProtectBootArea` setting no longer ends with an internal name.
  Comments, test names and the documents no longer use internal planning names, say no fact
  twice, and the check commands in CONTRIBUTING stop at the first failure.

### Removed

- `tools\Find-PrivateData.ps1`, which looked for the stick's settings values in the repository.
  The commit hook's privacy scan and its denylists cover those values, except the guest system's
  name, which is too common a word to deny.

### Fixed

- On Linux the launcher reads the stick's identity again after the administrator password. A stick
  pulled out while the password window was open stops the start before any write. If the password
  gave access to another disk by then, the message says so.

## [1.0.1] - 2026-12-11

### Changed

- README, CONTRIBUTING and SECURITY say each fact once: SECURITY points to the README for
  what a deploy deletes and to CONTRIBUTING for the history scan, and the README no longer
  repeats that Data is blanked in both programs.

### Fixed

- `tools\Test-StickState.ps1` and `tools\New-StickSettings.ps1` run from the release zip. In
  1.0.0 they stopped at once with "is not recognized", since they loaded
  `tools\Compare-StickDryRun.ps1`, which only a clone holds. Their shared read-only helpers are
  now in `tools\StickTools.ps1`, which the zip holds. A clone, the launcher and the deploy were
  not affected.
- The release build now unpacks the zip into an empty folder and runs the tools from it
  (`ci/release-check`), and a test does the same with the files the zip would hold, so a tool
  that needs a file the zip leaves out fails the checks. The README marks the two tools that only
  a clone holds and links CONTRIBUTING on GitHub, since the zip leaves it out.

## [1.0.0] - 2026-12-11

The first release. "Before" below means the launcher that sticks ran before this repository's
redesign. The README sections the entries name are those of this release; today the README and
the pages in `docs/` hold the rules in full.

### Migration

- Deploy once with `-MigrateSettings`, after a try with `-WhatIf`. It moves the settings, the log
  and the copies the old launcher kept beside the VM files into `LauncherData`, and writes the
  settings as schema 2 with every value and comment. Until then the launcher stops while
  `Launcher\settings.psd1` exists, so an old copy is not edited by mistake. ("Install or update")
- Add `suspend.disabled = "TRUE"` and `uuid.action = "keep"` to the `.vmx`. Without them a VMware
  start stops and names the line to add. With the key set, VMware refuses to suspend the VM; a VM
  suspended before still resumes, after a Yes.
- A VirtualBox guest no longer sees the Data partition: it reads as zeros, as in VMware. Before,
  `HideDataPartition = $false` showed it, so a guest that mounts it, as through an `fstab` line,
  must stop doing so.
- Start and resume the VM only through the launcher. At rest both disk files now point at no
  disk, so a start from VMware's or VirtualBox's own window finds none. ("Arm, verify, watch")
- An older launcher may refuse the new settings: change them before you go back to one.
  ("Settings")

### Added

- The start on Linux: `Start VM.desktop` beside `Start VM.cmd`, on a Debian-based Linux with
  VirtualBox 7 and PowerShell 7.4 or newer. It runs as your user and takes the same lock as on
  Windows. The first start after each plug-in asks once for the administrator password, which
  gives your user access to the stick's whole disk until the stick is unplugged or ejected, or
  the PC restarts; nothing is installed on the PC, and a dry run asks no password. ("On Linux")
  - The stick must also be of the same plug-in, by the number the kernel gives each disk it
    connects; without that number a start stops.
  - VirtualBox is used only from `/usr/lib/virtualbox` or `/opt/VirtualBox`, and only when root
    owns all of it and no one else can write to it, in the place of Windows' check of the
    signature. VMware is not used on Linux.
  - Each of these stops with its own message: a run as root; an open partition in the VM's part
    of the stick; a read-only Data part; a closed password window, or a password the system
    refused; a missing or too old program; other users' processes hidden from yours; a PC
    whose memory or the VM's cannot be read, or that a `VBoxInternal/RamSize` setting changes;
    VirtualBox's kernel driver not loaded. A start that VirtualBox refuses because another
    program uses the processor's VM feature says so.
  - An old version that could not be removed in three tries stops the run even when it goes by
    itself later, and a disarm is not done while it is there.
  - The log names no mount path, device or user name. A system other than Windows and Linux
    stops with a plain message.
- One VirtualBox VM for Windows and Linux. Linux keeps a VM list of its own, in the folder beside
  `VirtualBoxHome` with `-linux` added; a start moves the paths the other system wrote. Before any
  file of a start changes, it records which system started the VM with which main version of
  VirtualBox in `LauncherData\state\virtualbox.txt`; a record that cannot be written stops the
  start with exit code 1. A start stops before any write when:
  - the VM list names another `.vbox` for the VM, or names it more than once;
  - VirtualBox has another main version than the other system's last start had;
  - the other system saved the VM's state;
  - a bridged or host-only network adapter is missing on this PC (on Linux, `vboxnet0` and the
    like, which VirtualBox's service makes, do not count);
  - the `.vbox`, or on Linux the VM list of its own, is no UTF-8 text, or moved paths would not
    come back as written.

  An unreadable `VirtualBox.xml` is named as such. A VBoxManage that cannot tell its version stops
  nothing.
- Arm, verify, watch. At rest both disk files name a device that does not exist,
  `\\.\PortableVM-disarmed`, or `/dev/PortableVM-disarmed` after a run on Linux. A start reads the
  stick's identity once more, points the disk file of the program it starts at the stick, checks
  within 60 s that the VM runs, watches it hidden and points the file away when the VM has ended;
  a VM that VirtualBox says runs already once the file is armed is watched too. A disk file that
  is missing, cannot be read, holds a line the launcher cannot read, or is no descriptor that
  points away, such as an empty file, counts as maybe still armed: the run ends with exit code 1
  and says to start the VM only through the launcher. A disarm also replaces a disk device after
  a byte order mark or with a CR in its name. ("Arm, verify, watch")
- The VM's size at each start: CPUs and memory from the PC's, written to the `.vmx` or `.vbox`
  only when they differ, with the optional settings `VmSizing`, `VmCpus`, `VmMemoryGB`,
  `VmMaxCpus` and `VmMaxMemoryGB`. Beside the cases in the README, it also leaves the size when
  VMware's memory file at the larger size would not fit on the stick, and for a `.vbox` with
  snapshots or with IOAPIC off. Log notes name a PC that is small for the VM and little free
  memory. A start stops when the PC would keep less than 2 GB of its memory with the VM running.
  ("What it does")
- One view of the stick in both programs: the Data partition reads as zeros and the guest's
  writes there are dropped; the rest of the VM's part, the boot area included, is the guest's to
  read and write. ("What it does", "Boot area")
- Checks of the VM's own files: the launcher reads the raw-disk file and the VM's UUID from the
  `.vmx` and the `.vbox`, so `VMwareDisk`, `VirtualBoxDisk` and `VirtualBoxVmUuid` are optional
  and only checked when set. A VirtualBox start needs host I/O cache on and no bandwidth group
  for the stick's disk; a start in either program stops while Windows has mounted a partition in
  the VM's part of the stick. A missing VMware descriptor is created with the adapter type of its
  controller. ("What it does")
- `vmware.exe` and `VBoxManage.exe` run only when signed by their makers, and the launcher says
  why not otherwise. Saved states in both programs stop the start with one message that says
  which is newer. A VM that VirtualBox is busy with, reports as stuck or lists as inaccessible
  stops the start with what to do. ("What it does")
- Safe writes: every file the launcher or the deploy writes on the stick goes to `.pvm-tmp`
  first, is read back and only then takes the file's place. Two copies of each rewritten file,
  the first version and the one before the latest rewrite, below `LauncherData\backups`. After a
  cut-off write, the next start names the step that sets it right and asks, No by default, once
  for each such write; the fix deletes nothing and moves what it removes to
  `LauncherData\backups\removed`. ("What it does")
- One run at a time on a PC, through the named mutex `Global\PortableVM-Launcher`. A log in
  `LauncherData\logs`, moved aside at 1 MiB, with the launcher's version, a `Timings:` line, an
  End line with the exit code, error details, and the reason a disk file was rewritten, by kinds
  only. A `Launcher\VERSION` that cannot be read is logged as unreadable and never stops a start.
  ("Log", "Public interface")
- `VmDisplayName` and `GuestName`, which name the VM and the guest in messages; the dialog's
  title is `VmDisplayName`, or 'Portable VM' without it.
- The tools ("Settings", "Install or update", "Check the stick"):
  - `tools\Deploy-PortableVM.ps1` installs or updates the launcher, checks every copy, keeps one
    earlier launcher and puts `Start VM.desktop` on the stick, hidden on Windows. It refuses
    settings that fail the launcher's checks, and reports an error from Windows by its cause;
    `-Verbose` shows the system's message, which can name folders. When a program holds the old
    version of a replaced file, the report says that it stays beside it.
  - `tools\New-StickSettings.ps1` writes or compares the settings and can turn on VirtualBox's
    host I/O cache. `-Compare` also names a disk file or UUID in the settings that the VM's
    files contradict. It runs no program.
  - `tools\Test-StickState.ps1` checks the stick read-only on Windows and Linux.
  - `tools\Get-StickInventory.ps1` gives a first read-only look at a stick.
  - A clone also holds `tools\Compare-StickDryRun.ps1`, the first part of a pull request's stick
    check, and `tools\Find-PrivateData.ps1`.
- Releases as a zip with `SHA256SUMS`, built and attested by GitHub Actions. A deploy from the
  unpacked zip writes `v` and its `VERSION` as the launcher's version. ("Get it"; CONTRIBUTING's
  "Release contract")
- The README, `SECURITY.md` with the trust model, `CONTRIBUTING.md`, `docs\stick-tests.md` and an
  MIT licence.

### Changed

- The settings live in `LauncherData\settings.psd1`, in schema 2, and are checked before the
  launcher reads the PC: a value of the wrong type or an unknown word stops it, with one message
  that names each bad key and no value. A path setting must lie below the stick folder, without a
  drive, `.` or `..`, and refuses the characters Windows forbids, on every system; outside
  Windows, names compare in their case, which the message about a missing VM file then says. The
  file is read as data, so nothing in it runs. A settings file that cannot be opened is reported
  by its cause, and the log keeps the system's message. ("Settings")
- The log and the copies of rewritten files moved to `LauncherData`; the descriptor copies there
  are disarmed. The launcher's code in `Launcher` is replaced as a whole by each deploy.
- A saved state is resumed only after a Yes in a dialog whose default is No;
  `SavedStatePolicy = 'Refuse'` makes the launcher stop instead.
- A dry run takes a real start's decisions: it needs administrator rights, takes the lock, exits
  with 1 and the first message a real start would stop with, and prints a "What if:" line for each
  file it would change. In VirtualBox it asks VBoxManage for its version. It still changes no VM
  file and starts nothing. ("What it does")
- Log lines carry the local time to the millisecond, the UTC offset and the process ID; each
  message is appended in one write. A log that cannot be written at the start stops the launcher.
  When a later write fails, the message says that the log is incomplete, and a start that
  succeeded shows as a warning. ("Log")
- An unexpected error names the step it happened in and the innermost error's message.
- A raw-disk descriptor is read byte for byte, and only its extent lines and `createType` change;
  one it does not understand stops the start, naming the line, instead of being half rewritten.
- A start checks every VM file it would change before it changes one; a read-only or linked VM
  file, or such a copy of the version before its latest rewrite, stops it, a dry run too.
- Only VirtualBox's background service of your own Windows session makes a start wait, and its
  message says to close every VirtualBox window and wait until the service has ended. VMware is
  found through the native registry key first. With `Hypervisor = 'VirtualBox'` and only VMware
  installed, the message names VirtualBox as missing.

### Deprecated

- `HideDataPartition` does nothing, and neither does `ProtectBootArea`, which only builds before
  1.0.0 knew. A settings file may keep them, whatever their value, and the log notes each.

### Fixed

- A missing or unreadable `.vmx` or `.vbox` stops the start; before, a missing one counted as no
  saved state.
- `VirtualBoxVmUuid` is compared as a UUID; before, it was used as a regular expression.
- The stick's drive letter comes from the root of the launcher's path, and a network or
  substituted drive stops the start; before, it was the path's first character.
- A descriptor that already points at the stick is left alone when it differs only by blanks or
  tabs at the end of a line; before, every VMware start rewrote it and its copy.
- The drive-letter fix in the VirtualBox files ignores the case of folder names, takes `$` and
  `&` as written, and moves only the stick's paths when the stick folder is a drive's root. A
  VirtualBox file that is not UTF-8 stops the start instead of being rewritten with replacement
  characters.
- A second launcher writing the log no longer fails, and a log error no longer hides the message
  box.

[Unreleased]: https://github.com/Ochsyp/portable-vm-launcher/compare/v1.1.0...HEAD
[1.1.0]: https://github.com/Ochsyp/portable-vm-launcher/compare/v1.0.2...v1.1.0
[1.0.2]: https://github.com/Ochsyp/portable-vm-launcher/compare/v1.0.1...v1.0.2
[1.0.1]: https://github.com/Ochsyp/portable-vm-launcher/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/Ochsyp/portable-vm-launcher/releases/tag/v1.0.0
