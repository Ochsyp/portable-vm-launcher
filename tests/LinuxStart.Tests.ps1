# Tests of a start on Linux in the module: the gate of a run (not as root, the lock, the read-only
# Data part before the log's own stop, another system), and the access to the stick's disk, which
# the administrator password gives through pkexec once per plug-in. The host is mocked, no program
# runs and no device is opened, so they run on every system and in both engines.

BeforeAll {
    $script:previousTestFlag = $env:PVM_TEST
    $env:PVM_TEST = '1'
    $script:repoRoot = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force
    $script:names = @{ VM = 'the VM'; Guest = 'the guest' }

    # Return the message of the stop that the script block $Run throws, or fail when it throws none.
    function Get-TestStop {
        param([scriptblock]$Run)
        try { $null = & $Run } catch {
            $message = Get-PvmStopMessage -ErrorRecord $_
            if ($null -eq $message) { throw "No stop, but: $($_.Exception.Message)" }
            return $message
        }
        throw 'It threw no stop.'
    }

    # Return the messages of the log $Path, without their prefixes.
    function Get-TestLog {
        param([string]$Path)
        @([IO.File]::ReadAllLines($Path) | ForEach-Object { $_ -replace '^.*?  ', '' })
    }

    # Take the Linux side, or with -Other a system that is neither Windows nor Linux.
    function Set-TestSystem {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that sets mocks only.')]
        param([switch]$Other)
        $linux = -not $Other
        Mock -ModuleName PortableVM Test-PvmWindowsHost { $false }
        Mock -ModuleName PortableVM Test-PvmLinuxHost { $linux }.GetNewClosure()
    }
}

AfterAll { $env:PVM_TEST = $script:previousTestFlag }

Describe 'The gate of a run on Linux' {
    BeforeEach {
        Set-TestSystem
        $script:stick = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory((Join-Path $script:stick 'Launcher'))
        $null = [IO.Directory]::CreateDirectory((Join-Path $script:stick 'LauncherData'))
        $script:launcher = Join-Path $script:stick 'Launcher'
        $script:log = [IO.Path]::Combine($script:stick, 'LauncherData', 'logs', 'launcher.log')
        $script:uid = '1000'
        $script:readOnly = $false
        Mock -ModuleName PortableVM Write-Host {}
        Mock -ModuleName PortableVM Get-PvmEffectiveUserId { $script:uid }
        Mock -ModuleName PortableVM Invoke-PvmTestAdministrator { throw [PlatformNotSupportedException]::new('Windows Principal functionality is not supported on this platform.') }
        Mock -ModuleName PortableVM Invoke-PvmEnterLock { [pscustomobject]@{ State = 'Acquired'; Mutex = $null } }
        Mock -ModuleName PortableVM Invoke-PvmExitLock {}
        Mock -ModuleName PortableVM Import-PvmSetting { @{ VmDisplayName = 'Test VM'; GuestName = 'Test guest' } }
        Mock -ModuleName PortableVM Get-PvmCaption { 'Portable VM' }
        Mock -ModuleName PortableVM Get-PvmStickLocation {
            [pscustomobject]@{ Kind = 'MountPoint'; Letter = ''; Path = $Root; Mount = $Root; Source = '/dev/sdq3'; Device = '65:3'; FileSystem = 'fuseblk'; ReadOnly = $script:readOnly }
        }
        Mock -ModuleName PortableVM Invoke-PvmLaunch { 'Started' }
    }

    It 'runs as the user, with the lock, and asks for no administrator rights: dry run <DryRun>' -ForEach @(@{ DryRun = $false }, @{ DryRun = $true }) {
        $result = Invoke-PortableVM -LauncherPath $script:launcher -DryRun:$DryRun
        $result.ExitCode | Should -Be 0 -Because $result.Message
        Should -Invoke -CommandName Invoke-PvmLaunch -ModuleName PortableVM -Times 1 -Exactly
        Should -Invoke -CommandName Invoke-PvmTestAdministrator -ModuleName PortableVM -Times 0 -Exactly
        Should -Invoke -CommandName Invoke-PvmEnterLock -ModuleName PortableVM -Times 1 -Exactly
        Should -Invoke -CommandName Invoke-PvmExitLock -ModuleName PortableVM -Times 1 -Exactly
    }

    It 'stops a run as root before the lock, and says why' {
        $script:uid = '0'
        $result = Invoke-PortableVM -LauncherPath $script:launcher
        $stop = 'Start the VM as your own user, not as root: VirtualBox would keep the VM''s files as root''s, and your next start would fail on them. Nothing was started.'
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly $stop
        Should -Invoke -CommandName Invoke-PvmEnterLock -ModuleName PortableVM -Times 0 -Exactly
        Should -Invoke -CommandName Invoke-PvmLaunch -ModuleName PortableVM -Times 0 -Exactly
        Get-TestLog -Path $script:log | Should -Contain "STOPPED: $stop"
    }

    It 'goes on when it cannot read its own user ID, as for a user that is not root' {
        $script:uid = ''
        (Invoke-PortableVM -LauncherPath $script:launcher).ExitCode | Should -Be 0
    }

    It 'stops as busy while another run holds the lock' {
        Mock -ModuleName PortableVM Invoke-PvmEnterLock { [pscustomobject]@{ State = 'Busy'; Mutex = $null } }
        $result = Invoke-PortableVM -LauncherPath $script:launcher
        $result.Message | Should -BeExactly (Get-PvmBusyMessage)
        Should -Invoke -CommandName Invoke-PvmLaunch -ModuleName PortableVM -Times 0 -Exactly
    }

    It 'names a Data part that Linux opened read-only before the log''s own stop' {
        $script:readOnly = $true
        # Linux refuses the logs folder on a read-only Data part; a file in its way does the same here.
        [IO.File]::WriteAllText((Join-Path $script:stick 'LauncherData/logs'), '')
        $result = Invoke-PortableVM -LauncherPath $script:launcher
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly ('The stick''s Data part is open read-only on this PC, so the launcher cannot write the VM''s files. Plug the stick into a Windows PC, ' +
            'wait until Windows has opened it, eject it there, then start the VM again. Nothing was started.')
        Should -Invoke -CommandName Invoke-PvmLaunch -ModuleName PortableVM -Times 0 -Exactly
    }

    It 'keeps the log''s own stop when the Data part is writable, or its place cannot be told' {
        [IO.File]::WriteAllText((Join-Path $script:stick 'LauncherData/logs'), '')
        (Invoke-PortableVM -LauncherPath $script:launcher).Message | Should -BeLike 'The launcher cannot write its log, *'
        Mock -ModuleName PortableVM Get-PvmStickLocation { throw (& (Get-Module PortableVM) { Get-PvmStopException -Message 'findmnt failed' }) }
        (Invoke-PortableVM -LauncherPath $script:launcher).Message | Should -BeLike 'The launcher cannot write its log, *'
    }
}

