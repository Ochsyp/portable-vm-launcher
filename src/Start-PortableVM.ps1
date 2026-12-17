<#
  Starts the VM straight from this USB stick, with a hypervisor installed on this PC. With
  Hypervisor 'Auto' it resumes a saved VM in the program that saved it, else takes VMware
  Workstation when the PC has it and the VM has a .vmx, else VirtualBox; on Linux always
  VirtualBox. No VM list is shown.
  Double-click "Start VM.cmd" (one folder up) to run it on Windows, or "Start VM.desktop" on
  Linux, where it runs as the user and the VM gets the stick's disk through the administrator
  password, once per plug-in.

  The VM boots this stick itself (raw disk). Before every start the launcher:
    - on Windows asks for administrator rights (needed to give a VM a physical disk); on Linux
      it runs as the user and asks for the administrator password once per plug-in,
    - checks the settings and names every setting that is wrong,
    - finds which disk number the stick has on this PC and checks that it really is
      this stick (MBR signature, size, partition layout) - otherwise nothing starts,
    - reads the stick's identity once more, then points the VM's raw-disk file at that disk
      number ("arms" it), and checks that the VM starts,
    - stays in the background while the VM runs, hidden, and points the raw-disk file away from
      the stick again when the VM has ended ("disarms" it), as "Arm, verify, watch" in
      docs/how-it-works.md says,
    - fixes the stick's drive letter in the VirtualBox files,
    - refuses to start the VM in one program while it has a saved state in the other.
  One run at a time: a start or a dry run holds the lock Global\PortableVM-Launcher, a start
  until the VM has ended, and a second double-click meanwhile says so before it asks for
  administrator rights.

  The checks and start steps are in PortableVM.psm1 next to this script.
  Settings: ..\LauncherData\settings.psd1. Log: ..\LauncherData\logs\launcher.log, as "Log" in
  docs/reference.md describes it.
  -DryRun takes a real start's decisions and logs what would change, without changing a VM file
  or starting anything; it adds to the log and may move a full or old-format log aside. On
  Windows it needs administrator rights, as a real start has them; on Linux it asks no password.
#>
# Show-Dialog and Show-Question load System.Windows.Forms with Add-Type before they use the
# types, which the analyzer's compatibility profile cannot see: it lists only the assemblies that
# load by default. Open-AppendStream uses FileSystemAclExtensions only under PowerShell 7.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseCompatibleTypes', '', Justification = 'Show-Dialog and Show-Question load System.Windows.Forms with Add-Type first; FileSystemAclExtensions is used only under PowerShell 7.')]
param([switch]$DryRun)

$ErrorActionPreference = 'Stop'
$Here = $PSScriptRoot
$script:AskingForRights = $false
$script:OnWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT

# --- Log and dialogs -------------------------------------------------------------------------
# The script logs what happens before the module runs and when the module cannot run, in the
# module's format (Format-PvmLogText, Write-PvmLog); tests\StartScript.Tests.ps1 pins the two
# equal.

# Return $Message as log text: each of its lines after the prefix "<Time as
# yyyy-MM-ddTHH:mm:ss.fff+hh:mm> [<ProcessId>]  ", joined with CRLF.
function Format-LogText([DateTimeOffset]$Time, [int]$ProcessId, [string]$Message) {
    $prefix = [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:yyyy-MM-dd''T''HH:mm:ss.fffzzz} [{1}]  ', $Time, $ProcessId)
    (@($Message -split '\r\n|\r|\n') | ForEach-Object { $prefix + $_ }) -join "`r`n"
}

