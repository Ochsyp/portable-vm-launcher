# Tests on the test bed and the stick

How a pull request that changes the launcher is checked with a real raw disk before it is merged.
This page is for a clone; the release zip leaves it out.

- [The order](#the-order)
- [Rules for the real stick](#rules-for-the-real-stick)
- [The dry-run check of a pull request](#the-dry-run-check-of-a-pull-request)
- [Other checks a pull request may need](#other-checks-a-pull-request-may-need)
- [Recording results](#recording-results)

## The order

Some behaviour shows only with a real raw disk:

- what a hypervisor does with a ZERO extent;
- whether it takes volumes offline;
- what happens when a descriptor names a disk that is gone.

Such tests run in this order, and a step starts only after the one before it passed:

1. **Scratch VMs** on the development PC, with no raw disk, for hypervisor settings such as
   `suspend.disabled`.
2. **A VHDX test disk.** Create a small, fixed-size VHDX in Disk Management (*Action > Create
   VHD*), for example `C:\TestDisks\example-stick.vhdx`. Disk Management attaches it; Windows then
   gives it a `PhysicalDriveN` like a USB disk.

   **Before you initialise or partition anything, find the VHDX's own disk number,** and use only
   that one. This line, in an elevated PowerShell, shows it with the disk's size:

   ```text
   Get-DiskImage -ImagePath 'C:\TestDisks\example-stick.vhdx' | Get-Disk
   ```

   Then initialise that disk as MBR and partition it like a stick: a small partition for the guest,
   then an NTFS Data partition. Detach it when done:

   ```text
   Dismount-DiskImage -ImagePath 'C:\TestDisks\example-stick.vhdx'
   ```

   Attach it again for the next test, then check the disk number again with the `Get-DiskImage`
   line:

   ```text
   Mount-DiskImage -ImagePath 'C:\TestDisks\example-stick.vhdx'
   ```
3. **The stick, without changes to the VM:** dry runs, and reading the VM files without changing
   them.
4. **The stick, one gated write at a time.** First copy its config text files to a folder on the PC
   outside the repository: the settings, `.vmx`, `.vbox`, `VirtualBox.xml` and the descriptors.

Every check on the stick starts with the dry-run check below. A dry run on the stick still adds to
the launcher's log and may move a full log aside. So, apart from what a deploy or a start itself
writes, the log is the one file a check may see change. Run the inventory tool before and after a
check; every answer must stay the same:

```text
powershell -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Get-StickInventory.ps1 -Root X:\
```

**If a step fails,** put the previous launcher back
([Go back](install-and-update.md#go-back-to-the-previous-launcher)) and describe what happened in
the pull request.

## Rules for the real stick

- Never switch VirtualBox's host I/O cache off for the stick's controller.
- Never pull the stick while a VM runs.
- Never boot the stick another way while the VM is suspended or saved.
- Never run a test on the stick before it passed on the VHDX test disk.
- Never make a case on the real stick that only the tests should make. Such cases are a saved
  state in both programs, a program not signed by its maker, or a cut-off write. The tests cover
  them on a synthetic stick.

## The dry-run check of a pull request

`tools\Compare-StickDryRun.ps1` is the first part of every stick check. Run it from the clone at the
pull request's pushed commit. Before you run it:

- plug the stick in, make sure that `X:` is the stick's Data partition, and let no VM run;
- close VMware;
- close VirtualBox a minute before, so that its background service has ended.

The command:

```text
powershell -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Compare-StickDryRun.ps1 -Target X:\
```

`-Target` is the folder that holds `Launcher` and `LauncherData`. Without it, the tool takes the
one such folder at a drive's root or one level below. It asks for administrator rights in a second
window and prints that window's result. It starts no VM.

```mermaid
flowchart TD
  A[List the stick's top level] --> B{Safe to go on?}
  B -->|no| X[Refuse, change nothing]
  B -->|yes| C[Dry run with the launcher on the stick]
  C -->|fails| Y[Stop, deploy nothing]
  C -->|passes| D[Deploy the clone]
  D --> E[Same dry run again, compare line by line]
  E --> F[Check the deploy's result and every other file]
```

1. It lists the stick's top folders and files and the kinds of what they hold, and saves that
   listing as `listing.txt` on the PC. A name the tool does not know shows as `other folder <n>`
   or `other file <n>`.
2. It refuses, changing nothing, in any of these cases:
   - a VM runs;
   - a write or deploy was left unfinished;
   - the clone is not clean at its pushed commit;
   - the stick holds that commit already.
3. It runs a dry run with the launcher on the stick, and deploys nothing if it fails.
4. It deploys the clone through `tools\Deploy-PortableVM.ps1`.
5. It runs the same dry run again and compares the two line by line. It leaves out:
   - the version line, the `Timings:` line and a wait line;
   - the note on a log moved aside;
   - the note on little free memory, which changes from minute to minute.
6. It checks that:
   - `Launcher.previous` holds what `Launcher` held;
   - `Launcher` and `Start VM.cmd` are the clone's;
   - `Start VM.desktop` is the clone's and hidden;
   - every other file has its old hash, apart from the log;
   - the top-level names are those of the listing, apart from `Launcher.previous`, the launcher's
     `.cmd` and `Start VM.desktop`.

The last line is `RESULT: PASSED - ...` with exit code 0, or `RESULT: FAILED - <reason>` with exit
code 1.

The output names kinds of log lines, such as `stick found` or `using VMware`, and counts. A line the
tool does not know is an `other line`; it is still compared, so it cannot pass unnoticed. Raw log
lines stay in memory. The listing and the output are saved in a folder for each run below
`%LOCALAPPDATA%\PortableVM\stick-checks`, or below `-OutputFolder`.

### Expected changes

What a pull request expects to change goes into `-ExpectChange`, one entry per changed line, as the
kinds of the line before and after. For a pull request that points a descriptor at the stick where
it was not:

```text
-ExpectChange 'descriptor would be pointed at the stick => descriptor already points at the stick'
```

- `'=> <kind>'` expects an added line, and `'<kind> =>'` a removed one.
- Where several lines in a row differ, the removed and added ones pair up in order, and the output
  names each pair.
- Each expected change must happen, on one line per pair of dry runs at most. Any other difference
  fails the check.
- Read the listing before writing an expectation about the stick's folders: `-ListOnly` prints and
  saves it and changes nothing.

Several expected changes need `-Command` instead of `-File`. Through `-File`, Windows PowerShell
gives `-ExpectChange` only the first value. It binds the next ones by position to `-Target`,
`-OutputFolder` and `-RunFolder`; the tool then refuses with a plain reason and changes nothing:

```text
powershell -NoProfile -ExecutionPolicy RemoteSigned -Command "& '.\tools\Compare-StickDryRun.ps1' -ExpectChange '=> a', 'b => c'"
```

For a change of the VM's size on this PC, for example, the entry is `'=> VM size changes'`, or
`'=> VM size OK'` when the size does not differ.

### Both programs

`-AlsoVirtualBox` adds a second pair of dry runs with `Hypervisor` set to VirtualBox, for a pull
request that touches that path. Both pairs of dry runs must show no difference other than the
expected changes.

- The tool first keeps the settings' bytes in the output folder on the PC.
- It writes the change through the launcher's safe write, and puts the bytes back after each
  VirtualBox dry run. The run folder keeps that copy.
- If a run is cut off in between, the next run stops and says how to put the settings back.

## Other checks a pull request may need

The dry-run check covers no VM start. Most pull requests also run the read-only check, which must
end with `RESULT: OK`. A pull request that needs more lists it, from these:

- **The read-only check first.** When the real stick may disagree with its settings, run the
  branch's `tools\Test-StickState.ps1` before anything is deployed. Its lines on the VM's files,
  host I/O cache, the bandwidth group and mounted partitions must say yes, none and 0, and it must
  end with `RESULT: OK`. A "no" stops the check: nothing is deployed until you decide which file
  is right. [The read-only check](reference.md#the-read-only-check) lists what it reports.
- **The settings tool.** `tools\New-StickSettings.ps1 -Compare` must end with `RESULT: SAME` and
  say that host I/O cache is on. Keys set only in the stick's settings, such as `Hypervisor` or the
  optional disk keys, are listed by name and are no difference.
- **A real start.** With the guest's own hibernation off, the owner starts the VM through
  `Start VM.cmd` in the program the pull request names, uses the guest and shuts it down from
  inside. For VirtualBox, set `Hypervisor` for that start, then put the settings file back byte for
  byte. Afterwards:
  - the log shows the lines the pull request expects and exit code 0;
  - no `.pvm-tmp` or `.pvm-old` file is below the stick folder;
  - the read-only check says the disk files point at no disk;
  - the descriptor's extent lines equal those of a copy taken before, apart from the device names;
  - its other lines differ only where the program keeps its own entries, the `CID` and `ddb.`
    lines;
  - its `.previous.orig` copy below `LauncherData\backups` equals that earlier copy, disarmed, and a
    first copy that was there before is unchanged;
  - after a VirtualBox start, the log has a drive-letter line for the `.vbox` and one for
    `VirtualBox.xml`;
  - a file whose paths moved has a `.previous.launcher-backup` copy below `LauncherData\backups`,
    equal to its copy taken before;
  - for a VM size change, the `.vmx` or `.vbox` holds the new size, and the next start logs
    `VM size OK`.

  VirtualBox rewrites the `.vbox` and `VirtualBox.xml` itself while the VM runs, so do not compare
  them with earlier copies.
- **A scratch copy for the lock and the administrator prompt.** Copy `src\Start-PortableVM.ps1` and
  `src\PortableVM.psm1` of the branch to `Launcher` in a temporary folder on the PC, beside an
  empty `LauncherData`, never on the stick. Every run there stops at the missing settings before it
  reads a disk, so a Yes in the administrator prompt starts nothing.

To hold the launcher's lock for such a scratch test, type this in an elevated PowerShell:

```text
$m = [System.Threading.Mutex]::new($false, 'Global\PortableVM-Launcher'); $m.WaitOne(0)
```

It prints `True` when it took the lock.

Start the scratch dry run as a new process (`powershell -NoProfile -ExecutionPolicy Bypass -File
... -DryRun`), never in the PowerShell that holds the lock: a thread may take a mutex it holds
again, so there the dry run would not be busy. `$m.ReleaseMutex(); $m.Dispose()` releases it.

What the scratch copy should show:

- Run from a normal PowerShell, answering No to the administrator prompt shows the warning. The scratch log holds the request
  line, then a `STOPPED:` line with `Error detail:` lines, all under one process ID.
- Run from a normal PowerShell, answering Yes: after the request line, the elevated run logs its start, the stop at the missing
  settings, `Timings:` and `----- End: exit code 1 -----`, under another process ID.
- While the lock is held, the scratch script from a normal PowerShell shows the busy message
  without an administrator prompt and exits with 1. An elevated scratch dry run stops as busy.
- After the release, the dry run stops at the missing settings again.
- A scratch dry run from a normal PowerShell stops with "A dry run needs administrator rights" and
  exit code 1, without an administrator prompt.
- With the scratch `launcher.log` set read-only, an elevated scratch dry run stops with "The
  launcher cannot write its log ..." and exit code 1, and the file stays unchanged. Then clear the
  read-only attribute again.

To test a lock that a run left behind, keep a handle without taking it, in an elevated PowerShell:

```text
$k = [System.Threading.Mutex]::new($false, 'Global\PortableVM-Launcher')
```

Then let a new process take the lock and end without releasing it. The single quotes keep the
outer PowerShell from expanding the `$` names:

```text
powershell -NoProfile -Command '$m = [System.Threading.Mutex]::new($false, ''Global\PortableVM-Launcher''); $null = $m.WaitOne(0)'
```

Start the next elevated scratch dry run as a new process. It logs that an earlier run ended without
releasing the lock and that it took the lock over. Then it stops at the missing settings.
`$k.Dispose()` ends the test.

To compare dry runs by hand, drop the log prefixes, which end at the first two consecutive spaces,
and the `Timings:` lines.

## Recording results

A pull request that needs such a test lists it under "Checks on the target", and the result goes
there: pass or fail, and what was seen, in words. Never paste disk numbers, signatures, UUIDs,
sizes, paths or log lines from a real stick.