Describe 'A run on a system that is neither Windows nor Linux' {
    BeforeEach {
        Set-TestSystem -Other
        $script:stick = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory((Join-Path $script:stick 'Launcher'))
        $null = [IO.Directory]::CreateDirectory((Join-Path $script:stick 'LauncherData'))
        Mock -ModuleName PortableVM Write-Host {}
        Mock -ModuleName PortableVM Invoke-PvmTestAdministrator { throw 'not here' }
        Mock -ModuleName PortableVM Get-PvmEffectiveUserId { throw 'not here' }
        Mock -ModuleName PortableVM Invoke-PvmEnterLock { throw 'not here' }
        Mock -ModuleName PortableVM Invoke-PvmLaunch { throw 'not here' }
    }

    It 'stops with the plain message, before the rights check and the lock' {
        $result = Invoke-PortableVM -LauncherPath (Join-Path $script:stick 'Launcher')
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly 'On this system the launcher cannot tell which disk is the USB stick; it starts the VM on Windows and Linux only. Nothing was started.'
        Get-PvmOtherSystemMessage | Should -BeExactly $result.Message
    }
}

Describe 'The effective user ID on Linux' {
    It 'is read from the second number of Uid: <Case>' -ForEach @(
        @{ Case = 'a user'; Status = "Name:`tpwsh`nUid:`t1000`t1000`t1000`t1000`n"; Expect = '1000' }
        @{ Case = 'sudo'; Status = "Uid:`t0`t0`t0`t0`n"; Expect = '0' }
        @{ Case = 'a program that runs with more rights'; Status = "Uid:`t1000`t0`t0`t0`n"; Expect = '0' }
        @{ Case = 'no Uid line'; Status = "Name:`tpwsh`n"; Expect = '' }
    ) {
        $script:status = $Status
        Mock -ModuleName PortableVM Invoke-PvmReadSystemFile { $script:status } -ParameterFilter { $Path -eq '/proc/self/status' }
        Get-PvmEffectiveUserId | Should -BeExactly $Expect
    }

    It 'is none when the file cannot be read' {
        Mock -ModuleName PortableVM Invoke-PvmReadSystemFile { throw 'no /proc' }
        Get-PvmEffectiveUserId | Should -BeExactly ''
    }
}

