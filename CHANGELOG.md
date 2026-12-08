# Changelog

All notable changes to this project are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). There are no releases yet.

## [Unreleased]

### Added

- The launcher: `Start VM.cmd` and `src\Start-PortableVM.ps1`, as they ran before the
  redesign but with neutral names in the messages, the message box title and the log's start
  line, and `src\PortableVM.psm1`. Phase 1 moved the launcher's checks and start steps into
  that module: functions that take parameters, throw instead of exiting, send every write and
  start through ShouldProcess and reach the PC only through adapters that tests mock. What the
  launcher checks and does is unchanged; the start line of `Start VM.cmd` and the script's
  administrator-rights step stay exactly as they were, which `tests\Repo.Tests.ps1` checks.
- `examples\settings.example.psd1`, marked `IsExample = $true` and with placeholders that match
  no disk, so the launcher refuses it as the example until the real values are in and the line
  is deleted.
- `tools\Deploy-PortableVM.ps1`, which copies the launcher from a clone to a stick. It checks
  every copy against the clone, writes `VERSION` and `SHA256SUMS`, swaps `Launcher.new` in and
  keeps the old launcher as `Launcher.previous`, leaves `LauncherData` as it is, and moves an older
  launcher `.cmd` into `Launcher.previous`.
- `tools\Get-StickInventory.ps1`, a read-only report on the stick, its VM files and the PC that
  prints only check names with yes, no or unknown, for a first look at a real stick.
- `tests\PortableVM.Tests.ps1` and `tests\Tools.Tests.ps1`: characterisation tests of the
  launcher's decisions, messages, log lines and writes, and tests of both tools, on a synthetic
  stick in TestDrive. Known issues that later phases fix are pinned and named.
- `LICENSE` (MIT).
- `.gitattributes`, which stores text with LF and checks PowerShell and batch files out with
  CRLF, and `.gitignore`, which keeps real settings and copies of them, logs, the launcher's
  backups, VM files and disk images out of the repository.
- CI on `windows-latest`: PSScriptAnalyzer 1.25.0 over `src`, `tools`, `tests` and `examples`,
  where any finding fails the run, and Pester 6.2.0 through `tests\run-checks.ps1`, then the
  privacy scan over the tracked files.
- `tests\Repo.Tests.ps1`: no private files tracked, text stored with LF, ASCII sources that
  parse in Windows PowerShell 5.1, a comment above every function, the example settings have
  exactly the keys the launcher reads, and the privacy guard rails refuse what they should. Its
  static guards check that importing the module runs nothing, that in `src` only the script
  exits or shows dialogs, that only the module's adapters read the PC, that no source calls a
  Storage command other than a read or a CIM or WMI method, that the inventory tool calls
  nothing that writes, and that the deploy tool deletes nothing.
- `.githooks/privacy-scan`, which refuses identifiers, private addresses, home paths, e-mail
  addresses and denylisted strings in the contents and names of the files.
- `tools\Find-PrivateData.ps1`, which looks for the values of the real settings file and the
  denylist in git's index and, with `-History`, in every commit, commit message, file name and
  ref name. It prints where, never the value, and exits 0 when clean, 1 on a finding and 2 when
  it cannot run.
- Git hooks: `pre-commit` refuses commits on `main` and runs `privacy-scan` on the staged
  files; `pre-push` refuses pushes to `main` and, when the settings file or the denylist exists,
  runs `tools\Find-PrivateData.ps1 -History`.
- gitleaks with the rules of `privacy-scan`, Dependabot for the pinned GitHub Actions, a pull
  request template, and the README, SECURITY.md, CONTRIBUTING.md and `docs\stick-tests.md`.
- Settings schema 2 (phase 3): `SchemaVersion = 2`, the defaults of the optional keys, and a
  check of every key before the launcher reads the PC. A file with problems stops the launcher
  with one message that names each bad key and no value. The file is parsed as data: only plain
  text, numbers, `$true`, `$false` and `$null` are accepted, so nothing in it runs, not even a
  type conversion. A file without a byte order mark must be ASCII.