# Return the cause of the error $Exception without its path, in the words of Get-PvmErrorCause in
# the module, which is not loaded when the script logs before it asks for administrator rights.
function Get-ErrorCause([Exception]$Exception) {
    $code = if (($Exception.HResult -band 0xFFFF0000) -eq 0x80070000) { $Exception.HResult -band 0xFFFF } else { 0 }
    if ($code -eq 32 -or $code -eq 33) { return 'it is open in another program' }
    if ($Exception -is [UnauthorizedAccessException] -or $code -eq 5) { return 'access is denied' }
    if ($Exception -is [IO.FileNotFoundException] -or $Exception -is [IO.DirectoryNotFoundException] -or $code -eq 2 -or $code -eq 3) { return 'it is missing' }
    if ($code -eq 80 -or $code -eq 183) { return 'an item of that name exists already' }
    if ($code -eq 39 -or $code -eq 112) { return 'the disk is full' }
    if ($Exception -is [IO.PathTooLongException] -or $code -eq 206) { return 'a path is too long' }
    if ($code -eq 19) { return 'the drive is write-protected' }
    if ($code -eq 21) { return 'the drive is not ready' }
    if ($code -eq 1167) { return 'the drive is not connected' }
    if (@(23, 31, 121, 483, 1117, 1392) -contains $code) { return 'the drive reported a read or write error' }
    if ($code -eq 1920) { return 'Windows cannot access it' }
    "an error of type $($Exception.GetType().Name)"
}

# Return the cause of the error $Exception of a write to the file $Path as Get-PvmPathCause in the
# module gives it: Get-ErrorCause's words, but 'a path is too long' when they are 'it is missing'
# and $Path has 260 characters or more.
function Get-PathCause([Exception]$Exception, [string]$Path) {
    $cause = Get-ErrorCause -Exception $Exception
    if ($cause -eq 'it is missing' -and $Path.Length -ge 260) { return 'a path is too long' }
    $cause
}

# Return $Message, followed after a blank line by the note that it could not be logged when
# $Problem gives the cause. A cause that names only an error's type reads "because of <cause>", as
# Format-PvmBecause in the module words it.
function Add-LogNote([string]$Message, [string]$Problem) {
    if (-not $Problem) { return $Message }
    $because = if ($Problem.StartsWith('an error of type ')) { "of $Problem" } else { $Problem }
    "$Message`n`nThe launcher could not write this message to its log, LauncherData\logs\launcher.log, because $because."
}

# Return the system's ANSI code page, in which the log is written, as Get-PvmAnsiEncoding does.
function Get-AnsiEncoding {
    if ($PSVersionTable.PSEdition -eq 'Desktop') { return [Text.Encoding]::Default }
    [Text.Encoding]::GetEncoding(0)
}

# Open the file $Path to append, sharing reading, writing and deletion, as Open-PvmAppendStream
# does: on Windows through a handle that may only append, so that a write stays in one piece.
function Open-AppendStream([string]$Path) {
    $share = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
    if ($PSVersionTable.PSEdition -eq 'Desktop') {
        return [IO.FileStream]::new($Path, [IO.FileMode]::Append, [Security.AccessControl.FileSystemRights]::AppendData, $share, 4096, [IO.FileOptions]::None)
    }
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        return [System.IO.FileSystemAclExtensions]::Create([IO.FileInfo]::new($Path), [IO.FileMode]::Append,
            [Security.AccessControl.FileSystemRights]::AppendData, $share, 4096, [IO.FileOptions]::None, $null)
    }
    [IO.FileStream]::new($Path, [IO.FileMode]::Append, [IO.FileAccess]::Write, $share, 4096, [IO.FileOptions]::None)
}

