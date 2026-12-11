# -------------------------------------------------------
#                  STICK TOOLS (shared)
# -------------------------------------------------------
#
# The read-only helpers that tools\Test-StickState.ps1, tools\New-StickSettings.ps1 and
# tools\Compare-StickDryRun.ps1 share: the VM processes, the drives and the stick folders on them,
# whether one path lies below another, the exception that ends a check, and the kinds of the
# launcher's log lines. Each tool dot-sources this file. It has no parameters, so dot-sourcing it
# changes none of the tool's own, and it runs nothing by itself. It ships in the release zip,
# which leaves the stick-check tool out.

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', 'CompareSkippedNames', Justification = 'The stick tools read it after they dot-source this file.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', 'CompareLeftoverNames', Justification = 'The stick tools read it after they dot-source this file.')]
param()

$ErrorActionPreference = 'Stop'

# vmware-vmx% also covers the debug and stats builds of VMware's VM process.
$CompareVmProcessFilter = "Name LIKE 'vmware-vmx%' OR Name='VirtualBoxVM.exe' OR Name='VBoxHeadless.exe'"
$CompareLinuxVmProcessNames = @('VirtualBoxVM', 'VBoxHeadless')
# Folders Windows keeps at a drive's root, which nobody else may read.
$CompareSkippedNames = @('System Volume Information', '$RECYCLE.BIN')
# What an earlier deploy or migration leaves when it stops.
$CompareLeftoverNames = @('Launcher.new', 'Launcher.previous.remove', 'LauncherData.new', 'Start VM.cmd.new')

# Throw when the tests run ($env:PVM_TEST is '1') and reached the adapter $Name unmocked.
function Assert-CompareNotUnderTest {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)
    if ($env:PVM_TEST -eq '1') { throw "$Name reached this PC during a test; mock it." }
}

# Return the names of the VM processes, VMware's or VirtualBox's, that run on this PC. Linux names
# them without .exe, in its process list.
function Get-CompareVmProcess {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Assert-CompareNotUnderTest -Name $MyInvocation.MyCommand.Name
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Unix) {
        return (Get-Process | Where-Object { $_.ProcessName -like 'vmware-vmx*' -or $CompareLinuxVmProcessNames -ccontains $_.ProcessName } | ForEach-Object { $_.ProcessName })
    }
    Get-CimInstance -ClassName Win32_Process -Filter $CompareVmProcessFilter | ForEach-Object { $_.Name }
}

# Return the root folders of the drives that are ready, such as C:\; on Linux only the mounts
# below /media and /run/media, where the system mounts a disk that is plugged in.
function Get-CompareDriveRoot {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Assert-CompareNotUnderTest -Name $MyInvocation.MyCommand.Name
    $roots = [IO.DriveInfo]::GetDrives() | Where-Object { $_.IsReady } | ForEach-Object { $_.RootDirectory.FullName }
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Unix) { $roots = $roots | Where-Object { $_ -like '/media/?*' -or $_ -like '/run/media/?*' } }
    $roots
}

