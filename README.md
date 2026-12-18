# portable-vm-launcher

A launcher for a virtual machine (VM) that lives on a USB stick and boots that stick as its disk.
You plug the stick into a PC with VMware Workstation or VirtualBox and double-click `Start VM.cmd`.

[![CI](https://github.com/Ochsyp/portable-vm-launcher/actions/workflows/ci.yml/badge.svg)](https://github.com/Ochsyp/portable-vm-launcher/actions/workflows/ci.yml)

The launcher checks that the disk really is your stick, points the VM's disk file at it and starts
the VM. It refuses to start when anything is unsafe, and says why in plain words. It runs on
Windows, and with VirtualBox on Linux too.

## Safety rules

Keep these rules every time. Breaking one can damage the guest's file system on the stick.

- **Start and resume the VM only through the launcher,** never from the VMware or VirtualBox window
  or library. Once the VM has run through the launcher in a program, that program's disk file
  names no disk between runs, so such a start finds none.
- **Never boot the stick another way while the VM is suspended or saved.** The resume would write
  the VM's old view of the disk over what changed in between. Resume the VM through the launcher
  and shut the guest down first.
- **Never pull the stick while the VM runs.** Shut the guest down from inside first.
- **VirtualBox: keep "Use Host I/O Cache" on** for the controller that holds the stick's disk.
  With it off, VirtualBox takes every volume of the stick away from the PC, the Data partition
  included. A VirtualBox start stops when it is off.
- **Keep the guest's own hibernation off.** A guest that hibernated with more memory may not wake
  with less.
- **Inside the guest, a partition editor or a boot-loader install to the whole disk changes the
  real stick.** Keep a copy of the boot area first: the part from the start of the disk to the
  first partition. The launcher does not copy it, and you need a disk imaging tool for it; see
  [Boot area](docs/how-it-works.md#boot-area).
- **Keep shared folders, drag and drop and a shared clipboard off** for this VM. The hypervisor
  runs with administrator rights, so these would act on the PC with them.

## What you need

| | Windows | Linux |
|---|---|---|
| System | Windows 10 or 11 with Windows PowerShell 5.1 | A current Linux; see [On Linux](#on-linux) |
| Hypervisor | VMware Workstation or VirtualBox 7 | VirtualBox 7 |
| Set up and update | Yes | Yes |
| Rights | Administrator rights on the PC | The administrator password, once per plug-in |
| Other | — | See [On Linux](#on-linux) |

You need the hypervisor on each PC where you use the stick. The stick needs:

- an MBR partition table and 512-byte sectors;
- the VM's partitions first, then an NTFS partition called the Data partition, which holds the
  launcher and the VM's files;
- the VM in both VMware and VirtualBox: the settings need its `.vmx` and its `.vbox`, and a start
  stops when either is missing. In each, its disk file is a raw-disk descriptor (`.vmdk`) on
  the stick;
- for VMware, the lines `suspend.disabled = "TRUE"` and `uuid.action = "keep"` in the VM's `.vmx`;
- for VirtualBox, host I/O cache on, as the safety rules say.

The launcher starts a VM that is already there; it does not create one. This repository has no
guide for creating the VM on the stick yet.

### On Linux

Any distribution works that has:

- Linux 5.15 or newer and util-linux 2.38 or newer;
- VirtualBox 7 and PowerShell 7.4 or newer (`pwsh`);
- polkit (`pkexec` and the desktop's password window) and `setfacl` (package `acl`);
- zenity or xmessage for the messages.

Without `pwsh` a double-click on the launcher file shows nothing, since no message can be shown
without it.

You start the VM with `Start VM.desktop`, beside `Start VM.cmd` on the stick's Data partition. The
deploy puts it there. A deploy on Windows marks it hidden, so Windows' Explorer does not show it.
Linux cannot set that mark, so Explorer shows the file after a deploy on Linux wrote it. The deploy
and the settings tool run on Linux as well.

- **Open only the Data partition** in the file manager. A click on another partition of the stick
  in its side pane opens that partition, and a start then stops until it is closed. To close it,
  right-click it in the side pane and choose Unmount. The eject sign beside it would close the
  whole stick, the Data partition included.
- **Trust the launcher file once.** Until the file manager trusts it, it shows the file as
  `Start VM.desktop`, not "Start VM", and asks before it runs it. Thunar 4.20 offers "Mark As
  Secure And Launch" there. A deploy that leaves the file as it is keeps that trust; a deploy that
  changes it brings the question back once.
- **Start it as your own user, never with sudo.** VirtualBox would keep the VM's files as root's.
- **The first start after each plug-in asks for the administrator password** in the system's
  "Authenticate" window with Cancel and Authenticate. It gives your user access to the stick's
  whole disk until the stick is unplugged or ejected, or the PC restarts. Nothing is installed on
  the PC.
- **The read-only check runs on Linux too,** from the unpacked release and without the password.
  `-Target` is the folder where the Data partition is mounted, here for a stick folder at its
  root:

  ```text
  pwsh -NoProfile -File ./tools/Test-StickState.ps1 -Target /media/<user>/<stick>
  ```

  On Linux it also says which partitions in the VM's part of the stick are open. It says too
  whether your user may use the stick's disk already, so the next start asks for no password.

## Get it

1. Download the zip of the newest release, and the `SHA256SUMS` beside it, from the
   [releases page](https://github.com/Ochsyp/portable-vm-launcher/releases). Take the release's
   zip, not GitHub's "Download ZIP" of a branch. That one holds the `VERSION` of the last
   release, so a deploy from it would name that version for newer code.
2. In PowerShell, in the download folder, print the zip's hash:

   ```text
   Get-FileHash -Algorithm SHA256 .\portable-vm-launcher-X.Y.Z.zip
   ```

3. Compare it with the zip's line in `SHA256SUMS`. **If they differ, stop:** delete the zip and
   download it again.
4. Unblock the zip, then unpack it with Extract All:

   ```text
   Unblock-File .\portable-vm-launcher-X.Y.Z.zip
   ```

   Without the unblock, Windows marks every unpacked file as downloaded, and the tools, which run
   with `-ExecutionPolicy RemoteSigned`, refuse to start.

On Linux, `sha256sum --check --ignore-missing SHA256SUMS` in the download folder does steps 2
and 3, and no unblock is needed.

With the GitHub CLI, `gh attestation verify <zip> --repo Ochsyp/portable-vm-launcher` also shows
that GitHub Actions built the zip from this repository.

The commands below run in the folder that holds `README.md` and `tools`. A clone of this repository
works the same way, and also holds the tests and the stick checks of a pull request.

## Set up a stick

Run these steps with the stick plugged in. They run on Windows and on Linux, with the Linux
commands under each step. On Linux run them in a terminal, as your own user, not with `sudo`.

In the examples `X:\` is the stick folder: the folder that holds, or is to hold, `Launcher` and
`LauncherData`. It is the Data partition's root, or a folder one level below it. On Linux the
Data partition is mounted below `/media/<user>` or `/run/media/<user>`, and the Linux examples
write `<stick folder>`.
[Layout on the stick](docs/how-it-works.md#layout-on-the-stick) says what lies where.

**Make sure `X:` is the stick's Data partition.** The settings name the disk that holds this
folder, and a start then gives that disk to the VM. The tools refuse only the PC's own system
disk. `Get-Partition -DriveLetter X | Get-Disk` shows the disk's name and size; on Linux,
`lsblk -o NAME,SIZE,MODEL,MOUNTPOINTS` shows which disk holds the stick folder.

1. **Write the settings.** The settings tool reads the stick's identity and the VM's files, and
   writes `LauncherData\settings.psd1`. It needs no administrator rights. On a stick that already
   has settings, add `-Compare`: then it writes no settings and names the keys that differ.

   ```text
   powershell -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\New-StickSettings.ps1 -Target X:\
   ```

   ```bash
   pwsh -NoProfile -File ./tools/New-StickSettings.ps1 -Target '<stick folder>'
   ```

   [Settings](docs/reference.md#settings) lists every key and the tool's other options.
2. **Shut down every VM on the PC.** The deploy refuses while a VM runs.
3. **Try the deploy first with `-WhatIf`.** It runs every check and says what it would change and
   remove, and changes nothing:

   ```text
   powershell -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Deploy-PortableVM.ps1 -Target X:\ -WhatIf
   ```

   ```bash
   pwsh -NoProfile -File ./tools/Deploy-PortableVM.ps1 -Target '<stick folder>' -WhatIf
   ```

4. **Deploy.** Run the same line without `-WhatIf`. It copies the launcher to the stick, checks
   every copy, and keeps the launcher it replaces as `Launcher.previous`:

   ```text
   powershell -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Deploy-PortableVM.ps1 -Target X:\
   ```

5. **Check the stick** with the read-only check below. On a new stick it ends with
   `RESULT: ATTENTION` for each disk file that still points at the stick; otherwise it should end
   with `RESULT: OK`.

On a new stick, each program's disk file points at the stick until the first start through the
launcher in that program has ended. Until then a start from that program's own window would reach
the stick. Start the VM once through the launcher in each program, and shut the guest down. For
the VirtualBox start on a PC with both programs, set `Hypervisor = 'VirtualBox'` in the settings,
and set it back afterwards. Then check again.

To update the launcher later, unpack the new release and repeat steps 2 to 5, on Windows or on
Linux; the settings stay as they are. On Linux, eject the stick in the file manager before you
unplug it.
[Install and update](docs/install-and-update.md) says what the deploy keeps, what stops it, and
how to go back to the previous launcher.

## Use it

### Start the VM

- **Windows:** double-click `Start VM.cmd` in the stick folder, and allow the administrator
  rights. A VM needs them to use a physical disk.
- **Linux:** double-click `Start VM.desktop` in the stick folder, as your own user.

With `Hypervisor = 'Auto'`, the default, the launcher resumes a saved VM in the program that saved
it. Otherwise it takes VMware Workstation if the PC has it and the VM has a `.vmx`, else
VirtualBox; on Linux it is always VirtualBox. It runs once at a
time on a PC: a second double-click says that another run is in progress.

1. The launcher checks the settings, the stick's identity, the VM's files and the PC. Any failed
   check stops it before it changes anything, with a message that says why.
2. It points the disk file of the program it starts at the stick ("arms" it) and starts the VM.
3. If the VM does not run within 60 seconds, it points the file away again and says so.
4. Otherwise it stays in the background, hidden, and checks every 5 seconds whether the VM still
   runs.
5. When the VM has ended, it points the disk file away from the stick ("disarms" it) and ends.

[How it works](docs/how-it-works.md) lists every check and what each step writes.

### Check the stick

The read-only check shows how the stick stands at any time. It writes, moves and starts nothing,
and needs no administrator rights. Run it after a start, before a deploy, or whenever something
looks wrong.

On Windows as below; on Linux, the command in [On Linux](#on-linux):

```text
powershell -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Test-StickState.ps1 -Target X:\
```

It ends with one of these lines:

| Last line | Exit code | Means |
|---|---|---|
| `RESULT: OK - nothing needs attention` | 0 | All is well |
| `RESULT: ATTENTION - <what needs it>` | 1 | Read what it names; [What can go wrong](#what-can-go-wrong) says what to do |
| `RESULT: FAILED - <reason>` | 2 | The check could not run |

[The read-only check](docs/reference.md#the-read-only-check) lists everything it reports.

### Try a start without starting: the dry run

A dry run takes every decision of a real start and logs what would change, without changing a VM
file or starting anything. Run it from an elevated PowerShell; here the stick folder is the root of
`X:`. [Dry run](docs/reference.md#dry-run) has the details, and how to read it.

```text
powershell -NoProfile -ExecutionPolicy Bypass -File X:\Launcher\Start-PortableVM.ps1 -DryRun
```

## What can go wrong

The launcher stops with a message that names the problem and the step to take. These are the
common cases:

| What you see | What to do |
|---|---|
| "Another run is in progress" | A start holds the lock until the VM ends. A double-click during the first administrator prompt, or just after it, brings a second prompt; that run then stops this way. |
| A question about a write that did not finish | A crash or a pulled stick cut off a write. No is the default and stops; Yes takes the one step it names. See [Writes that did not finish](docs/how-it-works.md#writes-that-did-not-finish). |
| A question about resuming a saved state | No is the default. Answer Yes only if you did not boot the stick another way since the VM was saved. |
| The read-only check says a disk file "points at the stick: yes, although no VM runs" | The launcher was cut off while the VM ran, or the VM never started through it yet. The next start through the launcher sets it right. |
| A stop because the Data partition is open read-only on Linux | With a Windows PC, open and eject the stick there. Without one, see [A read-only Data partition](docs/reference.md#a-read-only-data-partition). |
| A stop because Windows or Linux has a partition of the VM's part open | Close it: on Linux, Unmount it in the file manager's side pane. |
| A stop because host I/O cache is off (the VM needs no saved state or snapshots for the fix) | Close VirtualBox and wait a minute. Then run the command of [Set up a stick](#set-up-a-stick) step 1, on Windows or on Linux, with `-Compare -TurnOnHostIOCache` added. |
| A stop because the stick's disk has a bandwidth group in VirtualBox | Set its bandwidth group to none, as the message says. |
| A stop because the VM runs in the other program | Shut the VM down in the program that runs it. |
| A stop because the other program holds a saved state | Start through the launcher with `Hypervisor = 'Auto'`, on a PC with that program: the launcher resumes the VM there. Shut the guest down, then start again. |
| A stop because both programs hold a saved state | The message says which is newer. Discard the other in its own program. |
| A stop for too little memory | The PC would keep less than 2 GB with the VM running. Use a PC with more memory; see [The VM's size](docs/how-it-works.md#the-vms-size). |
| A run hangs and shows no window, while no VM runs | End its Windows PowerShell process in Task Manager, or sign out; the next run then takes the lock. While a VM runs, that process is the watch: leave it running. |

A run that waits for an answer to its resume question keeps the lock too: answer the question.
The log, `LauncherData\logs\launcher.log`, records every run; see [Log](docs/reference.md#log).

## Repository layout

- `src/`: the launcher, which the deploy copies into the stick's `Launcher` folder.
- `tools/`: the deploy, the settings tool, the read-only check, the inventory and their shared code.
  `Compare-StickDryRun.ps1` is for contributors, and the release zip leaves it out.
- `examples/`: the example settings.
- `docs/`: the pages below; `writing.md` and `stick-tests.md` are for contributors, not in the zip.
- `tests/`, `ci/`, `.github/` and `.githooks/`: the tests, CI and the repository standard, for
  contributors; the release zip leaves them out.

## Where the details are

- [How it works](docs/how-it-works.md): every check before a start, arming and watching, safe
  writes, the VM's size, the boot area and the layout on the stick.
- [Reference](docs/reference.md): the settings, the tools and their exit codes, the log, the dry
  run and what stays the same between versions.
- [Install and update](docs/install-and-update.md): the deploy in detail, going back, and moving
  the settings of an old launcher.
- [CHANGELOG.md](CHANGELOG.md): what each release changed.
- [SECURITY.md](SECURITY.md): how to report a problem, and the trust model.
- [CONTRIBUTING.md](https://github.com/Ochsyp/portable-vm-launcher/blob/main/CONTRIBUTING.md): how
  a change is made and checked.

## Licence

MIT, see [LICENSE](LICENSE).