# Return the log message $Message as Hide-PvmLogPlace in the module gives it on Linux, where the
# stick's folder and the home folder name the user: their paths become <stick> and <home>, and
# devices, mounts, other home folders and the user's name go too. On Windows it stays as it is.
function Hide-LogPlace([string]$Message) {
    if ($script:OnWindows) { return $Message }
    $places = @()
    foreach ($place in @(@{ Text = [IO.Path]::GetDirectoryName($Here); Name = '<stick>' }, @{ Text = [Environment]::GetFolderPath('UserProfile'); Name = '<home>' })) {
        $text = "$($place.Text)".TrimEnd('/')
        if ($text.Length -lt 2) { continue }
        $places += [pscustomobject]@{ Text = $text; Name = $place.Name }
        if ($text -cmatch '\A((?:/run)?/media/[^/]+)/') { $places += [pscustomobject]@{ Text = $Matches[1]; Name = '<mounts>' } }
    }
    foreach ($place in @($places | Sort-Object -Property { $_.Text.Length } -Descending)) { $Message = $Message.Replace($place.Text, $place.Name) }
    $Message = $Message -creplace '/dev/(?!PortableVM-disarmed(?![\w/-]|\.\w))[^\s"''<>|()]*[^\s"''<>|().,;:]', '<device>'
    $Message = $Message -creplace '/tmp/\.vbox-[^/\s"'']+-ipc', '<ipc>'
    $Message = $Message -creplace '(?:(?:/run)?/media|/mnt)/[^\s"'',;)]+', '<mounts>' -creplace '/home/[^\s"'',;)]+', '<home>'
    $user = "$([Environment]::UserName)"
    if ($user.Length -lt 3 -or @('dev', 'home', 'media', 'mnt', 'run', 'tmp', 'usr', 'root') -contains $user) { return $Message }
    $Message -creplace "(?<=[/~'""=:@])(?<!state: ""|VMState="")$([regex]::Escape($user))(?![\w-]|\.\w)", '<user>'
}

# Show $Message in the log's format on the console and append it to
# LauncherData\logs\launcher.log beside the Launcher folder, in one write as Write-PvmLog does,
# creating the logs folder. Returns '' when the text is written, or when there is no LauncherData
# and so no log; else the cause, without a path, of why it could not be written. It never throws.
function Add-LogLine([string]$Message) {
    $text = Format-LogText -Time ([DateTimeOffset]::Now) -ProcessId $PID -Message (Hide-LogPlace -Message $Message)
    Write-Host $text
    # .NET builds the paths, since PowerShell can throw for a removable drive that is gone, as when
    # the stick was pulled; the logs folder comes first, then the file.
    $path = ''
    $folder = $true
    try {
        $data = [IO.Path]::Combine([IO.Path]::GetDirectoryName($Here), 'LauncherData')
        if (-not [IO.Directory]::Exists($data)) { return '' }
        $path = [IO.Path]::Combine($data, 'logs')
        $null = [IO.Directory]::CreateDirectory($path)
        $folder = $false
        $path = [IO.Path]::Combine($path, 'launcher.log')
        $bytes = (Get-AnsiEncoding).GetBytes($text + "`r`n")
        $stream = Open-AppendStream -Path $path
        try { $stream.Write($bytes, 0, $bytes.Length) }
        finally { $stream.Dispose() }
        ''
    } catch {
        $exception = $_.Exception
        while ($exception -is [System.Management.Automation.MethodInvocationException] -and $null -ne $exception.InnerException) { $exception = $exception.InnerException }
        Write-Host "launcher.log could not be written: $($exception.Message)"
        if (-not $folder) {
            # Windows denies the write to a folder of the log's name, which is the cause to name.
            if ([IO.Directory]::Exists($path)) { return 'it is a folder, not a file' }
            return (Get-PathCause -Exception $exception -Path $path)
        }
        # An item that is in the way of the logs folder is a file of that name, as in the module.
        $cause = Get-ErrorCause -Exception $exception
        if ($cause -eq 'an item of that name exists already') { 'LauncherData\logs is a file, not a folder' } else { $cause }
    }
}

# Return the log lines that describe the error $ErrorRecord, as Format-PvmErrorDetail in the
# module gives them: "Error detail: <type>: <message>" for its exception and up to three inner
# ones, "Error ID: <id>", and "Error trace: <frame>" for the first 10 frames of its script stack.
function Get-ErrorDetail([System.Management.Automation.ErrorRecord]$ErrorRecord) {
    $exception = $ErrorRecord.Exception
    for ($depth = 0; $null -ne $exception -and $depth -le 3; $depth++) {
        "Error detail: $($exception.GetType().FullName): $(($exception.Message -replace '\s*[\r\n]+\s*', ' ').Trim())"
        $exception = $exception.InnerException
    }
    "Error ID: $($ErrorRecord.FullyQualifiedErrorId)"
    foreach ($frame in @("$($ErrorRecord.ScriptStackTrace)" -split '\r\n|\r|\n' | Where-Object { $_.Trim() } | Select-Object -First 10)) {
        "Error trace: $($frame.Trim())"
    }
}