# Return the stick folders the tool can find by itself: each ready drive's root, or a folder
# directly in it, that holds Launcher\Start-PortableVM.ps1 and LauncherData\settings.psd1.
function Find-CompareStick {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    foreach ($root in @(Get-CompareDriveRoot)) {
        $folders = @($root) + @(Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
        foreach ($folder in $folders) {
            # A folder this account may not read is no stick folder.
            if ((Test-Path -LiteralPath (Join-Path $folder 'Launcher\Start-PortableVM.ps1') -PathType Leaf -ErrorAction SilentlyContinue) -and
                (Test-Path -LiteralPath (Join-Path $folder 'LauncherData\settings.psd1') -PathType Leaf -ErrorAction SilentlyContinue)) { $folder }
        }
    }
}

# Return whether the path $Path is the folder $Folder or below it.
function Test-CompareBelow {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Folder
    )
    $separator = [IO.Path]::DirectorySeparatorChar
    $p = [IO.Path]::GetFullPath($Path).TrimEnd('\', '/') + $separator
    $f = [IO.Path]::GetFullPath($Folder).TrimEnd('\', '/') + $separator
    # Linux tells names apart by case.
    $p.StartsWith($f, $(if ($separator -eq '/') { [StringComparison]::Ordinal } else { [StringComparison]::OrdinalIgnoreCase }))
}

# Return the exception that ends the check with the reason $Reason, which must name nothing from
# the stick.
function ConvertTo-CompareStop {
    [CmdletBinding()]
    [OutputType([Exception])]
    param([Parameter(Mandatory)][string]$Reason)
    $exception = New-Object InvalidOperationException $Reason
    $exception.Data['CompareStop'] = $true
    $exception
}

# Return the message of the launcher log line $Line: what follows the first two consecutive spaces.
function Get-CompareLogMessage {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Line)
    $Line -replace '^.*?  ', ''
}

# Return the kind of the launcher log message $Message from a fixed list, with no text the message
# holds; any other message is 'other line'. $Version, the clone's version, tells its version line
# apart.
function Get-CompareKind {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Message,
        [string]$Version
    )
    switch -Regex -CaseSensitive ($Message) {
        '^STOPPED: ' { return 'STOPPED line' }
        '^Error (detail|ID|trace): ' { return "error $($Matches[1]) line" }
        '^----- Start VM( \(dry run\))? -----$' { return "start line$($Matches[1])" }
        '^----- End( \(dry run\))?: exit code (\d{1,3}) -----$' { return "end line$($Matches[1]), exit code $($Matches[2])" }
        '^Launcher version (.*)$' {
            if ($Version -and $Matches[1] -ceq $Version) { return 'version line: this clone' }
            return 'version line: another version'
        }
        '^Timings: ' { return 'timings line' }
        '^Note: the earlier lines of the log are in launcher-\d{8}-\d{6}\.log\.$' { return 'note: the earlier lines were moved aside' }
        '^Note: the log could not be moved aside, ' { return 'note: the log could not be moved aside' }
        '^Note: an earlier run of the launcher ended without releasing its lock' { return 'note: lock taken over' }
        '^Note: the launcher could not release its lock' { return 'note: lock not released' }
        '^Note: Memory Integrity ' { return 'note: Memory Integrity' }
        '^Note: the old version of .+ could not be removed at first, but is gone now$' { return 'note: an old version of a file went late' }
        '^Note: .* could not be (removed|put back)' { return 'note: a copy of a rewrite could not be removed or put back' }
        '^Asking for administrator rights$' { return 'asking for administrator rights' }
        '^DRY RUN - would ask for the administrator password, ' { return 'a real start would ask for the administrator password' }
        '^Asking for the administrator password, ' { return 'asking for the administrator password' }
        '^Access to the stick''s disk given until it is unplugged$' { return 'access to the stick''s disk given' }
        '^Could not record which VirtualBox starts the VM: ' { return 'note: the record of the VirtualBox start could not be written' }
        '^Removed what a cut-off write of the VirtualBox record left beside it$' { return 'what a cut-off write of the VirtualBox record left was removed' }
        '^DRY RUN - would add the VM to VirtualBox''s VM list for Linux$' { return 'would add the VM to the VM list for Linux' }
        '^Added the VM to VirtualBox''s VM list for Linux$' { return 'added the VM to the VM list for Linux' }
        '^DRY RUN - no (VMware|VirtualBox) disk file to point at the stick$' { return "no $($Matches[1]) disk file to point at the stick" }
        '^Waiting up to 30 s for ' { return 'waiting for VBoxSVC' }
        '^Stick found: ' { return 'stick found' }
        '^VM size OK: ' { return 'VM size OK' }
        '^VM size: ' { return 'VM size changes' }
        '^VM size left as it is, because ' { return 'VM size left as it is' }
        '^Note: this PC is small for the VM' { return 'note: a PC small for the VM' }
        '^Note: this PC has less free memory' { return 'note: little free memory' }
        '^Note: HideDataPartition is no longer used' { return 'note: HideDataPartition no longer used' }
        '^Note: ProtectBootArea is no longer used' { return 'note: ProtectBootArea no longer used' }
        '^Saved state found: (suspended in VMware|saved in VirtualBox)$' { return "saved state found: $($Matches[1])" }
        '^Using (VMware|VirtualBox)$' { return "using $($Matches[1])" }
        '^Already running in (VMware|VirtualBox)\.$' { return "already running in $($Matches[1])" }
        '^VirtualBox VM state: "?([a-z]{1,20})"?$' { return "VirtualBox VM state: $($Matches[1])" }
        '^Resume of the saved state in (VMware|VirtualBox) confirmed\.$' { return "resume confirmed in $($Matches[1])" }
        '^DRY RUN - would start .* with (VMware Workstation|VirtualBox) \(' { return "would start with $($Matches[1])" }
        '^DRY RUN - a real start would ask whether to resume ' { return 'a real start would ask whether to resume' }
        '^DRY RUN - a real start would stop here: ' { return 'a real start would stop here' }
        '^DRY RUN - a real start would ask whether to set it right: ' { return 'a real start would ask whether to set right a write that did not finish' }
        '^Fix confirmed: ' { return 'fix of a write that did not finish confirmed' }
        '^Moved aside: ' { return 'a file the fix moved aside' }
        '^Renamed: ' { return 'a file the fix renamed' }
        '^Started with (VMware Workstation|VirtualBox)\b' { return "started with $($Matches[1])" }
        '^Running in (VMware|VirtualBox); the launcher watches the VM' { return "watching the VM in $($Matches[1])" }
        '^The VM has ended, after \d+ min$' { return 'the VM ended' }
        '^[^:]+: pointed away from the stick$' { return 'descriptor pointed away from the stick' }
        '^[^:]+: pointed at the stick again after the VM ended' { return 'descriptor armed again after the VM ended' }
        '^Note: .+ could not be pointed away from the stick: ' { return 'note: a disk file could not be pointed away from the stick' }
        '^Note: .+ is pointed away from the stick, but a write of it did not finish: ' { return 'note: a disk file is pointed away, but its write did not finish' }
        '^Note: .+ is pointed away from the stick, but the system did not say ' { return 'note: a disk file is pointed away, but not confirmed on the disk' }
        '^Note: the launcher could not check whether the VM runs' { return 'note: a check whether the VM runs failed' }
        '^Note: .+ could not be read once more after ' { return 'note: a disk file could not be read once more' }
        '^Note: VirtualBox''s background service still ran \d+ s after the VM ended' { return 'note: the background service still ran after the VM ended' }
        '^Note: VBoxManage could not tell its version: ' { return 'note: VBoxManage could not tell its version' }
        '^Creating .+ -> ' { return 'descriptor would be created' }
        '^[^:]+: rewritten because ' { return 'reason for the descriptor rewrite' }
        '\.vbox: drive letter OK$' { return 'the .vbox file: drive letter OK' }
        '^VirtualBox\.xml: drive letter OK$' { return 'VirtualBox.xml: drive letter OK' }
        '\.vbox: paths moved to drive [A-Za-z]:$' { return 'the .vbox file: paths would move to the drive letter' }
        '^VirtualBox\.xml: paths moved to drive [A-Za-z]:$' { return 'VirtualBox.xml: paths would move to the drive letter' }
        ' already points at the stick$' { return 'descriptor already points at the stick' }
        ' -> ' { return 'descriptor would be pointed at the stick' }
    }
    'other line'
}
