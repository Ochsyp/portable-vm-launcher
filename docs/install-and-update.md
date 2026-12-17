# Install and update

What the deploy does on the stick, what stops it, and how to go back. The README's
[Set up a stick](../README.md#set-up-a-stick) gives the steps; this page adds the details.

- [The deploy](#the-deploy)
- [What stops a deploy](#what-stops-a-deploy)
- [Go back to the previous launcher](#go-back-to-the-previous-launcher)
- [Move the settings of an old launcher](#move-the-settings-of-an-old-launcher)

In the examples, `X:\` is the stick folder: the folder that holds `Launcher` and `LauncherData`.
On Linux it is the folder where the stick's Data partition is mounted.

## The deploy

`tools\Deploy-PortableVM.ps1` copies the launcher from the unpacked release, or a clone, to the
stick. It runs on Windows and on Linux, and always needs `-Target`. **Shut down every VM on the PC
first,** and try it with `-WhatIf`, which runs the checks only and says what it would remove:

```text
powershell -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Deploy-PortableVM.ps1 -Target X:\ -WhatIf
```

On Linux, run it in PowerShell 7 as your own user:

```bash
pwsh -NoProfile -File ./tools/Deploy-PortableVM.ps1 -Target '<stick folder>' -WhatIf
```

Then run the same line without `-WhatIf`. It needs a `LauncherData\settings.psd1` that passes the
launcher's checks.

On Linux the deploy also:

- refuses to run as root, as with `sudo`: the launcher's files would then be root's;
- looks for running VMs among the processes of every user;
- forces the stick folder onto the disk when it is done, also when it stopped part way. Eject the
  stick in the file manager before you unplug it all the same;
- leaves the hidden mark of `Start VM.desktop` as it is, since Linux cannot set it.

```mermaid
flowchart TD
  A[Deploy] --> K{Checks pass?}
  K -->|no| X[Stop before the first change]
  K -->|yes| B{Launcher folder on the stick?}
  B -->|no| C[Install the launcher and Start VM.cmd]
  B -->|yes| D[Build Launcher.new and check every copy]
  D -->|a copy differs| X
  D -->|all pass| E[Launcher becomes Launcher.previous]
  E --> F[Launcher.new becomes Launcher; the .cmd moves to Launcher.previous]
  F --> G[Remove the older copy]
  C --> H[Write Start VM.desktop]
  G --> H
```

1. It runs its checks first; [What stops a deploy](#what-stops-a-deploy) lists them. On a stick
   without a `Launcher` folder, it then installs the launcher.
2. Otherwise it builds the new launcher in `Launcher.new`, and checks every copy against the
   release before it changes anything.
3. The old `Launcher.previous` becomes `Launcher.previous.remove`, and the old `Launcher` becomes
   `Launcher.previous`.
4. The new launcher takes the place of `Launcher`. Then the launcher `.cmd` in the stick folder,
   `Start VM.cmd` or an older one, moves into `Launcher.previous`, and the new `Start VM.cmd` takes
   its place.
5. It removes the launcher copy that the new `Launcher.previous` replaced, and writes
   `Start VM.desktop`.

What it keeps and deletes:

- It keeps one earlier launcher, so no folder has to be moved by hand between deploys.
- It deletes one thing: the earlier launcher copy that the new `Launcher.previous` replaces, and
  only when every file in it is what a deploy wrote. That copy waits as `Launcher.previous.remove`
  until the new launcher is in place and checked.
- It never touches `LauncherData`, the VM files or any other folder.

**`Start VM.desktop`.** Last, the deploy writes the launcher file for Linux in the stick folder when
it is missing or differs from the release's, and on Windows marks it hidden. An equal file it leaves as it is,
so the file manager on Linux keeps trusting it. The file never moves into `Launcher.previous`: it
starts whichever launcher `Launcher` holds. If that last write fails, the new launcher is in place
and the message says so.

**The version.** A deploy from the unpacked release writes `v` and its `VERSION` into the stick's
`Launcher\VERSION`. A deploy from a clone at a release's tag writes the tag.

## What stops a deploy

Each of these stops the deploy before its first change, with a message that says what to do:

- a VM running on the PC;
- settings that do not pass the launcher's checks;
- a `Launcher.previous` that is not a deploy's own unchanged copy. It may hold another file, such
  as the old settings after a migration, or a hidden, read-only or linked file. The message says
  what to move away;
- a `Launcher` whose files no longer match its `SHA256SUMS`, while a `Launcher.previous` exists:
  after the deploy, that changed copy would be the only way back;
- a `Start VM.desktop` that does not start the launcher, that is a folder, a link or read-only, or a
  copy that a write of it left;
- a `<file>.pvm-tmp` or `<file>.pvm-old` that a write left; the message names the step to take;
- a `Launcher.new`, `Start VM.cmd.new` or `LauncherData.new` left from an earlier deploy;
- a `.cmd` in the stick folder that is in the way.

Two more cases:

- **A deploy that was cut off.** The next one finishes the removal, or names the renames to do.
- **A deploy of the version `Launcher` already holds,** file for file, stops before any change, so
  the earlier version stays in `Launcher.previous`. The one exception: it brings `Start VM.desktop`
  in line with the release, if that differs.

## Go back to the previous launcher

Going back reaches one version: the one in `Launcher.previous`. Before you start:

- **Shut down the VM.**
- **Check that the older launcher takes your settings.** A launcher older than 1.0.0 may refuse the
  VM's size settings or `ProtectBootArea`, or need `VMwareDisk`, `VirtualBoxDisk` and
  `VirtualBoxVmUuid`. Change the settings first.

Then, in the stick folder, in the file manager or with `mv` on Linux:

1. Rename `Launcher` to `Launcher.bad`. Avoid `Launcher.new` and `Launcher.previous.remove`: the
   deploy treats those as its own.
2. Rename `Launcher.previous` to `Launcher`.
3. Move the launcher `.cmd` that the restored `Launcher` holds to the stick folder, over the one
   there. A deploy put it there, and the next deploy stops while `Launcher` holds it.

Before you start the VM, run a dry run of the restored launcher, as the README's dry run says: it
shows whether the launcher takes your settings. Delete `Launcher.bad` once the older launcher
works. Without a `Launcher.previous`, or for an older
version, deploy an older release, or that commit of a clone.

After a migration, `Launcher.previous` holds the old settings file, so the old launcher finds it
there. A later deploy asks you to move that file away; a copy stays in
`LauncherData\backups\legacy\Launcher`, from where you can put it back before you go back.

## Move the settings of an old launcher

Early launchers, all older than 1.0.0, keep their settings in `Launcher\settings.psd1`. A stick
whose settings are still there needs one deploy with `-MigrateSettings`. It runs on Windows only,
since the old file may be in Windows' ANSI code page.

The migration refuses while a `Launcher.previous` exists: move that folder off the stick first, to a folder on the PC. It holds a
launcher older than the one the migration keeps, so delete it once the new launcher works. **Then
try it with `-WhatIf`,** which prints the plan and changes nothing:

```text
powershell -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Deploy-PortableVM.ps1 -Target X:\ -MigrateSettings -WhatIf
```

Then run the same line without `-WhatIf`. `-VmDisplayName` and `-GuestName` add those settings
when you give them. The migration:

- writes `LauncherData\settings.psd1` as schema 2, with every value and comment of the old file;
- keeps a copy of the old file in `LauncherData\backups\legacy\Launcher`;
- moves `Launcher\launcher.log` to `LauncherData\logs`;
- moves the copies an older launcher kept beside the VM files (`*.vmdk.orig`,
  `*.vbox.launcher-backup`, `VirtualBox.xml.launcher-backup`) to `LauncherData\backups\legacy`,
  where it disarms the descriptor copies;
- leaves any other `*.orig` or `*.launcher-backup` file where it is, and counts it in the report;
- refuses a settings file without a byte order mark whose values read differently as UTF-8 and as
  ANSI, until it is saved with one.

The code swap comes last, so the old launcher works until then.

- **If the migration stops before the code swap,** the old launcher keeps working. You see this
  when `Launcher\VERSION` is still the old one.

  Remove what its message names, if anything, and run the same command again. It keeps the
  `LauncherData\settings.psd1` it wrote, and moves what is left, also a log or copy that the old
  launcher wrote in between. When the two settings files differ by then, it names the settings that
  differ and asks you to make the files agree first.
- **If it stops later,** do what its message says; the new launcher is in place by then.
- **To undo a migration that stopped before the code swap:** if it moved nothing yet, rename
  `LauncherData` to `LauncherData.bad`. If it moved something, also move back by hand the log from
  `LauncherData\logs` to `Launcher\launcher.log`, and the copies from
  `LauncherData\backups\legacy` to their places beside the VM files. The descriptor copies there
  are disarmed. Remove a `Launcher.new`, `Start VM.cmd.new` or `LauncherData.new` the migration
  left, since each stops the next deploy.