Describe 'Access to the stick''s disk on Linux' {
    BeforeEach {
        Set-TestSystem
        $script:folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($script:folder)
        $script:log = Join-Path $script:folder 'l.log'
        $script:context = [pscustomobject]@{ LogPath = $script:log; Names = $script:names; DryRun = $false; WouldStop = '' }
        Mock -ModuleName PortableVM Write-Host {}
        # Linux refuses the device until the password is given.
        $script:given = $false
        Mock -ModuleName PortableVM Invoke-PvmTestDeviceAccess { $script:given }
        Mock -ModuleName PortableVM Invoke-PvmFindProgram { "/usr/bin/$Name" }
        Mock -ModuleName PortableVM Get-PvmEffectiveUserId { '1000' }
        $script:answer = @{ ExitCode = 0; Output = '' }
        Mock -ModuleName PortableVM Invoke-PvmNative { $script:given = $script:answer.ExitCode -eq 0; [pscustomobject]$script:answer }
        $script:grant = { Grant-PvmDiskAccess -Context $script:context -Device '/dev/sdq' }
    }

    It 'asks nothing and runs nothing when this user may open the disk' {
        $script:given = $true
        & $script:grant | Should -BeFalse
        Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly
        $script:log | Should -Not -Exist
    }

    It 'asks for the password once through pkexec, for this user''s access to that one device, and logs it' {
        & $script:grant | Should -BeTrue
        Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter {
            $FilePath -ceq '/usr/bin/pkexec' -and ($ArgumentList -join '|') -ceq '/usr/bin/setfacl|-m|u:1000:rw|/dev/sdq'
        }
        Should -Invoke -CommandName Invoke-PvmTestDeviceAccess -ModuleName PortableVM -Times 2 -Exactly -ParameterFilter { $Path -ceq '/dev/sdq' }
        $log = Get-TestLog -Path $script:log
        $log | Should -BeExactly @('Asking for the administrator password, for access to the stick''s disk until it is unplugged', 'Access to the stick''s disk given until it is unplugged')
    }

    It 'asks nothing in a dry run, and logs that a start would' {
        $script:context.DryRun = $true
        & $script:grant | Should -BeFalse
        Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly
        Get-TestLog -Path $script:log | Should -BeExactly @('DRY RUN - would ask for the administrator password, for access to the stick''s disk')
        $script:context.WouldStop | Should -BeExactly ''
    }

    It 'stops when <Case>' -ForEach @(
        @{ Case = 'the password window was closed'; Exit = 126; Output = ''; Expect = 'The administrator password was not given, so the VM cannot use the stick. Nothing was started.' }
        @{ Case = 'the password was wrong'; Exit = 127; Output = 'Error executing command as another user: Not authorized'; Expect = 'The administrator password was not accepted, so the VM cannot use the stick. Nothing was started.' }
        @{ Case = 'the window was closed, as pkexec words it'; Exit = 126; Output = 'Error executing command as another user: Request dismissed'; Expect = 'The administrator password was not given, so the VM cannot use the stick. Nothing was started.' }
        @{ Case = 'pkexec refused for another reason'; Exit = 127; Output = 'Error executing command as another user: Not permitted'; Expect = "The launcher could not give you access to the USB stick's disk:`n`nError executing command as another user: Not permitted`n`nNothing was started." }
        @{ Case = 'no polkit agent runs'; Exit = 127; Output = 'Error executing command as another user: No authentication agent found.'; Expect = 'No password window could be shown on this PC (no polkit agent). Nothing was started.' }
        @{ Case = 'setfacl fails'; Exit = 1; Output = 'setfacl: /dev/sdq: Operation not supported'; Expect = "The launcher could not give you access to the USB stick's disk:`n`nsetfacl: /dev/sdq: Operation not supported`n`nNothing was started." }
    ) {
        $script:answer = @{ ExitCode = $Exit; Output = $Output }
        Get-TestStop $script:grant | Should -BeExactly $Expect
    }

    It 'stops when pkexec cannot run' {
        Mock -ModuleName PortableVM Invoke-PvmNative { throw 'Permission denied' }
        Get-TestStop $script:grant | Should -BeExactly "The launcher could not give you access to the USB stick's disk:`n`nPermission denied`n`nNothing was started."
    }

    It 'stops when the access is still refused after the password' {
        Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = 0; Output = '' } }
        Get-TestStop $script:grant | Should -BeExactly 'This PC still gives you no access to the USB stick''s disk after the administrator password. Unplug the stick, plug it in again, then start the VM again. Nothing was started.'
    }

    It 'stops without <Program>, and runs nothing' -ForEach @(
        @{ Program = 'pkexec'; Expect = 'This PC has no pkexec, which the launcher needs to ask for the administrator password that gives you access to the USB stick''s disk. Install polkit, then start the VM again. Nothing was started.' }
        @{ Program = 'setfacl'; Expect = 'This PC has no setfacl, which the launcher needs to give you access to the USB stick''s disk. Install the package acl, then start the VM again. Nothing was started.' }
    ) {
        $script:missing = $Program
        Mock -ModuleName PortableVM Invoke-PvmFindProgram { if ($Name -eq $script:missing) { '' } else { "/usr/bin/$Name" } }
        Get-TestStop $script:grant | Should -BeExactly $Expect
        Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly
    }

    It 'stops when it cannot tell its own user, or it is root: <Uid>' -ForEach @(@{ Uid = '' }, @{ Uid = '0' }, @{ Uid = 'x' }) {
        $script:uid = $Uid
        Mock -ModuleName PortableVM Get-PvmEffectiveUserId { $script:uid }
        Get-TestStop $script:grant | Should -BeExactly 'The launcher cannot tell which user runs it, so it cannot give that user access to the USB stick''s disk. Nothing was started.'
        Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly
    }

    It 'gives root nothing for a device that is not a plain whole disk: <Device>' -ForEach @(@{ Device = '/dev/mapper/x' }, @{ Device = '/dev/sdq -x' }, @{ Device = 'sdq' }, @{ Device = '/dev/../etc/x' }) {
        $script:device = $Device
        { Grant-PvmDiskAccess -Context $script:context -Device $script:device } | Should -Throw
        Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly
    }

    It 'keeps the device out of the log, and shows it in the message' {
        InModuleScope PortableVM { $script:PvmLogPlace = @(); Add-PvmLogPlace -Text '/dev/sdq' -Name '<stick disk>' }
        $script:answer = @{ ExitCode = 1; Output = 'setfacl: /dev/sdq: Operation not supported' }
        Get-TestStop $script:grant | Should -BeLike '*/dev/sdq*'
        InModuleScope PortableVM { $script:PvmLogPlace = @() }
    }
}