- `LauncherData`, beside `Launcher`: `settings.psd1`, `logs\launcher.log` and `backups\`, where
  the launcher keeps the first version of each file it rewrites, at its path below the stick
  folder. Copies of raw-disk descriptors there name a disarmed device instead of a disk.
- `VmDisplayName` and `GuestName`, which name the VM and the guest in messages and the VM in the
  dialog title. Without them the launcher says "the VM" and "the guest" and keeps the title
  'Portable VM', so its messages read as before.
- `tools\Deploy-PortableVM.ps1 -MigrateSettings`, with `-VmDisplayName` and `-GuestName`, which
  moves a stick's schema 1 settings, log and old backup copies to `LauncherData` before the code
  swap, as the README's *Install or update* says. The deploy tool now also installs the launcher
  on a stick without a `Launcher` folder.
- `tests\Settings.Tests.ps1`, the inventory's checks of `LauncherData`, and Repo checks that the
  script's administrator-rights step and the start line of `Start VM.cmd` stay as they were, that
  the module sets strict mode first, and that the deploy tool replaces a file only to disarm a
  descriptor copy.
- A *Public interface* section in the README.
- One launcher run at a time (phase 4): a start or a dry run holds the named mutex
  `Global\PortableVM-Launcher` from before its first log line until it returns, the resume
  question included. Another run meanwhile stops with "Another run of the launcher is in progress
  on this PC ..." before it reads the stick, and a second double-click says so before it asks for
  administrator rights. A lock left by a run that ended without releasing it is taken over and
  noted in the log.
- Log rotation: when `LauncherData\logs\launcher.log` holds 1 MiB or more, or starts with a line
  in the format before phase 4, the run that holds the lock renames it to
  `launcher-<yyyyMMdd-HHmmss>.log` before its first line and starts a new one. The launcher
  deletes no log.
- More of each run in the log: the request for administrator rights, and a declined or failed
  request with its error; a `Timings:` line with each step's duration and
  `----- End: exit code N -----` at the end of every run that the module begins; `Error detail:`,
  `Error ID:` and `Error trace:` lines after an unexpected error, and the system's message when
  the settings file cannot be opened; and a line when a start waits for VirtualBox's background
  service.
- `tests\StartScript.Tests.ps1` for the script's own functions; a dry-run parity table that runs
  each case as a real start and as a dry run and compares their decisions; Repo checks that the
  module branches on `-DryRun` only where it must, keeps the mutex and the rights check in their
  helpers, deletes nothing and moves only the log, that the module and the script append each log
  text in one write, and that the script checks the lock before its administrator-rights block
  and ends unhandled errors in a trap that logs and shows them.
- Safe writes (phase 5): every file the launcher or the deploy tool writes on the stick goes
  to `<file>.pvm-tmp` beside it first, is forced onto the stick and read back, and only then
  takes the file's place, the replaced version staying as `<file>.pvm-old` until the new one
  reads back. A crash or a pulled stick leaves the old or the new version, never a mix, and the
  next start, in either hypervisor, stops at a leftover copy and names the one step to take,
  which keeps the version from before that write, or the copy itself beside a copy whose old
  version repeats its file as it is now; when that file is missing or cannot be read, it asks
  for the file first rather than guess. A new version that does not read back from its place,
  and an old one that cannot be removed after three tries a second apart, stop the start the
  same way, before the VM starts.
- A copy of the version before the latest rewrite, `*.previous.orig` or
  `*.previous.launcher-backup` in `LauncherData\backups`, beside the first version, which stays
  as it was. A rewrite that fails puts back the copy it replaced.
- Tests of the safe write, the descriptor parser, the drive-letter rule, both copies and a start
  that checks every file before it changes one. Repo checks that the module writes files only
  through the safe write, apart from its log, and deletes, moves or swaps a file only in that
  write or to put the log aside, and that the deploy tool writes files only through it.
- The code also runs under PowerShell 7, the engine Linux uses; `Start VM.cmd` still runs it in
  Windows PowerShell 5.1. On Windows the log is opened only to append in both engines, so a
  write stays in one piece, and it stays in the system's ANSI code page. The lock check before
  the prompt for administrator rights and the deploy tool's check of a file it moves work in
  both engines too. When the clone's module does not load, the deploy tool reads it as the
  running engine reads a script, ANSI or UTF-8, to say whether it does not parse.
- CI runs the tests in PowerShell 7 on Windows and on Linux, beside the Windows PowerShell 5.1
  job. `tests\run-checks.ps1` takes `-Tag` and `-ExcludeTag`; `WindowsOnly` marks a test that
  needs Windows, and the Linux job leaves those out. In PowerShell 7 on Windows it uses the
  pinned modules installed for Windows PowerShell.
- Rules that hold on Windows and on Linux alike, with nothing changed for a start on Windows:
  path settings refuse the characters Windows forbids on every system; path settings and backup
  copies use the system's separator, and outside Windows names compare in their case, which the
  message about a missing VM file then says; error causes read Linux's error numbers; the
  descriptor parser takes a device below `/dev` as a raw disk, and a disarmed copy names
  `/dev/PortableVM-disarmed` for it; the launcher finds the stick through a location (the drive
  letter on Windows) and stops, on a system without one yet, before it reads a disk; running
  VMs are found by program name. The pre-push hook runs its privacy check in `pwsh` where
  `powershell.exe` is missing. 497 tests now run in the Linux job, up from 287.
- `tools\Compare-StickDryRun.ps1`, the first part of every stick check as one tested command. It
  lists the stick's top folders and saves that listing on the PC, runs a dry run with the
  launcher on the stick, deploys the clone, runs the same dry run again and compares the two
  line by line. A pull request names the differences it expects with `-ExpectChange`, by the
  kinds of the lines; any other difference, a changed file outside the launcher's folders, or
  folders that differ from the listing fail the check. `-AlsoVirtualBox` adds a pair of dry runs
  with VirtualBox and puts the settings back byte for byte. It asks for administrator rights in
  a second window, refuses while a VM runs, a write was left unfinished or the clone is not clean
  at its pushed commit, and prints kinds of log lines, counts and the deploy's own lines.
- The log says why a disk file was rewritten: after the line with the new layout, a line such as
  `stick.vmdk: rewritten because the disk device differs`. It names kinds only (the disk device, a
  size, a start offset, the access mode, the extent type, the number of extents, a missing or
  different `createType` line, other line content), never a value from the stick. A dry run logs
  it too, and the stick-check tool knows the line.
- `tools\Test-StickState.ps1`, a read-only check of the stick that can run at any time without
  administrator rights and writes no file. It reports, by kinds, yes or no and counts only, the
  settings, whether the stick is the configured one, writes that did not finish and what a deploy
  left, the VM files and their copies, whether each disk file points at the stick and why the
  next start would rewrite it, saved states, and the last run in the log. It ends with `RESULT:
  OK`, `RESULT: ATTENTION - <what>` or `RESULT: FAILED - <reason>`.
- Before a start the launcher reads this PC and the VM once, into one snapshot, and one
  table-tested rule decides (phase 6). It runs `vmware.exe` or `VBoxManage.exe` only when it is
  signed by its maker, and says why not. Saved states in both programs stop the start with one
  message that says which is newer, instead of each program sending you to the other; the
  launcher discards neither. A VM that VirtualBox is still busy with, reports as stuck or lists
  as inaccessible, and a VirtualBox call that fails, each stop the start with what to do.
- Tests of whole VMware starts and dry runs with VMware's blank at the end of the extent line and
  a tab at the end of the `createType` line: the disk file and its copies stay byte for byte as
  they were, so a later start path that compares the file another way fails a test.
- One disk layout for both programs (phase 8, d228 and d236). A VirtualBox start now gives the
  guest the stick as a VMware start does: the Data partition reads as zeros and the guest's
  writes there are dropped, so the guest never sees the partition that Windows uses at the same
  time. Both disk files get the same two extents, the stick writable up to Data and Data as
  zeros, and `createType="fullDevice"`. The stick's boot area stays the guest's to read and
  write, as before. A read-only boot area was built first and dropped in the stick check: with
  the stick named in a read-only extent in front of a writable one, VirtualBox opened it once,
  read-only, and refused every write of the guest. `HideDataPartition` and `ProtectBootArea` are
  no longer used; a file may keep them, and the log notes each. At the next start in each
  program, the launcher rewrites that program's disk file with copies where it differs. The
  read-only check compares each disk file with the one layout; the stick-check tool knows the new
  notes. Both keys that are no longer used pass whatever their value, so neither stops a start.
- `tools\Compare-StickDryRun.ps1` says plainly, before it changes anything, when `-Target`,
  `-OutputFolder` or `-RunFolder` holds `=>`, as when it was started through
  `powershell -File` with several values after `-ExpectChange`. Its header and
  `docs\stick-tests.md` show the `-Command` form that passes several.
- The VM's size at each start (request r9). The launcher reads the PC's cores, threads and memory
  and sizes the VM in the program it starts: all but one core or two threads, 2 to 8 CPUs, and
  half the PC's memory while leaving the PC at least 6 GB, 4 to 16 GB. It writes the `.vmx`
  (`numvcpus`, `cpuid.coresPerSocket`, `memsize`) or the `.vbox` (`CPU count`, `RAMSize`) only
  when the size differs, changing those values and nothing else, through the safe write with
  copies; the `.vbox` change goes into the same write as its drive letters, and the `.vmx` joins
  the files whose cut-off writes the next start offers to set right. It leaves the size, and says
  why, while the VM has a saved state, while VMware Workstation is open, when the PC's numbers
  cannot be read, when VMware's memory file of a larger size would not fit on the stick, and for
  a `.vbox` with snapshots or with IOAPIC off. Notes in the log name a PC that is small for the VM
  and little free memory. A dry run logs the same line and changes nothing. New optional settings:
  `VmSizing` (`Auto`, `Off`, `Fixed`), `VmCpus`, `VmMemoryGB`, `VmMaxCpus` and `VmMaxMemoryGB`.
  The stick-check tool knows the new lines and ignores the note on little free memory.
- `tools\New-StickSettings.ps1`, the stick setup tool (phase 7, second pull request). Run from a
  clone with the stick plugged in, it reads the stick's identity as the launcher checks it, finds
  the `.vmx`, the `.vbox` and `VirtualBox.xml` below the stick folder, checks with the launcher's
  module that the settings pass and that each VM file attaches one raw disk on the stick, and
  writes `LauncherData\settings.psd1` through the safe write. It never replaces a settings file.
  It works on a new stick before the first deploy. With `-Compare` it writes nothing on the stick
  and names the keys that differ, also a disk file or UUID there that the VM's files contradict.
  It needs no administrator rights, runs no program and prints key names, never values.
  Beyond the approved plan, by the owner's later answers: it reports whether host I/O cache is on
  for the VirtualBox controller that holds the stick disk, and `-TurnOnHostIOCache` switches it on
  (d219): that one setting in the `.vbox`, through the safe write with the launcher's copies, only
  while VirtualBox and its background service are closed and the VM has no saved state and no
  snapshots.
- A VMware start now stops too, a dry run as it stops, when Windows has mounted a partition in
  the VM's part of the stick, before Data (d220): the guest could not write to it while Windows
  uses it. Before, only a VirtualBox start checked this. The read-only check names such a
  partition apart from VirtualBox's storage settings.
- VM config checks (phase 7, first pull request). The launcher reads which raw-disk file the VM
  uses from its own `.vmx` and `.vbox`, and the VM's UUID from the `.vbox`, and points exactly
  those files at the stick. `VMwareDisk`, `VirtualBoxDisk` and `VirtualBoxVmUuid` become
  optional; when set, they must agree with the VM's files, or the start stops and names both. A
  VM file that attaches no raw disk, more than one, or one outside the stick folder stops the
  start. Before a VirtualBox start, the stick's disk must have host I/O cache on and no bandwidth
  group, and Windows may have mounted no partition in the VM's part of the stick, before Data.
  A FLAT extent that names a file through a long path, such as `\\?\C:\...`, counts as a file,
  not a raw disk. A missing VMware descriptor is created where the `.vmx` names it, with the
  adapter type of its controller instead of always `ide`. A dry run logs each stop and goes on;
  a start where all agrees logs no new line. The read-only check reports each of these by kind.
- A guided fix after a cut-off write (request r4). Where a start finds a write that did not
  finish, it shows the step that sets it right as a question, with No as the default, and says
  what a Yes puts aside. On Yes it takes exactly that step, checks the file again and goes on with
  the start; it asks once for each such write. It deletes nothing: a file the step removes is
  moved to `LauncherData\backups\removed\<date-time>`, under its path below the stick folder, so
  each Yes can be undone. No, a closed box or a step the launcher cannot take by itself stops the
  start as before, and so does any step while VMware, VirtualBox or VirtualBox's background
  service runs, since they may hold or rewrite these files. A dry run asks nothing and changes
  nothing; it logs that a real start would ask and ends with the step, as a No would. The
  stick-check tool does not count what the fix put aside as a write that did not finish.
- Finding the stick on Linux, the first part of request r1's Linux step. The launcher still starts
  nothing on Linux: it stops there before it uses any of this. The stick is found by the mount that
  holds its folder and by its disk, as `findmnt` and `lsblk` give them to a normal user, and it is
  checked by the same identity as on Windows; a missing, failing or too old program, and an answer
  that cannot be read, stop a start and are named. Right before the arm, the stick must also be of
  the same plug-in, by the number the kernel gives each disk it connects; without that number a
  start stops. A start stops while one of the VM's own partitions is mounted, swap or opened by
  LVM, RAID or encryption, and while the Data part is read-only. A safe write also forces the
  folder onto the disk there. On Linux the log names neither the stick's mount path, which holds
  the user's name, nor its device. Windows starts, messages and logs stay as they are. CI tests
  it on Linux with real programs on test disks made from image files.
- Finding and trusting VirtualBox on Linux, the second part of request r1's Linux step. The launcher
  still starts nothing on Linux: it stops there before it uses any of this, and nothing changes on
  Windows. VirtualBox is taken from `/usr/lib/virtualbox` or `/opt/VirtualBox`, never from the
  search path, and only when everything in it, everything in a folder that a link in it leads to,
  and every folder on the way belongs to root and cannot be written by others, which takes the place
  of Windows' check of the signature. VMware is not used there. A background service counts as the
  user's own by its user, since it has a session of its own there, and a process that has ended does
  not count; `VBoxSDL` can run a VM too, and one started by its name may be the launcher's. The VM's
  size comes from `/proc`. Stops on Linux, each before any file is written: other users' processes
  are hidden; a PC that would keep less than 2 GB, or whose size, or the VM's memory, cannot be
  read, or that a setting `VBoxInternal/RamSize` changes; a program of VirtualBox that is missing;
  VirtualBox's kernel driver that is not loaded. A start that VirtualBox refuses because another
  program uses the processor's VM feature says so. On Linux the log holds no device, no place of
  other users' files, no folder of VirtualBox's that has the user's name and no such name in a path.
  Tests tagged `LinuxOnly` read the running Linux itself, in CI's `system` stage.
- A start on Windows stops too, with exit code 1, when the PC would keep less than 2 GB (2048 MB) of
  its installed memory with the VM running, in VMware and in VirtualBox. What counts is the memory
  the VM's file gives it as this start would leave it, whatever sized it, and the largest one of a
  `.vbox` with snapshots. The stop comes before the start rewrites any VM file and before the
  question whether to resume a saved state, which would need the memory it was saved with. The
  message names the reason when the size stays: the saved state, `VmSizing`, or the one in the log's
  line. With `VmSizing` Auto that is a PC with less than 6 GB, or a file that keeps a bigger PC's
  size. When the PC's or the VM's memory cannot be read, the start goes on. On Linux the stop for a
  saved state now comes before the question too, and the message names the same reasons.
- One VM on the stick for VirtualBox on Windows and on Linux. Linux keeps a VM list of its own, in
  the folder beside `VirtualBoxHome` with `-linux` added, since Linux VirtualBox cannot open the
  list that Windows wrote, and adds the VM to it right before the first start there. A start moves
  the full paths into the stick folder that the other system wrote in the `.vbox` to this system's
  form, by the stick folder that the other system's list names; on Linux also its own list's paths
  and the `.vbox`'s, when the stick's mount point moved. Each start records which system started
  the VM with which main version of VirtualBox, in `LauncherData\state\virtualbox.txt`. Stops, with
  exit code 1 and on both systems: the VM list names another `.vbox` for the VM than
  `VirtualBoxVbox`, or names it more than once; VirtualBox here has another main version than the
  other system started the VM with last; a saved state that the other system saved, before the
  question and before VirtualBox could refuse it and keep it as aborted-saved; a bridged or
  host-only network adapter that this PC lacks (on Linux not `vboxnet0` and the like, which
  VirtualBox's service makes when it starts). All of them come before any file is written, as do
  a `.vbox` that is no UTF-8 text and moved paths that would not come back as written. A dry run
  in VirtualBox now asks VBoxManage for its version. The launcher still starts nothing on Linux, so
  there the tests alone use this part for now.
- Safer VirtualBox starts on both systems, the first part of the Linux step "start and setup". The
  record of which system started the VM is now written before any file of the start changes, and
  one that cannot be written stops the start with exit code 1, so the other system cannot later
  try to resume a state it cannot. When the VM has ended but its disk file cannot be read once more
  after VirtualBox's background service ended, the launcher now says so, with what the file shows
  then, and ends with exit code 1, instead of only a note in the log. VBoxManage is asked for its
  version once per start, and one that cannot tell it stops nothing. On Linux a VM list of its own
  that is not UTF-8 text stops before any write; a `VirtualBox.xml` that cannot be read is named as
  such in the message; and a user named like one of VirtualBox's VM states keeps that state in the
  log.
- The start on Linux, the second part of that step. `Start VM.desktop`, beside `Start VM.cmd`,
  starts the same script from the folder it is in, and the deploy tool puts it there. On Linux
  the launcher runs as the user, takes the same lock, and stops a run as root, since VirtualBox
  would keep the VM's files as root's. After every check and before the first write it asks once per
  plug-in for the administrator password, through pkexec, which gives the user access to the stick's
  whole disk with setfacl until the stick is unplugged or ejected, or the PC restarts; nothing is
  installed on the PC, and a dry run asks nothing. A Data part that Linux opened read-only is named
  before the log's own stop. The script shows its messages and questions with zenity, or else
  xmessage, No by default, and keeps the stick's folder, the home folder and devices out of its log
  lines as the module does. The stop for an open partition of the VM says how to close it in the
  file manager and that Data is the one to open. A system other than Windows and Linux still stops
  with a plain message.
- The deploy puts `Start VM.desktop` on the stick. Once the new launcher is in place, it writes the
  clone's file at the stick's root through the safe write when it is missing or differs, and marks
  it hidden, so Windows' Explorer does not show it. An equal file stays untouched, so the Linux
  file manager keeps trusting it. The file never moves into `Launcher.previous`. A file there that
  does not start the launcher, a folder, a link, a read-only file or a copy that a write left stops
  the deploy before its first change. A deploy of the commit that `Launcher` holds only brings the
  file in line, and a failure of this last write says that the new launcher is in place. When a
  program holds the replaced file's old version, the report says that it stays beside it.
- The read-only check runs on Linux, in PowerShell 7 from a clone and without the password. It
  finds the stick folder below `/media` and `/run/media` or takes `-Target`, and reads the stick
  through the launcher's own Linux steps. On Linux it also says whether the user may use the
  stick's disk already, so that the next start asks for no password, and which partitions in the
  VM's part of the stick are open. On both systems it reports VirtualBox's VM list for Linux and
  which system started the VM last with VirtualBox.

### Changed

- Repository standard 1.4.0: adopted, with the hooks, checks, workflows and blocks (d238). Its
  hooks replace this repository's own, and its `ci` and `secret-scan` workflows the old ones: CI
  runs the stages `lint` and `test` on Windows (the analyzer, and every test in Windows
  PowerShell 5.1 and PowerShell 7) and `system` on Linux (the tests in PowerShell 7), and fails
  on a skipped test; the test stage turns off the backup and restore privileges that Git Bash
  enables on the runner, so the tests' Deny rules hold. The privacy rules run with the `base`,
  `disk` and `vm` packs; `.gitleaks.toml` and the tests of the old privacy scan are gone.
  Releases are zips of the standard's release flow, from `VERSION` 0.1.0-dev on, with none
  before the release audit. `tests\run-checks.ps1` reads the tool versions that `install-tools`
  pins and gets `-FailOnSkip`, two tests of one edition of PowerShell are tagged `DesktopOnly`
  and `CoreOnly` instead of skipping, and `tools\Find-PrivateData.ps1` reads every denylist the
  hooks read; it now runs by hand, no longer before each push.
- Repository standard 1.5.0: the copies and blocks of this release. The Dependabot block no longer
  names a cooldown; this repository set none, so its entries are unchanged.
- Arm, verify, watch, as decided in d239. At rest both disk files point at no disk: their raw-disk
  extents name `\\.\PortableVM-disarmed`, so a VM started from VMware's or VirtualBox's own window,
  or with another disk in the stick's place, writes nowhere. A start reads the stick's identity once
  more right before it points the disk file of the program it starts at the stick, checks within
  60 s that the VM runs, and then stays in the background, hidden, until the VM has ended, logging
  once and checking again when a check fails, for up to 60 s; then it points the file away from the
  stick again and logs how long the VM ran. After a VirtualBox start it waits up to 60 s for
  VirtualBox's background service to end and reads the file once more, pointing it away again, with
  a log line, should it point at the stick again; a first try to point it away that fails is tried
  once more after that wait, and a VM that VirtualBox says runs already once the file is armed is
  watched too. A start that stops after the arm points the file away too, and any stop that leaves
  the file pointed at the stick says so. The read-only check says when a disk file points at the
  stick while no VM runs, which needs attention, and the stick-check tool knows the new log lines
  and notes (phase 9)
- A missing disk file no longer counts as pointed away from the stick, in VMware and in VirtualBox.
  A stick pulled out around the VM's end could be reported so, although it still holds the file that
  points at it. Only these messages and log lines change, and only when the file is missing:
  - After the VM's end, where the launcher said nothing and ended with exit code 0, or said "still
    names the stick's disk" when the whole drive was gone or the file went while it was written, now
    with exit code 1: "The VM has ended, but stick.vmdk is missing, so the launcher could not point
    it away from the stick. If the stick was pulled out, the file on it may still name the stick's
    disk. Start the VM only through the launcher, whose next start sets that right."
  - After a start that failed, or a VM that did not start: "stick.vmdk is missing now.", then the
    same last two sentences, and no longer "so the launcher pointed its disk file away from the
    stick again" or "names the stick's disk now".
  - When a swap that was cut off left the file under another name, its step and "The file that this
    step puts back may name the stick's disk, so start the VM only through the launcher." take the
    place of those two sentences.
  - In the log, for a failed start, a VM that did not start, and the first try in VirtualBox: "Note:
    stick.vmdk could not be pointed away from the stick: it is missing". The same note holds another
    cause, as of a file that went while it was written, where the message held it before; with the
    whole drive gone, the log on it cannot be written. Such a first try in VirtualBox is followed by
    the wait of up to 60 s and the second try, as any failed one. A file that is back by the second
    try is pointed away there, and "pointed at the stick again after the VM ended" is no longer
    logged for it. For a file that is still missing then, the stop takes the place of the note that
    it could not be read once more.
- The messages about a disk file say what one read of it shows (d256 and three other points). They
  change only where the file is not simply pointed at the stick:
  - A file that is pointed away but whose old version could not be removed: "The VM has ended, and
    stick.vmdk is pointed away from the stick, but its old version is still beside it.", or the same
    words after a failed start or a VM that did not start, then the step. It said before that the
    file still names, or names, the stick's disk; in VirtualBox the run ended after the second try
    with exit code 0, and ends with 1 now. The log's note says that the file is pointed away, but a
    write of it did not finish.
  - The step for such a file, in the message, at the next start, in its question and in the
    read-only check's count, is "remove stick.vmdk.pvm-old, which names the stick's disk; stick.vmdk
    itself is whole and pointed away from the stick" (d256, "Remove the old version"). It put the
    old version back before. It is named only when the file holds the old version's bytes with every
    disk device replaced by the disarmed one, and the fix checks that again and else refuses with
    nothing moved. When one of the two, or both, cannot be read, the step asks to close the program
    that holds it. The fix moves the old version to LauncherData\backups\removed, as every fix does.
    A disarm of a legacy copy by the deploy tool names the same step when the launcher understands
    that copy. The copy of the version before the disarm is no longer put back in this case.
  - A disarmed file that is not exactly its old version pointed away keeps the step that puts the
    old version back; the message warns that the file this step puts back may name the stick's disk.
  - A file that cannot be read, or that another program changed: "so it may still name the stick's
    disk. Start the VM only through the launcher." in the place of "so it still names the stick's
    disk. The next start sets it right.", and "may name" after a failed start.
  - A file in which a disarm finds nothing to change although it is no descriptor that is pointed
    away, such as an empty one: the same words, with exit code 1. It counted as pointed away before,
    and VirtualBox's second read of the file said nothing of it.
  - A stick that was pulled out while its file was pointed at it, or created: the stop is followed
    by "stick.vmdk is missing now." and the words for a stick that was pulled out.
  - A disarm also replaces a disk device after a byte order mark or with a CR in its name, as the
    launcher reads such a line. On Linux, a disarm whose old version is still there is not done.
  - The stop of a watch whose checks failed for 60 s says of a missing, unknown or disarmed file
    what it is, in the place of "names the stick's disk until the next start".
  - The log's line "pointed at the stick again after the VM ended" no longer says that the launcher
    pointed it away once more; that line follows when it did.
- Two rare cases around the VM's disk file (request r39):
  - A disk line that the launcher cannot read beside one it points away, as when another program
    added it while the VM ran: the run ends with exit code 1 and "The VM has ended, but the launcher
    could not point stick.vmdk away from the stick, so it may still name the stick's disk. Start the
    VM only through the launcher.", then "stick.vmdk holds a disk line that the launcher cannot
    read."; after a failed start or a VM that did not start, "stick.vmdk may name the stick's disk
    now. Start the VM only through the launcher." It counted as pointed away before, which the log
    said too. VirtualBox's first try logs "Note: stick.vmdk could not be pointed away from the
    stick: it holds a disk line that the launcher cannot read". The lines it can read are pointed
    away as before.
  - A write whose old version could not be removed in three tries, but went by itself then: the
    start or the end goes on, with "Note: the old version of stick.vmdk could not be removed at
    first, but is gone now" in the log (d260, "Go on, with a note in the log"), when nothing is left
    beside the file and it holds exactly what was written. It stopped before with "The launcher
    could not remove ... after it rewrote ... Check both, then start again.", and put back a copy
    one version too old. On Linux, where a stop stays, that copy is kept too.
- The same for the copy of the version before, in the launcher and the deploy tool (request r40,
  d262, "Build it: go on, with a note"). When the old version of such a copy could not be removed in
  three tries, but went by itself then, the launcher and the deploy go on, with "Note: the old
  version of stick.vmdk.previous.orig could not be removed at first, but is gone now" in the log, or
  behind -Verbose, when nothing is left beside the copy and it holds exactly what was written. It
  stopped before with an internal text ("Cannot bind argument to parameter 'Detail' because it is an
  empty string."), the copy had lost the version before, and after a VMware run the disk file stayed
  pointed at the stick; the deploy's migration stopped part way. Where it must not go on and no step
  is there, the launcher says "The launcher could not write the copy ..., because its version before
  could not be removed from beside it, so it did not rewrite ...." The note of a copy that was put
  back is the one above when its old version is gone and the copy is whole; when that cannot be
  told, "Note: the launcher could not tell whether ... was put back as it was before the failed
  rewrite, because its version before could not be removed from beside it at first." The deploy tool
  says when a copy it disarmed is gone, names no step for a leftover that went meanwhile, and stops
  at one that the folder still lists but that it cannot look at.
- The history scan accepts one made-up test value (d242): the USB disk name of a fictitious
  `Test_Stick` under `/dev/disk/by-id`, kind `disk-by-id`, in the ten versions of
  `tests/PortableVM.Tests.ps1` on main that hold it, through ten `PRIVACY_HISTORY_ACCEPT` records
  in `.github/standard.conf`. Nothing else is accepted, and the test now uses the disk pack's
  synthetic form.

Compared with the launcher on a stick before the redesign:

- The log names the launcher's version, from `Launcher\VERSION`, after the start line. A
  `VERSION` that cannot be read is logged as unreadable and never stops a start.
- A dry run also prints PowerShell's "What if:" line on the console for each file it would
  change. The log stays the same.
- The settings and the log moved from `Launcher` to `LauncherData`, and the settings need
  `SchemaVersion = 2`. The launcher stops while `Launcher\settings.psd1` exists, so an old copy
  is not edited by mistake. To upgrade a stick, deploy once with `-MigrateSettings`.
- Settings are checked: a value of the wrong type, such as `'false'` for `$false`, and an
  unknown `Hypervisor`, `VMwareView` or `SavedStatePolicy` stop the launcher. Before, an unknown
  word meant Auto or a window, and a wrong type stopped it with an unexpected error or carried
  on. A path setting must lie below the stick folder, without a drive, `.` or `..`.
- `VirtualBoxVmUuid` is compared as a UUID: a VirtualBox process counts as this VM when a UUID
  in its command line equals it, and VirtualBox's VM list lists the VM only by the UUID at the
  end of a line. Before, the setting was used as a regular expression.
- The launcher keeps its first-version copies in `LauncherData\backups` instead of beside the
  VM files (`.orig`, `.launcher-backup`), and the descriptor copies there are disarmed.
- The deploy tool no longer copies settings or a log into `Launcher`, and refuses settings that
  fail the checks. `tools\Find-PrivateData.ps1` and `pre-push` read `LauncherData\settings.psd1`
  too, and look for the VM's and the guest's names unless they are the neutral defaults. The
  rem line of `Start VM.cmd` names `LauncherData\settings.psd1`.
- The deploy tool reports an error from Windows by its cause, such as a file that is open in
  another program or a drive that reports a read error, and leaves out the system's message, which
  can name folders on the stick or above the clone; `-Verbose` shows that message. The launcher
  reports a settings file that it cannot open by its cause too.
- A start in VMware needs `suspend.disabled = "TRUE"` and `uuid.action = "keep"` in the `.vmx`;
  without them the launcher stops and names the line to add. With the key set, VMware refuses to
  suspend the VM, and a VM suspended before the key was added still resumes.
- A saved state, which the launcher does not record yet, is resumed only after a Yes in a dialog
  whose default is No: any VirtualBox save, and a VMware suspend from before `suspend.disabled`
  was set. The new setting `SavedStatePolicy = 'Refuse'` makes the launcher stop instead; without
  the setting it asks.
- A `.vmx` or `.vbox` that is missing, cannot be read, lacks `config.version` or is no valid XML
  stops the launcher, naming the setting and the path. Before, a missing file counted as "no saved
  state".
- Log lines read `<local time with milliseconds and UTC offset> [<process ID>]  <message>`, as in
  `2026-11-12T08:15:06.904+01:00 [6732]  ----- Start VM -----`, every line of a message that spans
  lines included. The message still follows the first two consecutive spaces. Each message is
  appended in one write that other launcher processes cannot break up or block; before, a second
  writer failed.
- A log that cannot be written when a run starts stops the launcher before it reads the PC,
  naming the cause. A later failure to write changes no decision and no longer hides a message:
  the message says that the log is incomplete, and a start that succeeded says that the VM was
  started, with that note, as a warning. Before, a log error hid the message box.
- An unexpected error names the step it happened in, as in "Unexpected error while finding the
  stick: ...", with the innermost error's message.
- The launcher takes the stick's drive letter from the root of its path. It stops with a message
  when it runs from a path without a drive letter, or from a letter that no partition has, such as
  a network or substituted drive. Before, it took the path's first character.
- Dry runs take a real start's decisions: they need administrator rights, take the lock, wait for
  VirtualBox's background service, and exit with 1 and the first message a real start would stop
  with (before: 0 and no message). They still change no VM file, start nothing, ask nothing, and
  do not ask VBoxManage for the VM list or the VM's state after the file step.
- A raw-disk descriptor is read byte for byte and only its extent lines and `createType` change;
  every other byte stays, a windows-1252 one and a byte order mark too, where it was read as
  UTF-8 and written back without them. A descriptor without `createType` gets one. A descriptor
  the launcher does not understand stops the start, naming the line: an extent other than FLAT
  on a raw disk or ZERO, extents apart from each other, `createType` set twice, a line of no
  known kind, a disk image or binary content. Before, such a file could be half rewritten.
- A raw-disk descriptor that already points at the stick is left alone when it differs only by
  blanks or tabs at the end of an extent or `createType` line. VMware ends an extent line with a
  blank when it writes the file, so before, every VMware start rewrote the descriptor and
  replaced its `.previous` copy for nothing. Any other difference is still written.
- The drive-letter fix ignores the case of folder names, takes a `$` in a folder name literally,
  matches an `&` as VirtualBox writes it (`&amp;`), and works when the stick folder is a drive
  root: there it moves only the paths on the stick's old letter, which the paths to the VM's own
  files show, so a path on another drive never moves. A VirtualBox file that is not UTF-8 stops
  the start instead of being rewritten with replacement characters, and a byte order mark stays.
- A start checks every VM file it would change before it changes the first one, so a refusal
  leaves all of them as they were. A read-only or linked VM file, or such a copy of the version
  before its latest rewrite, stops the start, a dry run too, with a message that names it.
- The deploy tool writes the code, `VERSION`, `SHA256SUMS`, the migrated settings and the
  disarmed copies through the safe write. It stops at a leftover copy instead of overwriting
  it: before it changes anything at one beside the staged `Start VM.cmd.new`, and at one beside
  a copy it disarms, whose step `-Verbose` names.
- A deploy keeps one earlier launcher and needs no folder moved by hand. Once the new launcher is
  in place and checked, it deletes the copy before it, and only when every file in that copy is
  what a deploy wrote; anything else, or a changed `Launcher` that would take its place, stops the
  deploy before its first change. It never touches `LauncherData`, the VM files or any other
  folder. A deploy that is cut off leaves the older copy as `Launcher.previous.remove`, and the
  next one finishes the removal or names the renames to do. A deploy of the commit that
  `Launcher` already holds stops before any change, so the earlier version stays.
- On Linux, the stop for open partitions in the VM's part of the stick speaks of each one when
  more than one is open. For partitions that are only mounted, it says to right-click each one in
  the file manager's side pane and choose Unmount, since the eject sign there closes the whole
  stick, the Data part included. The stick check and the read-only check read the launcher's Linux
  log lines by their kinds: the password step, the access, the record and the VM list for Linux.
- On Linux, a start after wrong passwords, which the system refuses, stops with its own text: the
  administrator password was not accepted. Closing the password window keeps the stop that says it
  was not given.
- VMware Workstation is found through the native registry key first, then the 32-bit one. Only
  VirtualBox's background service of your own Windows session makes a start wait, and its stop
  message says to close every VirtualBox window and wait until the service has ended. With
  `Hypervisor = 'VirtualBox'` and only VMware installed, the message names VirtualBox as missing.
- The README, CONTRIBUTING, SECURITY, `docs\stick-tests.md` and the comments in the code and the
  tests are in plain words, in the present tense, and say each fact once. The README's "Layout on
  the stick" names the stick folder, which may lie below the Data partition's root. Its new
  section "Check the stick" holds the read-only check. The checks to run and the stick checks of
  a pull request moved to CONTRIBUTING. No code changed.

### Fixed

- Four tests that failed in CI's first Linux run, with no change to the launcher: one filtered a
  path by its Windows separator, one built the expected `.vbox` path from the test folder instead
  of the stick's made-up Windows path, one read an error's cause while the test file told the
  launcher it ran on Windows, and one expected an open log to block its move, which only Windows
  does; that test now runs on Windows only.
- `tests\run-checks.ps1` exited 0 when Invoke-Pester returned no result, as when another version
  of Pester was loaded first, so a run that tested nothing passed. It now fails with a plain line
  that says nothing was tested. `tests\Repo.Tests.ps1` pins this.

[Unreleased]: https://github.com/Ochsyp/portable-vm-launcher/commits/main
