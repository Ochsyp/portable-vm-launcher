# Reference

The settings, the tools, the log and what a stick or a script may rely on between versions. The
[README](../README.md) says how to use the launcher; [How it works](how-it-works.md) explains the
checks.

- [Settings](#settings)
- [Tools and exit codes](#tools-and-exit-codes)
- [The read-only check](#the-read-only-check)
- [A read-only Data partition](#a-read-only-data-partition)
- [Dry run](#dry-run)
- [Log](#log)
- [What stays the same between versions](#what-stays-the-same-between-versions)

In the examples, `X:\` is the stick folder: the folder that holds `Launcher` and `LauncherData`.

## Settings

The settings are `LauncherData\settings.psd1` in the stick folder. There are two ways to write
them.

**The settings tool.** Run it from the unpacked release with the stick plugged in:

```text
powershell -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\New-StickSettings.ps1 -Target X:\
```

On Linux, in a terminal, as your own user:

```bash
pwsh -NoProfile -File ./tools/New-StickSettings.ps1 -Target '<stick folder>'
```

- It reads the stick's identity as the launcher checks it, and finds the one `.vmx`, `.vbox` and
  `VirtualBox.xml` below the stick folder. It leaves out the VirtualBox home that a start on Linux
  makes beside the settings' one, named like it with `-linux` added.
- When there are more, name them with `-VMwareVmx`, `-VirtualBoxVbox` and `-VirtualBoxHome`. Give
  each by its path from the stick folder, such as `VirtualBox`, or in full. `-VirtualBoxHome`
  names the folder that holds `VirtualBox.xml`, not the file.
- It writes the file only when there is none, and only when each VM file attaches one raw disk on
  the stick. It never replaces a settings file.
- It needs no administrator rights, and prints key names, never values. On Linux it refuses to run
  as root, since the files it writes would then be root's.
- It refuses a folder on the PC's own system disk. On Linux it also refuses a Data partition that
  Linux opened read-only, unless `-Compare` alone writes nothing on the stick.
- Without `-Target` it takes the one folder with a `Launcher` folder at a drive's root or one level
  below. On Linux it looks below `/media` and `/run/media`. So a new stick without a launcher needs
  `-Target`.

Its options:

| Option | What it does |
|---|---|
| `-Compare` | Writes no settings on the stick. Names the keys that differ from the stick's settings, and keeps the file it would write on the PC, in the folder below. |
| `-TurnOnHostIOCache` | Switches host I/O cache on for the VirtualBox controller that holds the stick's disk. See below. |

On a stick that has settings, give `-Compare`: without it the tool stops at the settings file
there. `-Compare` keeps its file below `%LOCALAPPDATA%\PortableVM\setup` on Windows. On Linux it
keeps it below `~/.local/state/PortableVM/setup`, or below `$XDG_STATE_HOME/PortableVM/setup` when
that is set.

The tool also says whether host I/O cache is on for that controller. `-TurnOnHostIOCache` changes
that one setting in the `.vbox`, with copies below `LauncherData\backups`. It does so only while
VirtualBox is closed and the VM has no saved state or snapshots, on Windows and on Linux alike.

Its last line is `RESULT: WRITTEN`, `SAME`, `DIFFERENT`, `NOT WRITTEN - <why>` or
`FAILED - <why>`.

**By hand.** Copy `examples\settings.example.psd1` to `LauncherData\settings.psd1` on the stick,
fill it in and delete its `IsExample` line. Its comments say how to read each value. Until the line
is gone, the launcher stops and says the file is still the example.

The keys, with their defaults:

| Key | Default | What it sets |
|---|---|---|
| `SchemaVersion` | `2` | The file's format; the launcher reads only schema 2 |
| `VmDisplayName`, `GuestName` | "the VM", "the guest" | How messages name the VM and the guest system; up to 40 characters each. The dialog title is `VmDisplayName`, or "Portable VM" without it |
| `Hypervisor` | `'Auto'` | `'Auto'`, `'VMware'` or `'VirtualBox'`; see [Saved states](how-it-works.md#saved-states) |
| `VMwareView` | `'Window'` | `'Window'` or `'FullScreen'`, for VMware |
| `SavedStatePolicy` | `'Ask'` | `'Ask'` before a saved state is resumed, or `'Refuse'` to stop instead |
| `StickMbrSignature`, `StickSectors`, `VmSectors`, `DataPartitionStart` | none | The stick's identity; the example's comments say how to read each value |
| `VirtualBoxHome`, `VirtualBoxVbox` | none | VirtualBox's home folder and the VM's `.vbox` |
| `VMwareVmx` | none | The VM's `.vmx` |
| `VirtualBoxVmUuid`, `VirtualBoxDisk`, `VMwareDisk` | read from the VM's files | Optional; see below |
| `VmSizing` | `'Auto'` | `'Auto'`, `'Off'` or `'Fixed'`; see [The VM's size](how-it-works.md#the-vms-size) |
| `VmMaxCpus`, `VmMaxMemoryGB` | `8`, `16` | The limits of `'Auto'` |
| `VmCpus`, `VmMemoryGB` | none | The size for `'Fixed'` |

The rules for the file:

- Every value is checked before the launcher reads the PC. A value of the wrong type or an unknown
  word is refused rather than guessed.
- The path settings are relative to the stick folder. They use `\` or `/`, and have no drive
  letter, no `.` or `..` part and no part that ends in a dot or a blank.
- The VM's size settings are optional.
- `VMwareDisk`, `VirtualBoxDisk` and `VirtualBoxVmUuid` are optional: the launcher reads them from
  the `.vmx` and the `.vbox`. Set one only to have the launcher check it. A value that differs from
  the VM's file stops the start and names both.
- The launcher ignores `HideDataPartition` and `ProtectBootArea`. A file may keep them, whatever
  their value, and the log notes each on every start.
- Keep the file ASCII, or save it as UTF-8 with BOM. A file without a byte order mark that holds
  other characters is refused.

## Tools and exit codes

Run each tool from the top of the unpacked release, or of a clone, as shown in the README. The
tools marked "clone only" are not in the release zip.

| Tool | What it does | Exit codes |
|---|---|---|
| `Launcher\Start-PortableVM.ps1`, which `Start VM.cmd` starts | Starts the VM; `-DryRun` takes a start's decisions only | 0 when the VM started, already runs, or a dry run passed; else 1, also when another run is in progress |
| `tools\New-StickSettings.ps1` | Writes or compares the settings | 0 when it wrote the settings or they are the same; 1 when they differ or it wrote nothing; 2 when it cannot run |
| `tools\Deploy-PortableVM.ps1` | Copies the launcher to the stick | 0 when done; 1 when it refused or failed |
| `tools\Test-StickState.ps1` | The read-only check | 0 when nothing needs attention; 1 when something does; 2 when it cannot run |
| `tools\Get-StickInventory.ps1` | Lists what the launcher relies on, as yes, no or unknown | 0 after its report; 2 when it cannot run |
| `tools\Compare-StickDryRun.ps1` (clone only) | The stick check of a pull request | 0 when the check passed; 1 when it refused or failed |

`Start VM.cmd` itself returns at once, before the launcher has run. The script that asks for
administrator rights returns 0 once it has asked, also when the request
was declined (the log says so). It returns 1 when another run held the lock.

The inventory tool takes the stick folder as `-Root`, not `-Target`:

```text
powershell -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Get-StickInventory.ps1 -Root X:\
```

Its lines hold a check and yes, no or unknown, never a value read from the stick or the PC.

## The read-only check

`tools\Test-StickState.ps1` reads the stick with the launcher's own module and changes nothing. It
writes no file, on the stick or on the PC, and needs no administrator rights. The README gives its
commands for Windows and Linux.

For a stick folder one level below the Data partition's root, add its name to the `-Target` path.
Without `-Target` it looks for the stick folder at a drive's root and one level below; on Linux,
below `/media` and `/run/media`.

Each line is a check and a kind, a yes or no, or a count. It reports:

- whether the settings pass the launcher's checks, and whether the stick is the configured one
  (unknown when the system does not say which disk it is);
- on Linux, whether your user may read and write the stick's disk already, so that the next start
  asks for no password. The system's program `test` tells this without opening the disk;
- writes that did not finish, not counting what a guided fix put aside;
- whether the next start would ask about or stop at such a write, and what a deploy left;
- for the VMware and VirtualBox disk files, the `.vbox` file and `VirtualBox.xml`: whether each is
  there, with its first copy and its `.previous` copy;
- whether a disk file's copies name no raw disk;
- whether each disk file points at the stick, and if not, why the next start rewrites it, in the
  same words as the log;
- saved states in VMware and VirtualBox;
- on Linux, which partitions in the VM's part of the stick are open: mounted, used as swap, or
  opened by LVM, RAID or encryption; on Windows, how many are mounted;
- whether VirtualBox's VM list for Linux is there and names the VM;
- which system the record of the last start with VirtualBox names, with or without VirtualBox's
  main version;
- the last run in the log: a start or a dry run, how many days ago, and the program it used;
- that run's end, whether it stopped, and the kinds of its lines;
- whether a declined request for administrator rights, or a stop without a run, came after it.

An answer the check cannot give at the moment, such as for a disk file that a running VM holds, is
`unknown`. The rest of the report still shows.

The result comes from the stick's state alone:

- A disk file that does not point at the stick needs no attention, since the next start points it
  there.
- A `Note:` line in the last run does not change the result line, so read the kinds of line listed
  for the last run as well.

## A read-only Data partition

On Linux the launcher and the settings tool stop, and write nothing, when Linux opened the stick's
Data partition read-only. What the drivers' documentation says, not tried on a stick for this
page:

- ntfs-3g, which shows as `fuseblk`, opens it read-only after Windows hibernated or used fast
  startup with the stick plugged in.
- ntfs3 has an option to mount "even if volume is marked dirty". So a partition that was not
  closed cleanly, as after a stick was pulled out, may not open for writing without it.
- Other drivers, such as a newer in-kernel `ntfs`, may behave otherwise.

This shows which driver opened the Data partition, in the `FSTYPE` column, and `ro` in `OPTIONS`:

```bash
findmnt -t fuseblk,ntfs3,ntfs -o TARGET,FSTYPE,OPTIONS
```

**With a Windows PC** plug the stick in, wait until Windows has opened it, then eject it there.
If a Windows PC hibernated or used fast startup with the stick plugged in, start that Windows and
shut it down fully. With `fuseblk` that is the likely cause.

**Without Windows** use `ntfsfix`, a tool from the NTFS tools of ntfs-3g. Distributions ship it
in a package named after ntfs-3g or ntfsprogs. When a hibernated or fast-started Windows holds the
stick, `ntfsfix` throws away what that Windows kept for it, such as the last changes to files. Use
it then only when that Windows PC is gone for good.

1. Shut down every VM. In the file manager, right-click the Data partition in the side pane and
   choose Unmount. Do not eject the stick: it must stay plugged in.
2. Find the Data partition: the stick's partition with `ntfs` as its file system.

   ```bash
   lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS
   ```

   Its `MOUNTPOINTS` column must be empty. If it is not, unmount it first; `ntfsfix` must not run
   on a mounted partition.
3. Run `ntfsfix` on that partition, with its name from `lsblk` in place of `<name>`. `pkexec`
   asks for the administrator password, as a start of the launcher does:

   ```bash
   pkexec ntfsfix -d /dev/<name>
   ```

4. Unplug the stick and plug it in again. Then run [the read-only check](#the-read-only-check).

What `ntfsfix` does, as its manual says: it fixes some basic faults, empties the NTFS journal,
and with `-d` clears the mark that the partition needs a check. It is not Windows' `chkdsk` and
repairs no damage. Emptying the journal can lose the last changes before the stick was pulled
out. A write of the launcher's that was cut off this way shows as a
[write that did not finish](how-it-works.md#writes-that-did-not-finish).

## Dry run

`-DryRun` takes the decisions of a real start and logs what would change. It changes no VM file and
starts nothing.

- It still adds its lines to the log, and may move a full or old-format log aside.
- It needs administrator rights, as a real start has them, and stops without them.
- It asks no question, neither whether to set right a write that did not finish nor whether to
  resume a saved state. It logs that a real start would ask.
- It does not ask VirtualBox for the VM list or the VM's state after it has checked the files,
  since that would start VirtualBox's background service with the stick's files. While that
  service runs, it waits for it like a real start.

How it ends:

- Where a real start would stop, it logs `DRY RUN - a real start would stop here: ...`, carries on
  with the other checks, and ends with the first such message.
- Some stops leave nothing to check after them, such as settings with problems, another disk at the
  drive letter, a missing hypervisor or another run in progress. They end a dry run with a
  `STOPPED:` line, as they end a real start. After an earlier would-stop line, the dry run still
  exits with that line's message.
- A dry run exits with 1 exactly when its log has such a line.

## Log

`LauncherData\logs\launcher.log` is text in the PC's ANSI code page. Each line of a message has a
prefix: the local time to the millisecond, its UTC offset and the ID of the process that wrote it.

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

How to read it:

- **The message** starts after the first two consecutive spaces. This holds for the older prefix
  of early launchers too, `yyyy-MM-dd HH:mm:ss` and two spaces.
- **A run** starts with `----- Start VM -----`, or `----- Start VM (dry run) -----`. It ends with a
  `Timings:` line, which gives each step's duration in milliseconds, and
  `----- End: exit code N -----`, or `----- End (dry run): exit code N -----`. A run with a start
  line but no End line was ended before it finished.
- **The dialog** comes after the End line. A dialog that fails adds a `STOPPED:` line after it, and
  the script then exits with 1. A lock that cannot be released adds a `Note:` line after it.
- **`DRY RUN - `** begins the lines in which a dry run differs.
- **`Note:`** tells of something that did not stop the run, such as Memory Integrity, which makes
  the VM run on top of Hyper-V, or a setting the launcher ignores.
- **`Asking for administrator rights`** comes before Windows asks; the elevated run follows under
  another process ID. When that line is the last line of `launcher.log`, the elevated launcher did
  not run, and an elevated dry run shows why.
- **A rewritten disk file** gets a line with the new layout, then one that says why, by kinds only
  and never a value from the stick, for example
  `stick.vmdk: rewritten because the disk device differs`. A file that differs only in blanks or
  tabs at the end of those lines, or in case, is left alone and logged as
  `already points at the stick`.
- **`Error detail:`, `Error ID:` and `Error trace:`** lines follow an unexpected error. They can
  name paths on the stick.
- **To compare runs,** drop the prefixes and the `Timings:` lines.

The kinds of reason for a rewrite are:

- the disk device;
- a size, or a start offset;
- the access mode, or the extent type;
- the number of extents;
- a missing or different `createType` line;
- other line content.

The script logs a few stops itself, before a run begins. Each is one `STOPPED:` line, with the
error's details where there was one, and has no start or End line:

| Stop | Exit code |
|---|---|
| another run in progress at the request for administrator rights | 1 |
| a declined or failed request, with `Error detail:` lines | 0 |
| a `PortableVM.psm1` that cannot be loaded | 1 |
| an error that no step handles | 1 |

A full log is moved aside when `launcher.log` holds 1 MiB or more, or when its first line has the
older prefix. The next run moves it to `launcher-<yyyyMMdd-HHmmss>.log` in the same folder and
starts a new one. A log that was moved aside can end with the request line of the run that moved it;
that run's lines start the new `launcher.log`. The launcher deletes no log.

## What stays the same between versions

A stick, a script or a user may rely on these:

- `Start VM.cmd` in the stick folder starts the launcher.
- `Launcher\Start-PortableVM.ps1 -DryRun` changes no VM file and starts nothing; [Dry run](#dry-run)
  says the rest.
- While a start or a dry run runs, the launcher holds the named mutex `Global\PortableVM-Launcher`.
- Log lines start with the prefix that [Log](#log) describes; the message follows the first two
  consecutive spaces.
- The exit codes in [Tools and exit codes](#tools-and-exit-codes).
- The settings are `LauncherData\settings.psd1` in schema 2. `examples\settings.example.psd1` lists
  every key with its default.
- `Launcher` holds code only, which each deploy replaces. `LauncherData` holds what the launcher
  keeps between runs, which a deploy leaves alone.
- `<file>.pvm-tmp` and `<file>.pvm-old` beside a file are the copies of a write that did not
  finish. The launcher asks whether to take the step that sets it right, and the deploy stops at
  them and names the step.
- `LauncherData\backups\removed\<date-time>` holds what the launcher's guided fix moved aside.