Describe 'The stop at a partition of the VM that is open on Linux' {
    It 'says how to close it, and that Data is the one to open, when it is mounted' {
        $text = InModuleScope PortableVM { Format-PvmOpenPartitionMessage -Names @{ VM = 'the VM'; Guest = 'the guest' } -Uses @('mounted') }
        $text | Should -BeExactly ('A partition in the part of the stick that the VM uses is open on this PC (mounted), and the guest would write into it meanwhile. ' +
            'Close it: in the file manager''s side pane, right-click it and choose Unmount; the eject sign would close the whole stick. Of the stick, open only its Data part, where Start VM is. Then start the VM again. Nothing was started.')
    }

    It 'says only to close it for another use: <Uses>' -ForEach @(@{ Uses = @('used as swap') }, @{ Uses = @('mounted', 'opened by LVM, RAID or encryption') }) {
        $script:uses = $Uses
        $text = InModuleScope PortableVM -Parameters @{ Uses = $Uses } { param($Uses) Format-PvmOpenPartitionMessage -Names @{ VM = 'the VM'; Guest = 'the guest' } -Uses $Uses }
        $text | Should -BeExactly "A partition in the part of the stick that the VM uses is open on this PC ($($Uses -join ', ')), and the guest would write into it meanwhile. Close it, then start the VM again. Nothing was started."
    }

    It 'speaks of each one when several are open: <Uses>' -ForEach @(@{ Uses = @('mounted') }, @{ Uses = @('mounted', 'used as swap') }) {
        $text = InModuleScope PortableVM -Parameters @{ Uses = $Uses } { param($Uses) Format-PvmOpenPartitionMessage -Names @{ VM = 'the VM'; Guest = 'the guest' } -Uses $Uses -Open 2 }
        $close = if ($Uses.Count -eq 1) { 'Close them: in the file manager''s side pane, right-click each one and choose Unmount; the eject sign would close the whole stick. Of the stick, open only its Data part, where Start VM is. Then start the VM again.' }
        else { 'Close them, then start the VM again.' }
        $text | Should -BeExactly "Partitions in the part of the stick that the VM uses are open on this PC ($($Uses -join ', ')), and the guest would write into them meanwhile. $close Nothing was started."
    }
}