# Log "STOPPED: $Message", with the lines of Get-ErrorDetail for $ErrorRecord when one is given, in
# one write (Add-LogLine), and return what Add-LogLine returns: '' or why the write failed.
function Add-StopLine([string]$Message, [System.Management.Automation.ErrorRecord]$ErrorRecord) {
    $lines = @("STOPPED: $Message")
    if ($null -ne $ErrorRecord) { $lines += @(Get-ErrorDetail -ErrorRecord $ErrorRecord) }
    Add-LogLine -Message ($lines -join "`n")
}

# Return whether the file $Path is there.
function Test-ProgramFile([string]$Path) {
    [IO.File]::Exists($Path)
}

# Return the path of the Linux program $Name in /usr/bin or /bin, or '' when it is in neither. The
# search path is not asked, since a folder of the user could come first there.
function Find-DialogProgram([string]$Name) {
    foreach ($folder in '/usr/bin/', '/bin/') { if (Test-ProgramFile -Path ($folder + $Name)) { return ($folder + $Name) } }
    ''
}

# Run the dialog program $Path with $Arguments, wait until it is closed and return its exit code.
function Invoke-DialogProgram([string]$Path, [string[]]$Arguments) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & $Path @Arguments 2>$null | Out-Null }
    finally { $ErrorActionPreference = $previous }
    $LASTEXITCODE
}

# On Linux, show $Message in a window titled $Caption with the icon $Icon: with zenity, which shows
# it as text and not as markup, or else with xmessage; without either, on the console.
function Show-LinuxDialog([string]$Message, [string]$Icon, [string]$Caption) {
    $zenity = Find-DialogProgram -Name 'zenity'
    if ($zenity) {
        $kind = switch ($Icon) { 'Error' { '--error' } 'Warning' { '--warning' } default { '--info' } }
        $null = Invoke-DialogProgram -Path $zenity -Arguments @($kind, '--no-markup', '--title', $Caption, '--text', $Message)
        return
    }
    $xmessage = Find-DialogProgram -Name 'xmessage'
    if ($xmessage) {
        $null = Invoke-DialogProgram -Path $xmessage -Arguments @('-center', '-title', $Caption, '-buttons', 'OK:0', '-default', 'OK', $Message)
        return
    }
    Write-Host "${Caption}: $Message"
}

# On Linux, ask $Message in a window titled $Caption with Yes and No and No as the default, with
# zenity or else xmessage, and return whether the answer is Yes. Without either the answer is No.
function Show-LinuxQuestion([string]$Message, [string]$Caption) {
    $zenity = Find-DialogProgram -Name 'zenity'
    if ($zenity) { return ((Invoke-DialogProgram -Path $zenity -Arguments @('--question', '--default-cancel', '--no-markup', '--title', $Caption, '--text', $Message)) -eq 0) }
    $xmessage = Find-DialogProgram -Name 'xmessage'
    if ($xmessage) { return ((Invoke-DialogProgram -Path $xmessage -Arguments @('-center', '-title', $Caption, '-buttons', 'No:1,Yes:0', '-default', 'No', $Message)) -eq 0) }
    $false
}

# Show $Message in a dialog titled $Caption, 'Portable VM' when empty, with the icon $Icon (Error,
# Warning or Information) on the default desktop, so it shows although the console is hidden. On
# Linux Show-LinuxDialog shows it.
function Show-Dialog([string]$Message, [string]$Icon, [string]$Caption) {
    if (-not $Caption) { $Caption = 'Portable VM' }
    if (-not $script:OnWindows) { return (Show-LinuxDialog -Message $Message -Icon $Icon -Caption $Caption) }
    Add-Type -AssemblyName System.Windows.Forms
    [void][System.Windows.Forms.MessageBox]::Show($Message, $Caption,
        [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]$Icon,
        [System.Windows.Forms.MessageBoxDefaultButton]::Button1, [System.Windows.Forms.MessageBoxOptions]::DefaultDesktopOnly)
}

