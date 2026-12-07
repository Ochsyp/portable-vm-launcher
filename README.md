# portable-vm-launcher

[![CI](https://github.com/Ochsyp/portable-vm-launcher/actions/workflows/ci.yml/badge.svg)](https://github.com/Ochsyp/portable-vm-launcher/actions/workflows/ci.yml)

A Windows launcher for a VM that lives on a USB stick and boots that stick as its disk. Plug
the stick into a Windows PC that has VMware Workstation or VirtualBox, double-click
`Start VM.cmd`, and the launcher starts the VM in whichever of the two is installed.

> **Status:** phase 5 of a hardening redesign. The launcher's checks and start steps live in a
> tested module; it guards against suspends and saved states, checks its settings before it
> reads the PC, keeps its settings, log and backups in `LauncherData`, apart from its code, runs
> one start at a time, logs each run with milliseconds, UTC offset, process ID and step timings,
> and rewrites VM files so that a crash never leaves one half-written, as *What it does* and
> *Log* say.
> [CHANGELOG.md](CHANGELOG.md) lists every change. More small pull requests follow. Until they
> land, follow the rules under [Known limits](#known-limits).

## What it does

Before every start the launcher:

- asks for administrator rights, which a VM needs to use a physical disk;
- checks `LauncherData\settings.psd1` before it reads anything on the PC, without running
  anything in it, and names every setting that is wrong in one message;
- finds the stick's disk number on this PC and checks that it is the configured stick: MBR
  disk signature, size, 512-byte sectors and the position of the Data partition it runs from.
  Otherwise nothing starts;
- refuses the PC's own Windows disk;
- reads which raw-disk descriptor (`.vmdk`) the VM uses from its own `.vmx` or `.vbox`, and
  the VM's UUID from the `.vbox`; settings that name them too must agree, and a VM file that
  attaches no raw disk, more than one, or one outside the stick folder stops the start;
- reads the stick's identity once more, right before it points the descriptor at the stick, and
  stops if the drive or the disk changed meanwhile;
- points that descriptor at the disk number, changing only its extent lines and `createType`,
  and stops at a descriptor it does not understand or whose extent names a file, also through
  a long path such as `\\?\C:\...`; a missing VMware descriptor is created where the `.vmx`
  names it, with the adapter type of its controller;
- before a VirtualBox start, checks the stick's disk in the `.vbox`: host I/O cache on for its
  controller and no bandwidth group, or VirtualBox takes the stick's volumes away from Windows;
- before a start in either program, checks that Windows has mounted no partition in the VM's part
  of the stick, before Data, since the guest could not write to it while Windows uses it;
- gives the guest the same view of the stick in VMware and in VirtualBox: the Data partition
  reads as zeros and the guest's writes there are dropped; the rest of the VM's part, the stick's
  boot area included, is the guest's to read and write (see [Boot area](#boot-area));
- sizes the VM to the PC in the program it starts (`VmSizing = 'Auto'`, the default): all but one
  core or two threads, 2 to `VmMaxCpus` (8) CPUs, and half the PC's memory while leaving the PC at
  least 6 GB, 4 to `VmMaxMemoryGB` (16) GB. It writes the `.vmx` or the `.vbox` only when the size
  differs, with copies as for any rewrite, and logs `VM size: <before> -> <after>`, or
  `VM size OK`. It leaves the size while the VM has a saved state, while VMware Workstation is open
  or when the PC's numbers cannot be read, and says why. `VmSizing = 'Off'` leaves the VM's file
  alone; `'Fixed'` sets `VmCpus` and `VmMemoryGB` on every PC. Keep the guest's own hibernation
  off: a guest that hibernated with more memory may not wake with less;
- stops before a start rewrites a VM file or asks about a saved state, when the PC would keep
  less than 2 GB of its memory with the VM running, whatever sized the VM, and says why. A saved
  state that is too large for the PC stays as it is, to be resumed on a PC with more memory. When
  the PC's or the VM's memory cannot be read, a start on Windows goes on;
- fixes the stick's drive letter in the VirtualBox files: below a drive root in every quoted
  path below the stick folder, whatever its letter, as before; when the stick folder is a drive
  root, only in the paths on the stick's old letter, so that a path on another drive never moves;
- checks every VM file it would change before it changes the first one, and writes each so that
  a crash or a pulled stick leaves the old or the new version, never a mix;
- refuses to start the VM in one hypervisor while it runs in the other, or while the other
  holds a saved or suspended state; when both hold one, it stops, says which one is newer, and
  leaves it to you to discard the other in its own program;
- runs `vmware.exe` or `VBoxManage.exe` only when it is signed by its maker: VMware, Inc. or
  Broadcom Inc. for VMware Workstation, Oracle America, Inc. or Oracle Corporation for
  VirtualBox, since it runs them with administrator rights;
- asks VirtualBox what the VM is doing: a VM that VirtualBox is still saving, stopping or
  snapshotting, one it reports as stuck or lists as inaccessible, and a VirtualBox call that
  fails each stop the start with what to do. It waits up to 30 seconds only for VirtualBox's
  background service of your own Windows session;
- refuses to start the VM in VMware unless its `.vmx` has `suspend.disabled = "TRUE"` and
  `uuid.action = "keep"`, and says which line to add;
- asks before it resumes a saved state: any VirtualBox save, or a VMware suspend from before
  `suspend.disabled` was set, which VMware still resumes. No is the default answer, and
  `SavedStatePolicy = 'Refuse'` in the settings makes the launcher stop instead;
- stops when it cannot tell whether the VM is saved, because its `.vmx` or `.vbox` is missing or
  cannot be read, the `.vmx` lacks `config.version` or sets a safety key twice, or the `.vbox` is
  no valid XML;
- runs once at a time on a PC: while a start or a dry run is in progress, another one stops and
  says so, a second double-click before it asks for administrator rights;
- logs every run, from the request for administrator rights to its exit code, with the time each
  step took (see [Log](#log)).

Both programs get the stick with the Data partition blanked, because Windows keeps using that
partition while the VM runs, and VMware takes every volume it gives the guest away from Windows.
The `HideDataPartition` and `ProtectBootArea` settings are no longer used; a settings file may
keep them, and the log notes each.

Messages and the dialog title name the VM and the guest system as `VmDisplayName` and
`GuestName` in the settings say; without them they say "the VM" and "the guest". Before the
launcher rewrites a VM file, it keeps two copies of it below `LauncherData\backups`: the first
version, which it never replaces, and the version before the latest rewrite, with `.previous`
in its name, which the next rewrite replaces; a rewrite that fails puts back the copy it
replaced. A copy of a raw-disk descriptor names a disarmed device there, so opening it by
mistake reaches no disk.

A rewrite goes to `<file>.pvm-tmp` beside the file first, is forced onto the stick and read
back, and only then takes the file's place; the replaced version stays as `<file>.pvm-old` until
the new one reads back from there, and is then removed, with up to three tries a second apart. A
crash or a pulled stick can leave one of these two beside the file. So can a new version that
does not read back, or an old one that cannot be removed; then the start stops before the VM
starts. An old one, of a file or of a copy of it, that goes by itself after the three tries, as
when the program that held it lets go, stops nothing when the file or copy holds exactly what
was written; the log has a note. The next start, in either hypervisor, stops at such a copy
beside a VM file or beside one of its copies below `LauncherData\backups`, and names the one
step to take, such as removing the `.pvm-tmp` or renaming the `.pvm-old` back. The step keeps
the version from before that write, with two exceptions. Beside a copy whose `.pvm-old` repeats
its file as it is now, it keeps the copy, and when that file is missing or cannot be read, it
asks for the file first rather than guess. Beside a raw-disk descriptor that is exactly its
`.pvm-old` pointed away from the stick, byte for byte, it keeps the descriptor and removes the
`.pvm-old`, which names the stick's disk; when one of the two, or both, cannot be read, it asks
to close the program that holds it. Before the fix removes such a `.pvm-old`, it checks this
again. The start shows that step as a question, with No as the default, and says what a Yes puts
aside, such as the file as it is now when the step puts its version before back. On Yes it takes
exactly that step, checks the file again and goes on; on No it stops, and you can take the step
by hand. While VMware, VirtualBox or VirtualBox's background service runs, it does not ask and
stops with the step. It deletes nothing: a file the step removes goes to
`LauncherData\backups\removed\<date-time>`, under its path below the stick folder, from where
you can move it back. Delete that folder when you no longer need it. A dry run asks nothing; it
logs that a real start would ask. The start then makes its change again. Bytes the launcher does
not mean to change stay as they were, a byte order mark too.

`-DryRun` takes the decisions of a real start and logs what would change, without changing a VM
file or starting anything. It still adds its lines to the log and may move a full or old-format
log aside (see [Log](#log)). It needs administrator rights, as a real start has them, and stops
without them, so run it from an elevated PowerShell, with `X:` as the stick's Data partition:

```text
powershell -NoProfile -ExecutionPolicy Bypass -File X:\Launcher\Start-PortableVM.ps1 -DryRun
```

Where a real start would stop, a dry run logs `DRY RUN - a real start would stop here: ...`,
carries on with the other checks, and exits with 1 and the first such message. A stop that
leaves nothing to check after it, such as settings with problems, another disk at the drive
letter, a missing hypervisor or another run in progress, ends a dry run with a `STOPPED:` line as
it ends a real start; after an earlier would-stop line, the dry run still exits with that line's
message. A dry run exits with 1 exactly when its log has such a line. It does not ask
whether to resume a saved state; it logs that a real start would ask. It does not ask VBoxManage
for the VM list or the VM's state after it has checked the files, since that would start
VirtualBox's background service with the stick's files. While that service runs, it waits for it
like a real start, up to 30 seconds.

## Layout on the stick

The stick is MBR-partitioned with 512-byte sectors. The VM sees the sectors from 0 up to the
end of the Data partition, an NTFS partition that Windows mounts and that holds the launcher
and the VM files:

| Path on the Data partition | What it is |
|---|---|
| `Start VM.cmd` | The launcher to double-click |
| `Launcher\` | The launcher's code, which each deploy replaces as a whole; no run writes here |
| `Launcher\Start-PortableVM.ps1` | The script `Start VM.cmd` starts |
| `Launcher\PortableVM.psm1` | The launcher's checks and start steps |
| `Launcher\VERSION`, `Launcher\SHA256SUMS` | The deployed version and the hashes of its code, written by the deploy tool |
| `LauncherData\settings.psd1` | Your settings, copied from `examples\settings.example.psd1` |
| `LauncherData\logs\launcher.log` | The log of every run (see [Log](#log)); full or older logs are kept beside it as `launcher-<date>-<time>.log` |
| `LauncherData\backups\` | The first version of each file the launcher rewrites, and the version before its latest rewrite (`*.previous.*`), at its path below the stick folder; descriptor copies are disarmed |
| `LauncherData\backups\legacy\` | What `-MigrateSettings` moved there: the old settings file and the copies the launcher used to keep beside the VM files |
| `Launcher.previous\` | The one earlier launcher: the one that the last deploy replaced |
| `VMware\` | The VMware VM (`.vmx`) and its raw-disk descriptor |
| `VirtualBox\` | The VirtualBox home: `VirtualBox.xml`, the VM folder and its descriptor |

The table's paths can also lie in a folder below the drive's root; `Launcher` and
`LauncherData` sit side by side in it, and the path settings start from it.

## Boot area

The stick's boot area is sector 0, the MBR, with the native boot code, the disk signature by which
the launcher finds the stick and the partition table, and the gap after it up to the first
partition, where a boot loader such as GRUB keeps the rest of its code. In VMware and in
VirtualBox, the guest can read and write it, as before phase 8: a boot-loader install to the
whole disk, such as `grub-install` on the stick's device, or a partition editor, such as fdisk,
parted or GParted, changes the real stick. Do such a job with care, and keep a copy of the boot
area first.

The launcher does not mark the boot area read-only. A disk file that does so names the stick in
two extents, a read-only one in front and a writable one, and VirtualBox opens a device named
twice only once, with the first extent's access: it then refused every write of the guest, and
the guest stopped at its file-system check. One layout for both programs, without the protection,
was chosen over keeping it in VMware alone.

A partition editor must leave the Data partition where it is: the launcher checks where it
starts and ends, and refuses to start otherwise.

## Log

`LauncherData\logs\launcher.log` is text in the PC's ANSI code page, one line per line of a
message, each after a prefix with the local time to the millisecond, its UTC offset and the ID
of the process that wrote it:

```text
2026-11-12T08:15:02.123+01:00 [4120]  Asking for administrator rights
2026-11-12T08:15:06.904+01:00 [6732]  ----- Start VM -----
2026-11-12T08:15:06.911+01:00 [6732]  Launcher version v0.4.0
2026-11-12T08:15:08.320+01:00 [6732]  Stick found: disk 3 (\\.\PhysicalDrive3), drive X:, ID 5CA1AB1E
2026-11-12T08:15:08.702+01:00 [6732]  Using VMware
2026-11-12T08:15:09.115+01:00 [6732]  stick.vmdk already points at the stick
2026-11-12T08:15:09.180+01:00 [6732]  Started with VMware Workstation (...)
2026-11-12T08:15:09.182+01:00 [6732]  Timings: setup 14 ms, settings 31 ms, stick 1409 ms, choice 382 ms, checks 405 ms, files 21 ms, start 62 ms, total 2324 ms
2026-11-12T08:15:09.183+01:00 [6732]  ----- End: exit code 0 -----
```

- The message starts after the first two consecutive spaces, in the lines of launchers before
  phase 4 too (`yyyy-MM-dd HH:mm:ss` and two spaces). Every line of a message that spans lines
  has the prefix.
- A run starts with `----- Start VM -----`, or `----- Start VM (dry run) -----`, and ends with a
  `Timings:` line, which gives each step's duration in milliseconds, and `----- End: exit code N
  -----`, or `----- End (dry run): exit code N -----`. A run that has its start line but no End
  line was ended before it finished. The End line comes before the run's dialog: a dialog that
  fails adds a `STOPPED:` line after it, and the script then exits with 1; a lock that cannot be
  released adds a `Note:` line after it. Lines in which a dry run differs begin with `DRY RUN - `.
- The script logs a few stops itself, before a run begins: another run in progress at the
  request for administrator rights, a declined or failed request, a `PortableVM.psm1` that
  cannot be loaded, and an error that no step handles. Each is one `STOPPED:` line, with the
  error's details where there was one, and has no start or End line. A declined or failed request
  exits with 0, the others with 1.
- Before Windows asks for administrator rights, the launcher logs `Asking for administrator
  rights`; the elevated run follows under another process ID. A declined or failed request logs a
  `STOPPED:` line with `Error detail:` lines. When the request line is the last line of
  `launcher.log`, the elevated launcher did not run, and an elevated dry run shows why. A log
  that was moved aside can end with the request line of the run that moved it; that run's lines
  start the new `launcher.log`.
- When a start points a disk file at the stick, the line with the new layout is followed by one
  that says why, by kinds only and never a value from the stick, for example
  `stick.vmdk: rewritten because the disk device differs`. The kinds are the disk device, a size,
  a start offset, the access mode, the extent type, the number of extents, a missing or different
  `createType` line, and other line content. A file that differs only in blanks or tabs at the end
  of those lines, or in case, is left alone and logged as `already points at the stick`.
- An unexpected error adds `Error detail:`, `Error ID:` and `Error trace:` lines, which can name
  paths on the stick.
- When `launcher.log` holds 1 MiB or more, or its first line is in the format of a launcher before
  phase 4, the next run moves it to `launcher-<yyyyMMdd-HHmmss>.log` in the same folder and starts
  a new one. The launcher deletes no log.
- To compare runs, drop the prefixes and the `Timings:` lines.

## Requirements

- Windows 10 or 11 with Windows PowerShell 5.1.
- VMware Workstation or VirtualBox 7 on each PC where the stick is used.
- Administrator rights on that PC.

### On Linux

A Debian-based Linux with VirtualBox 7, PowerShell 7.4 or newer (`pwsh`), polkit (`pkexec` and
the desktop's password window), `setfacl` (package `acl`), and zenity or xmessage for the
messages. Without `pwsh` a double-click on the launcher file shows nothing, since no message can
be shown without it.

Start the VM with `Start VM.desktop`, beside `Start VM.cmd` on the stick's Data part. The deploy
puts it there and marks it hidden, so Windows' Explorer does not show it; the Linux file manager
still does. The deploy itself runs on Windows only.

- Open only the Data part in the file manager. A click on another partition of the stick in its
  side pane opens that partition, and a start then stops until it is closed: right-click it in the
  side pane and choose Unmount. The eject sign beside it would close the whole stick, the Data part
  included.
- Until the file manager trusts the launcher file, it shows it by its file name,
  `Start VM.desktop`, not as "Start VM", and asks before it runs it; Thunar 4.20 offers
  "Mark As Secure And Launch" there. A deploy that leaves the file as it is keeps that trust; a
  deploy that changes the file brings the question back once.
- Start it as your own user, never with sudo: VirtualBox would keep the VM's files as root's.
- The first start after each plug-in asks for the administrator password once, in the system's
  "Authenticate" window with Cancel and Authenticate. It gives your user access to the stick's
  whole disk until the stick is unplugged or ejected, or the PC restarts; nothing is installed on
  the PC.
- The read-only check runs on Linux too, from a clone of this repository and without the
  password, with the folder where the Data part is mounted:

  ```text
  pwsh -NoProfile -File ./tools/Test-StickState.ps1 -Target /media/<user>/<stick>
  ```

  Without `-Target` it looks below `/media` and `/run/media`. On Linux it also says whether your
  user may use the stick's disk already, so that the next start asks for no password, and which
  partitions in the VM's part of the stick are open.

## Settings

`tools\New-StickSettings.ps1` writes `LauncherData\settings.psd1` for a stick, run from a clone
of this repository with the stick plugged in and `X:\` as the folder that holds, or is to hold,
`Launcher` and `LauncherData`:

```text
powershell -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\New-StickSettings.ps1 -Target X:\
```

It reads the stick's identity as the launcher checks it and finds the one `.vmx`, `.vbox` and
`VirtualBox.xml` below that folder; `-VMwareVmx`, `-VirtualBoxVbox` and `-VirtualBoxHome` name
them when there are more. It writes the file only when there is none and only when each VM file
attaches one raw disk on the stick, and never replaces one. With `-Compare` it writes nothing on
the stick: it names the keys that differ from the settings there, and keeps the file it would
write below `%LOCALAPPDATA%\PortableVM\setup` on the PC. It needs no administrator rights and
prints key names, never values. Without `-Target` it takes the one folder with a `Launcher`
folder at a drive's root or one level below. It also says whether host I/O cache is on for the
VirtualBox controller that holds the stick disk; `-TurnOnHostIOCache` switches it on, changing
that one setting in the `.vbox` with copies below `LauncherData\backups`, and only while
VirtualBox is closed and the VM has no saved state or snapshots. On a stick that has settings,
give it with `-Compare`, since without `-Compare` the tool stops at the settings file there.

Or copy `examples\settings.example.psd1` from this repository to `LauncherData\settings.psd1` on
the stick, fill it in and delete its `IsExample` line; its comments say how to read each value.
Until then the launcher stops and says the file is still the example. The settings follow
schema 2 (`SchemaVersion = 2`): every value is checked before the launcher reads the PC, and a
value of the wrong type or an unknown word is refused rather than guessed. The path settings are
relative to the folder that holds `Launcher` and `LauncherData`, without a drive, `.` or `..`.
The VM's size settings, `VmSizing`, `VmCpus`, `VmMemoryGB`, `VmMaxCpus` and `VmMaxMemoryGB`, are
optional; a launcher from before request r9 refuses them, so remove them before going back to one.
`HideDataPartition` and `ProtectBootArea` are no longer used: a file may keep them, whatever
their value, and the log notes each. A launcher from before phase 8 refuses `ProtectBootArea`, so
remove it before going back to one.
`VMwareDisk`, `VirtualBoxDisk` and `VirtualBoxVmUuid` are optional: the launcher reads them from
the `.vmx` and the `.vbox`. Set one only to have the launcher check it; a value that differs
from the VM's file stops the start and names both. A launcher from before phase 7 still needs all
three.
Keep the file ASCII, or save it as UTF-8 with BOM; a file without a byte order mark that holds
other characters is refused. The file is read as data, so nothing in it runs.

## Install or update

`tools\Deploy-PortableVM.ps1` copies the launcher from a clone of this repository to a stick,
with `X:` as the stick's Data partition:

```text
powershell -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Deploy-PortableVM.ps1 -Target X:\
```

It needs a `LauncherData\settings.psd1` that passes the launcher's checks and refuses while a
VM runs on the PC. On a stick without a `Launcher` folder it installs the launcher. Otherwise
it builds the new launcher in `Launcher.new` and checks every copy against the clone before it
changes anything. Then the old `Launcher` becomes `Launcher.previous`, an older launcher `.cmd`
at the stick's root moves in there too, and `Start VM.cmd` takes its place. `LauncherData` and
the VM folders stay as they are. `-WhatIf` runs the checks only and says what it would remove.

Last, the deploy writes `Start VM.desktop`, the launcher file for Linux, at the stick's root when
it is missing or differs from the clone's, and marks it hidden. An equal file it leaves as it is.
The file never moves into `Launcher.previous`: it starts whichever launcher `Launcher` holds. A
`Start VM.desktop` that does not start the launcher, that is a folder, a link or read-only, or a
copy that a write of it left, stops the deploy before its first change. A deploy of the commit
that `Launcher` already holds only brings `Start VM.desktop` in line with the clone, if it
differs. If that last write fails, the new launcher is in place and the message says so.

A deploy keeps one earlier launcher, so no folder has to be moved by hand between deploys. A
deploy deletes one thing: the earlier launcher copy that the new `Launcher.previous` replaces, and
only when every file in it is what a deploy wrote. It never touches `LauncherData`, the VM files
or any other folder. The older copy waits as `Launcher.previous.remove` until the new launcher is
in place and checked. A `Launcher.previous` that holds anything else, such as the old settings
after a migration, stops the deploy before its first change, and the message says what to move
away. A changed `Launcher` stops it too while a `Launcher.previous` exists, because that
`Launcher` would become the only way back. If a deploy is cut off, the next one finishes the
removal or names the renames to do. A deploy of the commit that `Launcher` already holds, file
for file, stops before any change, so the earlier version stays in `Launcher.previous`, unless
`Start VM.desktop` needs to be brought in line.

A stick whose settings are still in `Launcher\settings.psd1`, from a launcher before phase 3,
needs one deploy with `-MigrateSettings`; try it with `-WhatIf` first, which prints the plan:

```text
powershell -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Deploy-PortableVM.ps1 -Target X:\ -MigrateSettings -WhatIf
```

It writes `LauncherData\settings.psd1` as schema 2 with every value and comment of the old file,
adds `-VmDisplayName` and `-GuestName` when you give them, and keeps a copy of the old file in
`LauncherData\backups\legacy\Launcher`. It moves `Launcher\launcher.log` to
`LauncherData\logs` and the copies the launcher used to keep beside the VM files
(`*.vmdk.orig`, `*.vbox.launcher-backup`, `VirtualBox.xml.launcher-backup`) to
`LauncherData\backups\legacy`, where it disarms the descriptor copies. Any other `*.orig` or
`*.launcher-backup` file stays where it is, and the report counts it. The code swap comes last,
so the old launcher works until then. If the migration stops before the code swap, remove what
its message names, if anything, and run the same command again: it keeps the
`LauncherData\settings.psd1` it wrote and moves what is left, also a log or copy that the old
launcher wrote in between. When the two settings files differ by then, it names the settings that
differ and asks you to make the files agree first. If it stops later, do what its message says;
the new launcher is in place by then. A settings file without a byte order mark whose values read
differently as UTF-8 and as ANSI is refused until it is saved with one.

To go back, rename `Launcher` to any other name, rename `Launcher.previous` to `Launcher`, and
move the old `.cmd` from it back to the stick's root. After a migration, `Launcher.previous`
still holds the old settings file, so the old launcher finds it; `Start VM.cmd` can stay. Going
back reaches one version. For an older one, check out that commit in the clone and deploy it.

## Public interface

What a stick, a script or a user may rely on between versions:

- `Start VM.cmd` at the stick folder starts the launcher; `Launcher\Start-PortableVM.ps1
  -DryRun` takes a real start's decisions without changing a VM file or starting anything,
  writing only its log, and needs administrator rights.
- While a start or a dry run runs, the launcher holds the named mutex
  `Global\PortableVM-Launcher`.
- Log lines start with the prefix that *Log* describes; the message follows the first two
  consecutive spaces.
- Exit codes: the launcher returns 0 when the VM started, is already running, or a dry run
  passed, in which a real start would not stop; else 1, also when another run of the launcher is
  in progress. The script that asks for administrator rights returns 0 once it has asked, also
  when the request was declined (the log says so), and 1 when another run held the lock.
  `tools\Deploy-PortableVM.ps1` returns 0 when done, 1 when it refused or failed;
  `tools\Get-StickInventory.ps1` 0 after its report, 2 when it cannot run;
  `tools\Compare-StickDryRun.ps1` 0 when the check passed, 1 when it refused or failed;
  `tools\Test-StickState.ps1` 0 when nothing needs attention, 1 when something does, 2 when it
  cannot run;
  `tools\New-StickSettings.ps1` 0 when it wrote the settings or they are the same, 1 when they
  differ or it wrote nothing, 2 when it cannot run;
  `tools\Find-PrivateData.ps1` 0 when clean, 1 on a finding, 2 when it cannot run.
- The settings are `LauncherData\settings.psd1` in schema 2; `examples\settings.example.psd1`
  lists every key with its default.
- `Launcher` holds code only, which each deploy replaces; `LauncherData` holds what the launcher
  keeps between runs, which a deploy leaves alone.
- `<file>.pvm-tmp` and `<file>.pvm-old` beside a file are the copies of a write that did not
  finish; the launcher asks whether to take the step that sets it right, and the deploy tool
  stops at them and names the step.
- `LauncherData\backups\removed\<date-time>` holds what the launcher's guided fix moved aside.

## Arm, verify, watch

While no VM runs, both disk files point at no disk: their raw-disk extents name the device
`\\.\PortableVM-disarmed`, which does not exist ("disarmed"). A VM started from VMware's or
VirtualBox's own window, or with another disk in the stick's place, then finds no disk and
writes nowhere. Only a start through the launcher points the disk file of the program it starts
at the stick ("armed"), right after reading the stick's identity once more.

After the start, the launcher checks that the VM runs: within 60 s, VMware must run a
`vmware-vmx` process for the VM's `.vmx`, or VirtualBox a VM process for its UUID. If not, it
points the disk file away from the stick again and says so. Then it stays in the background,
hidden and with the administrator rights it was given: no window stays open, and Task Manager
lists it as Windows PowerShell. It checks every 5 s whether the VM still runs; a check that fails for a moment is logged once and tried again, and after 60 s of
failed checks the launcher stops watching and says so, leaving the file armed. When the VM has
ended, it points the disk file away from the stick and logs how long the VM ran. After a
VirtualBox start it then waits up to 60 s for VirtualBox's background service to end and reads
the disk file once more: should the service have pointed it at the stick again, the log says so,
and the launcher points it away once more. Should the first try to point the file away fail
while the service still holds it, the launcher tries once more after that wait. Then it ends. A
start that stops after the arm, such as a VirtualBox that cannot start the VM, also points the
file away before it ends. Any stop that leaves the file pointed at the stick says so in its
message, and the log says why.

If the launcher is cut off while the VM runs (the PC crashes, the stick is pulled, you sign out,
or its Windows PowerShell process is ended in Task Manager), the disk file stays armed. The
read-only check then says "points at the stick: yes, although no VM runs" and needs attention,
and the next start through the launcher sets it right. A second `Start VM.cmd`
while the launcher watches finds its lock and says so.

## Known limits

The redesign removes these. Until then:

- **Never boot the stick another way while the VM is suspended or saved.** The resume would
  write the VM's old view of the disk over what changed in between, which can corrupt the
  guest's file system. Resume the VM through the launcher and shut the guest down first.
- **Start and resume the VM only through the launcher**, never from the VMware or VirtualBox
  window or library. Between runs the disk file names no disk ("Arm, verify, watch"), so such a
  start finds no disk; only a launcher cut off while the VM ran leaves it armed.
- **VirtualBox: keep "Use Host I/O Cache" on** for the controller that holds the raw disk. With
  it off, VirtualBox takes every volume of the stick offline, the Data partition included. A
  VirtualBox start stops when it is off.
- A second double-click while Windows still asks for administrator rights for the first one, or
  in the second after that, asks again. That second run then stops, saying that another run is in
  progress.
- A start keeps the lock until the VM has ended, so every double-click meanwhile says that another
  run is in progress.
- While a run waits for the answer to its resume question, or hangs, it keeps the lock too. Answer
  the question. A run that hangs while no VM runs shows no window: end its Windows PowerShell
  process in Task Manager, or sign out; the next run then takes the lock. While the VM runs, that
  process is the watch: leave it running.

## Development

The launcher's code is in `src`, the tools in `tools`, the tests in `tests`, the example
settings in `examples` and the CI stages in `ci`. The repository follows the repository standard
1.4.0, whose copies are listed in `.github/standard/MANIFEST`. CI runs the standard's checks (its
copies, the privacy rules over the tree, the version, the changelog and the pull request), then
three stages of this repository: `lint`, PSScriptAnalyzer in Windows PowerShell 5.1 on Windows;
`test`, every Pester test in Windows PowerShell 5.1 and in PowerShell 7 on Windows; and `system`,
the tests not tagged `WindowsOnly`, in PowerShell 7 on Linux. A skipped test fails CI. The
versions of Pester and PSScriptAnalyzer are those `.github/standard/bin/install-tools` pins. The
tests mock everything that reads the PC, so they never touch a disk or a VM. The two exceptions
run only in CI's `system` stage: the tests tagged `LoopDisk` use test disks made from image files
there, and those tagged `LinuxOnly` read the running Linux. Locally:

```text
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-checks.ps1
pwsh -NoProfile -File .\tests\run-checks.ps1
sh .githooks/privacy-scan --tracked
```

In PowerShell 7 on Windows, `run-checks.ps1` uses the pinned Pester and PSScriptAnalyzer that
are installed for Windows PowerShell, so one install serves both. When a pinned module is
installed nowhere, it stops and prints the one `Install-Module` line that installs it for the
current user.

The hooks refuse every denylist term in a commit or push. This also checks that no value of the
real settings file or of the denylists is in git's index or anywhere in the history; run it now
and then, and before a release:

```text
powershell -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Find-PrivateData.ps1 -History
```

A pull request that changes the launcher is checked on the stick before it is merged. The first
part of that check is one command, run from the clone at the pull request's pushed commit, with
the stick plugged in and no VM running:

```text
powershell -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Compare-StickDryRun.ps1 -Target X:\
```

It asks for administrator rights, deploys the clone between two dry runs and compares them. It
ends with `RESULT: PASSED` or `RESULT: FAILED - <reason>`;
[docs/stick-tests.md](docs/stick-tests.md) says how to read it.

To see how the stick stands at any time, without changing anything and without administrator
rights, run the read-only check:

```text
powershell -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Test-StickState.ps1 -Target X:\
```

It reports whether the settings pass, whether the stick is the configured one, writes that did
not finish, the VM files and their copies, whether each disk file points at the stick, saved
states, VirtualBox's VM list for Linux, which system started the VM last with VirtualBox, and the
last run in the log, by kinds and counts only. On Linux, see [On Linux](#on-linux). It ends with
`RESULT: OK`, `RESULT: ATTENTION - <what>` or `RESULT: FAILED - <reason>`.

[CONTRIBUTING.md](CONTRIBUTING.md) describes the workflow and the git hooks,
[SECURITY.md](SECURITY.md) the trust model, and [docs/stick-tests.md](docs/stick-tests.md) how
behaviour that needs a real raw disk is tested.

## Licence

MIT, see [LICENSE](LICENSE).
