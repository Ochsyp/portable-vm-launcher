# Tests of the functions of src\Start-PortableVM.ps1, the entry script: its log lines before and
# around the module, the lock check before it asks for administrator rights, and its dialogs. The
# tests parse the script and load its functions only, so its top-level statements, its trap and the
# administrator-rights block never run here. Dialogs are mocked, the lock check uses unique Local\
# names, and $env:PVM_TEST makes an unmocked adapter of the module throw.

BeforeAll {
    $script:previousTestFlag = $env:PVM_TEST
    $env:PVM_TEST = '1'
    $script:repoRoot = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:repoRoot 'src\Start-PortableVM.ps1'), [ref]$null, [ref]$parseErrors)
    if (@($parseErrors).Count) { throw "src\Start-PortableVM.ps1 does not parse: $($parseErrors[0].Message)" }
    foreach ($function in @($ast.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] })) {
        . ([scriptblock]::Create($function.Extent.Text))
    }

    # Return the system's ANSI code page, read from the registry, in which the launcher writes its
    # log: a test of the log checks the launcher's bytes against it, not against the launcher's
    # own choice of encoding.
    function Get-TestAnsiEncoding {
        [Text.Encoding]::GetEncoding([int](Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Nls\CodePage').ACP)
    }

    # Create and return the mutex named $Name with a security descriptor that denies this user
    # every right to it, as when an elevated run holds the lock. .NET Framework and .NET take the
    # descriptor in different calls.
    function New-TestDeniedMutex {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that makes a mutex of this process only.')]
        param([string]$Name)
        $security = [System.Security.AccessControl.MutexSecurity]::new()
        $security.AddAccessRule([System.Security.AccessControl.MutexAccessRule]::new([System.Security.Principal.WindowsIdentity]::GetCurrent().User,
                [System.Security.AccessControl.MutexRights]::FullControl, [System.Security.AccessControl.AccessControlType]::Deny))
        $created = $false
        if ($PSVersionTable.PSEdition -eq 'Desktop') {
            $mutex = [System.Threading.Mutex]::new($false, $Name, [ref]$created, $security)
        } else {
            $acl = [Type]::GetType('System.Threading.MutexAcl, System.Threading.AccessControl', $true)
            $mutex = $acl::Create($false, $Name, [ref]$created, $security)
        }
        if (-not $created) { $mutex.Dispose(); throw "The mutex $Name existed already." }
        $mutex
    }

    # Point the script's functions at a fresh synthetic stick in TestDrive, with LauncherData, as
    # the script's own variables do: $Here is the Launcher folder.
    function Initialize-TestStick {
        $script:stickRoot = Join-Path $TestDrive 'stick'
        Remove-Item -LiteralPath $script:stickRoot -Recurse -Force -ErrorAction SilentlyContinue
        $script:Here = Join-Path $script:stickRoot 'Launcher'
        $null = New-Item -ItemType Directory -Path $script:Here, (Join-Path $script:stickRoot 'LauncherData') -Force
        $script:log = Join-Path $script:stickRoot 'LauncherData\logs\launcher.log'
        $script:DryRun = $false
        $script:AskingForRights = $false
        $script:OnWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
    }

    # Return the messages of the log, without their prefixes.
    function Get-TestLog {
        @([IO.File]::ReadAllLines($script:log, (Get-TestAnsiEncoding)) | ForEach-Object { $_ -replace '^.*?  ', '' })
    }

    # Return a drive letter that neither Windows nor PowerShell knows, as for a stick that is gone.
    function Get-TestFreeDriveLetter {
        $used = @([IO.DriveInfo]::GetDrives() | ForEach-Object { $_.Name.Substring(0, 1).ToUpperInvariant() }) +
        @(Get-PSDrive -PSProvider FileSystem | ForEach-Object { $_.Name.ToUpperInvariant() })
        $free = @(90..68 | ForEach-Object { [string][char]$_ } | Where-Object { $used -notcontains $_ })
        if (-not $free.Count) { throw 'No drive letter is free.' }
        $free[0]
    }
}

AfterAll {
    Remove-Module PortableVM -ErrorAction SilentlyContinue
    $env:PVM_TEST = $script:previousTestFlag
}

Describe 'The script''s log lines' -Tag 'WindowsOnly' {
    BeforeEach {
        Mock Write-Host {}
        Initialize-TestStick
    }

    It 'are made as the module makes them' {
        foreach ($offset in 1, -5) {
            $time = [DateTimeOffset]::new(2026, 11, 12, 10, 15, 30, 123, [TimeSpan]::FromHours($offset))
            foreach ($message in 'one', "one`ntwo", "a`r`nb`rc", '') {
                Format-LogText -Time $time -ProcessId 4242 -Message $message | Should -BeExactly (Format-PvmLogText -Time $time -ProcessId 4242 -Message $message)
            }
        }
    }

    It 'are made as the module makes them under a culture with another time separator too' {
        $culture = [Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::new('fi-FI')
            $time = [DateTimeOffset]::new(2026, 11, 12, 10, 15, 30, 123, [TimeSpan]::FromHours(1))
            $time.ToString('HH:mm:ss') | Should -BeExactly '10.15.30'
            Format-LogText -Time $time -ProcessId 4242 -Message 'x' | Should -BeExactly '2026-11-12T10:15:30.123+01:00 [4242]  x'
        } finally {
            [Threading.Thread]::CurrentThread.CurrentCulture = $culture
        }
    }

    It 'are shown on the console but not written without LauncherData, and nothing is created' {
        Remove-Item -LiteralPath (Join-Path $script:stickRoot 'LauncherData') -Recurse
        Add-LogLine -Message 'x' | Should -BeExactly ''
        Join-Path $script:stickRoot 'LauncherData' | Should -Not -Exist
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { "$Object" -like '*  x' }
    }

    It 'are written in the system''s ANSI code page, as the module writes them' {
        (Get-AnsiEncoding).CodePage | Should -Be (Get-TestAnsiEncoding).CodePage
        Add-LogLine -Message "caf$([char]0xE9)" | Should -BeExactly ''
        $bytes = [IO.File]::ReadAllBytes($script:log)
        $expected = (Get-TestAnsiEncoding).GetBytes("caf$([char]0xE9)`r`n")
        [Convert]::ToBase64String($bytes, $bytes.Length - $expected.Length, $expected.Length) | Should -BeExactly ([Convert]::ToBase64String($expected))
    }

    It 'name the cause of a failed write as the module does: <Case>' -ForEach @(
        @{ Case = 'open in another program'; HResult = 0x80070020 }
        @{ Case = 'locked'; HResult = 0x80070021 }
        @{ Case = 'denied'; HResult = 0x80070005 }
        @{ Case = 'missing file'; HResult = 0x80070002 }
        @{ Case = 'missing folder'; HResult = 0x80070003 }
        @{ Case = 'existing file'; HResult = 0x80070050 }
        @{ Case = 'existing item'; HResult = 0x800700B7 }
        @{ Case = 'full disk'; HResult = 0x80070070 }
        @{ Case = 'disk without space'; HResult = 0x80070027 }
        @{ Case = 'path too long'; HResult = 0x800700CE }
        @{ Case = 'write-protected'; HResult = 0x80070013 }
        @{ Case = 'not ready'; HResult = 0x80070015 }
        @{ Case = 'not connected'; HResult = 0x8007048F }
        @{ Case = 'CRC error'; HResult = 0x80070017 }
        @{ Case = 'device error'; HResult = 0x8007045D }
        @{ Case = 'no access for the system'; HResult = 0x80070780 }
        @{ Case = 'not from Windows'; HResult = 0x80131620 }
    ) {
        $exception = [IO.IOException]::new("The file 'X:\Ann's VM\launcher.log' failed.", [int]$HResult)
        $record = [System.Management.Automation.ErrorRecord]::new($exception, 'Test', 'NotSpecified', $null)
        Get-ErrorCause -Exception $exception | Should -BeExactly (Get-PvmErrorCause -ErrorRecord $record)
    }

    It 'are appended with the prefix and this process''s ID, one per line of the message, creating the logs folder' {
        Add-LogLine -Message "a`nb" | Should -BeExactly ''
        $lines = [IO.File]::ReadAllLines($script:log)
        $lines.Count | Should -Be 2
        $lines[0] | Should -Match ('\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}[+-]\d\d:\d\d \[' + $PID + '\]  a\z')
        $lines[1] | Should -Match ('\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}[+-]\d\d:\d\d \[' + $PID + '\]  b\z')
    }

    It 'name a missing part of a long file path as the module does: <Case>' -ForEach @(
        @{ Case = 'a path of 260 characters'; Length = 260; HResult = 0x80070003; Cause = 'a path is too long' }
        @{ Case = 'a path of 259 characters'; Length = 259; HResult = 0x80070003; Cause = 'it is missing' }
        @{ Case = 'a long path held by another program'; Length = 300; HResult = 0x80070020; Cause = 'it is open in another program' }
    ) {
        $exception = [IO.IOException]::new('x', [int]$HResult)
        $record = [System.Management.Automation.ErrorRecord]::new($exception, 'Test', 'NotSpecified', $null)
        $path = 'X:\' + 'a' * ($Length - 3)
        Get-PathCause -Exception $exception -Path $path | Should -BeExactly $Cause
        Get-PvmPathCause -Path $path -ErrorRecord $record | Should -BeExactly $Cause
    }

    It 'say that a file is in the way of the logs folder, as the module does' {
        [IO.File]::WriteAllText((Join-Path $script:stickRoot 'LauncherData\logs'), '')
        Add-LogLine -Message 'x' | Should -BeExactly 'LauncherData\logs is a file, not a folder'
    }

    It 'say that the log is a folder, as the module does' {
        $null = New-Item -ItemType Directory -Path $script:log -Force
        Add-LogLine -Message 'x' | Should -BeExactly 'it is a folder, not a file'
    }

    It 'have a note whose cause reads after "because" as the module''s do: <Problem>' -ForEach @(
        @{ Problem = 'it is open in another program'; Text = 'it is open in another program' }
        @{ Problem = 'an error of type IOException'; Text = 'of an error of type IOException' }
    ) {
        Add-LogNote -Message 'm' -Problem $Problem | Should -BeExactly "m`n`nThe launcher could not write this message to its log, LauncherData\logs\launcher.log, because $Text."
        Format-PvmBecause -Cause $Problem | Should -BeExactly $Text
    }

    It 'never throw, and write nothing, when the drive of the script is gone' {
        $script:Here = "$(Get-TestFreeDriveLetter):\Stick\Launcher"
        { $script:reason = Add-LogLine -Message 'x' } | Should -Not -Throw
        $script:reason | Should -BeExactly ''
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { "$Object" -like '*  x' }
    }

    It 'are appended with their lines together while another writer holds the log open, as the module''s are' {
        $null = [IO.Directory]::CreateDirectory((Split-Path $script:log))
        $other = Open-AppendStream -Path $script:log
        try {
            $bytes = [Text.Encoding]::ASCII.GetBytes("other 1`r`n")
            $other.Write($bytes, 0, $bytes.Length)
            $other.Flush()
            Add-LogLine -Message "x`ny" | Should -BeExactly ''
            $bytes = [Text.Encoding]::ASCII.GetBytes("other 2`r`n")
            $other.Write($bytes, 0, $bytes.Length)
            $other.Flush()
        } finally {
            $other.Dispose()
        }
        @(Get-TestLog) | Should -BeExactly @('other 1', 'x', 'y', 'other 2')
    }

    It 'return the cause, without a path, of why they could not be written, without throwing' {
        $null = Add-LogLine -Message 'first'
        $holder = [IO.File]::Open($script:log, 'Open', 'Read', 'Read')
        try { $reason = Add-LogLine -Message 'second' }
        finally { $holder.Dispose() }
        $reason | Should -BeExactly 'it is open in another program'
        @(Get-TestLog) | Should -BeExactly @('first')
    }

    It 'describe an error as the module does' {
        $missing = try { $null = [IO.File]::ReadAllText((Join-Path $TestDrive 'none\x.txt')) } catch { $_ }
        $thrown = try { throw 'boom' } catch { $_ }
        # Five nested exceptions, the outer one with a message on two lines.
        $exception = [Exception]::new('level 5')
        foreach ($level in 4, 3, 2) { $exception = [Exception]::new("level $level", $exception) }
        $exception = [Exception]::new("level 1`r`n  second line", $exception)
        $nested = [System.Management.Automation.ErrorRecord]::new($exception, 'Test', 'NotSpecified', $null)
        foreach ($record in $missing, $thrown, $nested) {
            @(Get-ErrorDetail -ErrorRecord $record) | Should -BeExactly @(Format-PvmErrorDetail -ErrorRecord $record)
        }
    }
}

Describe 'The warning of the rights request' -Tag 'WindowsOnly' {
    BeforeEach {
        Mock Write-Host {}
        Mock Show-Dialog {}
        Initialize-TestStick
        $script:AskingForRights = $true
        $script:warning = 'The launcher needs administrator rights, because the VM boots this USB stick directly.'
    }

    It 'is logged with the error of the step that asked, then shown as the step gives it' {
        # The administrator-rights block calls Show-Message from its catch block in this way.
        try { throw [InvalidOperationException]::new('This command cannot be run due to the error: The operation was canceled by the user.') }
        catch { Show-Message $script:warning 'Warning' }
        $lines = Get-TestLog
        $lines[0] | Should -BeExactly "STOPPED: $script:warning"
        $lines[1] | Should -BeExactly 'Error detail: System.InvalidOperationException: This command cannot be run due to the error: The operation was canceled by the user.'
        @($lines | Where-Object { $_ -like 'Error ID: *' }).Count | Should -Be 1
        @($lines | Where-Object { $_ -like 'Error trace: *' }).Count | Should -BeGreaterOrEqual 1
        Should -Invoke Show-Dialog -Times 1 -Exactly -ParameterFilter { $Message -ceq $script:warning -and $Icon -eq 'Warning' }
        $script:AskingForRights | Should -BeFalse
    }

    It 'says in the dialog when it could not be logged' {
        $null = Add-LogLine -Message 'first'
        $holder = [IO.File]::Open($script:log, 'Open', 'Read', 'Read')
        try {
            try { throw [InvalidOperationException]::new('canceled') }
            catch { Show-Message $script:warning 'Warning' }
        } finally {
            $holder.Dispose()
        }
        Should -Invoke Show-Dialog -Times 1 -Exactly -ParameterFilter {
            $Message -ceq "$script:warning`n`nThe launcher could not write this message to its log, LauncherData\logs\launcher.log, because it is open in another program."
        }
    }

    It 'is shown when the drive of the script is gone, as when the stick was pulled during the prompt' {
        $script:Here = "$(Get-TestFreeDriveLetter):\Stick\Launcher"
        try { throw [InvalidOperationException]::new('canceled') }
        catch { Show-Message $script:warning 'Warning' }
        Should -Invoke Show-Dialog -Times 1 -Exactly -ParameterFilter { $Message -ceq $script:warning -and $Icon -eq 'Warning' }
    }

    It 'is not logged without the flag, and a dry run shows no dialog' {
        $script:AskingForRights = $false
        Show-Message 'a message' 'Error'
        $script:log | Should -Not -Exist
        Should -Invoke Show-Dialog -Times 1 -Exactly
        $script:DryRun = $true
        Show-Message 'a message' 'Error'
        Should -Invoke Show-Dialog -Times 1 -Exactly
    }
}

Describe 'The request for administrator rights' -Tag 'WindowsOnly' {
    BeforeEach {
        Mock Write-Host {}
        Initialize-TestStick
        Mock Test-LockHeld { $false }
        Mock Test-Administrator { $false }
    }

    It 'asks for nothing <Case>' -ForEach @(
        @{ Case = 'in a dry run'; Dry = $true; Admin = $false }
        @{ Case = 'with the rights'; Dry = $false; Admin = $true }
    ) {
        $script:DryRun = $Dry
        $script:admin = $Admin
        Mock Test-Administrator { $script:admin }
        Invoke-RightsRequest | Should -BeNullOrEmpty
        $script:log | Should -Not -Exist
        Should -Invoke Test-LockHeld -Times 0 -Exactly
        $script:AskingForRights | Should -BeFalse
    }

    It 'logs the request and lets the warning be logged, when no run holds the lock' {
        Invoke-RightsRequest | Should -BeNullOrEmpty
        @(Get-TestLog) | Should -BeExactly @('Asking for administrator rights')
        $script:AskingForRights | Should -BeTrue
        Should -Invoke Test-LockHeld -Times 1 -Exactly -ParameterFilter { $Name -ceq (Get-PvmLockName) }
    }

    It 'returns the busy result, logged, without asking, while another run holds the lock' {
        Mock Test-LockHeld { $true }
        $result = Invoke-RightsRequest
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly (Get-PvmBusyMessage)
        $result.Icon | Should -BeExactly 'Error'
        $result.Caption | Should -BeExactly 'Portable VM'
        @(Get-TestLog) | Should -BeExactly @("STOPPED: $(Get-PvmBusyMessage)")
        $script:AskingForRights | Should -BeFalse
    }

    It 'says in the busy message when its line could not be logged' {
        Mock Test-LockHeld { $true }
        $null = Add-LogLine -Message 'first'
        $holder = [IO.File]::Open($script:log, 'Open', 'Read', 'Read')
        try { $result = Invoke-RightsRequest }
        finally { $holder.Dispose() }
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly "$(Get-PvmBusyMessage)`n`nThe launcher could not write this message to its log, LauncherData\logs\launcher.log, because it is open in another program."
        @(Get-TestLog) | Should -BeExactly @('first')
    }

    It 'checks the lock without LauncherData too, and logs nothing' {
        Mock Test-LockHeld { $true }
        Remove-Item -LiteralPath (Join-Path $script:stickRoot 'LauncherData') -Recurse
        (Invoke-RightsRequest).Message | Should -BeExactly (Get-PvmBusyMessage)
        Join-Path $script:stickRoot 'LauncherData' | Should -Not -Exist
    }
}

Describe 'The lock check before the prompt' -Tag 'WindowsOnly' {
    It 'finds no lock on a free name, and finds one while a handle holds the name' {
        # Only a unique Local\ name, never the launcher's own lock.
        $name = "Local\PortableVM-Test-$([guid]::NewGuid())"
        Test-LockHeld -Name $name | Should -BeFalse
        # The check created no mutex of that name.
        $none = $null
        [System.Threading.Mutex]::TryOpenExisting($name, [ref]$none) | Should -BeFalse
        $mutex = [System.Threading.Mutex]::new($false, $name)
        try { Test-LockHeld -Name $name | Should -BeTrue }
        finally { $mutex.Dispose() }
    }

    It 'finds a lock that this process may not open, as when an elevated run holds it' {
        $name = "Local\PortableVM-Test-$([guid]::NewGuid())"
        $mutex = New-TestDeniedMutex -Name $name
        try {
            Test-LockHeld -Name $name | Should -BeTrue
        } finally {
            $mutex.Dispose()
        }
    }
}

Describe 'The result''s message' -Tag 'WindowsOnly' {
    BeforeEach {
        Mock Write-Host {}
        Initialize-TestStick
    }

    It 'is shown, and the result returned' {
        Mock Show-Message {}
        $result = Show-Result -Result ([pscustomobject]@{ ExitCode = 0; Message = 'm'; Icon = 'Information'; Caption = 'c' })
        $result.ExitCode | Should -Be 0
        Should -Invoke Show-Message -Times 1 -Exactly -ParameterFilter { $Message -ceq 'm' -and $Icon -eq 'Information' -and $Caption -ceq 'c' }
    }

    It 'is not shown when the result has none, and nothing is logged' {
        Mock Show-Message {}
        $result = Show-Result -Result ([pscustomobject]@{ ExitCode = 0; Message = ''; Icon = ''; Caption = 'Portable VM' })
        $result.ExitCode | Should -Be 0
        Should -Invoke Show-Message -Times 0 -Exactly
        Test-Path -LiteralPath $script:log | Should -BeFalse
    }

    It 'is logged as an unexpected error with exit code 1 when its dialog fails' {
        Mock Show-Message { throw 'no desktop' }
        $result = Show-Result -Result ([pscustomobject]@{ ExitCode = 0; Message = 'm'; Icon = 'Information'; Caption = 'c' })
        $result.ExitCode | Should -Be 1
        $lines = Get-TestLog
        $lines[0] | Should -BeExactly 'STOPPED: Unexpected error while showing the message: no desktop'
        @($lines | Where-Object { $_ -like 'Error detail: *' }).Count | Should -BeGreaterOrEqual 1
    }
}

Describe 'The launcher run' -Tag 'WindowsOnly' {
    BeforeEach {
        Mock Write-Host {}
        Initialize-TestStick
    }

    # The test with the real Import-Module may leave no module behind.
    AfterAll { Import-Module (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force }

    It 'runs the module and passes the resume question and the question of a fix on to the dialog' {
        $script:ask = $null
        Mock Import-Module {}
        Mock Invoke-PortableVM { $script:ask = $AskResume; $script:askFix = $AskFix; [pscustomobject]@{ ExitCode = 0; Message = ''; Icon = ''; Caption = 'Portable VM' } }
        Mock Show-Question { $true }
        (Invoke-Launcher).ExitCode | Should -Be 0
        Should -Invoke Invoke-PortableVM -Times 1 -Exactly -ParameterFilter { $LauncherPath -ceq $script:Here -and -not $DryRun }
        & $script:ask 'Q' 'C' | Should -BeTrue
        Should -Invoke Show-Question -Times 1 -Exactly -ParameterFilter { $Message -ceq 'Q' -and $Caption -ceq 'C' }
        & $script:askFix 'F' 'C' | Should -BeTrue
        Should -Invoke Show-Question -Times 1 -Exactly -ParameterFilter { $Message -ceq 'F' -and $Caption -ceq 'C' }
    }

    It 'names the step when the module cannot be loaded, and logs the details' {
        $result = Invoke-Launcher
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeLike 'Unexpected error while loading PortableVM.psm1: *'
        $result.Icon | Should -BeExactly 'Error'
        $result.Caption | Should -BeExactly 'Portable VM'
        $lines = Get-TestLog
        $lines[0] | Should -BeLike 'STOPPED: Unexpected error while loading PortableVM.psm1: *'
        @($lines | Where-Object { $_ -like 'Error detail: *' }).Count | Should -BeGreaterOrEqual 1
    }

    It 'says in the message when it could not be logged' {
        Mock Import-Module { throw 'no module' }
        $null = New-Item -ItemType Directory -Path (Split-Path $script:log) -Force
        [IO.File]::WriteAllText($script:log, '')
        $holder = [IO.File]::Open($script:log, 'Open', 'Read', 'Read')
        try { $result = Invoke-Launcher }
        finally { $holder.Dispose() }
        $result.Message | Should -BeExactly "Unexpected error while loading PortableVM.psm1: no module`n`nThe launcher could not write this message to its log, LauncherData\logs\launcher.log, because it is open in another program."
    }

    It 'names the step when the launcher fails' {
        Mock Import-Module {}
        Mock Invoke-PortableVM { throw 'boom' }
        (Invoke-Launcher).Message | Should -BeExactly 'Unexpected error while running the launcher: boom'
    }

    It 'leaves the tests'' guard of the module''s adapters in place' {
        Mock Import-Module {}
        Mock Invoke-PortableVM { [pscustomobject]@{ ExitCode = 0; Message = ''; Icon = ''; Caption = 'Portable VM' } }
        $null = Invoke-Launcher
        $env:PVM_TEST | Should -BeExactly '1'
    }
}

Describe 'The script on Linux' {
    BeforeEach {
        Mock Write-Host {}
        Initialize-TestStick
        $script:OnWindows = $false
        $script:have = @('/usr/bin/zenity', '/usr/bin/xmessage')
        Mock Test-ProgramFile { $script:have -ccontains $Path }
        $script:exit = 0
        $script:calls = @()
        Mock Invoke-DialogProgram { $script:calls += , @(@($Path) + $Arguments); $script:exit }
    }

    It 'asks for no administrator rights and checks no lock before the module' {
        Mock Test-Administrator { throw 'Windows only' }
        Mock Test-LockHeld { throw 'Windows only' }
        Invoke-RightsRequest | Should -BeNullOrEmpty
        $script:AskingForRights | Should -BeFalse
        $script:log | Should -Not -Exist
    }

    It 'shows a message with zenity, as text and not as markup: <Icon>' -ForEach @(
        @{ Icon = 'Error'; Kind = '--error' }, @{ Icon = 'Warning'; Kind = '--warning' }, @{ Icon = 'Information'; Kind = '--info' }
    ) {
        Show-Dialog -Message "a <b> & c`nd" -Icon $Icon -Caption 'Test VM'
        $script:calls.Count | Should -Be 1
        $script:calls[0] | Should -BeExactly @('/usr/bin/zenity', $Kind, '--no-markup', '--title', 'Test VM', '--text', "a <b> & c`nd")
    }

    It 'shows a message with xmessage when zenity is missing, and on the console when both are' {
        $script:have = @('/bin/xmessage')
        Show-Dialog -Message 'm' -Icon 'Error' -Caption ''
        $script:calls[0] | Should -BeExactly @('/bin/xmessage', '-center', '-title', 'Portable VM', '-buttons', 'OK:0', '-default', 'OK', 'm')
        $script:have = @()
        { Show-Dialog -Message 'm' -Icon 'Error' -Caption 'c' } | Should -Not -Throw
        $script:calls.Count | Should -Be 1
        Should -Invoke Write-Host -ParameterFilter { "$Object" -ceq 'c: m' }
    }

    It 'asks with zenity, No by default, and takes only its Yes: exit <Exit>' -ForEach @(@{ Exit = 0; Yes = $true }, @{ Exit = 1; Yes = $false }, @{ Exit = 5; Yes = $false }) {
        $script:exit = $Exit
        Show-Question -Message 'Resume?' -Caption 'Test VM' | Should -Be $Yes
        $script:calls[0] | Should -BeExactly @('/usr/bin/zenity', '--question', '--default-cancel', '--no-markup', '--title', 'Test VM', '--text', 'Resume?')
    }

    It 'asks with xmessage when zenity is missing, No first and by default: exit <Exit>' -ForEach @(@{ Exit = 0; Yes = $true }, @{ Exit = 1; Yes = $false }) {
        $script:have = @('/usr/bin/xmessage')
        $script:exit = $Exit
        Show-Question -Message 'Resume?' -Caption '' | Should -Be $Yes
        $script:calls[0] | Should -BeExactly @('/usr/bin/xmessage', '-center', '-title', 'Portable VM', '-buttons', 'No:1,Yes:0', '-default', 'No', 'Resume?')
    }

    It 'takes No when no program can ask' {
        $script:have = @()
        Show-Question -Message 'Resume?' -Caption 'c' | Should -BeFalse
        $script:calls.Count | Should -Be 0
    }

    It 'takes the dialog programs from /usr/bin and /bin only' {
        $script:have = @('/usr/local/bin/zenity', '/bin/zenity')
        Find-DialogProgram -Name 'zenity' | Should -BeExactly '/bin/zenity'
        $script:have = @('/usr/local/bin/zenity', '/opt/x/zenity')
        Find-DialogProgram -Name 'zenity' | Should -BeExactly ''
    }

    It 'keeps the stick''s folder, the home folder and devices out of its log lines, as the module does' {
        $stick = Split-Path $script:Here
        $profileFolder = [Environment]::GetFolderPath('UserProfile')
        $message = "Could not find file '$stick/Launcher/x.psm1'; $profileFolder/y, /dev/sdq3 and /media/other/DATA/z."
        $null = Add-LogLine -Message $message
        $logged = ([IO.File]::ReadAllText($script:log) -replace '^.*?  ', '').TrimEnd()
        Mock -ModuleName PortableVM Test-PvmWindowsHost { $false }
        Mock -ModuleName PortableVM Test-PvmLinuxHost { $true }
        Mock -ModuleName PortableVM Get-PvmUserName { [Environment]::UserName }
        $expected = InModuleScope PortableVM -Parameters @{ Stick = $stick; HomeFolder = $profileFolder; Message = $message } {
            param($Stick, $HomeFolder, $Message)
            $script:PvmLogPlace = @()
            Add-PvmLogPlace -Text $Stick -Name '<stick>'
            Add-PvmLogPlace -Text $HomeFolder -Name '<home>'
            try { Hide-PvmLogPlace -Message $Message } finally { $script:PvmLogPlace = @() }
        }
        $logged | Should -BeExactly $expected
        $logged | Should -Match ([regex]::Escape("'<stick>/Launcher/x.psm1'"))
        $logged | Should -Match '<device> and <mounts>'
    }

    It 'leaves its log lines on Windows as they are' {
        $script:OnWindows = $true
        Hide-LogPlace -Message '/dev/sdq C:\x' | Should -BeExactly '/dev/sdq C:\x'
    }
}