# Show $Message as Show-Dialog does; a dry run shows nothing. While the step below asks for
# administrator rights ($script:AskingForRights), the message is that step's warning: it is first
# logged with the error of the catch block that calls this function ($_), and the dialog says so
# when that write fails.
function Show-Message([string]$Message, [string]$Icon, [string]$Caption) {
    if ($script:AskingForRights) {
        $script:AskingForRights = $false
        $record = if ($_ -is [System.Management.Automation.ErrorRecord]) { $_ } else { $null }
        $Message = Add-LogNote -Message $Message -Problem (Add-StopLine -Message $Message -ErrorRecord $record)
    }
    if ($DryRun) { return }
    Show-Dialog -Message $Message -Icon $Icon -Caption $Caption
}

# Show the message of the run's result $Result, when it has one, and return $Result. A dialog that
# fails is logged with its details, and the exit code becomes 1.
function Show-Result($Result) {
    try {
        if ($Result.Message) { Show-Message -Message $Result.Message -Icon $Result.Icon -Caption $Result.Caption }
    } catch {
        $null = Add-StopLine -Message "Unexpected error while showing the message: $($_.Exception.Message)" -ErrorRecord $_
        $Result.ExitCode = 1
    }
    $Result
}

# Return whether this process runs with administrator rights.
function Test-Administrator {
    (New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Return whether another run holds the lock named $Name: the mutex exists, or this process may not
# open it, as when an elevated run holds it. It never creates the mutex. When the check fails it
# says so and returns $false, and the elevated run checks again.
function Test-LockHeld([string]$Name) {
    $mutex = $null
    # A mutex that exists but may not be opened throws UnauthorizedAccessException, caught below.
    try { [System.Threading.Mutex]::TryOpenExisting($Name, [ref]$mutex) }
    catch [System.UnauthorizedAccessException] { $true }
    catch {
        Write-Host "The check for another run of the launcher failed: $($_.Exception.Message)"
        $false
    } finally {
        if ($null -ne $mutex) { $mutex.Dispose() }
    }
}

# Before the step below asks for administrator rights: return the busy result (Get-PvmBusyMessage
# in the module) when another run holds the lock, so a second double-click gets no prompt; else log
# the request, and Show-Message logs a declined or failed one. A dry run, a process with the rights
# and a run on Linux ask for nothing; the module then checks the lock itself.
function Invoke-RightsRequest {
    if (-not $script:OnWindows -or $DryRun -or (Test-Administrator)) { return }
    if (Test-LockHeld -Name 'Global\PortableVM-Launcher') {
        $message = 'Another run of the launcher is in progress on this PC: a start of the VM or a dry run, or the launcher watching the VM while it runs. If the VM runs, nothing needs doing; otherwise wait until that run has finished, then start the VM again. Nothing was started.'
        $message = Add-LogNote -Message $message -Problem (Add-StopLine -Message $message)
        return [pscustomobject]@{ ExitCode = 1; Message = $message; Icon = 'Error'; Caption = 'Portable VM' }
    }
    $null = Add-LogLine -Message 'Asking for administrator rights'
    $script:AskingForRights = $true
}

# --- Start -------------------------------------------------------------------------------
# PortableVM.psm1 next to this script checks the settings and the stick and starts the VM. It logs
# to LauncherData\logs\launcher.log beside the Launcher folder and returns the exit code, the
# message to show and the dialog's title. Every message shows, with a note when its line could not
# be logged. A module that cannot be loaded or that fails, and a dialog that fails, are logged
# with their details as unexpected errors that name the step.

# Ask $Message as a question in a dialog titled $Caption, 'Portable VM' when empty, on the default
# desktop, with Yes and No and No as the default button, and return whether the answer is Yes. On
# Linux Show-LinuxQuestion asks it.
function Show-Question([string]$Message, [string]$Caption) {
    if (-not $Caption) { $Caption = 'Portable VM' }
    if (-not $script:OnWindows) { return (Show-LinuxQuestion -Message $Message -Caption $Caption) }
    Add-Type -AssemblyName System.Windows.Forms
    $answer = [System.Windows.Forms.MessageBox]::Show($Message, $Caption,
        [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning,
        [System.Windows.Forms.MessageBoxDefaultButton]::Button2, [System.Windows.Forms.MessageBoxOptions]::DefaultDesktopOnly)
    $answer -eq [System.Windows.Forms.DialogResult]::Yes
}

# Return the result of the unexpected error $ErrorRecord in the step $Step of this script, after
# logging it with its details: exit code 1 and "Unexpected error while <Step>: <message>".
function Get-UnexpectedResult([string]$Step, [System.Management.Automation.ErrorRecord]$ErrorRecord) {
    $message = "Unexpected error while ${Step}: $($ErrorRecord.Exception.Message)"
    $message = Add-LogNote -Message $message -Problem (Add-StopLine -Message $message -ErrorRecord $ErrorRecord)
    [pscustomobject]@{ ExitCode = 1; Message = $message; Icon = 'Error'; Caption = 'Portable VM' }
}

# Load PortableVM.psm1 from this folder and run the launcher (Invoke-PortableVM), which asks a
# resume question, and whether to set right a write that did not finish, with Show-Question.
# Returns the run's result, or that of the error that ended it.
function Invoke-Launcher {
    try { Import-Module -Name (Join-Path $Here 'PortableVM.psm1') -Force -ErrorAction Stop }
    catch { return (Get-UnexpectedResult -Step 'loading PortableVM.psm1' -ErrorRecord $_) }
    $ask = { param([string]$Question, [string]$Caption) Show-Question -Message $Question -Caption $Caption }
    try { Invoke-PortableVM -LauncherPath $Here -DryRun:$DryRun -AskResume $ask -AskFix $ask }
    catch { Get-UnexpectedResult -Step 'running the launcher' -ErrorRecord $_ }
}

# Run the launcher (Invoke-Launcher), show its message and return its exit code.
function Invoke-Start {
    $result = Show-Result -Result (Invoke-Launcher)
    $result.ExitCode
}

# An error that no step of this script handles ends the run here: it is logged with its details
# and shown, and the exit code is 1.
trap {
    $script:AskingForRights = $false
    $message = "Unexpected error in Start-PortableVM.ps1: $($_.Exception.Message)"
    # Nothing may keep the trap from its message and its exit code, a failed log line neither.
    $problem = try { Add-StopLine -Message $message -ErrorRecord $_ } catch { Get-ErrorCause -Exception $_.Exception }
    $message = Add-LogNote -Message $message -Problem $problem
    try { Show-Message -Message $message -Icon 'Error' -Caption '' }
    catch { Write-Host "The message could not be shown: $($_.Exception.Message)" }
    exit 1
}

$busy = Invoke-RightsRequest
if ($null -ne $busy) {
    $busy = Show-Result -Result $busy
    exit $busy.ExitCode
}

# The tests set PVM_TEST so that the module's adapters refuse to run; a value left in this
# process's environment must not stop a real start.
Remove-Item -LiteralPath 'Env:\PVM_TEST' -ErrorAction SilentlyContinue

# On Linux the launcher runs as the user: the module asks for the administrator password only for
# the stick's disk (Grant-PvmDiskAccess).
if (-not $script:OnWindows) { exit (Invoke-Start) }

# --- Administrator rights -------------------------------------------------------------
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$isAdmin = (New-Object Security.Principal.WindowsPrincipal $identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $DryRun) {
    try {
        Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden `
            -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    } catch {
        Show-Message 'The launcher needs administrator rights, because the VM boots this USB stick directly.' 'Warning'
    }
    exit
}

exit (Invoke-Start)
