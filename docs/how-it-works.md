# How it works

What the launcher checks and writes at each start, and why. The [README](../README.md) says how to
use it; [Reference](reference.md) lists the settings, the tools and the log.

- [Layout on the stick](#layout-on-the-stick)
- [Checks before a start](#checks-before-a-start)
- [Saved states](#saved-states)
- [The VM's size](#the-vms-size)
- [Arm, verify, watch](#arm-verify-watch)
- [Safe writes and copies](#safe-writes-and-copies)
- [Writes that did not finish](#writes-that-did-not-finish)
- [Boot area](#boot-area)

## Layout on the stick

The stick is MBR-partitioned with 512-byte sectors. The VM sees the sectors from 0 up to the end
of the Data partition. The Data partition is an NTFS partition that the PC mounts, and it holds the
launcher and the VM's files.

They sit in the stick folder: the folder that holds `Launcher` and `LauncherData` side by side. It
is the Data partition's root, or a folder below it.

- A tool that runs without `-Target` looks for the stick folder at a drive's root and one level
  below. Give `-Target` for a stick folder that lies deeper.
- The deploy always needs `-Target`.

The paths in this table start from the stick folder:

| Path | What it is |
|---|---|
| `Start VM.cmd` | The launcher to double-click on Windows |
| `Start VM.desktop` | The launcher file for Linux, hidden on Windows after a deploy there |
| `Launcher\` | The launcher's code, which each deploy replaces as a whole; no run writes here |
| `Launcher\Start-PortableVM.ps1` | The script that `Start VM.cmd` starts |
| `Launcher\PortableVM.psm1` | The launcher's checks and start steps |
| `Launcher\VERSION`, `Launcher\SHA256SUMS` | The deployed version and the hashes of its code, written by the deploy |
| `LauncherData\settings.psd1` | Your settings, written by the settings tool or copied from `examples\settings.example.psd1` |
| `LauncherData\logs\launcher.log` | The log of every run; full or older logs are kept beside it as `launcher-<date>-<time>.log` |
| `LauncherData\backups\` | Copies of the files the launcher rewrites, at their paths below the stick folder; see [Safe writes and copies](#safe-writes-and-copies) |
| `LauncherData\backups\legacy\` | What `-MigrateSettings` moved there: the old settings file and the copies an older launcher kept beside the VM files |
| `LauncherData\backups\removed\<date-time>` | What the guided fix put aside |
| `Launcher.previous\` | The one earlier launcher: the one that the last deploy replaced |
| `VMware\` | The VMware VM (`.vmx`) and its raw-disk descriptor |
| `VirtualBox\` | The VirtualBox home: `VirtualBox.xml`, the VM folder and its descriptor |
| `VirtualBox-linux\` | VirtualBox's home on Linux, which a start on Linux makes: its own `VirtualBox.xml` |

## Checks before a start

Each check stops the start with a message that says why.
The launcher:

- Asks for administrator rights, which a VM needs to use a physical disk.
- Runs once at a time on a PC. While a start or a dry run is in progress, another one stops and
  says so; a second double-click stops before it asks for administrator rights.
- Checks `LauncherData\settings.psd1` before it reads anything on the PC, without running
  anything in it, and names every wrong setting in one message.
- Finds the stick's disk number on the PC and checks that it is the configured stick. It checks
  the MBR disk signature, the size, the 512-byte sectors and the position of the Data partition it
  runs from.
- Refuses the PC's own Windows disk.
- Reads which raw-disk descriptor (`.vmdk`) the VM uses from its own `.vmx` or `.vbox`, and the
  VM's UUID from the `.vbox`. Settings that name them too must agree. It stops at a VM file that
  attaches no raw disk, more than one, or one outside the stick folder.
- Stops when it cannot tell whether the VM is saved:
  - the `.vmx` or `.vbox` is missing or cannot be read;
  - the `.vmx` lacks `config.version` or sets a safety key twice;
  - the `.vbox` is no valid XML.
- In VMware, refuses to start unless the `.vmx` has `suspend.disabled = "TRUE"` and
  `uuid.action = "keep"`, and says which line to add.
- Before a VirtualBox start, checks the stick's disk in the `.vbox`: host I/O cache must be on for
  its controller, and it must have no bandwidth group. Otherwise VirtualBox takes the stick's
  volumes away from Windows.
- In either program, checks that the PC has mounted no partition in the VM's part of the stick,
  before the Data partition. The guest could not write to it while the PC uses it.
- Refuses to start the VM in one program while it runs in the other, or while the other holds a
  saved or suspended state. When both hold one, it stops, says which one is newer, and leaves
  it to you to discard the other in its own program.
- Runs `vmware.exe` or `VBoxManage.exe` only when it is signed by its maker, since it runs them
  with administrator rights:
  - VMware, Inc. or Broadcom Inc. for VMware Workstation;
  - Oracle America, Inc. or Oracle Corporation for VirtualBox.
- Asks VirtualBox what the VM is doing. Each of these stops the start with what to do:
  - a VM that VirtualBox is still saving, stopping or snapshotting;
  - a VM it reports as stuck or lists as inaccessible;
  - a VirtualBox call that fails.

  It waits up to 30 seconds, only for VirtualBox's background service of your own Windows session.
- Stops when the PC would keep less than 2 GB of its memory with the VM running; see
  [The VM's size](#the-vms-size).
- Asks before it resumes a saved state; see [Saved states](#saved-states).
- Checks every VM file it would change before it changes the first one.
- Reads the stick's identity once more, right before it points the descriptor at the stick, and
  stops if the drive or the disk changed meanwhile. On Linux it reads it again after the
  administrator password, since the password window can wait while the stick is pulled out.

Then it changes the files:

- **The descriptor.** It points the descriptor at the stick's disk number, changing only its extent
  lines and `createType`. It stops at a descriptor it does not understand, or whose extent names a
  file, also through a long path such as `\\?\C:\...`. A missing VMware descriptor is created where
  the `.vmx` names it, with the adapter type of its controller.
- **The drive letter in the VirtualBox files.** When the stick folder lies below a drive's root, it
  fixes every quoted path below the stick folder, whatever its letter. When the stick folder is a
  drive's root, it fixes only the paths on the stick's old letter, so that a path on another drive
  never moves.
- **The same view in both programs.** The guest sees the Data partition as zeros, and its writes
  there are dropped. The rest of the VM's part, the stick's boot area included, is the guest's to
  read and write. The Data partition is blanked because Windows keeps using it while the VM runs,
  and VMware takes every volume it gives the guest away from Windows.

Messages name the VM and the guest system as `VmDisplayName` and `GuestName` in the settings say.
Without them they say "the VM" and "the guest". The dialog title is `VmDisplayName`, or
"Portable VM" without it.

The launcher logs every run, from the request for administrator rights to its exit code, with the
time each step took; see [Log](reference.md#log).

## Saved states

The launcher asks before it resumes a saved state it did not record: any VirtualBox save, or a
VMware suspend from before `suspend.disabled` was set, which VMware still resumes. Such a state
holds changes to the stick.

- No is the default answer.
- `SavedStatePolicy = 'Refuse'` in the settings makes the launcher stop instead of asking.
- With `Hypervisor = 'Auto'`, a saved VM is resumed in the program that saved it. A VM saved in one
  program is never started in the other.

## The VM's size

With `VmSizing = 'Auto'`, the default, the launcher sizes the VM to the PC in the program it starts:

| | Auto gives | Limits |
|---|---|---|
| CPUs | the PC's cores minus one, or its threads minus two, whichever is fewer | 2 to `VmMaxCpus` (default 8) |
| Memory | half the PC's memory, and no more than leaves the PC 6 GB | 4 to `VmMaxMemoryGB` (default 16) GB; the 4 GB floor wins on a small PC |

- It writes the `.vmx` or the `.vbox` only when the size differs, with copies as for any rewrite.
  It logs `VM size: <before> -> <after>`, or `VM size OK`.
- It leaves the size as it is, and says why, while the VM has a saved state, while VMware
  Workstation is open, or when the PC's numbers cannot be read.
- `VmSizing = 'Off'` leaves the VM's file alone. `'Fixed'` sets `VmCpus` and `VmMemoryGB` on every
  PC.
- A changing size is why the README's [Safety rules](../README.md#safety-rules) keep the guest's
  own hibernation off.

Whatever sized the VM, a start stops when the PC would keep less than 2 GB of its memory with the
VM running, and says why. It stops before it rewrites a VM file or asks about a saved state.

- A saved state that is too large for the PC stays as it is, to be resumed on a PC with more
  memory.
- When the PC's or the VM's memory cannot be read, a start on Windows goes on.

## Arm, verify, watch

While no VM runs, the disk file of each program points at no disk ("disarmed"), once the VM has run
through the launcher in that program. Their raw-disk extents name the
device `\\.\PortableVM-disarmed`, or `/dev/PortableVM-disarmed` after a run on Linux, which does
not exist. A VM started from VMware's or VirtualBox's own window, or with another disk in the
stick's place, then finds no disk and writes nowhere.

```mermaid
stateDiagram-v2
  [*] --> Disarmed
  [*] --> LeftArmed: a new VM, never started through the launcher in this program
  Disarmed --> Armed: start through the launcher, after the last identity check
  Armed --> Disarmed: the VM does not run within 60 s
  Armed --> Watching: the VM runs
  Watching --> Disarmed: the VM has ended
  Watching --> LeftArmed: 60 s of failed checks, or the launcher is cut off
  LeftArmed --> Disarmed: the next start through the launcher
```

1. **Arm.** Only a start through the launcher points the disk file of the program it starts at the
   stick, right after it reads the stick's identity once more. On Linux that read comes after the
   administrator password.
2. **Verify.** Within 60 seconds, VMware must run a `vmware-vmx` process for the VM's `.vmx`, or
   VirtualBox a VM process for its UUID. If not, the launcher points the disk file away again and
   says so.
3. **Watch.** The launcher stays in the background, hidden, with the administrator rights it was
   given. No window stays open, and Task Manager lists it as Windows PowerShell. It checks every 5
   seconds whether the VM still runs. A check that fails for a moment is logged once and tried
   again. After 60 seconds of failed checks it stops watching and says so, leaving the file armed.
4. **Disarm.** When the VM has ended, the launcher points the disk file away from the stick and
   logs how long the VM ran. After a VirtualBox start it then waits up to 60 seconds for
   VirtualBox's background service to end, and reads the disk file once more:
   - should the service have pointed it at the stick again, the log says so, and the launcher
     points it away once more;
   - should the first try to point the file away fail while the service still holds it, the
     launcher tries once more after that wait.

A start that stops after the arm, such as when VirtualBox cannot start the VM, also points the file
away before it ends. Any stop that leaves the file pointed at the stick says so in its message, and
the log says why.

If the launcher is cut off while the VM runs, the disk file stays armed. That happens when the PC
crashes, the stick is pulled, you sign out, or its Windows PowerShell process is ended in Task
Manager. The read-only check then says "points at the stick: yes, although no VM runs" and needs
attention. The next start through the launcher sets it right.

## Safe writes and copies

Before the launcher rewrites a VM file, it keeps two copies of it below `LauncherData\backups`:

| Copy | Replaced |
|---|---|
| the first version | never |
| the version before the latest rewrite, with `.previous` in its name | by the next rewrite |

A rewrite that fails puts back the copy it replaced. A copy of a raw-disk descriptor names a
disarmed device, so opening it by mistake reaches no disk.

Each rewrite goes this way, so that a crash or a pulled stick leaves the old or the new version,
never a mix:

1. It writes `<file>.pvm-tmp` beside the file, forces it onto the stick and reads it back.
2. The new version takes the file's place. The replaced version stays as `<file>.pvm-old` until
   the new one reads back from there.
3. Then `<file>.pvm-old` is removed, with up to three tries a second apart.

Bytes the launcher does not mean to change stay as they were, a byte order mark too.

A crash or a pulled stick can leave a `.pvm-tmp` or `.pvm-old` beside the file. So can a new
version that does not read back, or an old one that cannot be removed; then the start stops before
the VM starts.

A `.pvm-old` that three tries could not remove may go later by itself, for example when the program
that held it closes it. If the file or copy then holds exactly what was written, the start goes on,
and the log has a note.

## Writes that did not finish

The next start, in either program, stops at a `.pvm-tmp` or `.pvm-old` beside a VM file or beside
one of its copies below `LauncherData\backups`. It names the one step to take, such as removing the
`.pvm-tmp` or renaming the `.pvm-old` back. The step keeps the version from before that write, with
two exceptions:

- **When a backup copy's `.pvm-old` is identical to the VM file as it is now,** it keeps the backup
  copy. When that
  file is missing or cannot be read, it asks for the file first rather than guess.
- **Beside a raw-disk descriptor that is exactly its `.pvm-old` pointed away from the stick,** byte
  for byte, it keeps the descriptor and removes the `.pvm-old`, which names the stick's disk. When
  one of the two, or both, cannot be read, it asks to close the program that holds it. Before the
  fix removes such a `.pvm-old`, it checks this again.

The start shows that step as a question, with No as the default. It says what a Yes puts aside,
such as the file as it is now when the step puts its earlier version back.

- **On Yes** it takes exactly that step, checks the file again and goes on, and the start then
  makes its change again.
- **On No** it stops, and you can take the step by hand.
- While VMware, VirtualBox or VirtualBox's background service runs, it does not ask, and stops
  with the step.

The fix deletes nothing. A file the step removes goes to `LauncherData\backups\removed\<date-time>`,
under its path below the stick folder, from where you can move it back. Delete that folder when you
no longer need it.

## Boot area

The stick's boot area is sector 0 and the gap after it up to the first partition:

- sector 0, the MBR, holds the native boot code, the disk signature by which the launcher finds the
  stick, and the partition table;
- the gap is where a boot loader such as GRUB keeps the rest of its code.

In VMware and in VirtualBox the guest can read and write it. So these change the real stick:

- a boot-loader install to the whole disk, such as `grub-install` on the stick's device;
- a partition editor, such as fdisk, parted or GParted.

**Before such a job, keep a copy of the boot area, and do the job with care.** The launcher does not
copy it; a disk imaging tool can, from the start of the disk to the first partition. A partition
editor must leave the Data partition where it is: the launcher checks where it starts and ends, and
refuses to start otherwise.

The launcher does not mark the boot area read-only. A disk file that does so names the stick in two
extents, a read-only one in front and a writable one. VirtualBox opens a device named twice only
once, with the first extent's access. So it refuses every write of the guest, and the guest stops
at its file-system check. The launcher gives both programs one layout, without that protection,
rather than keep it in VMware alone.
