# Tests of tools\Deploy-PortableVM.ps1, tools\Get-StickInventory.ps1, tools\Compare-StickDryRun.ps1,
# tools\Test-StickState.ps1 and tools\New-StickSettings.ps1 on a synthetic clone and stick in
# TestDrive. Each tool is dot-sourced for its functions, which skips its main block, and the
# functions that read the PC (processes, git, disks, registry) are mocked. The deploy tool imports
# the clone's src\PortableVM.psm1, so the fake clone holds a copy of the real module.

BeforeDiscovery {
    # Some cases differ on Linux, where the deploy sets no hidden mark and takes no migration.
    $script:onWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
}

BeforeAll {
    $script:repoRoot = Split-Path $PSScriptRoot -Parent
    $script:onWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
    # The end of a report line on Start VM.desktop, which only Windows marks hidden.
    $script:hiddenNote = if ($script:onWindows) { ', hidden on Windows' } else { '' }
    $script:utf8 = New-Object System.Text.UTF8Encoding $false
    # A made-up name with letters outside ASCII that Windows-1252 holds too.
    $script:sampleName = 'K' + [char]0x00E9 + 'l' + [char]0x00F8 + 'n' + [char]0x00EF
    . (Join-Path $script:repoRoot 'tools\Deploy-PortableVM.ps1')
    . (Join-Path $script:repoRoot 'tools\Get-StickInventory.ps1')
    . (Join-Path $script:repoRoot 'tools\Compare-StickDryRun.ps1')
    . (Join-Path $script:repoRoot 'tools\Test-StickState.ps1')
    . (Join-Path $script:repoRoot 'tools\New-StickSettings.ps1')
    # The deploy runs as an ordinary user here.
    Mock Get-DeployUserId { '1000' }
    $script:importDeployModule = ${function:Import-DeployModule}

    # Load the fake clone's module once, as the deploy would, and keep it loaded through the
    # deploy, so that mocks in it hold: on Linux each safe write forces its folder onto the disk
    # through programs of the PC (Sync-PvmFolder), which a test must not reach.
    function Use-TestDeployModule {
        Get-Module -Name PortableVM | Remove-Module -Force
        Import-Module (Join-Path $script:clone 'src\PortableVM.psm1') -Force -Global
        Mock -ModuleName PortableVM Sync-PvmFolder {}
        Mock Import-DeployModule {}
        Mock -ModuleName PortableVM Sync-PvmFolder {}
    }

    # Return the system's ANSI code page, read from the registry: the encoding of old settings
    # files, which Windows PowerShell 5.1 calls Default.
    function Get-TestAnsiEncoding {
        [Text.Encoding]::GetEncoding([int](Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Nls\CodePage').ACP)
    }

    # Write $Text to the file $Path as UTF-8 without a BOM, creating its folder.
    function Write-TestFile {
        param([string]$Path, [string]$Text)
        $null = New-Item -ItemType Directory -Path (Split-Path $Path) -Force
        [IO.File]::WriteAllText($Path, $Text, $script:utf8)
    }

    # Return the schema 1 settings.psd1 text of the synthetic stick, with a comment and CRLF, as
    # the older layout keeps it in Launcher.
    function Get-TestSettingsText {
        @("# The stick's settings", "@{", "    Hypervisor = 'Auto'", "    VMwareView = 'Window'", '    HideDataPartition = $false',
            "    StickMbrSignature = '5CA1AB1E'", '    StickSectors = 4000000', '    VmSectors = 3900000', '    DataPartitionStart = 2500000',
            "    VirtualBoxVmUuid = '5ca1ab1e-0000-4000-8000-000000000001'", "    VirtualBoxHome = 'VirtualBox'",
            "    VirtualBoxVbox = 'VirtualBox\Test VM\Test VM.vbox'", "    VirtualBoxDisk = 'VirtualBox\Test VM\stick.vmdk'",
            "    VMwareVmx = 'VMware\Test VM.vmx'", "    VMwareDisk = 'VMware\stick.vmdk'", '}', '') -join "`r`n"
    }

    # Return the schema 2 text that a migration makes of Get-TestSettingsText, with the lines in
    # $Add after SchemaVersion.
    function Get-TestSchema2Text {
        param([string[]]$Add = @())
        $lines = @('    SchemaVersion = 2') + @($Add | ForEach-Object { "    $_" })
        (Get-TestSettingsText).Replace("@{`r`n", "@{`r`n" + (($lines | ForEach-Object { "$_`r`n" }) -join ''))
    }

    # Return a descriptor text whose one extent names the raw disk $Device.
    function Get-TestDescriptorText {
        param([string]$Device = '\\.\PhysicalDrive3')
        @('# Disk DescriptorFile', 'createType="fullDevice"', "RW 3900000 FLAT `"$Device`" 0", 'ddb.adapterType = "ide"', '') -join "`r`n"
    }

    # Return every folder and file below $Root, a file with its SHA-256 hash, as sorted lines.
    function Get-TestTree {
        param([string]$Root)
        @(Get-ChildItem -LiteralPath $Root -Recurse -Force | Sort-Object FullName | ForEach-Object {
                $relative = $_.FullName.Substring($Root.Length + 1)
                if ($_.PSIsContainer) { "$relative\" } else { "$relative $((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)" }
            })
    }

    # Create the fake clone TestDrive\clone: the real module, a stand-in launcher script,
    # Start VM.cmd and the real Start VM.desktop.
    function Initialize-TestClone {
        $script:clone = Join-Path $TestDrive 'clone'
        Remove-Item -LiteralPath $script:clone -Recurse -Force -ErrorAction SilentlyContinue
        Write-TestFile -Path (Join-Path $script:clone 'src\Start-PortableVM.ps1') -Text "# new script`r`n"
        Copy-Item -LiteralPath (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Destination (Join-Path $script:clone 'src\PortableVM.psm1')
        Write-TestFile -Path (Join-Path $script:clone 'Start VM.cmd') -Text "@echo off`r`nstart `"`" -File `"%~dp0Launcher\Start-PortableVM.ps1`"`r`n"
        Copy-Item -LiteralPath (Join-Path $script:repoRoot 'Start VM.desktop') -Destination (Join-Path $script:clone 'Start VM.desktop')
    }

    # Put the clone's Start VM.desktop at the stick folder $Root, marked hidden, as a deploy leaves it.
    function Add-TestDesktop {
        param([string]$Root)
        $path = Join-Path $Root 'Start VM.desktop'
        [IO.File]::Copy((Join-Path $script:clone 'Start VM.desktop'), $path)
        [IO.File]::SetAttributes($path, [IO.FileAttributes]::Hidden)
    }

    # Return a .vbox text for the VM, with $Machine added to its Machine element and $Body inside it.
    function Get-TestVboxText {
        param([string]$Machine = '', [string]$Body = '')
        @('<?xml version="1.0"?>', '<VirtualBox xmlns="http://www.virtualbox.org/" version="1.19-windows">',
            "  <Machine uuid=`"{5ca1ab1e-0000-4000-8000-000000000001}`" name=`"Test VM`"$Machine>", $Body, '  </Machine>', '</VirtualBox>', '') -join "`n"
    }

    # Return the .vbox body that registers the descriptor (unless $Registered is false) and
    # attaches it on a controller with useHostIOCache $Cache and the AttachedDevice attributes
    # $Device.
    function Get-TestVboxBody {
        param([bool]$Registered = $true, [string]$Cache = 'true', [string]$Device = '')
        $registry = if ($Registered) { '<MediaRegistry><HardDisks><HardDisk uuid="{5ca1ab1e-0000-4000-8000-000000000002}" location="stick.vmdk" format="VMDK"/></HardDisks></MediaRegistry>' } else { '' }
        "    $registry<Hardware><StorageControllers><StorageController name=`"SATA`" type=`"AHCI`" useHostIOCache=`"$Cache`">" +
        "<AttachedDevice type=`"HardDisk`" port=`"0`" device=`"0`"$Device><Image uuid=`"{5ca1ab1e-0000-4000-8000-000000000002}`"/></AttachedDevice>" +
        '</StorageController></StorageControllers></Hardware>'
    }

    # Create the synthetic stick TestDrive\$Name for the inventory: the settings, a .vmx with the
    # lines $Vmx, both descriptors, the .vbox text $Vbox and the VirtualBox.xml text $Registry.
    # Returns its root.
    function Initialize-InventoryStick {
        param(
            [string]$Name,
            [string[]]$Vmx,
            [string]$Vbox,
            [string]$Registry
        )
        $root = Join-Path $TestDrive $Name
        Write-TestFile -Path (Join-Path $root 'Launcher\settings.psd1') -Text (Get-TestSettingsText)
        Write-TestFile -Path (Join-Path $root 'VMware\Test VM.vmx') -Text (($Vmx + '') -join "`r`n")
        $descriptor = @('# Disk DescriptorFile', 'createType="fullDevice"', 'RW 3900000 FLAT "\\.\PhysicalDrive3" 0', '') -join "`r`n"
        Write-TestFile -Path (Join-Path $root 'VMware\stick.vmdk') -Text $descriptor
        Write-TestFile -Path (Join-Path $root 'VirtualBox\Test VM\stick.vmdk') -Text $descriptor
        Write-TestFile -Path (Join-Path $root 'VirtualBox\Test VM\Test VM.vbox') -Text $Vbox
        Write-TestFile -Path (Join-Path $root 'VirtualBox\VirtualBox.xml') -Text $Registry
        $root
    }

    # Return the VirtualBox.xml text that lists the VM, with $Media added to its Global element.
    function Get-TestRegistryText {
        param([string]$Media = '')
        @('<?xml version="1.0"?>', '<VirtualBox xmlns="http://www.virtualbox.org/" version="1.12-windows">',
            "  <Global>$Media<MachineRegistry><MachineEntry uuid=`"{5ca1ab1e-0000-4000-8000-000000000001}`" src=`"Q:/VirtualBox/Test VM/Test VM.vbox`"/></MachineRegistry></Global>",
            '</VirtualBox>', '') -join "`n"
    }

    # Return the answers of the inventory of the stick at $Root as a hashtable of check name and
    # $true, $false or $null.
    function Get-TestAnswer {
        param([string]$Root, [string]$SettingsPath = (Join-Path $Root 'Launcher\settings.psd1'))
        $answers = @{}
        foreach ($check in Get-StickInventory -Root $Root -SettingsPath $SettingsPath) { $answers[$check.Name] = $check.Answer }
        $answers
    }
}

AfterAll {
    # The deploy tool imported the fake clone's copy of the module.
    Remove-Module PortableVM -ErrorAction SilentlyContinue
}

Describe 'Deploy-PortableVM' {
    BeforeEach {
        Initialize-TestClone
        $script:target = Join-Path $TestDrive 'target'
        Remove-Item -LiteralPath $script:target -Recurse -Force -ErrorAction SilentlyContinue
        Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text)
        Write-TestFile -Path (Join-Path $script:target 'LauncherData\logs\launcher.log') -Text "old log line`r`n"
        Write-TestFile -Path (Join-Path $script:target 'Launcher\Old-Launcher.ps1') -Text "# old script`r`n"
        Write-TestFile -Path (Join-Path $script:target 'Start Old.cmd') -Text "@echo off`r`nstart `"`" -File `"%~dp0LAUNCHER\Old-Launcher.ps1`"`r`n"
        Write-TestFile -Path (Join-Path $script:target 'Other.cmd') -Text "@echo off`r`nrem reads %~dp0Launcher\launcher.log`r`n"
        Write-TestFile -Path (Join-Path $script:target 'VMware\Test VM.vmx') -Text "displayName = `"Test VM`"`r`n"
        Add-TestDesktop -Root $script:target
        Mock Get-DeployVmProcess { @() }
        Mock Get-DeployVersion { 'v0.0.0-test' }
        Use-TestDeployModule
    }

    It 'swaps in the new launcher, leaves LauncherData as it is, and moves the old .cmd away' {
        $data = Get-TestTree -Root (Join-Path $script:target 'LauncherData')
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        $result.Version | Should -BeExactly 'v0.0.0-test'
        $result.Mode | Should -BeExactly 'Update'
        $result.Applied | Should -BeTrue
        $result.MovedCmdCount | Should -Be 1
        $launcher = Join-Path $script:target 'Launcher'
        @(Get-ChildItem -LiteralPath $launcher -Name | Sort-Object) | Should -BeExactly @('PortableVM.psm1', 'SHA256SUMS', 'Start-PortableVM.ps1', 'VERSION')
        Get-TestTree -Root (Join-Path $script:target 'LauncherData') | Should -BeExactly $data
        [IO.File]::ReadAllText((Join-Path $launcher 'VERSION')) | Should -BeExactly "v0.0.0-test`n"
        $sums = @([IO.File]::ReadAllText((Join-Path $launcher 'SHA256SUMS')).TrimEnd("`n") -split "`n")
        $sums | Should -BeExactly @(
            "$((Get-FileHash -LiteralPath (Join-Path $script:clone 'src\Start-PortableVM.ps1') -Algorithm SHA256).Hash.ToLowerInvariant())  Start-PortableVM.ps1"
            "$((Get-FileHash -LiteralPath (Join-Path $script:clone 'src\PortableVM.psm1') -Algorithm SHA256).Hash.ToLowerInvariant())  PortableVM.psm1"
        )
        Join-Path $script:target 'Launcher.previous\Old-Launcher.ps1' | Should -Exist
        Join-Path $script:target 'Launcher.previous\Start Old.cmd' | Should -Exist
        Join-Path $script:target 'Start Old.cmd' | Should -Not -Exist
        Join-Path $script:target 'Other.cmd' | Should -Exist
        Join-Path $script:target 'Start VM.cmd.new' | Should -Not -Exist
        [IO.File]::ReadAllText((Join-Path $script:target 'Start VM.cmd')) | Should -BeExactly ([IO.File]::ReadAllText((Join-Path $script:clone 'Start VM.cmd')))
        [IO.File]::ReadAllText((Join-Path $script:target 'VMware\Test VM.vmx')) | Should -BeExactly "displayName = `"Test VM`"`r`n"
        Format-DeployReport -Result $result | Should -BeExactly @('deployed v0.0.0-test (Update).', 'old launcher .cmd files moved into Launcher.previous: 1.', 'Launcher.previous holds version unknown.')
    }

    It 'stops before it changes anything at <Left>, which an earlier deploy left' -ForEach @(
        @{ Left = 'Start VM.cmd.new.pvm-tmp' }
        @{ Left = 'Start VM.cmd.new.pvm-old' }
    ) {
        Write-TestFile -Path (Join-Path $script:target $Left) -Text 'left'
        $before = Get-TestTree -Root $script:target
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } | Should -Throw -ExpectedMessage ("'$Left' is left from an earlier deploy whose write of " +
            "'Start VM.cmd.new' did not finish, and nothing the launcher uses was changed. Remove it, and Launcher.new and 'Start VM.cmd.new' if they are there, then run the same command again.")
        Get-TestTree -Root $script:target | Should -BeExactly $before
    }

    It 'installs the launcher on a stick without a Launcher folder' {
        Remove-Item -LiteralPath (Join-Path $script:target 'Launcher') -Recurse
        Remove-Item -LiteralPath (Join-Path $script:target 'Start Old.cmd')
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        $result.Mode | Should -BeExactly 'Install'
        @(Get-ChildItem -LiteralPath (Join-Path $script:target 'Launcher') -Name | Sort-Object) | Should -BeExactly @('PortableVM.psm1', 'SHA256SUMS', 'Start-PortableVM.ps1', 'VERSION')
        Join-Path $script:target 'Start VM.cmd' | Should -Exist
        Join-Path $script:target 'Launcher.previous' | Should -Not -Exist
        Format-DeployReport -Result $result | Should -BeExactly @('deployed v0.0.0-test (Install).')
    }

    It 'replaces a Start VM.cmd from an earlier deploy, keeping it in Launcher.previous' {
        Move-Item -LiteralPath (Join-Path $script:target 'Start Old.cmd') -Destination (Join-Path $script:target 'Start VM.cmd')
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        $result.MovedCmdCount | Should -Be 1
        [IO.File]::ReadAllText((Join-Path $script:target 'Launcher.previous\Start VM.cmd')) | Should -BeLike '*Old-Launcher.ps1*'
        [IO.File]::ReadAllText((Join-Path $script:target 'Start VM.cmd')) | Should -BeLike '*Start-PortableVM.ps1*'
    }

    It 'refuses <Case>, changing nothing' -ForEach @(
        @{ Case = 'while a VM runs'; Setup = { Mock Get-DeployVmProcess { 'vmware-vmx.exe' } }; Extra = @{}; Message = 'A VM runs on this PC (vmware-vmx.exe). Shut the guest down first.' }
        @{ Case = 'without the stick''s settings'; Setup = { Remove-Item -LiteralPath (Join-Path $script:target 'LauncherData\settings.psd1') }; Extra = @{}; Message = 'The new launcher reads LauncherData\settings.psd1, which must pass its checks first, so nothing was changed. LauncherData\settings.psd1 is missing.*' }
        @{ Case = 'with settings that fail the checks'; Setup = { Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text).Replace("'Auto'", "'VBox'") }; Extra = @{}; Message = "*LauncherData\settings.psd1 has 1 problem:`n- Hypervisor: must be*" }
        @{ Case = 'on an install without the stick''s settings'; Setup = { Remove-Item -LiteralPath (Join-Path $script:target 'LauncherData'), (Join-Path $script:target 'Launcher') -Recurse }; Extra = @{}; Message = 'The new launcher reads LauncherData\settings.psd1*is missing*' }
        @{ Case = 'on an install with a launcher .cmd at the target'; Setup = { Remove-Item -LiteralPath (Join-Path $script:target 'Launcher') -Recurse }; Extra = @{}; Message = 'A launcher .cmd is at the target, but there is no Launcher folder to keep it in.*' }
        @{ Case = 'with Launcher.new left over'; Setup = { $null = New-Item -ItemType Directory -Path (Join-Path $script:target 'Launcher.new') }; Extra = @{}; Message = 'Launcher.new is left from an earlier deploy*' }
        @{ Case = 'with Start VM.cmd.new left over'; Setup = { Write-TestFile -Path (Join-Path $script:target 'Start VM.cmd.new') -Text 'rem x' }; Extra = @{}; Message = "'Start VM.cmd.new' is left from an earlier deploy*" }
        @{ Case = 'with LauncherData.new left over'; Setup = { $null = New-Item -ItemType Directory -Path (Join-Path $script:target 'LauncherData.new') }; Extra = @{}; Message = 'LauncherData.new is left from a migration whose staging did not finish*' }
        @{ Case = 'with a Launcher.previous that is not its own copy'; Setup = { $null = New-Item -ItemType Directory -Path (Join-Path $script:target 'Launcher.previous') }; Extra = @{}; Message = 'Launcher.previous is not a launcher copy that a deploy wrote and nothing changed since*so nothing was changed.*' }
        @{ Case = 'with a Start VM.cmd that does not start the launcher'; Setup = { Write-TestFile -Path (Join-Path $script:target 'Start VM.cmd') -Text 'rem mine' }; Extra = @{}; Message = "'Start VM.cmd' at the target does not start the launcher.*" }
        @{ Case = 'when Launcher holds a file named like the old .cmd'; Setup = { Write-TestFile -Path (Join-Path $script:target 'Launcher\Start Old.cmd') -Text 'rem x' }; Extra = @{}; Message = 'Launcher holds a file with the name of an old launcher .cmd*' }
        @{ Case = 'with schema 2 settings in Launcher'; Setup = { Write-TestFile -Path (Join-Path $script:target 'Launcher\settings.psd1') -Text (Get-TestSchema2Text) }; Extra = @{}; Message = 'Launcher\settings.psd1 holds schema 2 settings, but the launcher reads them from LauncherData\settings.psd1.*' }
        @{ Case = 'with -MigrateSettings on a migrated stick'; Setup = {}; Extra = @{ MigrateSettings = $true }
            Message = $(if ($onWindows) { 'The settings are in LauncherData already, so there is nothing to migrate.*' } else { 'A migration with -MigrateSettings runs on Windows only. Nothing was changed.' }) }
        @{ Case = 'with a name but no -MigrateSettings'; Setup = {}; Extra = @{ VmDisplayName = 'Test VM' }; Message = '-VmDisplayName and -GuestName go only with -MigrateSettings, which writes them into the new LauncherData\settings.psd1.*' }
    ) {
        & $Setup
        $before = Get-TestTree -Root $script:target
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target @Extra } | Should -Throw -ExpectedMessage $Message
        Get-TestTree -Root $script:target | Should -BeExactly $before
    }

    It 'refuses without a Launcher folder while Launcher.previous holds the one an interrupted swap replaced' {
        Rename-Item -LiteralPath (Join-Path $script:target 'Launcher') -NewName 'Launcher.previous'
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
            Should -Throw -ExpectedMessage 'The target has no Launcher folder, but Launcher.previous holds*Rename Launcher.previous back to Launcher*'
    }

    It 'leaves the launcher as it was when Launcher cannot be renamed, and says so' {
        Mock Rename-DeployItem { throw 'in use' } -ParameterFilter { $NewName -eq 'Launcher.previous' }
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
            Should -Throw -ExpectedMessage "Launcher could not be renamed, so the stick's launcher is unchanged.*Launcher.new and 'Start VM.cmd.new'*"
        Join-Path $script:target 'Launcher\Old-Launcher.ps1' | Should -Exist
        Join-Path $script:target 'Start Old.cmd' | Should -Exist
    }

    It 'puts Launcher back when Launcher.new cannot take its place' {
        # Pester 6 calls no real command when no filter matches, so the default mock renames.
        Mock Rename-DeployItem { Rename-Item -LiteralPath $Path -NewName $NewName }
        Mock Rename-DeployItem { throw 'held' } -ParameterFilter { $NewName -eq 'Launcher' -and $Path -like '*Launcher.new' }
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
            Should -Throw -ExpectedMessage 'Launcher.new could not take the place of Launcher, so Launcher is back as it was.*'
        Join-Path $script:target 'Launcher\Old-Launcher.ps1' | Should -Exist
        Join-Path $script:target 'Launcher.previous' | Should -Not -Exist
        Join-Path $script:target 'Start Old.cmd' | Should -Exist
    }

    It 'says how to recover when Launcher cannot be put back either' {
        Mock Rename-DeployItem { Rename-Item -LiteralPath $Path -NewName $NewName }
        Mock Rename-DeployItem { throw 'held' } -ParameterFilter { $NewName -eq 'Launcher' }
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
            Should -Throw -ExpectedMessage 'Launcher is missing: Launcher.previous holds the launcher that was in use.*Rename Launcher.previous back to Launcher*'
        Join-Path $script:target 'Launcher.previous\Old-Launcher.ps1' | Should -Exist
    }

    It 'names the cause but no path when a program holds a file in Launcher, and shows the message from Windows with -Verbose' -Tag 'WindowsOnly' {
        $script:failure = $null
        $held = [IO.File]::Open((Join-Path $script:target 'Launcher\Old-Launcher.ps1'), 'Open', 'Read', 'Read')
        try { $verbose = @(& { try { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -Verbose } catch { $script:failure = $_ } } 4>&1) }
        finally { $held.Dispose() }
        $script:failure.Exception.Message | Should -BeExactly ("Launcher could not be renamed, so the stick's launcher is unchanged. A window, console or program probably has " +
            "the Launcher folder or a file in it open: close it, remove Launcher.new and 'Start VM.cmd.new', then deploy again. Cause: access is denied (-Verbose shows the details).")
        # The message from Windows names the Launcher folder, in quotes of its language; the copies
        # that staging made name Launcher.new.
        $named = [regex]::Escape((Join-Path $script:target 'Launcher')) + '[^.\\]'
        @($verbose | Where-Object { $_ -is [Management.Automation.VerboseRecord] -and $_.Message -match $named }) | Should -Not -BeNullOrEmpty
        Join-Path $script:target 'Launcher\Old-Launcher.ps1' | Should -Exist
        Join-Path $script:target 'Start Old.cmd' | Should -Exist
    }

    It 'names the cause of settings it cannot open, and shows the message from Windows with -Verbose' {
        $script:failure = $null
        $settings = Join-Path $script:target 'LauncherData\settings.psd1'
        $held = [IO.File]::Open($settings, 'Open', 'Read', 'None')
        try { $verbose = @(& { try { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -Verbose } catch { $script:failure = $_ } } 4>&1) }
        finally { $held.Dispose() }
        $script:failure.Exception.Message | Should -BeExactly ('The new launcher reads LauncherData\settings.psd1, which must pass its checks first, so nothing was changed. ' +
            'LauncherData\settings.psd1 cannot be read: it is open in another program (-Verbose shows the details).')
        @($verbose | Where-Object { $_ -is [Management.Automation.VerboseRecord] -and $_.Message.IndexOf($settings, [StringComparison]::OrdinalIgnoreCase) -ge 0 }) |
            Should -Not -BeNullOrEmpty
    }

    # Windows PowerShell 5.1 reads a script without a byte order mark as ANSI, PowerShell 7 as
    # UTF-8, so some cases belong to one edition; DesktopOnly and CoreOnly let tests\run-checks.ps1
    # leave out the other edition's cases instead of skipping them.
    Context 'when the clone''s module cannot be loaded' {
        BeforeEach {
            # The load itself is the test here.
            Mock Import-DeployModule { & $script:importDeployModule -RepositoryPath $RepositoryPath }
        }

        BeforeAll {
            # The deploy names the cause but no path, and -Verbose shows PowerShell's own message.
            function Assert-ModuleLoadCase {
                param([string]$Cause, [bool]$Held, [bool]$Ansi, [scriptblock]$Failure, [scriptblock]$Bytes)
                if ($Ansi -and (Get-TestAnsiEncoding).CodePage -ne 1252) {
                    Set-ItResult -Skipped -Because 'the case needs Windows-1252 as the ANSI code page'
                    return
                }
                $module = Join-Path $script:clone 'src\PortableVM.psm1'
                $script:failure = $null
                $holder = $null
                if ($Bytes) { [IO.File]::WriteAllBytes($module, [byte[]](& $Bytes)) }
                if ($Held) { $holder = [IO.File]::Open($module, 'Open', 'Read', 'None') }
                if ($Failure) {
                    $script:loadFailure = & $Failure
                    Mock Import-Module { throw $script:loadFailure }
                }
                try {
                    # The message PowerShell gives for the same import, which -Verbose must show.
                    $expected = try { Import-Module -Name $module -Force -Global -ErrorAction Stop } catch { $_.Exception.Message }
                    $verbose = @(& { try { $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -Verbose } catch { $script:failure = $_ } } 4>&1)
                } finally {
                    if ($holder) { $holder.Dispose() }
                }
                $script:failure.Exception.Message | Should -BeExactly "The clone's src\PortableVM.psm1 cannot be loaded, so the settings cannot be checked$Cause (-Verbose shows the details)."
                $expected | Should -Not -BeNullOrEmpty
                @($verbose | Where-Object { $_ -is [Management.Automation.VerboseRecord] -and $_.Message -eq $expected }) | Should -Not -BeNullOrEmpty
            }
        }

        It 'names the cause but no path when the clone''s module <Case>, and shows the message with -Verbose' -ForEach @(
            @{ Case = 'does not parse'; Cause = '. Cause: it does not parse'; Held = $false; Ansi = $false; Failure = $null
                Bytes = { [Text.Encoding]::ASCII.GetBytes("function {`r`n") } }
            # With a byte order mark, PowerShell reads UTF-8, where a curly quote ends a string.
            @{ Case = 'does not parse as UTF-8 with a byte order mark'; Cause = '. Cause: it does not parse'; Held = $false; Ansi = $false; Failure = $null
                Bytes = { (New-Object System.Text.UTF8Encoding $true).GetPreamble() + (New-Object System.Text.UTF8Encoding $false).GetBytes("`$x = `"a $([char]0x201D) b`"`r`n") } }
            # Errors in the shape PowerShell gives, so that no test changes an ACL of the clone or the
            # execution policy, or sets off antivirus software.
            @{ Case = 'may not be read'; Cause = '. Cause: access is denied'; Held = $false; Ansi = $false; Bytes = $null
                Failure = { [Management.Automation.CommandNotFoundException]::new('X:\clone\src\PortableVM.psm1 may not be read.', [UnauthorizedAccessException]::new('Access is denied.')) } }
            @{ Case = 'is refused by the execution policy'; Cause = '. Cause: PowerShell''s execution policy blocks it'; Held = $false; Ansi = $false; Bytes = $null
                Failure = { [Management.Automation.PSSecurityException]::new('X:\clone\src\PortableVM.psm1 is not signed.', [UnauthorizedAccessException]::new('Access is denied.')) } }
            @{ Case = 'is refused by the execution policy and does not parse either'; Cause = '. Cause: PowerShell''s execution policy blocks it'; Held = $false; Ansi = $false
                Bytes = { [Text.Encoding]::ASCII.GetBytes("function {`r`n") }
                Failure = { [Management.Automation.PSSecurityException]::new('X:\clone\src\PortableVM.psm1 is not signed.', [UnauthorizedAccessException]::new('Access is denied.')) } }
            # A file that does not parse counts only when PowerShell reports a parse error.
            @{ Case = 'fails with another error and does not parse either'; Cause = ''; Held = $false; Ansi = $false
                Bytes = { [Text.Encoding]::ASCII.GetBytes("function {`r`n") }
                Failure = { [Management.Automation.CommandNotFoundException]::new('X:\clone\src\PortableVM.psm1 was not found.', [IO.FileNotFoundException]::new('Not found.')) } }
            @{ Case = 'fails with a parse error although it parses'; Cause = ''; Held = $false; Ansi = $false; Bytes = $null
                Failure = {
                    $extent = [Management.Automation.Language.Parser]::ParseInput('x', [ref]$null, [ref]$null).Extent
                    [Management.Automation.ParseException]::new([Management.Automation.Language.ParseError[]]@([Management.Automation.Language.ParseError]::new($extent, 'ContentBlocked', 'X:\clone\src\PortableVM.psm1 is blocked.')))
                } }
        ) {
            Assert-ModuleLoadCase -Cause $Cause -Held $Held -Ansi $Ansi -Failure $Failure -Bytes $Bytes
        }

        # Linux does not lock a file that a program holds open.
        It 'names the cause but no path when the clone''s module is open in another program, and shows the message with -Verbose' -Tag 'WindowsOnly' {
            Assert-ModuleLoadCase -Cause '. Cause: it is open in another program' -Held $true -Ansi $false -Failure $null -Bytes $null
        }

        It 'names the cause but no path when the clone''s module <Case>, and shows the message with -Verbose' -Tag 'DesktopOnly' -ForEach @(
            # Windows PowerShell 5.1 reads a script without a byte order mark as ANSI: there a dash in
            # UTF-8 ends a string early, and the curly quotes of Windows-1252 make one. PowerShell 7
            # reads it as UTF-8, so the same bytes give the opposite results there.
            @{ Case = 'does not parse as ANSI, although it parses as UTF-8'; Cause = '. Cause: it does not parse'; Held = $false; Ansi = $true; Failure = $null
                Bytes = { (New-Object System.Text.UTF8Encoding $false).GetBytes("`$dash = `"a $([char]0x2014) b`"`r`n") } }
            @{ Case = 'stops while it loads, although it does not parse as UTF-8'; Cause = ''; Held = $false; Ansi = $true; Failure = $null
                Bytes = { [byte[]]([Text.Encoding]::ASCII.GetBytes('$m = ') + 0x93 + [Text.Encoding]::ASCII.GetBytes('a (b') + 0x94 + [Text.Encoding]::ASCII.GetBytes("`r`nthrow 'stopped while it loads'`r`n")) } }
        ) {
            Assert-ModuleLoadCase -Cause $Cause -Held $Held -Ansi $Ansi -Failure $Failure -Bytes $Bytes
        }

        It 'names the cause but no path when the clone''s module <Case>, and shows the message with -Verbose' -Tag 'CoreOnly' -ForEach @(
            @{ Case = 'stops while it loads, although it does not parse as ANSI'; Cause = ''; Held = $false; Ansi = $false; Failure = $null
                Bytes = { (New-Object System.Text.UTF8Encoding $false).GetBytes("`$dash = `"a $([char]0x2014) b`"`r`nthrow 'stopped while it loads'`r`n") } }
            @{ Case = 'does not parse as UTF-8, although it parses as ANSI'; Cause = '. Cause: it does not parse'; Held = $false; Ansi = $false; Failure = $null
                Bytes = { [byte[]]([Text.Encoding]::ASCII.GetBytes('$m = ') + 0x93 + [Text.Encoding]::ASCII.GetBytes('a (b') + 0x94 + [Text.Encoding]::ASCII.GetBytes("`r`nthrow 'stopped while it loads'`r`n")) } }
        ) {
            Assert-ModuleLoadCase -Cause $Cause -Held $Held -Ansi $Ansi -Failure $Failure -Bytes $Bytes
        }
    }

    It 'only runs the checks under -WhatIf' {
        $before = Get-TestTree -Root $script:target
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -WhatIf
        $result.Applied | Should -BeFalse
        $result.Mode | Should -BeExactly 'Update'
        Get-TestTree -Root $script:target | Should -BeExactly $before
        Format-DeployReport -Result $result | Should -BeExactly @('would deploy v0.0.0-test (Update).', 'old launcher .cmd files to move into Launcher.previous: 1.', 'Launcher.previous would hold version unknown.')
        Mock Get-DeployVmProcess { 'VirtualBoxVM.exe' }
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -WhatIf } | Should -Throw -ExpectedMessage 'A VM runs on this PC*'
    }

    It 'finds only .cmd files that run a launcher script' {
        Write-TestFile -Path (Join-Path $script:target 'Start Slash.cmd') -Text 'start "" -File "%~dp0\Launcher\Old-Launcher.ps1"'
        Write-TestFile -Path (Join-Path $script:target 'Start Old.cmdx') -Text 'start "" -File "%~dp0Launcher\x.ps1"'
        @(Find-DeployLauncherCmd -Folder $script:target | ForEach-Object { $_.Name } | Sort-Object) | Should -BeExactly @('Start Old.cmd', 'Start Slash.cmd')
    }
}

Describe 'Deploy-PortableVM and Start VM.desktop' {
    BeforeEach {
        Initialize-TestClone
        $script:target = Join-Path $TestDrive 'target'
        Remove-Item -LiteralPath $script:target -Recurse -Force -ErrorAction SilentlyContinue
        Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text)
        Write-TestFile -Path (Join-Path $script:target 'Launcher\Old-Launcher.ps1') -Text "# old script`r`n"
        $script:desktop = Join-Path $script:target 'Start VM.desktop'
        $script:cloneDesktop = [IO.File]::ReadAllBytes((Join-Path $script:clone 'Start VM.desktop'))
        Mock Get-DeployVmProcess { @() }
        Mock Get-DeployVersion { 'v0.0.0-test' }
        Use-TestDeployModule

        # Return whether the target's Start VM.desktop holds the clone's bytes and, on Windows, is
        # marked hidden.
        function Test-TestDesktop {
            ([Convert]::ToBase64String([IO.File]::ReadAllBytes($script:desktop)) -ceq [Convert]::ToBase64String($script:cloneDesktop)) -and
            (-not $script:onWindows -or [IO.File]::GetAttributes($script:desktop).HasFlag([IO.FileAttributes]::Hidden))
        }
    }

    It 'writes it, hidden, beside Start VM.cmd when the stick has none' {
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        $result.Desktop | Should -BeExactly 'Write'
        Test-TestDesktop | Should -BeTrue
        Join-Path $script:target 'Start VM.cmd' | Should -Exist
        Join-Path $script:target 'Launcher.previous\Start VM.desktop' | Should -Not -Exist
        @(Format-DeployReport -Result $result)[-1] | Should -BeExactly "Start VM.desktop written at the stick's root$script:hiddenNote."
    }

    It 'writes it on an install too' {
        Remove-Item -LiteralPath (Join-Path $script:target 'Launcher') -Recurse
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        $result.Mode | Should -BeExactly 'Install'
        Test-TestDesktop | Should -BeTrue
        Format-DeployReport -Result $result | Should -BeExactly @('deployed v0.0.0-test (Install).', "Start VM.desktop written at the stick's root$script:hiddenNote.")
    }

    It 'replaces one that starts the launcher but differs from the clone''s' {
        [IO.File]::WriteAllText($script:desktop, "[Desktop Entry]`nExec=sh -c 'exec pwsh -File `"`${1%%/*}/Launcher/Start-PortableVM.ps1`"' sh %k`n# older`n")
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        $result.Desktop | Should -BeExactly 'Replace'
        Test-TestDesktop | Should -BeTrue
        @(Get-ChildItem -LiteralPath $script:target -Force -Name | Where-Object { $_ -like 'Start VM.desktop*' }) | Should -BeExactly @('Start VM.desktop')
        @(Format-DeployReport -Result $result)[-1] | Should -BeExactly "Start VM.desktop replaced with the clone's$script:hiddenNote."
    }

    It 'replaces an older one that an earlier deploy marked hidden' {
        [IO.File]::WriteAllText($script:desktop, "[Desktop Entry]`nExec=sh -c 'exec pwsh -File `"`${1%%/*}/Launcher/Start-PortableVM.ps1`"' sh %k`n# older`n")
        [IO.File]::SetAttributes($script:desktop, [IO.FileAttributes]::Hidden)
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        $result.Desktop | Should -BeExactly 'Replace'
        $result.DesktopOldStays | Should -BeFalse
        Test-TestDesktop | Should -BeTrue
        @(Get-ChildItem -LiteralPath $script:target -Force -Name | Where-Object { $_ -like 'Start VM.desktop*' }) | Should -BeExactly @('Start VM.desktop')
    }

    It 'says so when the old version of a replaced one stays beside it' {
        [IO.File]::WriteAllText($script:desktop, "[Desktop Entry]`nExec=sh -c 'exec pwsh -File `"`${1%%/*}/Launcher/Start-PortableVM.ps1`"' sh %k`n# older`n")
        # A program holds the old version longer than the safe write waits. The module stays as
        # loaded here, so that its mocks hold during the deploy.
        Import-Module (Join-Path $script:clone 'src\PortableVM.psm1') -Force -Global
        Mock -ModuleName PortableVM Sync-PvmFolder {}
        Mock Import-DeployModule {}
        Mock -ModuleName PortableVM Invoke-PvmSleep {}
        Mock -ModuleName PortableVM Remove-PvmWriteCopy { [IO.File]::Delete($Path) }
        Mock -ModuleName PortableVM Remove-PvmWriteCopy { throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020) } -ParameterFilter {
            $Path -like '*Start VM.desktop.pvm-old'
        }
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        $result.DesktopOldStays | Should -BeTrue
        Test-TestDesktop | Should -BeTrue
        @(Format-DeployReport -Result $result)[-2..-1] | Should -BeExactly @(
            "Start VM.desktop replaced with the clone's$script:hiddenNote."
            "the old version of Start VM.desktop stays beside it as 'Start VM.desktop.pvm-old'$(if ($script:onWindows) { ', a hidden file' }), since it could not be removed. Remove that file before the next deploy.")
    }

    It 'leaves the clone''s own file untouched, writing nothing to it' {
        Add-TestDesktop -Root $script:target
        $written = (Get-Item -LiteralPath $script:desktop -Force).LastWriteTimeUtc
        Start-Sleep -Milliseconds 50
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        $result.Desktop | Should -BeExactly 'None'
        Test-TestDesktop | Should -BeTrue
        (Get-Item -LiteralPath $script:desktop -Force).LastWriteTimeUtc | Should -Be $written
        @(Format-DeployReport -Result $result | Where-Object { $_ -like '*Start VM.desktop*' }) | Should -BeNullOrEmpty
    }

    # Linux sets no hidden mark, so there a file without it needs no step.
    It 'does only this step on the commit that Launcher holds, when the file is <Case>' -ForEach @(@(
            @{ Case = 'missing'; Setup = { Remove-Item -LiteralPath $script:desktop -Force }; Step = 'Write'; Line = "Start VM.desktop written at the stick's root, hidden on Windows." }
            @{ Case = 'not hidden'; Setup = { [IO.File]::SetAttributes($script:desktop, [IO.FileAttributes]::Normal) }; Step = 'Hide'; Line = "Start VM.desktop marked hidden on Windows; its content is the clone's." }
            @{ Case = 'changed'; Setup = { [IO.File]::SetAttributes($script:desktop, [IO.FileAttributes]::Normal); [IO.File]::AppendAllText($script:desktop, "# changed`n") }; Step = 'Replace'; Line = "Start VM.desktop replaced with the clone's, hidden on Windows." }
        ) | Where-Object { $onWindows -or $_.Case -ne 'not hidden' }) {
        $Line = $Line.Replace(', hidden on Windows', $script:hiddenNote)
        # An install first, so that Launcher.previous holds nothing a deploy did not write.
        Remove-Item -LiteralPath (Join-Path $script:target 'Launcher') -Recurse
        $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        & $Setup
        $launcher = Get-TestTree -Root (Join-Path $script:target 'Launcher')
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        $result.Mode | Should -BeExactly 'Desktop'
        $result.Desktop | Should -BeExactly $Step
        Test-TestDesktop | Should -BeTrue
        Get-TestTree -Root (Join-Path $script:target 'Launcher') | Should -BeExactly $launcher
        Join-Path $script:target 'Launcher.previous' | Should -Not -Exist
        Format-DeployReport -Result $result | Should -BeExactly @("Launcher already holds v0.0.0-test, file for file the clone's.", $Line)
    }

    It 'still refuses the commit that Launcher holds when the file is the clone''s, changing nothing' {
        Remove-Item -LiteralPath (Join-Path $script:target 'Launcher') -Recurse
        $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        $before = Get-TestTree -Root $script:target
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
            Should -Throw -ExpectedMessage 'Launcher already holds v0.0.0-test, file for file the commit this deploy would write, so nothing was changed*'
        Get-TestTree -Root $script:target | Should -BeExactly $before
    }

    It 'refuses <Case>, before it changes anything' -ForEach @(
        @{ Case = 'a Start VM.desktop that does not start the launcher'; Setup = { [IO.File]::WriteAllText($script:desktop, "[Desktop Entry]`nExec=firefox`n") }; Message = "'Start VM.desktop' at the target does not start the launcher. Move it away first." }
        @{ Case = 'a folder named Start VM.desktop'; Setup = { $null = New-Item -ItemType Directory -Path $script:desktop }; Message = "'Start VM.desktop' at the target is a folder, a link or read-only, so nothing was changed. Move it away first." }
        @{ Case = 'a read-only Start VM.desktop'; Setup = { Add-TestDesktop -Root $script:target; [IO.File]::SetAttributes($script:desktop, [IO.FileAttributes]'Hidden, ReadOnly') }; Message = "'Start VM.desktop' at the target is a folder, a link or read-only, so nothing was changed. Move it away first." }
        @{ Case = 'the new version of a write that did not finish'; Setup = { Write-TestFile -Path "$script:desktop.pvm-tmp" -Text 'x' }; Message = "'Start VM.desktop.pvm-tmp' is left from a write of 'Start VM.desktop' that did not finish, and nothing was changed. Remove it, then run the same command again: the deploy writes 'Start VM.desktop' from the clone." }
        @{ Case = 'the old version of a write that did not finish'; Setup = { Write-TestFile -Path "$script:desktop.pvm-old" -Text 'x' }; Message = "'Start VM.desktop.pvm-old' is left from a write of 'Start VM.desktop' that did not finish, and nothing was changed.*" }
    ) {
        & $Setup
        $before = Get-TestTree -Root $script:target
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } | Should -Throw -ExpectedMessage $Message
        Get-TestTree -Root $script:target | Should -BeExactly $before
        if (Test-Path -LiteralPath $script:desktop -PathType Leaf) { [IO.File]::SetAttributes($script:desktop, [IO.FileAttributes]::Normal) }
    }

    It 'refuses a clone without Start VM.desktop' {
        Remove-Item -LiteralPath (Join-Path $script:clone 'Start VM.desktop')
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } | Should -Throw -ExpectedMessage 'The clone has no Start VM.desktop.'
    }

    It 'only plans it under -WhatIf' {
        $before = Get-TestTree -Root $script:target
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -WhatIf
        Get-TestTree -Root $script:target | Should -BeExactly $before
        @(Format-DeployReport -Result $result)[-1] | Should -BeExactly "Start VM.desktop would be written at the stick's root$script:hiddenNote."
    }

    It 'says that the launcher is in place when the file cannot be written' {
        Mock Write-DeployDesktopFile { throw [UnauthorizedAccessException]::new('denied') }
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
            Should -Throw -ExpectedMessage "The launcher v0.0.0-test is in place, but 'Start VM.desktop', which starts it on Linux, could not be written$(if ($script:onWindows) { ' or marked hidden' }). Run the same command again, or copy the clone's 'Start VM.desktop' to the stick's root by hand.*"
        Join-Path $script:target 'Launcher.previous\Old-Launcher.ps1' | Should -Exist
        Join-Path $script:target 'Launcher\VERSION' | Should -Exist
    }
}

Describe 'Deploy-PortableVM keeps one previous launcher' {
    BeforeAll {
        # Write the folder $Path as a deploy of version $Version leaves it, with the clone's .cmd
        # unless -NoCmd is given.
        function Initialize-TestOwnCopy {
            param([string]$Path, [string]$Version, [switch]$NoCmd)
            $null = New-Item -ItemType Directory -Path $Path -Force
            $lines = foreach ($name in 'Start-PortableVM.ps1', 'PortableVM.psm1') {
                $file = Join-Path $Path $name
                [IO.File]::WriteAllText($file, "# $name of $Version`r`n", $script:utf8)
                '{0}  {1}' -f (Get-DeployHash -Path $file), $name
            }
            [IO.File]::WriteAllText((Join-Path $Path 'SHA256SUMS'), (($lines -join "`n") + "`n"), [Text.Encoding]::ASCII)
            [IO.File]::WriteAllText((Join-Path $Path 'VERSION'), "$Version`n", [Text.Encoding]::ASCII)
            if (-not $NoCmd) { [IO.File]::Copy((Join-Path $script:clone 'Start VM.cmd'), (Join-Path $Path 'Start VM.cmd')) }
        }

        # Return the sorted names directly in the target folder.
        function Get-TestTargetName {
            @(Get-ChildItem -LiteralPath $script:target -Force -Name | Sort-Object)
        }

        # Return the text of the VERSION file in the target's folder $Name, without its line end.
        function Get-TestVersion {
            param([string]$Name)
            [IO.File]::ReadAllText((Join-Path (Join-Path $script:target $Name) 'VERSION')).TrimEnd("`n")
        }

        # Point a junction at $Path to the folder $To, and remember it so it is removed after the
        # test without touching what it points at.
        # On Linux, which has no junctions, a symbolic link: .NET marks both as reparse points.
        function Add-TestJunction {
            param([string]$Path, [string]$To)
            $type = if ($script:onWindows) { 'Junction' } else { 'SymbolicLink' }
            $null = New-Item -ItemType $type -Path $Path -Target $To
            $script:junctions += $Path
        }
    }

    BeforeEach {
        Initialize-TestClone
        $script:junctions = @()
        $script:target = Join-Path $TestDrive 'target'
        Remove-Item -LiteralPath $script:target -Recurse -Force -ErrorAction SilentlyContinue
        Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text)
        Write-TestFile -Path (Join-Path $script:target 'VMware\Test VM.vmx') -Text "displayName = `"Test VM`"`r`n"
        Initialize-TestOwnCopy -Path (Join-Path $script:target 'Launcher') -Version 'v1' -NoCmd
        Initialize-TestOwnCopy -Path (Join-Path $script:target 'Launcher.previous') -Version 'v0'
        [IO.File]::Copy((Join-Path $script:clone 'Start VM.cmd'), (Join-Path $script:target 'Start VM.cmd'))
        Add-TestDesktop -Root $script:target
        $script:previous = Join-Path $script:target 'Launcher.previous'
        $script:removal = Join-Path $script:target 'Launcher.previous.remove'
        Mock Get-DeployVmProcess { @() }
        Mock Get-DeployVersion { 'v2' }
        Use-TestDeployModule
    }

    AfterEach {
        foreach ($junction in $script:junctions) {
            # On Linux a link whose target is gone is no folder to .NET.
            if (Test-DeployEntry -Path $junction) { if ($script:onWindows) { [IO.Directory]::Delete($junction) } else { [IO.File]::Delete($junction) } }
        }
    }

    It 'replaces the copy two versions old, and reports what it holds and what it removed' {
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        Get-TestTargetName | Should -BeExactly @('Launcher', 'Launcher.previous', 'LauncherData', 'Start VM.cmd', 'Start VM.desktop', 'VMware')
        Get-TestVersion -Name 'Launcher' | Should -BeExactly 'v2'
        Get-TestVersion -Name 'Launcher.previous' | Should -BeExactly 'v1'
        Format-DeployReport -Result $result | Should -BeExactly @(
            'deployed v2 (Update).'
            'old launcher .cmd files moved into Launcher.previous: 1.'
            'Launcher.previous holds version v1.'
            'removed the older launcher copy, version v0.'
        )
    }

    It 'needs no hand step for two deploys in a row' {
        $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        Mock Get-DeployVersion { 'v3' }
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        $result.Applied | Should -BeTrue
        Get-TestTargetName | Should -BeExactly @('Launcher', 'Launcher.previous', 'LauncherData', 'Start VM.cmd', 'Start VM.desktop', 'VMware')
        Get-TestVersion -Name 'Launcher' | Should -BeExactly 'v3'
        Get-TestVersion -Name 'Launcher.previous' | Should -BeExactly 'v2'
    }

    It 'leaves LauncherData, the VM files, hand-named launcher folders and other folders byte for byte' {
        Initialize-TestOwnCopy -Path (Join-Path $script:target 'Launcher.before-abc') -Version 'v-1'
        Write-TestFile -Path (Join-Path $script:target 'Other\file.txt') -Text 'mine'
        $names = 'LauncherData', 'VMware', 'Launcher.before-abc', 'Other'
        $before = @($names | ForEach-Object { Get-TestTree -Root (Join-Path $script:target $_) })
        $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        @($names | ForEach-Object { Get-TestTree -Root (Join-Path $script:target $_) }) | Should -BeExactly $before
    }

    It 'stops before any change when Launcher.previous <Case>' -ForEach @(
        @{ Case = 'holds an extra file'; Damage = { Write-TestFile -Path (Join-Path $script:previous 'notes.txt') -Text 'x' } }
        @{ Case = 'holds a hidden extra file'; Damage = { $f = Join-Path $script:previous 'desktop.ini'; Write-TestFile -Path $f -Text 'x'; [IO.File]::SetAttributes($f, 'Hidden') } }
        @{ Case = 'holds a subfolder'; Damage = { $null = New-Item -ItemType Directory -Path (Join-Path $script:previous 'sub') } }
        @{ Case = 'holds an empty subfolder named like a code file'; Damage = { $f = Join-Path $script:previous 'PortableVM.psm1'; [IO.File]::Delete($f); $null = New-Item -ItemType Directory -Path $f } }
        @{ Case = 'holds a changed code file'; Damage = { [IO.File]::AppendAllText((Join-Path $script:previous 'PortableVM.psm1'), '# changed') } }
        @{ Case = 'lacks a code file'; Damage = { [IO.File]::Delete((Join-Path $script:previous 'PortableVM.psm1')) } }
        @{ Case = 'lacks SHA256SUMS'; Damage = { [IO.File]::Delete((Join-Path $script:previous 'SHA256SUMS')) } }
        @{ Case = 'lacks VERSION'; Damage = { [IO.File]::Delete((Join-Path $script:previous 'VERSION')) } }
        @{ Case = 'has a changed SHA256SUMS'; Damage = { $f = Join-Path $script:previous 'SHA256SUMS'; $t = [IO.File]::ReadAllText($f); [IO.File]::WriteAllText($f, $(if ($t[0] -eq 'a') { 'b' } else { 'a' }) + $t.Substring(1)) } }
        @{ Case = 'has SHA256SUMS with CRLF'; Damage = { $f = Join-Path $script:previous 'SHA256SUMS'; [IO.File]::WriteAllText($f, [IO.File]::ReadAllText($f).Replace("`n", "`r`n")) } }
        @{ Case = 'has SHA256SUMS that names a path outside it'; Damage = { $f = Join-Path $script:previous 'SHA256SUMS'; [IO.File]::WriteAllText($f, [IO.File]::ReadAllText($f).Replace('  PortableVM.psm1', '  ..\PortableVM.psm1')) } }
        @{ Case = 'has SHA256SUMS that names a file twice'; Damage = { $f = Join-Path $script:previous 'SHA256SUMS'; $t = [IO.File]::ReadAllText($f); [IO.File]::WriteAllText($f, $t + $t) } }
        @{ Case = 'has an empty SHA256SUMS'; Damage = { [IO.File]::WriteAllText((Join-Path $script:previous 'SHA256SUMS'), '') } }
        @{ Case = 'has a VERSION of two lines'; Damage = { [IO.File]::WriteAllText((Join-Path $script:previous 'VERSION'), "v0`nv1`n") } }
        @{ Case = 'has a VERSION with CRLF'; Damage = { [IO.File]::WriteAllText((Join-Path $script:previous 'VERSION'), "v0`r`n") } }
        @{ Case = 'has a VERSION without a line end'; Damage = { [IO.File]::WriteAllText((Join-Path $script:previous 'VERSION'), 'v0') } }
        @{ Case = 'has a VERSION with a space'; Damage = { [IO.File]::WriteAllText((Join-Path $script:previous 'VERSION'), "v 0`n") } }
        @{ Case = 'holds a changed Start VM.cmd'; Damage = { [IO.File]::AppendAllText((Join-Path $script:previous 'Start VM.cmd'), 'rem changed') } }
        @{ Case = 'holds an old settings.psd1'; Damage = { Write-TestFile -Path (Join-Path $script:previous 'settings.psd1') -Text (Get-TestSettingsText) } }
        @{ Case = 'holds a read-only file'; Damage = { [IO.File]::SetAttributes((Join-Path $script:previous 'VERSION'), 'ReadOnly') } }
        @{ Case = 'is itself read-only'; Damage = { [IO.File]::SetAttributes($script:previous, 'Directory, ReadOnly') } }
        @{ Case = 'holds a junction'; Damage = { Add-TestJunction -Path (Join-Path $script:previous 'link') -To (Join-Path $script:target 'VMware') } }
        @{ Case = 'is a junction to a copy'; Damage = {
                $real = Join-Path $script:target 'real'
                [IO.Directory]::Move($script:previous, $real)
                Add-TestJunction -Path $script:previous -To $real
            } }
        @{ Case = 'is a file'; Damage = { [IO.Directory]::Delete($script:previous, $true); Write-TestFile -Path $script:previous -Text 'x' } }
    ) {
        & $Damage
        $before = Get-TestTree -Root $script:target
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
            Should -Throw -ExpectedMessage 'Launcher.previous is not a launcher copy that a deploy wrote and nothing changed since*so nothing was changed.*'
        Get-TestTree -Root $script:target | Should -BeExactly $before
        # A read-only folder cannot be emptied by the next test's clean-up.
        if (Test-Path -LiteralPath $script:previous -PathType Container) { [IO.File]::SetAttributes($script:previous, 'Directory') }
    }

    It 'stops at a copy whose file another program holds, since it cannot be checked' {
        $before = Get-TestTree -Root $script:target
        $held = [IO.File]::Open((Join-Path $script:previous 'PortableVM.psm1'), 'Open', 'Read', 'None')
        try {
            { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
                Should -Throw -ExpectedMessage 'Launcher.previous is not a launcher copy that a deploy wrote and nothing changed since (it cannot be read)*'
        } finally { $held.Dispose() }
        Get-TestTree -Root $script:target | Should -BeExactly $before
    }

    It 'keeps the good copy and stops before any change when Launcher <Case>' -ForEach @(
        @{ Case = 'holds a changed code file'; Damage = { [IO.File]::AppendAllText((Join-Path $script:target 'Launcher\PortableVM.psm1'), '# changed') } }
        @{ Case = 'holds an extra file'; Damage = { Write-TestFile -Path (Join-Path $script:target 'Launcher\notes.txt') -Text 'x' } }
        @{ Case = 'lacks its VERSION'; Damage = { [IO.File]::Delete((Join-Path $script:target 'Launcher\VERSION')) } }
    ) {
        & $Damage
        $before = Get-TestTree -Root $script:target
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
            Should -Throw -ExpectedMessage 'Launcher is not a launcher copy that a deploy wrote and nothing changed since (*), so replacing it would cost the copy in Launcher.previous, and nothing was changed. Rename Launcher.previous to keep it, then deploy again. The changed Launcher then becomes Launcher.previous, which the next deploy refuses until it is moved away.'
        Get-TestTree -Root $script:target | Should -BeExactly $before
    }

    It 'replaces a damaged Launcher once Launcher.previous has another name, which it leaves alone' {
        [IO.File]::AppendAllText((Join-Path $script:target 'Launcher\PortableVM.psm1'), '# changed')
        $kept = Join-Path $script:target 'Launcher.kept'
        [IO.Directory]::Move($script:previous, $kept)
        $before = Get-TestTree -Root $kept
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        $result.Applied | Should -BeTrue
        Get-TestVersion -Name 'Launcher' | Should -BeExactly 'v2'
        Get-TestTree -Root $kept | Should -BeExactly $before
    }

    It 'keeps the good copy when a deploy that failed its last check is run again' {
        [IO.Directory]::Delete($script:previous, $true)
        Mock Test-DeployStagedCode { $false }
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } | Should -Throw -ExpectedMessage 'The new launcher in Launcher does not match the clone*'
        [IO.File]::AppendAllText((Join-Path $script:target 'Launcher\PortableVM.psm1'), '# damaged')
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } | Should -Throw -ExpectedMessage 'Launcher is not a launcher copy*'
        Get-TestVersion -Name 'Launcher.previous' | Should -BeExactly 'v1'
    }

    It 'sees a junction whose target is gone as something at that name, and not as a copy' {
        $gone = Join-Path $script:target 'gone'
        $null = New-Item -ItemType Directory -Path $gone
        $link = Join-Path $script:target 'dangling'
        Add-TestJunction -Path $link -To $gone
        [IO.Directory]::Delete($gone)
        Test-DeployEntry -Path $link | Should -BeTrue
        Test-DeployEntry -Path (Join-Path $script:target 'nothing') | Should -BeFalse
        (Get-DeployOwnCopy -Folder $link -CmdSource (Join-Path $script:clone 'Start VM.cmd')).Problem | Should -Not -BeNullOrEmpty
    }

    It 'reads its own copy with its version and the files it may delete' {
        $copy = Get-DeployOwnCopy -Folder $script:previous -CmdSource (Join-Path $script:clone 'Start VM.cmd')
        $copy.Problem | Should -BeNullOrEmpty
        $copy.Version | Should -BeExactly 'v0'
        @($copy.Files | Sort-Object) | Should -BeExactly @('PortableVM.psm1', 'SHA256SUMS', 'Start VM.cmd', 'Start-PortableVM.ps1', 'VERSION')
    }

    It 'accepts a copy without a .cmd' {
        [IO.File]::Delete((Join-Path $script:previous 'Start VM.cmd'))
        (Get-DeployOwnCopy -Folder $script:previous -CmdSource (Join-Path $script:clone 'Start VM.cmd')).Problem | Should -BeNullOrEmpty
    }

    It 'lets a file that appears after the check survive with its folder' {
        [IO.Directory]::Move($script:previous, $script:removal)
        $copy = Get-DeployOwnCopy -Folder $script:removal -CmdSource (Join-Path $script:clone 'Start VM.cmd')
        Write-TestFile -Path (Join-Path $script:removal 'late.txt') -Text 'late'
        { Remove-DeployOwnCopy -Folder $script:removal -Files $copy.Files } | Should -Throw
        @(Get-ChildItem -LiteralPath $script:removal -Force -Name) | Should -BeExactly @('late.txt')
    }

    It 'deletes only a folder of the fixed name' {
        $copy = Get-DeployOwnCopy -Folder $script:previous -CmdSource (Join-Path $script:clone 'Start VM.cmd')
        $before = Get-TestTree -Root $script:previous
        { Remove-DeployOwnCopy -Folder $script:previous -Files $copy.Files } | Should -Throw -ExpectedMessage '*only*Launcher.previous.remove*'
        Get-TestTree -Root $script:previous | Should -BeExactly $before
    }

    It 'keeps the older copy and says so when a file appears in it before the last check' {
        # The check of the new launcher is the last step before the older copy's own check. The
        # same function first compares Launcher with the clone, before the older copy moves.
        Mock Test-DeployStagedCode {
            if (-not (Test-Path -LiteralPath $script:removal)) { return $false }
            Write-TestFile -Path (Join-Path $script:removal 'late.txt') -Text 'late'
            $true
        }
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        $result.Applied | Should -BeTrue
        Join-Path $script:removal 'late.txt' | Should -Exist
        Join-Path $script:removal 'VERSION' | Should -Exist
        $lines = @(Format-DeployReport -Result $result)
        $lines | Should -Not -Contain 'removed the older launcher copy, version v0.'
        $lines[-1] | Should -BeLike 'the older launcher copy stays in Launcher.previous.remove: *Check what it holds, then move it away before the next deploy.'
    }

    It 'deletes nothing when the new launcher fails its last check' {
        Mock Test-DeployStagedCode { $false }
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
            Should -Throw -ExpectedMessage 'The new launcher in Launcher does not match the clone*nothing was deleted*Launcher.previous.remove back to Launcher.previous*'
        Get-TestVersion -Name 'Launcher.previous.remove' | Should -BeExactly 'v0'
        Get-TestVersion -Name 'Launcher.previous' | Should -BeExactly 'v1'
        Get-TestVersion -Name 'Launcher' | Should -BeExactly 'v2'
    }

    It 'deletes nothing when the last check of the new launcher cannot read it' {
        Mock Test-DeployStagedCode { throw 'held' }
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
            Should -Throw -ExpectedMessage 'The new launcher in Launcher does not match the clone*nothing was deleted*'
        Get-TestVersion -Name 'Launcher.previous.remove' | Should -BeExactly 'v0'
    }

    It 'deletes nothing when the .cmd in place differs from the clone at the last check' {
        Mock Rename-DeployItem {
            [IO.Directory]::Move($Path, (Join-Path (Split-Path $Path) $NewName))
            if ($NewName -eq 'Start VM.cmd') { [IO.File]::AppendAllText((Join-Path (Split-Path $Path) $NewName), 'rem changed') }
        }
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
            Should -Throw -ExpectedMessage 'The new launcher in Launcher does not match the clone*nothing was deleted*'
        Get-TestVersion -Name 'Launcher.previous.remove' | Should -BeExactly 'v0'
    }

    It 'puts everything back when the rename to <NewName> of <From> fails' -ForEach @(
        @{ From = 'Launcher.previous'; NewName = 'Launcher.previous.remove'; Message = "Launcher.previous could not be renamed, so the stick's launcher is unchanged.*" }
        @{ From = 'Launcher'; NewName = 'Launcher.previous'; Message = "Launcher could not be renamed, so the stick's launcher is unchanged.*" }
        @{ From = 'Launcher.new'; NewName = 'Launcher'; Message = 'Launcher.new could not take the place of Launcher, so Launcher is back as it was.*' }
    ) {
        $script:failFrom = $From
        $script:failName = $NewName
        Mock Rename-DeployItem {
            if ((Split-Path $Path -Leaf) -eq $script:failFrom -and $NewName -eq $script:failName) { throw 'held' }
            [IO.Directory]::Move($Path, (Join-Path (Split-Path $Path) $NewName))
        }
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } | Should -Throw -ExpectedMessage $Message
        Get-TestVersion -Name 'Launcher' | Should -BeExactly 'v1'
        Get-TestVersion -Name 'Launcher.previous' | Should -BeExactly 'v0'
        $script:removal | Should -Not -Exist
        Join-Path $script:target 'Start VM.cmd' | Should -Exist
    }

    It 'names the exact renames when <Case>' -ForEach @(
        @{ Case = 'Launcher.previous.remove cannot go back after Launcher stayed'; Fail = @('Launcher>Launcher.previous', 'Launcher.previous.remove>Launcher.previous')
            Message = '*Rename Launcher.previous.remove back to Launcher.previous*Launcher.new and ''Start VM.cmd.new''*'; Left = @('Launcher', 'Launcher.new', 'Launcher.previous.remove') }
        @{ Case = 'Launcher cannot be put back'; Fail = @('Launcher.new>Launcher', 'Launcher.previous>Launcher')
            Message = 'Launcher is missing: Launcher.previous holds the launcher that was in use. Rename Launcher.previous back to Launcher, then Launcher.previous.remove back to Launcher.previous*'; Left = @('Launcher.new', 'Launcher.previous', 'Launcher.previous.remove') }
        @{ Case = 'Launcher went back but the older copy cannot'; Fail = @('Launcher.new>Launcher', 'Launcher.previous.remove>Launcher.previous')
            Message = 'Launcher is back as it was, but Launcher.previous.remove could not be renamed back. Rename Launcher.previous.remove back to Launcher.previous*'; Left = @('Launcher', 'Launcher.new', 'Launcher.previous.remove') }
    ) {
        $script:failRenames = $Fail
        Mock Rename-DeployItem {
            if ($script:failRenames -contains "$(Split-Path $Path -Leaf)>$NewName") { throw 'held' }
            [IO.Directory]::Move($Path, (Join-Path (Split-Path $Path) $NewName))
        }
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } | Should -Throw -ExpectedMessage $Message
        @(Get-TestTargetName | Where-Object { $_ -like 'Launcher*' -and $_ -ne 'LauncherData' }) | Should -BeExactly $Left
    }

    It 'keeps the older copy and names the steps when the .cmd cannot be put in place' {
        Mock Move-Item { throw 'held' }
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
            Should -Throw -ExpectedMessage "The new launcher is in Launcher, but its .cmd is not in place yet.*The next deploy then removes Launcher.previous.remove.*"
        Get-TestVersion -Name 'Launcher.previous.remove' | Should -BeExactly 'v0'
    }

    Context 'after a deploy that was cut off' {
        It 'stops and names the renames, with <Case>' -ForEach @(
            @{ Case = 'the older copy renamed'; Step = {
                    [IO.Directory]::Move($script:previous, $script:removal)
                    Initialize-TestOwnCopy -Path (Join-Path $script:target 'Launcher.new') -Version 'v2' -NoCmd
                    [IO.File]::Copy((Join-Path $script:clone 'Start VM.cmd'), (Join-Path $script:target 'Start VM.cmd.new'))
                }; Message = 'Launcher.previous.remove is left from a deploy that stopped, and Launcher.previous is missing. Rename Launcher.previous.remove back to Launcher.previous, remove Launcher.new and ''Start VM.cmd.new'' if they are there, then deploy again.' }
            @{ Case = 'Launcher renamed too'; Step = {
                    [IO.Directory]::Move($script:previous, $script:removal)
                    [IO.Directory]::Move((Join-Path $script:target 'Launcher'), $script:previous)
                    Initialize-TestOwnCopy -Path (Join-Path $script:target 'Launcher.new') -Version 'v2' -NoCmd
                    [IO.File]::Copy((Join-Path $script:clone 'Start VM.cmd'), (Join-Path $script:target 'Start VM.cmd.new'))
                }; Message = 'The target has no Launcher folder, but Launcher.previous holds the launcher that a deploy that stopped replaced. Rename Launcher.previous back to Launcher, then Launcher.previous.remove back to Launcher.previous, remove Launcher.new and ''Start VM.cmd.new'' if they are there, then deploy again.' }
            @{ Case = 'only the older copy left'; Step = {
                    [IO.Directory]::Move($script:previous, $script:removal)
                    [IO.Directory]::Delete((Join-Path $script:target 'Launcher'), $true)
                }; Message = 'The target has no Launcher or Launcher.previous folder, but Launcher.previous.remove holds an older launcher. Rename Launcher.previous.remove to Launcher, remove Launcher.new and ''Start VM.cmd.new'' if they are there, then deploy again.' }
            @{ Case = 'the new launcher in place but not its .cmd'; Step = {
                    [IO.Directory]::Move($script:previous, $script:removal)
                    [IO.Directory]::Move((Join-Path $script:target 'Launcher'), $script:previous)
                    Initialize-TestOwnCopy -Path (Join-Path $script:target 'Launcher') -Version 'v2' -NoCmd
                    [IO.File]::Copy((Join-Path $script:clone 'Start VM.cmd'), (Join-Path $script:target 'Start VM.cmd.new'))
                }; Message = "The new launcher is in Launcher, but its .cmd is not in place yet. Move the old launcher .cmd files at the stick's root into Launcher.previous, then rename 'Start VM.cmd.new' to 'Start VM.cmd', then deploy again." }
        ) {
            & $Step
            $before = Get-TestTree -Root $script:target
            { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } | Should -Throw -ExpectedMessage $Message
            Get-TestTree -Root $script:target | Should -BeExactly $before
        }

        It 'finishes the removal that was left, then deploys' {
            [IO.Directory]::Move($script:previous, $script:removal)
            [IO.Directory]::Move((Join-Path $script:target 'Launcher'), $script:previous)
            Initialize-TestOwnCopy -Path (Join-Path $script:target 'Launcher') -Version 'v1b' -NoCmd
            [IO.File]::Copy((Join-Path $script:target 'Start VM.cmd'), (Join-Path $script:previous 'Start VM.cmd'))
            $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
            Get-TestTargetName | Should -BeExactly @('Launcher', 'Launcher.previous', 'LauncherData', 'Start VM.cmd', 'Start VM.desktop', 'VMware')
            Get-TestVersion -Name 'Launcher' | Should -BeExactly 'v2'
            Get-TestVersion -Name 'Launcher.previous' | Should -BeExactly 'v1b'
            $lines = @(Format-DeployReport -Result $result)
            $lines | Should -Contain 'removed the older launcher copy, version v0.'
            $lines | Should -Contain 'removed the older launcher copy, version v1.'
        }

        It 'stops at a removal cut off half way and asks to remove the rest by hand' {
            [IO.Directory]::Move($script:previous, $script:removal)
            [IO.Directory]::Move((Join-Path $script:target 'Launcher'), $script:previous)
            Initialize-TestOwnCopy -Path (Join-Path $script:target 'Launcher') -Version 'v2' -NoCmd
            [IO.File]::Delete((Join-Path $script:removal 'PortableVM.psm1'))
            $before = Get-TestTree -Root $script:target
            { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
                Should -Throw -ExpectedMessage 'Launcher.previous.remove is not a launcher copy that a deploy wrote and nothing changed since*Check what it holds, remove it or move it away, then deploy again.'
            Get-TestTree -Root $script:target | Should -BeExactly $before
        }

        It 'finishes no removal while the launcher in use is not unchanged' {
            [IO.Directory]::Move($script:previous, $script:removal)
            [IO.Directory]::Move((Join-Path $script:target 'Launcher'), $script:previous)
            Initialize-TestOwnCopy -Path (Join-Path $script:target 'Launcher') -Version 'v2' -NoCmd
            [IO.File]::AppendAllText((Join-Path $script:target 'Launcher\PortableVM.psm1'), '# changed')
            $before = Get-TestTree -Root $script:target
            { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
                Should -Throw -ExpectedMessage 'Launcher does not match its SHA256SUMS*Launcher.previous.remove*'
            Get-TestTree -Root $script:target | Should -BeExactly $before
        }

        It 'stops with the staged files named when the left removal fails, and keeps the launcher' {
            [IO.Directory]::Move($script:previous, $script:removal)
            [IO.Directory]::Move((Join-Path $script:target 'Launcher'), $script:previous)
            Initialize-TestOwnCopy -Path (Join-Path $script:target 'Launcher') -Version 'v1b' -NoCmd
            Mock Remove-DeployOwnCopy { throw 'held' }
            { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
                Should -Throw -ExpectedMessage "Launcher.previous.remove could not be removed, so nothing the launcher uses was changed. Remove Launcher.new and 'Start VM.cmd.new', move Launcher.previous.remove away, then deploy again.*"
            Get-TestVersion -Name 'Launcher' | Should -BeExactly 'v1b'
            Get-TestVersion -Name 'Launcher.previous.remove' | Should -BeExactly 'v0'
        }

        It 'says under -WhatIf that it would remove both, and changes nothing' {
            [IO.Directory]::Move($script:previous, $script:removal)
            [IO.Directory]::Move((Join-Path $script:target 'Launcher'), $script:previous)
            Initialize-TestOwnCopy -Path (Join-Path $script:target 'Launcher') -Version 'v1b' -NoCmd
            $before = Get-TestTree -Root $script:target
            $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -WhatIf
            Get-TestTree -Root $script:target | Should -BeExactly $before
            $lines = @(Format-DeployReport -Result $result)
            $lines | Should -Contain 'would remove the older launcher copy, version v0.'
            $lines | Should -Contain 'would remove the older launcher copy, version v1.'
        }
    }

    It 'changes nothing under -WhatIf and says what it would remove' {
        $before = Get-TestTree -Root $script:target
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -WhatIf
        $result.Applied | Should -BeFalse
        Get-TestTree -Root $script:target | Should -BeExactly $before
        Format-DeployReport -Result $result | Should -BeExactly @(
            'would deploy v2 (Update).'
            'old launcher .cmd files to move into Launcher.previous: 1.'
            'Launcher.previous would hold version v1.'
            'would remove the older launcher copy, version v0.'
        )
    }

    Context 'a repeated deploy of the commit that Launcher holds' {
        It 'stops and keeps the earlier version as Launcher.previous' {
            $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
            { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
                Should -Throw -ExpectedMessage 'Launcher already holds v2, file for file the commit this deploy would write, so nothing was changed and Launcher.previous keeps version v1.*'
            Get-TestVersion -Name 'Launcher.previous' | Should -BeExactly 'v1'
            Get-TestVersion -Name 'Launcher' | Should -BeExactly 'v2'
        }

        It 'leaves the whole scratch stick byte for byte as it was' {
            $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
            $before = Get-TestTree -Root $script:target
            { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } | Should -Throw -ExpectedMessage 'Launcher already holds v2*'
            Get-TestTree -Root $script:target | Should -BeExactly $before
        }

        It 'stops also without a Launcher.previous, and says that nothing needs writing again' {
            $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
            [IO.Directory]::Delete($script:previous, $true)
            $before = Get-TestTree -Root $script:target
            { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
                Should -Throw -ExpectedMessage 'Launcher already holds v2, file for file the commit this deploy would write, so nothing was changed. There is nothing to write again: a Launcher that differs from the clone in any file is replaced as usual.'
            Get-TestTree -Root $script:target | Should -BeExactly $before
        }

        It 'names the root .cmd when it is the one file that differs' {
            $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
            [IO.File]::AppendAllText((Join-Path $script:target 'Start VM.cmd'), "rem changed`r`n")
            $before = Get-TestTree -Root $script:target
            { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
                Should -Throw -ExpectedMessage "Launcher already holds v2, file for file the commit this deploy would write, so nothing was changed and Launcher.previous keeps version v1. Only 'Start VM.cmd' at the stick's root differs from the clone's: copy the clone's 'Start VM.cmd' there by hand."
            Get-TestTree -Root $script:target | Should -BeExactly $before
        }

        It 'keeps a removal left over while the root .cmd differs from the clone' {
            $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
            Initialize-TestOwnCopy -Path $script:removal -Version 'v0'
            [IO.File]::AppendAllText((Join-Path $script:target 'Start VM.cmd'), "rem changed`r`n")
            $before = Get-TestTree -Root $script:target
            { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
                Should -Throw -ExpectedMessage "Launcher already holds v2, but 'Start VM.cmd' at the stick's root differs from the clone's, so Launcher.previous.remove stays and nothing was changed. Copy the clone's 'Start VM.cmd' to the stick's root, then deploy again."
            Get-TestTree -Root $script:target | Should -BeExactly $before
        }

        It 'deploys over a Launcher with the same version but other code' {
            [IO.Directory]::Delete((Join-Path $script:target 'Launcher'), $true)
            Initialize-TestOwnCopy -Path (Join-Path $script:target 'Launcher') -Version 'v2' -NoCmd
            $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
            $result.Applied | Should -BeTrue
            Get-TestVersion -Name 'Launcher.previous' | Should -BeExactly 'v2'
            [IO.File]::ReadAllText((Join-Path $script:target 'Launcher\Start-PortableVM.ps1')) | Should -BeExactly "# new script`r`n"
        }

        It 'only finishes a removal that a deploy of the same commit left, and keeps Launcher and Launcher.previous' {
            $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
            Initialize-TestOwnCopy -Path $script:removal -Version 'v0'
            $launcherTree = Get-TestTree -Root (Join-Path $script:target 'Launcher')
            $previousTree = Get-TestTree -Root $script:previous
            $plan = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -WhatIf
            Format-DeployReport -Result $plan | Should -BeExactly @(
                'Launcher already holds v2; would finish the removal that an earlier deploy left.'
                'Launcher.previous would hold version v1.'
                'would remove the older launcher copy, version v0.'
            )
            $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
            $script:removal | Should -Not -Exist
            Get-TestTree -Root (Join-Path $script:target 'Launcher') | Should -BeExactly $launcherTree
            Get-TestTree -Root $script:previous | Should -BeExactly $previousTree
            Format-DeployReport -Result $result | Should -BeExactly @(
                'Launcher already holds v2; finished the removal that an earlier deploy left.'
                'Launcher.previous holds version v1.'
                'removed the older launcher copy, version v0.'
            )
        }
    }

    It 'never deletes the Launcher.previous of a migration, which holds the old settings' -Tag 'WindowsOnly' {
        Remove-Item -LiteralPath (Join-Path $script:target 'LauncherData'), $script:previous -Recurse -Force
        Write-TestFile -Path (Join-Path $script:target 'Launcher\settings.psd1') -Text (Get-TestSettingsText)
        $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings
        Join-Path $script:previous 'settings.psd1' | Should -Exist
        $before = Get-TestTree -Root $script:target
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
            Should -Throw -ExpectedMessage 'Launcher.previous is not a launcher copy that a deploy wrote and nothing changed since*'
        Get-TestTree -Root $script:target | Should -BeExactly $before
    }

    It 'still refuses a migration while Launcher.previous is there, whatever it holds' -Tag 'WindowsOnly' {
        Write-TestFile -Path (Join-Path $script:target 'Launcher\settings.psd1') -Text (Get-TestSettingsText)
        $before = Get-TestTree -Root $script:target
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings } |
            Should -Throw -ExpectedMessage 'Launcher.previous holds the launcher that the last deploy replaced. A migration keeps the old settings there, so move it away first.'
        Get-TestTree -Root $script:target | Should -BeExactly $before
    }
}

Describe 'Deploy-PortableVM -MigrateSettings' -Tag 'WindowsOnly' {
    BeforeEach {
        Initialize-TestClone
        $script:target = Join-Path $TestDrive 'target'
        Remove-Item -LiteralPath $script:target -Recurse -Force -ErrorAction SilentlyContinue
        # A stick in the older layout, without LauncherData: settings and log in Launcher, and the
        # copies the older launcher kept beside the files it rewrote.
        Write-TestFile -Path (Join-Path $script:target 'Launcher\settings.psd1') -Text (Get-TestSettingsText)
        Write-TestFile -Path (Join-Path $script:target 'Launcher\launcher.log') -Text "old log line`r`n"
        Add-TestDesktop -Root $script:target
        Write-TestFile -Path (Join-Path $script:target 'Launcher\Start-PortableVM.ps1') -Text "# old script`r`n"
        Write-TestFile -Path (Join-Path $script:target 'Start VM.cmd') -Text "@echo off`r`nstart `"`" -File `"%~dp0Launcher\Start-PortableVM.ps1`"`r`n"
        Write-TestFile -Path (Join-Path $script:target 'VMware\Test VM.vmx') -Text "displayName = `"Test VM`"`r`n"
        Write-TestFile -Path (Join-Path $script:target 'VMware\stick.vmdk') -Text (Get-TestDescriptorText)
        Write-TestFile -Path (Join-Path $script:target 'VMware\stick.vmdk.orig') -Text (Get-TestDescriptorText -Device '\\.\PhysicalDrive1')
        Write-TestFile -Path (Join-Path $script:target 'VMware\Test VM.vmx.orig') -Text 'a copy made by hand'
        [IO.File]::WriteAllBytes((Join-Path $script:target 'VMware\big.vmdk.orig'), (New-Object byte[] 1048576))
        Write-TestFile -Path (Join-Path $script:target 'VirtualBox\VirtualBox.xml') -Text '<VirtualBox/>'
        Write-TestFile -Path (Join-Path $script:target 'VirtualBox\VirtualBox.xml.launcher-backup') -Text '<VirtualBox old="1"/>'
        Write-TestFile -Path (Join-Path $script:target 'VirtualBox\Test VM\Test VM.vbox') -Text '<VirtualBox/>'
        Write-TestFile -Path (Join-Path $script:target 'VirtualBox\Test VM\Test VM.vbox.launcher-backup') -Text '<VirtualBox old="2"/>'
        Write-TestFile -Path (Join-Path $script:target 'VirtualBox\Test VM\stick.vmdk') -Text (Get-TestDescriptorText)
        Write-TestFile -Path (Join-Path $script:target 'VirtualBox\Test VM\stick.vmdk.orig') -Text (Get-TestDescriptorText -Device '\\?\PhysicalDrive2').Replace("`r`n", "`n")
        $script:legacy = Join-Path $script:target 'LauncherData\backups\legacy'
        $script:vmFiles = @('VMware\Test VM.vmx', 'VMware\stick.vmdk', 'VirtualBox\VirtualBox.xml', 'VirtualBox\Test VM\Test VM.vbox', 'VirtualBox\Test VM\stick.vmdk')
        $script:vmHashes = @($script:vmFiles | ForEach-Object { (Get-FileHash -LiteralPath (Join-Path $script:target $_) -Algorithm SHA256).Hash })
        Mock Get-DeployVmProcess { @() }
        Mock Get-DeployVersion { 'v0.0.0-test' }
    }

    It 'moves the settings, the log and the old copies to LauncherData, disarms the descriptor copies, then swaps the code' {
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings
        $result.Mode | Should -BeExactly 'Migrate'
        $result.Applied | Should -BeTrue
        $result.Plan.Log | Should -BeTrue
        $result.Plan.Descriptors | Should -Be 2
        $result.Plan.VirtualBoxCopies | Should -Be 2
        $result.Plan.KeptCopies | Should -Be 2
        $data = Join-Path $script:target 'LauncherData'
        [IO.File]::ReadAllText((Join-Path $data 'settings.psd1')) | Should -BeExactly (Get-TestSchema2Text)
        $null = Import-PvmSetting -Path (Join-Path $data 'settings.psd1')
        [IO.File]::ReadAllText((Join-Path $script:legacy 'Launcher\settings.psd1')) | Should -BeExactly (Get-TestSettingsText)
        [IO.File]::ReadAllText((Join-Path $script:target 'Launcher.previous\settings.psd1')) | Should -BeExactly (Get-TestSettingsText)
        [IO.File]::ReadAllText((Join-Path $data 'logs\launcher.log')) | Should -BeExactly "old log line`r`n"
        Join-Path $script:target 'Launcher.previous\launcher.log' | Should -Not -Exist
        [IO.File]::ReadAllText((Join-Path $script:legacy 'VMware\stick.vmdk.orig')) | Should -BeExactly (Get-TestDescriptorText -Device '\\.\PortableVM-disarmed')
        [IO.File]::ReadAllText((Join-Path $script:legacy 'VirtualBox\Test VM\stick.vmdk.orig')) |
            Should -BeExactly (Get-TestDescriptorText -Device '\\.\PortableVM-disarmed').Replace("`r`n", "`n")
        [IO.File]::ReadAllText((Join-Path $script:legacy 'VirtualBox\VirtualBox.xml.launcher-backup')) | Should -BeExactly '<VirtualBox old="1"/>'
        [IO.File]::ReadAllText((Join-Path $script:legacy 'VirtualBox\Test VM\Test VM.vbox.launcher-backup')) | Should -BeExactly '<VirtualBox old="2"/>'
        foreach ($moved in 'VMware\stick.vmdk.orig', 'VirtualBox\VirtualBox.xml.launcher-backup', 'VirtualBox\Test VM\Test VM.vbox.launcher-backup', 'VirtualBox\Test VM\stick.vmdk.orig') {
            Join-Path $script:target $moved | Should -Not -Exist
        }
        Join-Path $script:target 'VMware\Test VM.vmx.orig' | Should -Exist
        Join-Path $script:target 'VMware\big.vmdk.orig' | Should -Exist
        @(Get-ChildItem -LiteralPath $script:target -Recurse -Filter '*.pvm-tmp') | Should -BeNullOrEmpty
        @($script:vmFiles | ForEach-Object { (Get-FileHash -LiteralPath (Join-Path $script:target $_) -Algorithm SHA256).Hash }) | Should -BeExactly $script:vmHashes
        @(Get-ChildItem -LiteralPath (Join-Path $script:target 'Launcher') -Name | Sort-Object) | Should -BeExactly @('PortableVM.psm1', 'SHA256SUMS', 'Start-PortableVM.ps1', 'VERSION')
        Join-Path $script:target 'Launcher.previous\Start-PortableVM.ps1' | Should -Exist
        Join-Path $script:target 'Launcher.previous\Start VM.cmd' | Should -Exist
        Format-DeployReport -Result $result | Should -BeExactly @(
            'deployed v0.0.0-test (Migrate).'
            'settings: LauncherData\settings.psd1 holds them in schema 2, with a copy of the old file in LauncherData\backups\legacy\Launcher.'
            'log moved to LauncherData\logs: 1.'
            'descriptor copies moved to LauncherData\backups\legacy and disarmed: 2.'
            'VirtualBox copies moved to LauncherData\backups\legacy: 2.'
            'other copies left beside the VM files: 2.'
            'old launcher .cmd files moved into Launcher.previous: 1.'
            'Launcher.previous holds version unknown.'
        )
    }

    It 'adds the names when they are given' {
        $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings -VmDisplayName "Ann's VM" -GuestName 'Test OS'
        [IO.File]::ReadAllText((Join-Path $script:target 'LauncherData\settings.psd1')) |
            Should -BeExactly (Get-TestSchema2Text -Add "VmDisplayName = 'Ann''s VM'", "GuestName = 'Test OS'")
    }

    It 'changes nothing under -WhatIf and reports its plan' {
        $before = Get-TestTree -Root $script:target
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings -WhatIf
        Get-TestTree -Root $script:target | Should -BeExactly $before
        (Format-DeployReport -Result $result)[0..2] | Should -BeExactly @(
            'would deploy v0.0.0-test (Migrate).'
            'settings: LauncherData\settings.psd1 would hold them in schema 2, with a copy of the old file in LauncherData\backups\legacy\Launcher.'
            'log to move to LauncherData\logs: 1.'
        )
    }

    It 'runs as a script with -WhatIf, printing its plan and changing nothing' {
        $before = Get-TestTree -Root $script:target
        $tool = Join-Path $script:repoRoot 'tools\Deploy-PortableVM.ps1'
        $output = @(& powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $tool -Target $script:target -MigrateSettings -WhatIf 2>&1 | ForEach-Object { "$_" })
        $exitCode = $LASTEXITCODE
        if ($output -match 'A VM runs on this PC') {
            Set-ItResult -Skipped -Because 'a VM runs on this PC'
            return
        }
        $exitCode | Should -Be 0
        ($output -join "`n") | Should -Match 'Deploy-PortableVM: would deploy \S+ \(Migrate\)\.'
        ($output -join "`n") | Should -Match 'Deploy-PortableVM: descriptor copies to move to LauncherData\\backups\\legacy and disarmed: 2\.'
        $output | Where-Object { $_ -like 'What if:*' -and $_ -notlike '*"Deploy the launcher *" on target "the -Target folder".' } | Should -BeNullOrEmpty
        Get-TestTree -Root $script:target | Should -BeExactly $before
    }

    It 'runs as a script and prints the cause of an error from Windows, not its path' {
        $tool = Join-Path $script:repoRoot 'tools\Deploy-PortableVM.ps1'
        $held = [IO.File]::Open((Join-Path $script:target 'Launcher\settings.psd1'), 'Open', 'Read', 'None')
        try { $output = @(& powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $tool -Target $script:target -MigrateSettings 2>&1 | ForEach-Object { "$_" }) }
        finally { $held.Dispose() }
        $exitCode = $LASTEXITCODE
        if ($output -match 'A VM runs on this PC') {
            Set-ItResult -Skipped -Because 'a VM runs on this PC'
            return
        }
        $exitCode | Should -Be 1
        $output | Should -Contain 'Deploy-PortableVM: Launcher\settings.psd1 cannot be read: it is open in another program (-Verbose shows the details).'
        ($output -join "`n").IndexOf($script:target, [StringComparison]::OrdinalIgnoreCase) | Should -Be -1
    }

    It 'runs as a script and prints only the cause of an error from Windows that no step catches' {
        # A resume hashes a 'Start VM.cmd.new' that it could reuse, and another program holds it.
        Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text)
        $cmd = Join-Path $script:target 'Start VM.cmd.new'
        Copy-Item -LiteralPath (Join-Path $script:repoRoot 'Start VM.cmd') -Destination $cmd
        $tool = Join-Path $script:repoRoot 'tools\Deploy-PortableVM.ps1'
        $held = [IO.File]::Open($cmd, 'Open', 'Read', 'None')
        try { $output = @(& powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $tool -Target $script:target -MigrateSettings 2>&1 | ForEach-Object { "$_" }) }
        finally { $held.Dispose() }
        $exitCode = $LASTEXITCODE
        if ($output -match 'A VM runs on this PC') {
            Set-ItResult -Skipped -Because 'a VM runs on this PC'
            return
        }
        $exitCode | Should -Be 1
        $output | Should -Contain 'Deploy-PortableVM: the deploy stopped: it is open in another program (-Verbose shows the details).'
        ($output -join "`n").IndexOf($script:target, [StringComparison]::OrdinalIgnoreCase) | Should -Be -1
    }

    It 'says which file it is when the settings a resume keeps cannot be read a second time' {
        Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text)
        # The first read passes; then another program opens the file. A test before may have left
        # no module behind, and a mock needs the command it replaces.
        Import-Module (Join-Path $script:clone 'src\PortableVM.psm1') -Force -Global
        Mock -ModuleName PortableVM Sync-PvmFolder {}
        Mock Import-PvmSetting { @{} }
        $held = [IO.File]::Open((Join-Path $script:target 'LauncherData\settings.psd1'), 'Open', 'Read', 'None')
        try { $message = try { $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings } catch { $_.Exception.Message } }
        finally { $held.Dispose() }
        $message | Should -BeExactly 'LauncherData\settings.psd1 cannot be read, so nothing was changed: it is open in another program (-Verbose shows the details).'
        Should -Invoke Import-PvmSetting -Times 1 -Exactly
    }

    It 'names the cause of <Case> that it cannot open, and shows the message from Windows with -Verbose' -ForEach @(
        @{ Case = 'the old settings'; File = 'Launcher\settings.psd1'; Resume = $false; Message = 'Launcher\settings.psd1 cannot be read: it is open in another program (-Verbose shows the details).' }
        @{ Case = 'the settings a resume keeps'; File = 'LauncherData\settings.psd1'; Resume = $true; Message = ('LauncherData\settings.psd1 is there from a migration that stopped, and this run keeps it, ' +
                'but it must pass the checks first, so nothing was changed. LauncherData\settings.psd1 cannot be read: it is open in another program (-Verbose shows the details).') }
    ) {
        if ($Resume) { Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text) }
        $script:failure = $null
        $settings = Join-Path $script:target $File
        $held = [IO.File]::Open($settings, 'Open', 'Read', 'None')
        try { $verbose = @(& { try { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings -Verbose } catch { $script:failure = $_ } } 4>&1) }
        finally { $held.Dispose() }
        $script:failure.Exception.Message | Should -BeExactly $Message
        @($verbose | Where-Object { $_ -is [Management.Automation.VerboseRecord] -and $_.Message.IndexOf($settings, [StringComparison]::OrdinalIgnoreCase) -ge 0 }) |
            Should -Not -BeNullOrEmpty
    }

    It 'runs as a script and says so when the -Target folder does not exist, also when its name holds brackets' {
        $tool = Join-Path $script:repoRoot 'tools\Deploy-PortableVM.ps1'
        $output = @(& powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $tool -Target (Join-Path $TestDrive 'no stick [1]') 2>&1 | ForEach-Object { "$_" })
        $LASTEXITCODE | Should -Be 1
        $output | Should -Contain 'Deploy-PortableVM: The -Target folder does not exist. Give the folder on the stick that holds the Launcher and LauncherData folders.'
    }

    It 'refuses <Case>, changing nothing' -ForEach @(
        @{ Case = 'without -MigrateSettings'; Setup = {}; Extra = @{}; Message = 'The stick keeps its settings in Launcher\settings.psd1*-MigrateSettings*' }
        @{ Case = 'settings that fail the checks of schema 2'; Setup = { Write-TestFile -Path (Join-Path $script:target 'Launcher\settings.psd1') -Text (Get-TestSettingsText).Replace("'Auto'", "'VBox'") }; Extra = @{ MigrateSettings = $true }; Message = "*do not pass the checks of schema 2, so nothing was changed.*`n- Hypervisor: must be*" }
        @{ Case = 'a name that fails the checks'; Setup = {}; Extra = @{ MigrateSettings = $true; GuestName = ' Test OS' }; Message = "*`n- GuestName: must be 1 to 40 characters of text*" }
        @{ Case = 'a resume when the two settings files differ'; Setup = { Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text).Replace("'Window'", "'FullScreen'") }; Extra = @{ MigrateSettings = $true }; Message = 'Launcher\settings.psd1 and LauncherData\settings.psd1 differ in VMwareView, so nothing was changed. The new launcher reads LauncherData\settings.psd1: make the two files agree, then run the same command again.' }
        @{ Case = 'settings that run code'; Setup = { Write-TestFile -Path (Join-Path $script:target 'Launcher\settings.psd1') -Text '@{ Hypervisor = $(Get-Date) }' }; Extra = @{ MigrateSettings = $true }; Message = 'Launcher\settings.psd1 cannot be read: line 1 holds an expression*' }
        @{ Case = 'LauncherData without settings.psd1'; Setup = { $null = New-Item -ItemType Directory -Path (Join-Path $script:target 'LauncherData') }; Extra = @{ MigrateSettings = $true }; Message = 'LauncherData is there, but without settings.psd1*' }
        @{ Case = 'a resume whose LauncherData settings fail the checks'; Setup = { Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text).Replace("'Auto'", "'VBox'") }; Extra = @{ MigrateSettings = $true }; Message = "LauncherData\settings.psd1 is there from a migration that stopped, and this run keeps it, but it must pass the checks first*`n- Hypervisor: must be*" }
        @{ Case = 'a resume with a name that LauncherData does not hold'; Setup = { Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text -Add "GuestName = 'Test OS'") }; Extra = @{ MigrateSettings = $true; GuestName = 'Other OS' }; Message = '*but its GuestName is not the one given, so nothing was changed. Set VmDisplayName and GuestName in LauncherData\settings.psd1*' }
    ) {
        & $Setup
        $before = Get-TestTree -Root $script:target
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target @Extra } | Should -Throw -ExpectedMessage $Message
        Get-TestTree -Root $script:target | Should -BeExactly $before
    }

    It 'refuses, changing nothing, while another program holds a file it would move' {
        $before = Get-TestTree -Root $script:target
        $held = [IO.File]::Open((Join-Path $script:target 'VMware\stick.vmdk.orig'), 'Open', 'Read', 'Read')
        try {
            { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings } |
                Should -Throw -ExpectedMessage 'A file that the migration moves is open in another program*'
        } finally {
            $held.Dispose()
        }
        Get-TestTree -Root $script:target | Should -BeExactly $before
    }

    It 'leaves the stick as it was when LauncherData.new cannot become LauncherData' {
        Mock Rename-DeployItem { Rename-Item -LiteralPath $Path -NewName $NewName }
        Mock Rename-DeployItem { throw 'held' } -ParameterFilter { $NewName -eq 'LauncherData' }
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings } |
            Should -Throw -ExpectedMessage 'LauncherData.new could not become LauncherData, and nothing the launcher uses was changed.*'
        Join-Path $script:target 'LauncherData' | Should -Not -Exist
        Join-Path $script:target 'VMware\stick.vmdk.orig' | Should -Exist
        Join-Path $script:target 'Launcher\launcher.log' | Should -Exist
    }

    It 'finishes, when the same command runs again, a migration that stopped while it moved the copies' {
        $script:failMove = $true
        # A mock that calls Move-Item would call itself, so the default one moves with .NET.
        Mock Move-Item { [IO.File]::Move($LiteralPath, $Destination) }
        Mock Move-Item { throw 'held' } -ParameterFilter { $script:failMove -and $Destination -like '*VirtualBox.xml.launcher-backup' }
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings } |
            Should -Throw -ExpectedMessage 'The migration stopped part way, but the launcher in Launcher still works with Launcher\settings.psd1. Run the same command again*'
        Join-Path $script:target 'Launcher\settings.psd1' | Should -Exist
        Join-Path $script:target 'Launcher.new' | Should -Exist

        $script:failMove = $false
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings
        $result.Mode | Should -BeExactly 'Resume'
        $result.Plan.Log | Should -BeFalse
        [IO.File]::ReadAllText((Join-Path $script:target 'LauncherData\logs\launcher.log')) | Should -BeExactly "old log line`r`n"
        [IO.File]::ReadAllText((Join-Path $script:legacy 'VirtualBox\VirtualBox.xml.launcher-backup')) | Should -BeExactly '<VirtualBox old="1"/>'
        [IO.File]::ReadAllText((Join-Path $script:legacy 'VMware\stick.vmdk.orig')) | Should -BeExactly (Get-TestDescriptorText -Device '\\.\PortableVM-disarmed')
        @(Get-ChildItem -LiteralPath (Join-Path $script:target 'Launcher') -Name | Sort-Object) | Should -BeExactly @('PortableVM.psm1', 'SHA256SUMS', 'Start-PortableVM.ps1', 'VERSION')
        Join-Path $script:target 'Launcher.new' | Should -Not -Exist
    }

    It 'disarms, when the same command runs again, a copy that was moved but not disarmed, and keeps a copy the old launcher made since' {
        # The state after a stop: LauncherData is in place with a moved copy that is still armed,
        # and the old launcher has made a new copy with the same name beside the VM files.
        Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text)
        Write-TestFile -Path (Join-Path $script:legacy 'VMware\stick.vmdk.orig') -Text (Get-TestDescriptorText -Device '\\.\PhysicalDrive7')
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings
        $result.Mode | Should -BeExactly 'Resume'
        [IO.File]::ReadAllText((Join-Path $script:legacy 'VMware\stick.vmdk.orig')) | Should -BeExactly (Get-TestDescriptorText -Device '\\.\PortableVM-disarmed')
        [IO.File]::ReadAllText((Join-Path $script:legacy 'VMware\stick (2).vmdk.orig')) | Should -BeExactly (Get-TestDescriptorText -Device '\\.\PortableVM-disarmed')
        [IO.File]::ReadAllText((Join-Path $script:legacy 'Launcher\settings.psd1')) | Should -BeExactly (Get-TestSettingsText)
        Join-Path $script:target 'VMware\stick.vmdk.orig' | Should -Not -Exist
    }

    It 'stops a resume at a copy whose disarm was cut off, naming no path, and changes that copy not' {
        Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text)
        $copy = Join-Path $script:legacy 'VMware\stick.vmdk.orig'
        Write-TestFile -Path $copy -Text (Get-TestDescriptorText -Device '\\.\PhysicalDrive7')
        Write-TestFile -Path "$copy.pvm-tmp" -Text 'cut off'
        $thrown = try { $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings } catch { $_ }
        $thrown.Exception.Message | Should -BeExactly ('The migration stopped part way at a copy below LauncherData\backups\legacy that needs a step by hand, but the launcher in Launcher ' +
            'still works with Launcher\settings.psd1. -Verbose names the copy and the step; take it, then run the same command again. ' +
            'Cause: An earlier write of the file did not finish, and its copy is still beside it (-Verbose shows the details).')
        $thrown.Exception.Message.Contains($script:target) | Should -BeFalse
        [IO.File]::ReadAllText($copy) | Should -BeExactly (Get-TestDescriptorText -Device '\\.\PhysicalDrive7')
        [IO.File]::ReadAllText("$copy.pvm-tmp") | Should -BeExactly 'cut off'
    }

    It 'stops a resume, before it moves anything, at a legacy copy whose disarm stopped between its two renames' {
        Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text)
        $copy = Join-Path $script:legacy 'VMware\stick.vmdk.orig'
        Write-TestFile -Path "$copy.pvm-old" -Text (Get-TestDescriptorText -Device '\\.\PhysicalDrive1')
        Write-TestFile -Path "$copy.pvm-tmp" -Text (Get-TestDescriptorText -Device '\\.\PortableVM-disarmed')
        # VMware\stick.vmdk.orig beside the VM files stands for a copy the old launcher made after
        # the stop.
        $thrown = try { $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings } catch { $_ }
        $thrown.Exception.Message | Should -BeLike 'The migration stopped part way at a copy below LauncherData\backups\legacy that needs a step by hand*'
        $copy | Should -Not -Exist
        Join-Path $script:target 'VMware\stick.vmdk.orig' | Should -Exist
        [IO.File]::ReadAllText("$copy.pvm-old") | Should -BeExactly (Get-TestDescriptorText -Device '\\.\PhysicalDrive1')
    }

    It 'names the step by hand when a disarm stops between its two renames, rather than say to run the same command again' {
        # The module stays as loaded here, so that its mocks hold during the deploy.
        Import-Module (Join-Path $script:clone 'src\PortableVM.psm1') -Force -Global
        Mock -ModuleName PortableVM Sync-PvmFolder {}
        Mock Import-DeployModule {}
        Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Replace($Temp, $Path, $Old) }
        Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Move($Path, $Old); throw [IO.IOException]::new('Unable to move the replacement file.', [int]0x80070499) } -ParameterFilter {
            $Path -like '*\backups\legacy\VMware\stick.vmdk.orig'
        }
        $thrown = try { $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings } catch { $_ }
        $thrown.Exception.Message | Should -BeLike 'The migration stopped part way at a copy below LauncherData\backups\legacy that needs a step by hand*'
        Join-Path $script:legacy 'VMware\stick.vmdk.orig.pvm-old' | Should -Exist
    }

    It 'stops a resume at a copy of the old settings whose write did not finish, rather than take it for the copy' {
        Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text)
        Write-TestFile -Path (Join-Path $script:legacy 'Launcher\settings.psd1.pvm-tmp') -Text (Get-TestSettingsText)
        $thrown = try { $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings } catch { $_ }
        $thrown.Exception.Message | Should -BeLike 'The migration stopped part way at a copy below LauncherData\backups\legacy that needs a step by hand*'
        Join-Path $script:legacy 'Launcher\settings.psd1' | Should -Not -Exist
    }

    It 'stops a resume at a disarmed copy whose armed version is still beside it, and changes neither' {
        Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text)
        $copy = Join-Path $script:legacy 'VMware\stick.vmdk.orig'
        Write-TestFile -Path $copy -Text (Get-TestDescriptorText -Device '\\.\PortableVM-disarmed')
        Write-TestFile -Path "$copy.pvm-old" -Text (Get-TestDescriptorText -Device '\\.\PhysicalDrive7')
        $thrown = try { $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings } catch { $_ }
        $thrown.Exception.Message | Should -BeLike 'The migration stopped part way at a copy below LauncherData\backups\legacy that needs a step by hand*'
        $thrown.Exception.Message.Contains($script:target) | Should -BeFalse
        [IO.File]::ReadAllText($copy) | Should -BeExactly (Get-TestDescriptorText -Device '\\.\PortableVM-disarmed')
        [IO.File]::ReadAllText("$copy.pvm-old") | Should -BeExactly (Get-TestDescriptorText -Device '\\.\PhysicalDrive7')
    }

    It 'stops when the armed version of a copy it disarmed cannot be removed from beside it' {
        # The module stays as loaded here, so that its mocks hold during the deploy.
        Import-Module (Join-Path $script:clone 'src\PortableVM.psm1') -Force -Global
        Mock -ModuleName PortableVM Sync-PvmFolder {}
        Mock Import-DeployModule {}
        Mock -ModuleName PortableVM Invoke-PvmSleep {}
        Mock -ModuleName PortableVM Remove-PvmWriteCopy { [IO.File]::Delete($Path) }
        Mock -ModuleName PortableVM Remove-PvmWriteCopy { throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020) } -ParameterFilter {
            $Path -like '*\backups\legacy\VMware\stick.vmdk.orig.pvm-old'
        }
        $thrown = try { $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings } catch { $_ }
        $thrown.Exception.Message | Should -BeLike ('The migration stopped part way at a copy below LauncherData\backups\legacy that needs a step by hand*' +
            'Cause: A copy was disarmed, but its armed version could not be removed from beside it (-Verbose shows the details).')
        $copy = Join-Path $script:legacy 'VMware\stick.vmdk.orig'
        [IO.File]::ReadAllText($copy) | Should -BeExactly (Get-TestDescriptorText -Device '\\.\PortableVM-disarmed')
        [IO.File]::ReadAllText("$copy.pvm-old") | Should -BeLike '*"\\.\PhysicalDrive1"*'
    }

    It 'goes on when the armed version of a copy it disarmed went by itself after the tries' {
        Import-Module (Join-Path $script:clone 'src\PortableVM.psm1') -Force -Global
        Mock -ModuleName PortableVM Sync-PvmFolder {}
        Mock Import-DeployModule {}
        Mock -ModuleName PortableVM Invoke-PvmSleep {}
        Mock -ModuleName PortableVM Remove-PvmWriteCopy { [IO.File]::Delete($Path) }
        $script:tries = 0
        Mock -ModuleName PortableVM Remove-PvmWriteCopy {
            $script:tries++
            if ($script:tries -eq 3) { [IO.File]::Delete($Path) }
            throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020)
        } -ParameterFilter { $Path -like '*\backups\legacy\VMware\stick.vmdk.orig.pvm-old' }
        $output = @(Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings -Verbose 4>&1)
        @($output | Where-Object { $_ -is [Management.Automation.VerboseRecord] -and $_.Message -ceq 'Note: the old version of stick.vmdk.orig could not be removed at first, but is gone now' }).Count | Should -Be 1
        ($output | Where-Object { $_ -isnot [Management.Automation.VerboseRecord] }).Applied | Should -BeTrue
        $script:tries | Should -Be 3
        [IO.File]::ReadAllText((Join-Path $script:legacy 'VMware\stick.vmdk.orig')) | Should -BeExactly (Get-TestDescriptorText -Device '\\.\PortableVM-disarmed')
        Join-Path $script:legacy 'VMware\stick.vmdk.orig.pvm-old' | Should -Not -Exist
    }

    It 'names no step of a copy whose leftover went while it looked, but stops at one it cannot look at: <Case>' -ForEach @(
        @{ Case = 'it went'; Went = $true; Lists = $true; Named = 0 }
        @{ Case = 'the folder still lists it, as with a path that is too long'; Went = $false; Lists = $true; Named = 1 }
        @{ Case = 'the folder cannot be listed any more'; Went = $true; Lists = $false; Named = 1 }
    ) {
        Import-Module (Join-Path $script:clone 'src\PortableVM.psm1') -Force -Global
        Mock -ModuleName PortableVM Sync-PvmFolder {}
        $script:held = Join-Path $script:legacy 'VMware\stick.vmdk.orig'
        Write-TestFile -Path $script:held -Text (Get-TestDescriptorText -Device '\\.\PortableVM-disarmed')
        Write-TestFile -Path "$script:held.pvm-old" -Text 'x'
        @(Get-DeployLeftoverStep -Folder $script:legacy).Count | Should -Be 1
        $script:went = $Went
        Mock Get-PvmLeftoverProblem { if ($script:went) { [IO.File]::Delete("$script:held.pvm-old") }; '' }
        if (-not $Lists) { Mock Get-PvmFolderName { throw [IO.IOException]::new('The device is not ready.', [int]0x80070015) } }
        $steps = @(Get-DeployLeftoverStep -Folder $script:legacy)
        $steps.Count | Should -Be $Named
        if ($Named) { $steps[0] | Should -BeExactly "A write of $script:held did not finish, and its copy beside it cannot be looked at, as with a path that is too long. Look at it by hand." }
    }

    It 'does not say that a copy is gone when its whole folder went, as with a pulled stick' {
        Import-Module (Join-Path $script:clone 'src\PortableVM.psm1') -Force -Global
        Mock -ModuleName PortableVM Sync-PvmFolder {}
        Mock -ModuleName PortableVM Invoke-PvmSleep {}
        $script:held = Join-Path $script:legacy 'VMware\stick.vmdk.orig'
        Write-TestFile -Path $script:held -Text (Get-TestDescriptorText -Device '\\.\PhysicalDrive1')
        $script:tries = 0
        Mock -ModuleName PortableVM Remove-PvmWriteCopy { [IO.File]::Delete($Path) }
        Mock -ModuleName PortableVM Remove-PvmWriteCopy {
            $script:tries++
            if ($script:tries -eq 3) { [IO.Directory]::Move($script:legacy, "$script:legacy.away") }
            throw [IO.DirectoryNotFoundException]::new('gone')
        } -ParameterFilter { $Path -like '*stick.vmdk.orig.pvm-old' }
        $thrown = try { $null = Set-DeployDisarmedCopy -Path $script:held } catch { $_ }
        finally { if ([IO.Directory]::Exists("$script:legacy.away")) { [IO.Directory]::Move("$script:legacy.away", $script:legacy) } }
        $thrown.Exception.Message | Should -BeExactly 'A copy was disarmed, but its armed version could not be removed from beside it.'
        [IO.File]::ReadAllText("$script:held.pvm-old") | Should -Match 'PhysicalDrive1'
        # With the folder back, the next run stops at the armed version.
        @(Get-DeployLeftoverStep -Folder $script:legacy).Count | Should -Be 1
    }

    It 'stops in plain words when that version went but the copy <Case>' -ForEach @(
        @{ Case = 'is not as written'; Set = { [IO.File]::AppendAllText($script:held, ' ') }; Cause = 'A copy was disarmed, but its armed version could not be removed from beside it' }
        @{ Case = 'is gone too'; Set = { [IO.File]::Delete($script:held) }; Cause = 'A copy was disarmed, but it is gone now, and so is its armed version. Check the copies below LauncherData\backups\legacy' }
        @{ Case = 'is the armed version again'; Set = { [IO.File]::WriteAllText($script:held, (Get-TestDescriptorText -Device '\\.\PhysicalDrive1')) }; Cause = 'A copy was disarmed, but its armed version could not be removed from beside it' }
    ) {
        Import-Module (Join-Path $script:clone 'src\PortableVM.psm1') -Force -Global
        Mock -ModuleName PortableVM Sync-PvmFolder {}
        Mock Import-DeployModule {}
        Mock -ModuleName PortableVM Invoke-PvmSleep {}
        Mock -ModuleName PortableVM Remove-PvmWriteCopy { [IO.File]::Delete($Path) }
        $script:tries = 0
        $script:held = Join-Path $script:legacy 'VMware\stick.vmdk.orig'
        $script:set = $Set
        Mock -ModuleName PortableVM Remove-PvmWriteCopy {
            $script:tries++
            if ($script:tries -eq 3) { [IO.File]::Delete($Path); & $script:set }
            throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020)
        } -ParameterFilter { $Path -like '*\backups\legacy\VMware\stick.vmdk.orig.pvm-old' }
        $thrown = try { $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings } catch { $_ }
        $thrown.Exception.Message | Should -BeLike ('The migration stopped part way, but the launcher in Launcher still works with Launcher\settings.psd1. Run the same command again to finish it. ' +
            "Cause: $Cause (-Verbose shows the details).")
        $thrown.Exception.Message | Should -Not -BeLike '*Cannot bind*'
        $thrown.Exception.Message.Contains($script:target) | Should -BeFalse
    }

    It 'keeps LauncherData''s settings and names on a resume and finishes, <Case>' -ForEach @(
        @{ Case = 'with the same name given again'; Extra = @{ GuestName = 'Test OS' } }
        @{ Case = 'without names'; Extra = @{} }
    ) {
        $kept = Get-TestSchema2Text -Add "GuestName = 'Test OS'"
        Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text $kept
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings @Extra
        $result.Mode | Should -BeExactly 'Resume'
        (Format-DeployReport -Result $result)[1] | Should -BeExactly 'settings: LauncherData\settings.psd1 was kept as it is, with a copy of the old file in LauncherData\backups\legacy\Launcher.'
        [IO.File]::ReadAllText((Join-Path $script:target 'LauncherData\settings.psd1')) | Should -BeExactly $kept
        [IO.File]::ReadAllText((Join-Path $script:legacy 'VMware\stick.vmdk.orig')) | Should -BeExactly (Get-TestDescriptorText -Device '\\.\PortableVM-disarmed')
        @(Get-ChildItem -LiteralPath (Join-Path $script:target 'Launcher') -Name | Sort-Object) | Should -BeExactly @('PortableVM.psm1', 'SHA256SUMS', 'Start-PortableVM.ps1', 'VERSION')
    }

    It 'keeps, on a resume, the log and a settings file that the old launcher changed after the stop, beside the earlier ones' {
        Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text)
        Write-TestFile -Path (Join-Path $script:target 'LauncherData\logs\launcher.log') -Text "old log line`r`n"
        Write-TestFile -Path (Join-Path $script:legacy 'Launcher\settings.psd1') -Text (Get-TestSettingsText)
        Write-TestFile -Path (Join-Path $script:target 'Launcher\launcher.log') -Text "line after the stop`r`n"
        $edited = (Get-TestSettingsText).Replace("# The stick's settings", "# The stick's settings, edited after the stop")
        Write-TestFile -Path (Join-Path $script:target 'Launcher\settings.psd1') -Text $edited
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings
        $result.Mode | Should -BeExactly 'Resume'
        $result.Plan.Log | Should -BeTrue
        [IO.File]::ReadAllText((Join-Path $script:target 'LauncherData\logs\launcher.log')) | Should -BeExactly "old log line`r`n"
        [IO.File]::ReadAllText((Join-Path $script:target 'LauncherData\logs\launcher (2).log')) | Should -BeExactly "line after the stop`r`n"
        [IO.File]::ReadAllText((Join-Path $script:legacy 'Launcher\settings.psd1')) | Should -BeExactly (Get-TestSettingsText)
        [IO.File]::ReadAllText((Join-Path $script:legacy 'Launcher\settings (2).psd1')) | Should -BeExactly $edited
        [IO.File]::ReadAllText((Join-Path $script:target 'LauncherData\settings.psd1')) | Should -BeExactly (Get-TestSchema2Text)
        Join-Path $script:target 'Launcher.previous\settings.psd1' | Should -Exist
    }

    It 'keeps comments outside ASCII of a schema 1 file that an editor saved as UTF-8 without a byte order mark' {
        $comment = "# $script:sampleName's stick"
        $text = (Get-TestSettingsText).Replace("# The stick's settings", $comment)
        [IO.File]::WriteAllBytes((Join-Path $script:target 'Launcher\settings.psd1'), (New-Object System.Text.UTF8Encoding $false).GetBytes($text))
        $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings
        $written = [IO.File]::ReadAllBytes((Join-Path $script:target 'LauncherData\settings.psd1'))
        @($written[0..2]) | Should -Be @(0xEF, 0xBB, 0xBF)
        (New-Object System.Text.UTF8Encoding $false).GetString($written, 3, $written.Length - 3) | Should -BeExactly (Get-TestSchema2Text).Replace("# The stick's settings", $comment)
    }

    It 'refuses, changing nothing, a schema 1 file without a byte order mark whose values read differently as UTF-8 and as ANSI' {
        $text = (Get-TestSettingsText).Replace("'VMware\Test VM.vmx'", "'VMware\$script:sampleName.vmx'")
        [IO.File]::WriteAllBytes((Join-Path $script:target 'Launcher\settings.psd1'), (New-Object System.Text.UTF8Encoding $false).GetBytes($text))
        $before = Get-TestTree -Root $script:target
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings } |
            Should -Throw -ExpectedMessage 'Launcher\settings.psd1 has no byte order mark, and VMwareVmx read differently as UTF-8*save the file as UTF-8 with BOM or as ANSI*'
        Get-TestTree -Root $script:target | Should -BeExactly $before
    }

    It 'reads a schema 1 file in ANSI as the launcher before LauncherData did' {
        $text = (Get-TestSettingsText).Replace("# The stick's settings", "# $script:sampleName").Replace("'VMware\Test VM.vmx'", "'VMware\$script:sampleName.vmx'")
        [IO.File]::WriteAllBytes((Join-Path $script:target 'Launcher\settings.psd1'), (Get-TestAnsiEncoding).GetBytes($text))
        $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings
        (Import-PvmDataFile -Path (Join-Path $script:target 'LauncherData\settings.psd1'))['VMwareVmx'] | Should -BeExactly "VMware\$script:sampleName.vmx"
    }

    It 'refuses to resume with a Launcher.new that is not what this run would stage' {
        Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text)
        Write-TestFile -Path (Join-Path $script:target 'Launcher.new\PortableVM.psm1') -Text '# another module'
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target -MigrateSettings } |
            Should -Throw -ExpectedMessage 'Launcher.new is left from an earlier deploy*'
    }
}

Describe 'Get-DeployVmProcess' {
    It 'looks for every VMware and VirtualBox VM process' -Tag 'WindowsOnly' {
        Mock Get-CimInstance {}
        $null = Get-DeployVmProcess
        Should -Invoke -CommandName Get-CimInstance -Times 1 -Exactly -ParameterFilter {
            $Filter -ceq "Name LIKE 'vmware-vmx%' OR Name='VirtualBoxVM.exe' OR Name='VBoxHeadless.exe'"
        }
    }

    It 'finds the VM processes of every user on Linux, by the names the launcher knows' -Tag 'LinuxOnly' {
        Get-Module -Name PortableVM | Remove-Module -Force
        Import-Module (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force -Global
        $script:id = 100
        Mock Get-Process {
            foreach ($name in 'bash', 'VirtualBox', 'VBoxSVC', 'VirtualBoxVM', 'VBoxHeadless', 'VBoxSDL', 'vmware-vmx', 'vmware-vmx-debug', 'virtualboxvm') {
                [pscustomobject]@{ ProcessName = $name; Id = ++$script:id }
            }
        }
        Mock Get-PvmLinuxProcessState { 'Other' }
        @(Get-DeployVmProcess) | Should -BeExactly @('VirtualBoxVM', 'VBoxHeadless', 'VBoxSDL', 'vmware-vmx', 'vmware-vmx-debug')
        Should -Invoke -CommandName Get-Process -Times 1 -Exactly
    }

    It 'leaves out on Linux a VM process that has ended and only waits to be removed' -Tag 'LinuxOnly' {
        Get-Module -Name PortableVM | Remove-Module -Force
        Import-Module (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force -Global
        Mock Get-Process { [pscustomobject]@{ ProcessName = 'VirtualBoxVM'; Id = 7 }; [pscustomobject]@{ ProcessName = 'VBoxHeadless'; Id = 8 } }
        Mock Get-PvmLinuxProcessState { 'Gone' } -ParameterFilter { $Id -eq 7 }
        Mock Get-PvmLinuxProcessState { 'Own' }
        @(Get-DeployVmProcess) | Should -BeExactly @('VBoxHeadless')
    }

    It 'finds nothing on Linux when no VM runs' -Tag 'LinuxOnly' {
        Get-Module -Name PortableVM | Remove-Module -Force
        Import-Module (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force -Global
        Mock Get-Process { [pscustomobject]@{ ProcessName = 'VirtualBox' }; [pscustomobject]@{ ProcessName = 'VBoxSVC' } }
        @(Get-DeployVmProcess) | Should -BeNullOrEmpty
    }
}

Describe 'Deploy-PortableVM on Linux' -Tag 'LinuxOnly' {
    BeforeEach {
        Initialize-TestClone
        $script:target = Join-Path $TestDrive 'target'
        Remove-Item -LiteralPath $script:target -Recurse -Force -ErrorAction SilentlyContinue
        Write-TestFile -Path (Join-Path $script:target 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text)
        Write-TestFile -Path (Join-Path $script:target 'Launcher\Old-Launcher.ps1') -Text "# old script`r`n"
        Write-TestFile -Path (Join-Path $script:target 'Start Old.cmd') -Text "@echo off`r`nstart `"`" -File `"%~dp0Launcher\Old-Launcher.ps1`"`r`n"
        Add-TestDesktop -Root $script:target
        Mock Get-DeployVmProcess { @() }
        Mock Get-DeployVersion { 'v0.0.0-test' }
        Use-TestDeployModule
    }

    It 'refuses <Case>, changing nothing' -ForEach @(
        @{ Case = 'as root'; Uid = '0'; Extra = @{}; Message = 'Run the deploy as your own user, not as root: the launcher''s files would then be root''s, and the next deploy could not replace them. Nothing was changed.' }
        @{ Case = 'as root also under -WhatIf'; Uid = '0'; Extra = @{ WhatIf = $true }; Message = 'Run the deploy as your own user, not as root:*' }
        @{ Case = 'when it cannot tell the user'; Uid = ''; Extra = @{}; Message = 'The deploy cannot tell which user runs it, so nothing was changed.' }
        @{ Case = 'a migration'; Uid = '1000'; Extra = @{ MigrateSettings = $true }; Message = 'A migration with -MigrateSettings runs on Windows only. Nothing was changed.' }
    ) {
        Mock Get-DeployUserId { $Uid }
        $before = Get-TestTree -Root $script:target
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target @Extra } | Should -Throw -ExpectedMessage $Message
        Get-TestTree -Root $script:target | Should -BeExactly $before
        Should -Invoke -CommandName Get-DeployVmProcess -Times 0 -Exactly
    }

    It 'refuses while a VirtualBox VM runs, changing nothing' {
        Mock Get-DeployVmProcess { 'VirtualBoxVM' }
        $before = Get-TestTree -Root $script:target
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } | Should -Throw -ExpectedMessage 'A VM runs on this PC (VirtualBoxVM). Shut the guest down first.'
        Get-TestTree -Root $script:target | Should -BeExactly $before
    }

    It 'leaves Start VM.desktop as it is when only Windows'' hidden mark is missing, which Linux cannot set' {
        # An install first, so that Launcher.previous holds nothing a deploy did not write.
        Remove-Item -LiteralPath (Join-Path $script:target 'Launcher'), (Join-Path $script:target 'Start Old.cmd') -Recurse
        [IO.File]::SetAttributes((Join-Path $script:target 'Start VM.desktop'), [IO.FileAttributes]::Normal)
        $null = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        $before = Get-TestTree -Root $script:target
        { Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target } |
            Should -Throw -ExpectedMessage 'Launcher already holds v0.0.0-test, file for file the commit this deploy would write, so nothing was changed*'
        Get-TestTree -Root $script:target | Should -BeExactly $before
    }

    It 'writes a new Start VM.desktop without marking it' {
        Remove-Item -LiteralPath (Join-Path $script:target 'Start VM.desktop')
        $result = Invoke-PvmDeploy -RepositoryPath $script:clone -Target $script:target
        $result.Desktop | Should -BeExactly 'Write'
        [IO.File]::ReadAllText((Join-Path $script:target 'Start VM.desktop')) | Should -BeExactly ([IO.File]::ReadAllText((Join-Path $script:clone 'Start VM.desktop')))
        @(Format-DeployReport -Result $result)[-1] | Should -BeExactly "Start VM.desktop written at the stick's root."
    }
}

Describe 'Invoke-DeployAndSync' {
    BeforeEach {
        $script:deploy = @{ RepositoryPath = 'clone'; Target = 'stick' }
        Mock Sync-DeployTarget {}
    }

    It 'forces the stick folder onto the disk after a deploy that applied' {
        Mock Invoke-PvmDeploy { [pscustomobject]@{ Applied = $true; Version = 'v2' } }
        (Invoke-DeployAndSync -Deploy $script:deploy -PlanOnly $false -Ask $false).Version | Should -BeExactly 'v2'
        Should -Invoke -CommandName Sync-DeployTarget -Times 1 -Exactly -ParameterFilter { $Target -ceq 'stick' }
    }

    It 'syncs nothing under -WhatIf, which passes on to the deploy' {
        Mock Invoke-PvmDeploy { [pscustomobject]@{ Applied = $false; Version = 'v2' } }
        $null = Invoke-DeployAndSync -Deploy $script:deploy -PlanOnly $true -Ask $false
        Should -Invoke -CommandName Invoke-PvmDeploy -Times 1 -Exactly -ParameterFilter { $WhatIf }
        Should -Invoke -CommandName Sync-DeployTarget -Times 0 -Exactly
    }

    It 'syncs nothing when the deploy changed nothing' {
        Mock Invoke-PvmDeploy { [pscustomobject]@{ Applied = $false; Version = 'v2' } }
        $null = Invoke-DeployAndSync -Deploy $script:deploy -PlanOnly $false -Ask $false
        Should -Invoke -CommandName Sync-DeployTarget -Times 0 -Exactly
    }

    It 'syncs after a deploy that stopped part way, and passes its message on as it was' {
        Mock Invoke-PvmDeploy { throw 'Launcher.new could not take the place of Launcher.' }
        { Invoke-DeployAndSync -Deploy $script:deploy -PlanOnly $false -Ask $false } | Should -Throw -ExpectedMessage 'Launcher.new could not take the place of Launcher.'
        Should -Invoke -CommandName Sync-DeployTarget -Times 1 -Exactly
    }

    It 'passes on the message of a stopped deploy also when the sync fails too' {
        Mock Invoke-PvmDeploy { throw 'A VM runs on this PC (VirtualBoxVM). Shut the guest down first.' }
        Mock Sync-DeployTarget { throw 'sync failed' }
        { Invoke-DeployAndSync -Deploy $script:deploy -PlanOnly $false -Ask $false } | Should -Throw -ExpectedMessage 'A VM runs on this PC (VirtualBoxVM). Shut the guest down first.'
    }

    It 'says to eject the stick when the sync fails after the deploy applied' {
        Mock Invoke-PvmDeploy { [pscustomobject]@{ Applied = $true; Version = 'v2' } }
        Mock Sync-DeployTarget { throw 'sync failed' }
        { Invoke-DeployAndSync -Deploy $script:deploy -PlanOnly $false -Ask $false } |
            Should -Throw -ExpectedMessage 'The launcher v2 is in place, but Linux did not confirm that it is on the stick. Eject the stick in the file manager before you unplug it, which writes what is left.'
    }
}

Describe 'Sync-DeployTarget' {
    It 'does nothing on Windows' {
        Get-Module -Name PortableVM | Remove-Module -Force
        Import-Module (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force -Global
        Mock Test-DeployWindows { $true }
        Mock Sync-PvmFolder { throw 'reached' }
        { Sync-DeployTarget -Target 'stick' } | Should -Not -Throw
    }

    It 'forces the folder onto the disk on Linux, as a write after the change' -Tag 'LinuxOnly' {
        Get-Module -Name PortableVM | Remove-Module -Force
        Import-Module (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force -Global
        Mock Test-DeployWindows { $false }
        Mock Sync-PvmFolder {}
        Sync-DeployTarget -Target 'stick'
        Should -Invoke -CommandName Sync-PvmFolder -Times 1 -Exactly -ParameterFilter { $Folder -ceq 'stick' -and $Code -ceq 'SyncAfter' }
    }
}

Describe 'Get-DeployCause' {
    BeforeAll {
        # Get-DeployCause asks the launcher's module for the cause of an error from Windows.
        Import-Module (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force -Global
        $script:cause = Join-Path $TestDrive "cause\Ann's VM (old)"
        $null = New-Item -ItemType Directory -Path $script:cause -Force
    }

    It 'passes on a message this tool wrote' {
        $record = try { throw 'The copy of PortableVM.psm1 does not match the clone.' } catch { $_ }
        Get-DeployCause -ErrorRecord $record | Should -BeExactly 'The copy of PortableVM.psm1 does not match the clone.'
    }

    It 'gives the cause of an error from Windows without its path: <Case>' -ForEach @(
        @{ Case = 'a file open in another program'; Cause = 'it is open in another program' }
        @{ Case = 'a missing file'; Cause = 'it is missing' }
        @{ Case = 'a move onto an existing file'; Cause = 'an item of that name exists already' }
    ) {
        $file = Join-Path $script:cause 'stick.vmdk.orig'
        Set-Content -LiteralPath $file -Value 'x'
        $record = switch ($Case) {
            'a file open in another program' {
                $held = [IO.File]::Open($file, 'Open', 'Read', 'None')
                try { try { $null = [IO.File]::ReadAllBytes($file) } catch { $_ } } finally { $held.Dispose() }
            }
            'a missing file' { try { $null = [IO.File]::ReadAllBytes((Join-Path $script:cause 'none.vmdk')) } catch { $_ } }
            'a move onto an existing file' {
                Set-Content -LiteralPath "$file.2" -Value 'y'
                try { Move-Item -LiteralPath "$file.2" -Destination $file -ErrorAction Stop } catch { $_ }
            }
        }
        $text = Get-DeployCause -ErrorRecord $record
        $text | Should -BeExactly "$Cause (-Verbose shows the details)"
        $text | Should -Not -Match 'Ann'
    }

    It 'passes on a message of the module and sends the message from Windows behind it to -Verbose' {
        $exception = [Management.Automation.RuntimeException]::new('it is open in another program')
        $exception.Data['PvmDetail'] = "The process cannot access the file 'X:\Ann's VM\settings.psd1'."
        $record = try { throw $exception } catch { $_ }
        $output = @(Get-DeployCause -ErrorRecord $record -Verbose 4>&1)
        @($output | Where-Object { $_ -is [string] }) | Should -BeExactly @('it is open in another program (-Verbose shows the details)')
        @($output | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | ForEach-Object { $_.Message }) |
            Should -BeExactly @("The process cannot access the file 'X:\Ann's VM\settings.psd1'.")
        # A stop's message ends with a full stop, which stays at the end.
        Get-DeployOwnMessage -ErrorRecord $record -Message 'LauncherData\settings.psd1 cannot be read: it is open in another program.' |
            Should -BeExactly 'LauncherData\settings.psd1 cannot be read: it is open in another program (-Verbose shows the details).'
    }

    It 'ends a message with the cause as a sentence of its own' {
        $record = try { throw 'in use' } catch { $_ }
        Format-DeployCause -ErrorRecord $record | Should -BeExactly 'Cause: in use.'
        $record = try { throw 'The copy of PortableVM.psm1 does not match the clone.' } catch { $_ }
        Format-DeployCause -ErrorRecord $record | Should -BeExactly 'Cause: The copy of PortableVM.psm1 does not match the clone.'
        $record = try { $null = [IO.File]::ReadAllBytes((Join-Path $script:cause 'none.vmdk')) } catch { $_ }
        Format-DeployCause -ErrorRecord $record | Should -BeExactly 'Cause: it is missing (-Verbose shows the details).'
    }
}

Describe 'Rename-DeployItem' {
    BeforeAll {
        Import-Module (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force -Global
    }

    BeforeEach {
        $script:folder = Join-Path $TestDrive "rename\Ann's VM [3]"
        Remove-Item -LiteralPath (Join-Path $TestDrive 'rename') -Recurse -Force -ErrorAction SilentlyContinue
        $null = New-Item -ItemType Directory -Path (Join-Path $script:folder 'Launcher')
        Set-Content -LiteralPath (Join-Path $script:folder 'Launcher\a.ps1') -Value 'x'
        Set-Content -LiteralPath (Join-Path $script:folder 'Start VM.cmd.new') -Value 'x'
    }

    It 'renames a folder and a file whose paths hold brackets and an apostrophe, also given a relative path' {
        # Should -Exist would read the brackets as a wildcard.
        Rename-DeployItem -Path (Join-Path $script:folder 'Launcher') -NewName 'Launcher.previous'
        Test-Path -LiteralPath (Join-Path $script:folder 'Launcher.previous\a.ps1') | Should -BeTrue
        Push-Location -LiteralPath $script:folder
        try { Rename-DeployItem -Path 'Start VM.cmd.new' -NewName 'Start VM.cmd' }
        finally { Pop-Location }
        Test-Path -LiteralPath (Join-Path $script:folder 'Start VM.cmd') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:folder 'Start VM.cmd.new') | Should -BeFalse
    }

    # Linux does not lock a file that a program holds open.
    It 'fails with an error whose cause Get-DeployCause names, without the path, when <Case>' -ForEach @(@(
            @{ Case = 'a program holds a file in the folder'; Cause = 'access is denied' }
            @{ Case = 'a program holds the file'; Cause = 'it is open in another program' }
            @{ Case = 'the item is missing'; Cause = 'it is missing' }
            @{ Case = 'the new name is taken'; Cause = 'an item of that name exists already' }
        ) | Where-Object { $onWindows -or $_.Case -notlike 'a program holds*' }) {
        $launcher = Join-Path $script:folder 'Launcher'
        $record = switch ($Case) {
            'a program holds a file in the folder' {
                $held = [IO.File]::Open((Join-Path $launcher 'a.ps1'), 'Open', 'Read', 'Read')
                try { try { Rename-DeployItem -Path $launcher -NewName 'Launcher.previous' } catch { $_ } } finally { $held.Dispose() }
            }
            'a program holds the file' {
                $file = Join-Path $script:folder 'Start VM.cmd.new'
                $held = [IO.File]::Open($file, 'Open', 'Read', 'None')
                try { try { Rename-DeployItem -Path $file -NewName 'Start VM.cmd' } catch { $_ } } finally { $held.Dispose() }
            }
            'the item is missing' { try { Rename-DeployItem -Path (Join-Path $script:folder 'none') -NewName 'Launcher.previous' } catch { $_ } }
            'the new name is taken' {
                $null = New-Item -ItemType Directory -Path (Join-Path $script:folder 'Launcher.previous')
                try { Rename-DeployItem -Path $launcher -NewName 'Launcher.previous' } catch { $_ }
            }
        }
        $text = Get-DeployCause -ErrorRecord $record
        $text | Should -BeExactly "$Cause (-Verbose shows the details)"
        $text | Should -Not -Match 'Ann'
    }

    It 'gives the cause from Windows, not a missing item, when Windows cannot read the attributes of the <Kind>' -Tag 'WindowsOnly' -ForEach @(
        @{ Kind = 'folder'; Name = 'Launcher' }
        @{ Kind = 'file'; Name = 'Start VM.cmd.new' }
    ) {
        $item = Join-Path $script:folder $Name
        $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        # Without the item's attributes and the folder's list, Directory.Exists and File.Exists
        # answer false although the item is there.
        $null = & icacls.exe $item /deny "*${sid}:(RA)"
        $null = & icacls.exe $script:folder /deny "*${sid}:(RD)"
        try {
            ([IO.Directory]::Exists($item) -or [IO.File]::Exists($item)) | Should -BeFalse
            $record = try { Rename-DeployItem -Path $item -NewName 'renamed' } catch { $_ }
        } finally {
            $null = & icacls.exe $script:folder /reset /Q
            $null = & icacls.exe $item /reset /Q
        }
        Get-DeployCause -ErrorRecord $record | Should -BeExactly 'access is denied (-Verbose shows the details)'
        Test-Path -LiteralPath $item | Should -BeTrue
    }
}

Describe 'Get-DeployVersion' {
    It 'calls a folder with neither .git nor VERSION version unknown' {
        $folder = Join-Path $TestDrive 'not-a-clone'
        $null = New-Item -ItemType Directory -Path $folder -Force
        Get-DeployVersion -RepositoryPath $folder | Should -BeExactly 'unknown'
    }

    It 'reads the version of this clone' {
        Get-DeployVersion -RepositoryPath $script:repoRoot | Should -Not -BeExactly 'unknown'
    }

    It 'reads the VERSION file of an unpacked release, which has no .git' {
        $folder = Join-Path $TestDrive 'release'
        $null = New-Item -ItemType Directory -Path $folder -Force
        $file = Join-Path $folder 'VERSION'
        [IO.File]::WriteAllText($file, "1.0.0`n")
        Get-DeployVersion -RepositoryPath $folder | Should -BeExactly 'v1.0.0'
        [IO.File]::WriteAllText($file, "1.0.0`r`n")
        Get-DeployVersion -RepositoryPath $folder | Should -BeExactly 'v1.0.0'
        [IO.File]::WriteAllText($file, '1.0.0')
        Get-DeployVersion -RepositoryPath $folder | Should -BeExactly 'v1.0.0'
    }

    It 'calls a VERSION file that is not one line with a version unknown' {
        $folder = Join-Path $TestDrive 'odd-release'
        $null = New-Item -ItemType Directory -Path $folder -Force
        $file = Join-Path $folder 'VERSION'
        foreach ($text in "1.0.0`n2.0.0`n", '', "`n", ' 1.0.0', "1.0.0 beta`n") {
            [IO.File]::WriteAllText($file, $text)
            Get-DeployVersion -RepositoryPath $folder | Should -BeExactly 'unknown' -Because "VERSION holds '$text'"
        }
    }

    It 'asks only git in a folder with .git, so the VERSION of a clone at a later commit does not name it' {
        $folder = Join-Path $TestDrive 'broken-clone'
        $null = New-Item -ItemType Directory -Path (Join-Path $folder '.git') -Force
        [IO.File]::WriteAllText((Join-Path $folder 'VERSION'), "1.0.0`n")
        Get-DeployVersion -RepositoryPath $folder | Should -BeExactly 'unknown'
    }
}

Describe 'Get-StickInventory' -Tag 'WindowsOnly' {
    BeforeAll {
        # The stick is disk 3: a guest partition, then the Data partition.
        Mock Get-InventoryPartition { [pscustomobject]@{ DiskNumber = 3; Offset = [uint64]2500000 * 512; Size = [uint64]1400000 * 512; DriveLetter = [char]'Q' } }
        Mock Get-InventoryDisk {
            [pscustomobject]@{ Number = 3; PartitionStyle = 'MBR'; Signature = [uint32]0x5CA1AB1E; LogicalSectorSize = 512; Size = [uint64]4000000 * 512; IsBoot = $false; IsSystem = $false }
        }
        Mock Get-InventoryDiskPartition {
            [pscustomobject]@{ DiskNumber = 3; Offset = [uint64]2048 * 512; Size = [uint64]2400000 * 512; DriveLetter = [char]0 }
            [pscustomobject]@{ DiskNumber = 3; Offset = [uint64]2500000 * 512; Size = [uint64]1400000 * 512; DriveLetter = [char]'Q' }
        }
        Mock Get-InventoryVolume { $null }
        Mock Get-InventoryRegistryValue { $null }
        $vmx = @('.encoding = "windows-1252"', 'displayName = "Test VM"', 'suspend.disabled = "FALSE"', 'suspend.disabled = "TRUE"',
            'uuid.action = "keep"', 'scsi0.present = "TRUE"', 'scsi0:0.present = "TRUE"', 'scsi0:0.fileName = "stick.vmdk"')
        $script:clean = Initialize-InventoryStick -Name 'clean-stick' -Vmx $vmx -Vbox (Get-TestVboxText -Body (Get-TestVboxBody)) -Registry (Get-TestRegistryText)
        $script:answers = Get-TestAnswer -Root $script:clean
    }

    It 'answers "<Name>" with <Answer> for a clean stick' -ForEach @(
        @{ Name = 'settings file read'; Answer = $true }
        @{ Name = 'LauncherData folder found'; Answer = $false }
        @{ Name = 'settings file has SchemaVersion 2'; Answer = $false }
        @{ Name = 'Launcher folder holds a settings file'; Answer = $true }
        @{ Name = 'LauncherData log found'; Answer = $false }
        @{ Name = 'LauncherData backups hold legacy copies'; Answer = $false }
        @{ Name = 'a legacy descriptor copy names a raw device'; Answer = $false }
        @{ Name = 'stick disk found from the drive letter'; Answer = $true }
        @{ Name = 'stick is MBR'; Answer = $true }
        @{ Name = 'stick signature matches StickMbrSignature'; Answer = $true }
        @{ Name = 'stick has 512-byte sectors'; Answer = $true }
        @{ Name = 'stick size matches StickSectors'; Answer = $true }
        @{ Name = 'Data partition starts at DataPartitionStart'; Answer = $true }
        @{ Name = 'Data partition ends at VmSectors'; Answer = $true }
        @{ Name = "stick is not this PC's boot or system disk"; Answer = $true }
        @{ Name = 'a partition before Data has a drive letter'; Answer = $false }
        @{ Name = 'a partition before Data has a Windows file system'; Answer = $false }
        @{ Name = 'VMware .vmx found'; Answer = $true }
        @{ Name = 'VMware .vmx has a suspended state'; Answer = $false }
        @{ Name = 'VMware .vmx has suspend.disabled = "TRUE"'; Answer = $true }
        @{ Name = 'VMware .vmx has uuid.action = "keep"'; Answer = $true }
        @{ Name = 'VMware .vmx has mainMem.useNamedFile = "FALSE"'; Answer = $false }
        @{ Name = 'VMware .vmx attaches the VMwareDisk descriptor'; Answer = $true }
        @{ Name = 'VMware folder has a .lck lock folder'; Answer = $false }
        @{ Name = 'VMware descriptor found'; Answer = $true }
        @{ Name = 'VMware descriptor names a PhysicalDrive'; Answer = $true }
        @{ Name = 'VMware descriptor has createType fullDevice'; Answer = $true }
        @{ Name = 'VMware folder has another descriptor that names a PhysicalDrive'; Answer = $false }
        @{ Name = 'VMware folder has a -pt.vmdk file'; Answer = $false }
        @{ Name = 'VMware descriptor has a .orig copy'; Answer = $false }
        @{ Name = 'VirtualBox .vbox found'; Answer = $true }
        @{ Name = 'VirtualBox .vbox parses as XML'; Answer = $true }
        @{ Name = 'VirtualBox .vbox has a saved state'; Answer = $false }
        @{ Name = 'VirtualBox .vbox attaches the VirtualBoxDisk descriptor'; Answer = $true }
        @{ Name = "VirtualBox host I/O cache is on for the descriptor's controller"; Answer = $true }
        @{ Name = 'VirtualBox descriptor has a bandwidth group'; Answer = $false }
        @{ Name = 'VirtualBox .vbox holds paths with a drive letter'; Answer = $false }
        @{ Name = 'VirtualBox.xml found'; Answer = $true }
        @{ Name = 'VirtualBox.xml parses as XML'; Answer = $true }
        @{ Name = 'VirtualBox.xml lists the VM'; Answer = $true }
        @{ Name = "VirtualBox.xml lists the VM's .vbox with a drive letter"; Answer = $true }
        @{ Name = 'VirtualBox descriptor found'; Answer = $true }
        @{ Name = 'VirtualBox descriptor has a .orig copy'; Answer = $false }
        @{ Name = 'VirtualBox files have .launcher-backup copies'; Answer = $false }
        @{ Name = 'VMware Workstation installed'; Answer = $false }
        @{ Name = 'VirtualBox installed'; Answer = $false }
    ) {
        $script:answers.ContainsKey($Name) | Should -BeTrue
        $script:answers[$Name] | Should -Be $Answer
    }

    It 'answers "<Name>" with <Answer> for a stick that has it' -ForEach @(
        @{ Name = 'a partition before Data has a drive letter'; Answer = $true }
        @{ Name = 'a partition before Data has a Windows file system'; Answer = $true }
        @{ Name = 'VMware .vmx has a suspended state'; Answer = $true }
        @{ Name = 'VMware .vmx has mainMem.useNamedFile = "FALSE"'; Answer = $true }
        @{ Name = 'VMware folder has a .lck lock folder'; Answer = $true }
        @{ Name = 'VMware folder has another descriptor that names a PhysicalDrive'; Answer = $true }
        @{ Name = 'VMware folder has a -pt.vmdk file'; Answer = $true }
        @{ Name = 'VMware descriptor has a .orig copy'; Answer = $true }
        @{ Name = 'VirtualBox .vbox has a saved state'; Answer = $true }
        @{ Name = "VirtualBox host I/O cache is on for the descriptor's controller"; Answer = $false }
        @{ Name = 'VirtualBox descriptor has a bandwidth group'; Answer = $true }
        @{ Name = 'VirtualBox .vbox holds paths with a drive letter'; Answer = $true }
        @{ Name = 'VirtualBox descriptor has a .orig copy'; Answer = $true }
        @{ Name = 'VirtualBox files have .launcher-backup copies'; Answer = $true }
        @{ Name = 'VMware Workstation installed'; Answer = $true }
        @{ Name = 'VirtualBox installed'; Answer = $true }
    ) {
        $vmx = @('checkpoint.vmState = "Test VM.vmss"', 'mainMem.useNamedFile = "FALSE"', 'scsi0:0.present = "TRUE"', 'scsi0:0.fileName = "stick.vmdk"')
        $vbox = Get-TestVboxText -Machine ' stateFile="Snapshots\x.sav" snapshotFolder="Q:\Snapshots"' -Body (Get-TestVboxBody -Cache 'false' -Device ' bandwidthGroup="Limit"')
        $root = Initialize-InventoryStick -Name 'flagged-stick' -Vmx $vmx -Vbox $vbox -Registry (Get-TestRegistryText)
        $null = New-Item -ItemType Directory -Path (Join-Path $root 'VMware\Test VM.vmx.lck') -Force
        Write-TestFile -Path (Join-Path $root 'VMware\old.vmdk') -Text 'RW 9 FLAT "\\.\PhysicalDrive1" 0'
        Write-TestFile -Path (Join-Path $root 'VMware\stick-pt.vmdk') -Text 'partition table'
        Write-TestFile -Path (Join-Path $root 'VMware\stick.vmdk.orig') -Text 'old'
        Write-TestFile -Path (Join-Path $root 'VirtualBox\Test VM\stick.vmdk.orig') -Text 'old'
        Write-TestFile -Path (Join-Path $root 'VirtualBox\VirtualBox.xml.launcher-backup') -Text 'old'
        Write-TestFile -Path (Join-Path $root 'Programs\vmware.exe') -Text ''
        Write-TestFile -Path (Join-Path $root 'Programs\VBoxManage.exe') -Text ''
        Mock Get-InventoryDiskPartition {
            [pscustomobject]@{ DiskNumber = 3; Offset = [uint64]2048 * 512; Size = [uint64]2400000 * 512; DriveLetter = [char]'F' }
            [pscustomobject]@{ DiskNumber = 3; Offset = [uint64]2500000 * 512; Size = [uint64]1400000 * 512; DriveLetter = [char]'Q' }
        }
        Mock Get-InventoryVolume { [pscustomobject]@{ FileSystem = 'NTFS' } }
        Mock Get-InventoryRegistryValue { Join-Path $TestDrive 'flagged-stick\Programs' }
        (Get-TestAnswer -Root $root)[$Name] | Should -Be $Answer
    }

    It 'reads the settings from LauncherData, else from Launcher' {
        $root = Join-Path $TestDrive 'settings-stick'
        Get-InventorySettingsPath -Root $root | Should -BeExactly (Join-Path $root 'LauncherData\settings.psd1')
        Write-TestFile -Path (Join-Path $root 'Launcher\settings.psd1') -Text (Get-TestSettingsText)
        Get-InventorySettingsPath -Root $root | Should -BeExactly (Join-Path $root 'Launcher\settings.psd1')
        Write-TestFile -Path (Join-Path $root 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text)
        Get-InventorySettingsPath -Root $root | Should -BeExactly (Join-Path $root 'LauncherData\settings.psd1')
    }

    It 'answers the LauncherData checks for a migrated stick, and finds a legacy copy that still names a raw device' {
        $root = Initialize-InventoryStick -Name 'migrated-stick' -Vmx @() -Vbox (Get-TestVboxText -Body (Get-TestVboxBody)) -Registry (Get-TestRegistryText)
        Remove-Item -LiteralPath (Join-Path $root 'Launcher\settings.psd1')
        Write-TestFile -Path (Join-Path $root 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text)
        Write-TestFile -Path (Join-Path $root 'LauncherData\logs\launcher.log') -Text "a line`r`n"
        Write-TestFile -Path (Join-Path $root 'LauncherData\backups\legacy\VMware\stick.vmdk.orig') -Text (Get-TestDescriptorText -Device '\\.\PortableVM-disarmed')
        Write-TestFile -Path (Join-Path $root 'LauncherData\backups\legacy\VirtualBox\VirtualBox.xml.launcher-backup') -Text '<VirtualBox/>'
        $answers = Get-TestAnswer -Root $root -SettingsPath (Get-InventorySettingsPath -Root $root)
        $answers['settings file read'] | Should -BeTrue
        $answers['LauncherData folder found'] | Should -BeTrue
        $answers['settings file has SchemaVersion 2'] | Should -BeTrue
        $answers['Launcher folder holds a settings file'] | Should -BeFalse
        $answers['LauncherData log found'] | Should -BeTrue
        $answers['LauncherData backups hold legacy copies'] | Should -BeTrue
        $answers['a legacy descriptor copy names a raw device'] | Should -BeFalse
        Write-TestFile -Path (Join-Path $root 'LauncherData\backups\legacy\VirtualBox\Test VM\stick.vmdk.orig') -Text (Get-TestDescriptorText -Device '\\?\PhysicalDrive2')
        (Get-TestAnswer -Root $root -SettingsPath (Get-InventorySettingsPath -Root $root))['a legacy descriptor copy names a raw device'] | Should -BeTrue
    }

    It 'counts a disk entry as attached only when it is switched on' {
        $vbox = Get-TestVboxText -Body (Get-TestVboxBody)
        $off = Initialize-InventoryStick -Name 'off-stick' -Vmx @('scsi0:0.present = "FALSE"', 'scsi0:0.fileName = "stick.vmdk"') -Vbox $vbox -Registry (Get-TestRegistryText)
        (Get-TestAnswer -Root $off)['VMware .vmx attaches the VMwareDisk descriptor'] | Should -BeFalse
        $controllerOff = Initialize-InventoryStick -Name 'controller-off-stick' -Vmx @('scsi0.present = "FALSE"', 'scsi0:0.present = "TRUE"', 'scsi0:0.fileName = "stick.vmdk"') -Vbox $vbox -Registry (Get-TestRegistryText)
        (Get-TestAnswer -Root $controllerOff)['VMware .vmx attaches the VMwareDisk descriptor'] | Should -BeFalse
        $unsaid = Initialize-InventoryStick -Name 'unsaid-stick' -Vmx @('scsi0:0.fileName = "stick.vmdk"') -Vbox $vbox -Registry (Get-TestRegistryText)
        (Get-TestAnswer -Root $unsaid)['VMware .vmx attaches the VMwareDisk descriptor'] | Should -BeNullOrEmpty
    }

    It 'reads the VirtualBox attachment from the current state, not from a snapshot' {
        $snapshot = "<Snapshot uuid=`"{5ca1ab1e-0000-4000-8000-000000000003}`" name=`"x`">$(Get-TestVboxBody -Registered $false)</Snapshot>"
        $body = '    <MediaRegistry><HardDisks><HardDisk uuid="{5ca1ab1e-0000-4000-8000-000000000002}" location="stick.vmdk" format="VMDK"/></HardDisks></MediaRegistry>' + $snapshot
        $root = Initialize-InventoryStick -Name 'snapshot-stick' -Vmx @() -Vbox (Get-TestVboxText -Body $body) -Registry (Get-TestRegistryText)
        $answers = Get-TestAnswer -Root $root
        $answers['VirtualBox .vbox attaches the VirtualBoxDisk descriptor'] | Should -BeFalse
        $answers["VirtualBox host I/O cache is on for the descriptor's controller"] | Should -BeNullOrEmpty
    }

    It 'finds a descriptor registered in the global media registry of VirtualBox.xml' {
        $media = '<MediaRegistry><HardDisks><HardDisk uuid="{5ca1ab1e-0000-4000-8000-000000000002}" location="Test VM\stick.vmdk" format="VMDK"/></HardDisks></MediaRegistry>'
        $root = Initialize-InventoryStick -Name 'global-stick' -Vmx @() -Vbox (Get-TestVboxText -Body (Get-TestVboxBody -Registered $false)) -Registry (Get-TestRegistryText -Media $media)
        (Get-TestAnswer -Root $root)['VirtualBox .vbox attaches the VirtualBoxDisk descriptor'] | Should -BeTrue
    }

    It 'skips a medium location that is no file path and carries on' {
        $body = '    <MediaRegistry><HardDisks><HardDisk uuid="{5ca1ab1e-0000-4000-8000-000000000004}" location="host|target" format="iSCSI"/>' +
        '<HardDisk uuid="{5ca1ab1e-0000-4000-8000-000000000002}" location="stick.vmdk" format="VMDK"/></HardDisks></MediaRegistry>' + (Get-TestVboxBody -Registered $false)
        $root = Initialize-InventoryStick -Name 'iscsi-stick' -Vmx @() -Vbox (Get-TestVboxText -Body $body) -Registry (Get-TestRegistryText)
        $answers = Get-TestAnswer -Root $root
        $answers['VirtualBox .vbox attaches the VirtualBoxDisk descriptor'] | Should -BeTrue
        $answers.ContainsKey('VirtualBox installed') | Should -BeTrue
    }

    It 'reports only names and yes, no or unknown, never a value from the stick' {
        $lines = @(Get-StickInventory -Root $script:clean -SettingsPath (Join-Path $script:clean 'Launcher\settings.psd1') | ForEach-Object { Format-InventoryLine -Check $_ })
        $lines.Count | Should -BeGreaterThan 30
        $lines | Where-Object { $_ -notmatch '^Get-StickInventory: [^:]+: (yes|no|unknown)$' } | Should -BeNullOrEmpty
        $text = $lines -join "`n"
        foreach ($value in '5CA1AB1E', '5ca1ab1e', 'Test VM', 'stick.vmdk', $script:clean) { $text.Contains($value) | Should -BeFalse }
    }

    It 'answers no for a drive letter that no partition has, and unknown for what it cannot read' {
        Mock Get-InventoryPartition { Write-Error -Message 'No partition has that drive letter.' -Category ObjectNotFound -ErrorAction Stop }
        $answers = Get-TestAnswer -Root (Join-Path $TestDrive 'no-such-stick') -SettingsPath (Join-Path $TestDrive 'missing.psd1')
        $answers['settings file read'] | Should -BeFalse
        $answers['stick disk found from the drive letter'] | Should -BeFalse
        $answers['stick is MBR'] | Should -BeNullOrEmpty
        $answers['VMware .vmx found'] | Should -BeNullOrEmpty
        $answers['VirtualBox .vbox found'] | Should -BeNullOrEmpty

        Mock Get-InventoryPartition { throw 'The storage service is not available.' }
        (Get-TestAnswer -Root $script:clean)['stick disk found from the drive letter'] | Should -BeNullOrEmpty
    }
}

Describe 'Compare-StickDryRun: kinds of log lines' {
    It 'calls <Message> "<Kind>"' -ForEach @(
        @{ Message = '----- Start VM (dry run) -----'; Kind = 'start line (dry run)' }
        @{ Message = '----- Start VM -----'; Kind = 'start line' }
        @{ Message = '----- End (dry run): exit code 0 -----'; Kind = 'end line (dry run), exit code 0' }
        @{ Message = '----- End: exit code 1 -----'; Kind = 'end line, exit code 1' }
        @{ Message = 'Launcher version v2'; Kind = 'version line: this clone' }
        @{ Message = 'Launcher version v1'; Kind = 'version line: another version' }
        @{ Message = 'Timings: setup 4 ms, total 9 ms'; Kind = 'timings line' }
        @{ Message = 'Note: the earlier lines of the log are in launcher-20260102-030405.log.'; Kind = 'note: the earlier lines were moved aside' }
        @{ Message = 'Note: the log could not be moved aside, because access is denied; this run adds to it.'; Kind = 'note: the log could not be moved aside' }
        @{ Message = 'Note: an earlier run of the launcher ended without releasing its lock; this run took the lock over.'; Kind = 'note: lock taken over' }
        @{ Message = 'Note: Memory Integrity is on, so the VM runs on top of Hyper-V (slower than native).'; Kind = 'note: Memory Integrity' }
        @{ Message = 'Waiting up to 30 s for VirtualBox''s background service (VBoxSVC) to end'; Kind = 'waiting for VBoxSVC' }
        @{ Message = 'Stick found: disk 3 (\\.\PhysicalDrive3), drive Q:, ID 5CA1AB1E'; Kind = 'stick found' }
        @{ Message = 'Saved state found: suspended in VMware'; Kind = 'saved state found: suspended in VMware' }
        @{ Message = 'Using VirtualBox'; Kind = 'using VirtualBox' }
        @{ Message = 'Already running in VMware.'; Kind = 'already running in VMware' }
        @{ Message = 'VirtualBox VM state: poweroff'; Kind = 'VirtualBox VM state: poweroff' }
        @{ Message = 'stick.vmdk already points at the stick'; Kind = 'descriptor already points at the stick' }
        @{ Message = 'stick.vmdk -> RW 2500000 FLAT "\\.\PhysicalDrive3" 0 | RW 1400000 ZERO'; Kind = 'descriptor would be pointed at the stick' }
        @{ Message = 'Creating stick.vmdk -> RW 2500000 FLAT "\\.\PhysicalDrive3" 0'; Kind = 'descriptor would be created' }
        @{ Message = 'stick.vmdk: rewritten because the disk device and the createType line differ'; Kind = 'reason for the descriptor rewrite' }
        @{ Message = 'Test VM.vbox: drive letter OK'; Kind = 'the .vbox file: drive letter OK' }
        @{ Message = 'VirtualBox.xml: paths moved to drive Q:'; Kind = 'VirtualBox.xml: paths would move to the drive letter' }
        @{ Message = 'DRY RUN - would start Q:\VMware\Test VM.vmx with VMware Workstation (Q:\Programs\VMware)'; Kind = 'would start with VMware Workstation' }
        @{ Message = 'DRY RUN - a real start would ask whether to resume the saved state in VMware.'; Kind = 'a real start would ask whether to resume' }
        @{ Message = 'DRY RUN - a real start would ask whether to set it right: A write of Q:\VMware\stick.vmdk did not finish. To set it right, rename stick.vmdk.pvm-old back to stick.vmdk.'
            Kind = 'a real start would ask whether to set right a write that did not finish'
        }
        @{ Message = 'Fix confirmed: A write of Q:\VMware\stick.vmdk did not finish. To set it right, remove stick.vmdk.pvm-tmp; stick.vmdk itself is whole.'; Kind = 'fix of a write that did not finish confirmed' }
        @{ Message = 'Moved aside: Q:\VMware\stick.vmdk.pvm-tmp -> Q:\LauncherData\backups\removed\20261112-101530\VMware\stick.vmdk.pvm-tmp'; Kind = 'a file the fix moved aside' }
        @{ Message = 'Renamed: Q:\VMware\stick.vmdk.pvm-old -> Q:\VMware\stick.vmdk'; Kind = 'a file the fix renamed' }
        @{ Message = 'VM size OK: 7 CPUs, 16384 MB'; Kind = 'VM size OK' }
        @{ Message = 'VM size: 6 CPUs, 12288 MB -> 7 CPUs, 16384 MB (this PC: 8 cores, 16 threads, 32768 MB)'; Kind = 'VM size changes' }
        @{ Message = 'VM size left as it is, because VmSizing in settings.psd1 is Off.'; Kind = 'VM size left as it is' }
        @{ Message = 'Note: this PC is small for the VM; with it running, the PC keeps less than 6 GB of memory or no core of its own.'; Kind = 'note: a PC small for the VM' }
        @{ Message = 'Note: this PC has less free memory than the VM''s size and 2 GB more; close other programs if the VM is slow.'; Kind = 'note: little free memory' }
        @{ Message = 'Note: HideDataPartition is no longer used: in VMware and in VirtualBox, the guest sees the Data partition as zeros.'; Kind = 'note: HideDataPartition no longer used' }
        @{ Message = 'Note: ProtectBootArea is no longer used: in VMware and in VirtualBox, the guest can write the stick''s boot area.'; Kind = 'note: ProtectBootArea no longer used' }
        @{ Message = 'stick.vmdk -> RW 2500000 FLAT "\\.\PhysicalDrive3" 0 | RW 1400000 ZERO'; Kind = 'descriptor would be pointed at the stick' }
        @{ Message = 'stick.vmdk: rewritten because the disk device, a size and the number of extents differ'; Kind = 'reason for the descriptor rewrite' }
        @{ Message = 'Started with VirtualBox 7.1.4r165100'; Kind = 'started with VirtualBox' }
        @{ Message = 'Running in VMware; the launcher watches the VM and points its disk file away from the stick when it ends'; Kind = 'watching the VM in VMware' }
        @{ Message = 'Running in VirtualBox; the launcher watches the VM and points its disk file away from the stick when it ends'; Kind = 'watching the VM in VirtualBox' }
        @{ Message = 'The VM has ended, after 42 min'; Kind = 'the VM ended' }
        @{ Message = 'stick.vmdk: pointed away from the stick'; Kind = 'descriptor pointed away from the stick' }
        @{ Message = 'stick.vmdk: pointed at the stick again after the VM ended, so the launcher pointed it away once more'; Kind = 'descriptor armed again after the VM ended' }
        @{ Message = 'stick.vmdk: pointed at the stick again after the VM ended'; Kind = 'descriptor armed again after the VM ended' }
        @{ Message = 'Note: the old version of stick.vmdk could not be removed at first, but is gone now'; Kind = 'note: an old version of a file went late' }
        @{ Message = 'Note: the old version of stick.vmdk.previous.orig could not be removed at first, but is gone now'; Kind = 'note: an old version of a file went late' }
        @{ Message = 'Note: stick.vmdk could not be pointed away from the stick: it holds a disk line that the launcher cannot read'; Kind = 'note: a disk file could not be pointed away from the stick' }
        @{ Message = 'Note: stick.vmdk is pointed away from the stick, but a write of it did not finish: x'; Kind = 'note: a disk file is pointed away, but its write did not finish' }
        @{ Message = 'Note: stick.vmdk could not be pointed away from the stick: Access to the path is denied.'; Kind = 'note: a disk file could not be pointed away from the stick' }
        @{ Message = 'Note: stick.vmdk is pointed away from the stick, but the system did not say that this is on the disk: x'; Kind = 'note: a disk file is pointed away, but not confirmed on the disk' }
        @{ Message = 'Stick found: on Linux, ID 5CA1AB1E'; Kind = 'stick found' }
        @{ Message = 'Note: the launcher could not check whether the VM runs, so it checks again: Call cancelled'; Kind = 'note: a check whether the VM runs failed' }
        @{ Message = "Note: stick.vmdk could not be read once more after VirtualBox's background service ended: Could not find file."; Kind = 'note: a disk file could not be read once more' }
        @{ Message = "Note: VirtualBox's background service still ran 60 s after the VM ended, so the launcher read stick.vmdk once more without waiting longer"; Kind = 'note: the background service still ran after the VM ended' }
        @{ Message = 'Note: VBoxManage could not tell its version: x'; Kind = 'note: VBoxManage could not tell its version' }
        @{ Message = 'DRY RUN - would ask for the administrator password, for access to the stick''s disk'; Kind = 'a real start would ask for the administrator password' }
        @{ Message = 'Asking for the administrator password, for access to the stick''s disk until it is unplugged'; Kind = 'asking for the administrator password' }
        @{ Message = 'Access to the stick''s disk given until it is unplugged'; Kind = 'access to the stick''s disk given' }
        @{ Message = 'Could not record which VirtualBox starts the VM: Kelda'; Kind = 'note: the record of the VirtualBox start could not be written' }
        @{ Message = 'Removed what a cut-off write of the VirtualBox record left beside it'; Kind = 'what a cut-off write of the VirtualBox record left was removed' }
        @{ Message = 'DRY RUN - would add the VM to VirtualBox''s VM list for Linux'; Kind = 'would add the VM to the VM list for Linux' }
        @{ Message = 'Added the VM to VirtualBox''s VM list for Linux'; Kind = 'added the VM to the VM list for Linux' }
        @{ Message = 'DRY RUN - would start VM {5ca1ab1e-0000-4000-8000-000000000001} with VirtualBox (/usr/lib/virtualbox)'; Kind = 'would start with VirtualBox' }
        @{ Message = 'DRY RUN - no VirtualBox disk file to point at the stick'; Kind = 'no VirtualBox disk file to point at the stick' }
        @{ Message = 'DRY RUN - no VMware disk file to point at the stick'; Kind = 'no VMware disk file to point at the stick' }
    ) {
        Get-CompareKind -Message $Message -Version 'v2' | Should -BeExactly $Kind
    }

    It 'tells a path below a folder from one beside it, with the separator of this system' {
        $root = Join-Path $TestDrive 'clone'
        Test-CompareBelow -Path (Join-Path (Join-Path $root 'a') 'b') -Folder $root | Should -BeTrue
        Test-CompareBelow -Path $root -Folder ($root + [IO.Path]::DirectorySeparatorChar) | Should -BeTrue
        Test-CompareBelow -Path ($root + 'x') -Folder $root | Should -BeFalse
    }

    It 'shows no text of an unknown line, a stop, an error line or a would-stop' {
        foreach ($message in @('Hello Kelda from the guest', 'STOPPED: the disk Kelda-7 is not the stick', 'Error detail: System.IO.IOException: Kelda',
                'DRY RUN - a real start would stop here: Kelda is gone', 'VirtualBox VM state: "Kelda is running"', 'Launcher version Kelda')) {
            Get-CompareKind -Message $message | Should -Not -Match 'Kelda'
        }
        Get-CompareKind -Message 'Hello Kelda' | Should -BeExactly 'other line'
        Get-CompareKind -Message 'STOPPED: Kelda' | Should -BeExactly 'STOPPED line'
        Get-CompareKind -Message 'Note: Kelda: rewritten because x' | Should -BeExactly 'other line'
    }

    It 'reads the message after the first two spaces, and keeps only the lines two launchers must log alike' {
        Get-CompareLogMessage -Line '2026-01-02T03:04:05.678+01:00 [42]  Using VMware' | Should -BeExactly 'Using VMware'
        $lines = @('Launcher version v1', 'Using VMware', 'Waiting up to 30 s for VBoxSVC', 'Timings: total 3 ms', 'Note: the earlier lines of the log are in launcher-20260102-030405.log.', 'Stick found: x',
            'Note: this PC has less free memory than the VM''s size and 2 GB more; close other programs if the VM is slow.') |
            ForEach-Object { "2026-01-02T03:04:05.678+01:00 [42]  $_" }
        Get-CompareDecision -Lines $lines | Should -BeExactly @('Using VMware', 'Stick found: x')
    }
}

Describe 'Compare-StickDryRun: the comparison of two dry runs' {
    BeforeAll {
        # Return the messages $Messages as log lines.
        function ConvertTo-TestLogLine {
            param([string[]]$Messages)
            @($Messages | ForEach-Object { "2026-01-02T03:04:05.678+01:00 [42]  $_" })
        }

        # Return one pair named $Name with the messages $Before and $After and the exit codes.
        function Get-TestPair {
            param([string[]]$Before, [string[]]$After, [int]$BeforeExit = 0, [int]$AfterExit = 0, [string]$Name = 'as configured')
            [pscustomobject]@{ Name = $Name; Before = ConvertTo-TestLogLine $Before; After = ConvertTo-TestLogLine $After; BeforeExit = $BeforeExit; AfterExit = $AfterExit }
        }

        # Return the expectations $Text as the tool reads them.
        function Get-TestExpected {
            param([string[]]$Text)
            @($Text | ForEach-Object { ConvertFrom-CompareExpectation -Text $_ })
        }

        $script:run = @('----- Start VM (dry run) -----', 'Launcher version v1', 'Stick found: disk 3, ID 5CA1AB1E', 'Using VMware', 'stick.vmdk already points at the stick',
            'DRY RUN - would start x.vmx with VMware Workstation (y)', 'Timings: total 3 ms', '----- End (dry run): exit code 0 -----')
    }

    It 'passes runs that differ only in the version, Timings and a wait line' {
        $after = @($script:run[0], 'Launcher version v2') + $script:run[2..5] + @('Waiting up to 30 s for x', 'Timings: total 9 ms', $script:run[7])
        $result = Test-CompareChange -Pairs @(Get-TestPair -Before $script:run -After $after) -Version 'v2'
        $result.Problems | Should -BeNullOrEmpty
        $result.Lines | Should -Contain '  as configured: lines that differ, apart from the version, Timings and a wait line: 0 of 6/6; exit codes 0 and 0'
    }

    It 'fails on a changed, a missing and an extra line, and names only their kinds' -ForEach @(
        @{ Case = 'changed'; Edit = { param($r) $r[2] = 'Stick found: disk 4, ID 5CA1AB1E'; $r }; Kinds = 'stick found => stick found' }
        @{ Case = 'missing'; Edit = { param($r) @($r | Where-Object { $_ -ne 'Using VMware' }) }; Kinds = 'using VMware =>' }
        @{ Case = 'extra'; Edit = { param($r) @($r[0..3]) + @('Note: Memory Integrity is on.') + @($r[4..7]) }; Kinds = '=> note: Memory Integrity' }
    ) {
        $after = & $Edit @($script:run)
        $result = Test-CompareChange -Pairs @(Get-TestPair -Before $script:run -After $after)
        $result.Problems | Should -BeExactly @('the dry runs (as configured) differ in 1 line(s) that no -ExpectChange names')
        $result.Lines | Should -Contain "  as configured: unexpected change: '$Kinds'"
        ($result.Lines -join "`n") | Should -Not -Match '5CA1AB1E|disk 4'
    }

    It 'aligns the lines around an added one, so the lines after it do not count as changed' {
        $after = @($script:run[0..2]) + @('Note: Memory Integrity is on.') + @($script:run[3..7])
        @(Get-CompareDifference -Before (Get-CompareDecision -Lines (ConvertTo-TestLogLine $script:run)) -After (Get-CompareDecision -Lines (ConvertTo-TestLogLine $after))).Count | Should -Be 1
    }

    It 'passes an expected change on that one line, and fails it when it happens twice in one pair' {
        $after = @($script:run)
        $after[4] = 'stick.vmdk -> RW 2500000 FLAT "\\.\PhysicalDrive3" 0'
        $expected = Get-TestExpected 'descriptor already points at the stick => descriptor would be pointed at the stick'
        $result = Test-CompareChange -Pairs @(Get-TestPair -Before $script:run -After $after) -Expected $expected
        $result.Problems | Should -BeNullOrEmpty
        $result.Lines | Should -Contain "  as configured: expected change: 'descriptor already points at the stick => descriptor would be pointed at the stick'"

        $twice = @($script:run[0..4]) + @('other.vmdk already points at the stick') + @($script:run[5..7])
        $twiceAfter = @($after[0..4]) + @('other.vmdk -> RW 1 FLAT "x" 0') + @($after[5..7])
        (Test-CompareChange -Pairs @(Get-TestPair -Before $twice -After $twiceAfter) -Expected $expected).Problems |
            Should -BeExactly @('the dry runs (as configured) differ in 1 line(s) that no -ExpectChange names')
    }

    It 'lets an expectation match once in each pair, and fails one that did not happen' {
        $after = @($script:run)
        $after[4] = 'stick.vmdk -> RW 1 FLAT "x" 0'
        $expected = Get-TestExpected 'descriptor already points at the stick => descriptor would be pointed at the stick', '=> note: Memory Integrity'
        $pairs = @((Get-TestPair -Before $script:run -After $after), (Get-TestPair -Before $script:run -After $after -Name 'VirtualBox'))
        (Test-CompareChange -Pairs $pairs -Expected $expected).Problems | Should -BeExactly @("the expected change '=> note: Memory Integrity' did not happen")
    }

    It 'fails runs whose exit codes differ' {
        (Test-CompareChange -Pairs @(Get-TestPair -Before $script:run -After $script:run -AfterExit 1)).Problems | Should -BeExactly @('the dry runs (as configured) ended with different exit codes')
    }

    It 'reads an expectation for a changed, an added and a removed line, and refuses any other form' {
        (ConvertFrom-CompareExpectation -Text 'stick found => stick found').Text | Should -BeExactly 'stick found => stick found'
        $added = ConvertFrom-CompareExpectation -Text '=> note: Memory Integrity'
        $added.Before | Should -BeExactly ''
        $added.Text | Should -BeExactly '=> note: Memory Integrity'
        (ConvertFrom-CompareExpectation -Text 'using VMware =>').Text | Should -BeExactly 'using VMware =>'
        foreach ($bad in @('stick found', ' => ', 'a => b => c', '')) {
            { ConvertFrom-CompareExpectation -Text $bad } | Should -Throw '*is not of the form*'
        }
    }
}

Describe 'Compare-StickDryRun: files and the listing' -Tag 'WindowsOnly' {
    BeforeEach {
        $script:folder = Join-Path $TestDrive 'files'
        Remove-Item -LiteralPath $script:folder -Recurse -Force -ErrorAction SilentlyContinue
        Write-TestFile -Path (Join-Path $script:folder 'Launcher\Start-PortableVM.ps1') -Text '# script'
        Write-TestFile -Path (Join-Path $script:folder 'Launcher\VERSION') -Text "v1`n"
        Write-TestFile -Path (Join-Path $script:folder 'LauncherData\logs\launcher.log') -Text 'line'
        Write-TestFile -Path (Join-Path $script:folder 'VMware\Test VM.vmx') -Text 'displayName = "Test VM"'
        Write-TestFile -Path (Join-Path $script:folder 'Private Name\diary.txt') -Text 'mine'
        Write-TestFile -Path (Join-Path $script:folder 'Launcher.before-v0\Start-PortableVM.ps1') -Text '# old'
        Write-TestFile -Path (Join-Path $script:folder 'System Volume Information\tracking.log') -Text 'windows'
        Write-TestFile -Path (Join-Path $script:folder 'Start VM.cmd') -Text "start `"`" -File `"%~dp0Launcher\Start-PortableVM.ps1`"`r`n"
        Write-TestFile -Path (Join-Path $script:folder 'Old Start.cmd') -Text "start `"`" -File `"%~dp0Launcher\Start-PortableVM.ps1`"`r`n"
    }

    It 'finds a changed, an added and a removed file, apart from the folders and names it leaves out' {
        $before = @(Get-CompareManifest -Target $script:folder)
        @($before | Where-Object { $_.Path -like 'System Volume Information*' }) | Should -BeNullOrEmpty
        Write-TestFile -Path (Join-Path $script:folder 'VMware\Test VM.vmx') -Text 'changed'
        Write-TestFile -Path (Join-Path $script:folder 'VMware\new.vmdk') -Text 'new'
        Remove-Item -LiteralPath (Join-Path $script:folder 'Private Name\diary.txt')
        Write-TestFile -Path (Join-Path $script:folder 'Launcher\Start-PortableVM.ps1') -Text '# changed'
        Write-TestFile -Path (Join-Path $script:folder 'LauncherData\logs\launcher.log') -Text 'more'
        Write-TestFile -Path (Join-Path $script:folder 'Start VM.cmd') -Text 'changed'
        $after = @(Get-CompareManifest -Target $script:folder)
        $change = Get-CompareFileChange -Before $before -After $after -Prefixes @('Launcher\', 'LauncherData\logs\') -Names 'Start VM.cmd'
        $change.Changed | Should -BeExactly @('VMware\Test VM.vmx')
        $change.Added | Should -BeExactly @('VMware\new.vmdk')
        $change.Removed | Should -BeExactly @('Private Name\diary.txt')
        $change.Count | Should -Be 4
    }

    It 'lists every top-level name, shows only known names, and counts the kinds of files' {
        $listing = Get-CompareListing -Target $script:folder -Manifest @(Get-CompareManifest -Target $script:folder) -Version 'v1'
        $listing.Lines | Should -BeExactly @(
            '  Launcher: folder, a launcher copy of this clone, 2 file(s): .ps1 1, no extension 1'
            '  other folder 1: folder, a launcher copy without VERSION, 1 file(s): .ps1 1'
            '  LauncherData: folder, 1 file(s): .log 1'
            '  other file 1: file (.cmd, starts the launcher)'
            '  other folder 2: folder, 1 file(s): .txt 1'
            '  Start VM.cmd: file (.cmd, starts the launcher)'
            '  System Volume Information: folder of Windows, not read'
            '  VMware: folder, 1 file(s): .vmx 1'
        )
        $listing.Labels['Private Name'] | Should -BeExactly 'other folder 2'
        ($listing.Lines -join "`n") | Should -Not -Match 'Private|diary|before-v0|Old Start|Test VM'
    }

    It 'counts what a write or deploy that did not finish left, but not what a guided fix put aside' {
        Write-TestFile -Path (Join-Path $script:folder 'VMware\stick.vmdk.pvm-tmp') -Text 'x'
        Write-TestFile -Path (Join-Path $script:folder 'LauncherData\backups\removed\20261112-101530\VMware\stick.vmdk.pvm-old') -Text 'x'
        $null = New-Item -ItemType Directory -Path (Join-Path $script:folder 'Launcher.new')
        Get-CompareLeftover -Target $script:folder -Manifest @(Get-CompareManifest -Target $script:folder) | Should -BeExactly @('Launcher.new', '1 .pvm-tmp or .pvm-old file(s)')
    }

    It 'masks paths, numbers, UUIDs and the names it is given in the deploy''s lines' {
        Format-CompareSafe -Text 'Deploy-PortableVM: X:\Kelda\stick 12345678 5ca1ab1e-0000-4000-8000-000000000001 Kelda VM, \\server\share' -Private 'Kelda VM' |
            Should -BeExactly 'Deploy-PortableVM: <path> <number> <uuid> <private>, <path>'
        Format-CompareSafe -Text 'Deploy-PortableVM: deployed 1234567 (Update), 7654321' -Version '1234567' |
            Should -BeExactly 'Deploy-PortableVM: deployed 1234567 (Update), <number>'
    }
}

Describe 'Compare-StickDryRun: a check on a scratch stick' -Tag 'WindowsOnly' {
    BeforeAll {
        # Write-PvmFile and Get-PvmAnsiEncoding come from the launcher's module.
        Import-Module -Name (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force -Global -DisableNameChecking

        # Write the folder $Path as a deploy of version $Version leaves it, without the .cmd.
        function Initialize-TestCompareCopy {
            param([string]$Path, [string]$Version)
            $null = New-Item -ItemType Directory -Path $Path -Force
            $lines = foreach ($name in 'Start-PortableVM.ps1', 'PortableVM.psm1') {
                $file = Join-Path $Path $name
                [IO.File]::WriteAllText($file, "# $name of $Version`r`n", $script:utf8)
                '{0}  {1}' -f (Get-DeployHash -Path $file), $name
            }
            [IO.File]::WriteAllText((Join-Path $Path 'SHA256SUMS'), (($lines -join "`n") + "`n"), [Text.Encoding]::ASCII)
            [IO.File]::WriteAllText((Join-Path $Path 'VERSION'), "$Version`n", [Text.Encoding]::ASCII)
        }

        # Return the messages of a dry run with the launcher of version $Version and the hypervisor
        # $Hypervisor; $script:runEdit, when set, changes those of the version $script:editVersion.
        function Get-TestRunMessage {
            param([string]$Version, [string]$Hypervisor)
            $program = if ($Hypervisor -eq 'VirtualBox') { 'VirtualBox' } else { 'VMware Workstation' }
            $messages = @('----- Start VM (dry run) -----', "Launcher version $Version", 'Stick found: disk 3 (\\.\PhysicalDrive3), drive Q:, ID 5CA1AB1E',
                "Using $(if ($Hypervisor -eq 'VirtualBox') { 'VirtualBox' } else { 'VMware' })", 'stick.vmdk already points at the stick',
                "DRY RUN - would start Q:\Kelda\Test VM.vmx with $program (Q:\Programs)", 'Timings: setup 1 ms, total 9 ms', '----- End (dry run): exit code 0 -----')
            if ($script:runEdit -and $Version -eq $script:editVersion) { $messages = & $script:runEdit $messages }
            $messages
        }

        # Stand in for the launcher's dry run on the stick $Target: append the lines of a run to its
        # log as the launcher writes them, for the version in Launcher and the settings' Hypervisor.
        function Add-TestRun {
            param([string]$Target)
            $version = [IO.File]::ReadAllText((Join-Path $Target 'Launcher\VERSION')).Trim()
            $settings = [IO.File]::ReadAllText((Join-Path $Target 'LauncherData\settings.psd1'))
            $hypervisor = if ($settings -match "Hypervisor = 'VirtualBox'") { 'VirtualBox' } else { 'Auto' }
            $script:hypervisors += $hypervisor
            $log = Join-Path $Target 'LauncherData\logs\launcher.log'
            $null = New-Item -ItemType Directory -Path (Split-Path $log) -Force
            $text = (@(Get-TestRunMessage -Version $version -Hypervisor $hypervisor | ForEach-Object { "2026-01-02T03:04:05.678+01:00 [$PID]  $_" }) -join "`r`n") + "`r`n"
            [IO.File]::AppendAllText($log, $text, (Get-PvmAnsiEncoding))
        }

        # Run the check on the scratch stick with the arguments $Arguments; return its result.
        function Invoke-TestCompare {
            param([hashtable]$Arguments = @{})
            $script:run = Join-Path $script:out ('run-' + [Guid]::NewGuid().ToString('N'))
            $null = New-Item -ItemType Directory -Path $script:run
            Invoke-StickCompare -RepositoryPath $script:clone -Target $script:stick -OutputFolder $script:out -Folder $script:run @Arguments
        }

        # Return every file below the scratch stick, other than its log, with its hash.
        function Get-TestStickState {
            @(Get-TestTree -Root $script:stick | Where-Object { $_ -notlike 'LauncherData\logs*' })
        }
    }

    BeforeEach {
        Initialize-TestClone
        $script:stick = Join-Path $TestDrive 'cstick'
        $script:out = Join-Path $TestDrive 'checks'
        foreach ($folder in $script:stick, $script:out) { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue }
        $null = New-Item -ItemType Directory -Path $script:out
        Write-TestFile -Path (Join-Path $script:stick 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text)
        Write-TestFile -Path (Join-Path $script:stick 'VMware\Test VM.vmx') -Text "displayName = `"Test VM`"`r`n"
        Write-TestFile -Path (Join-Path $script:stick 'Kelda Private\diary.txt') -Text 'mine'
        Initialize-TestCompareCopy -Path (Join-Path $script:stick 'Launcher') -Version 'v1'
        [IO.File]::Copy((Join-Path $script:clone 'Start VM.cmd'), (Join-Path $script:stick 'Start VM.cmd'))
        $script:runEdit = $null
        $script:editVersion = 'v2'
        $script:hypervisors = @()
        Mock Write-Host {}
        Mock Test-CompareAdministrator { $true }
        Mock Get-CompareVmProcess { @() }
        Mock Get-CompareClone { [pscustomobject]@{ Version = 'v2'; Problem = '' } }
        Mock Get-DeployVmProcess { @() }
        Mock Get-DeployVersion { 'v2' }
        Mock Invoke-CompareLauncher { Add-TestRun -Target $Target; 0 }
        Mock Invoke-CompareDeploy {
            try {
                $done = Invoke-PvmDeploy -RepositoryPath $RepositoryPath -Target $Target
                [pscustomobject]@{ Exit = 0; Lines = @(Format-DeployReport -Result $done | ForEach-Object { "Deploy-PortableVM: $_" }) }
            } catch {
                [pscustomobject]@{ Exit = 1; Lines = @("Deploy-PortableVM: $($_.Exception.Message)") }
            }
        }
    }

    It 'passes when the dry runs agree, deploys the clone, and keeps what Launcher held in Launcher.previous' {
        $oldLauncher = @(Get-TestTree -Root (Join-Path $script:stick 'Launcher'))
        $result = Invoke-TestCompare
        $result.ExitCode | Should -Be 0
        $result.Lines[-1] | Should -BeExactly 'RESULT: PASSED - deployed v2; the dry runs show no difference, and no other file changed'
        $result.Lines | Should -Contain '    version line: another version'
        $result.Lines | Should -Contain '    version line: this clone'
        $result.Lines | Should -Contain '  Deploy-PortableVM: deployed v2 (Update).'
        $result.Lines | Should -Contain "  Launcher.previous holds what Launcher held, plus the launcher's .cmd: yes"
        Get-CompareFolderVersion -Folder (Join-Path $script:stick 'Launcher') | Should -BeExactly 'v2'
        @(Get-TestTree -Root (Join-Path $script:stick 'Launcher.previous') | Where-Object { $_ -notlike 'Start VM.cmd *' }) | Should -BeExactly $oldLauncher
        Should -Invoke Invoke-CompareLauncher -Times 2 -Exactly
        @(Get-ChildItem -LiteralPath $script:run -Name | Sort-Object) | Should -BeExactly @('listing.txt', 'output.txt')
        [IO.File]::ReadAllLines((Join-Path $script:run 'output.txt')) | Should -BeExactly $result.Lines
    }

    It 'prints and saves nothing from the stick: no path, name, number or ID' {
        $result = Invoke-TestCompare -Arguments @{ AlsoVirtualBox = $true }
        $result.ExitCode | Should -Be 0
        # The run folder also keeps the bytes of the settings from before -AlsoVirtualBox, which stay
        # on the PC.
        $saved = @('listing.txt', 'output.txt' | ForEach-Object { [IO.File]::ReadAllText((Join-Path $script:run $_)) }) -join "`n"
        foreach ($text in @(($result.Lines -join "`n"), $saved)) {
            foreach ($value in @($script:stick, 'Kelda', 'diary', '5CA1AB1E', 'PhysicalDrive', 'Test VM', 'Q:\')) { $text.Contains($value) | Should -BeFalse -Because $value }
        }
    }

    It 'refuses, changing nothing, when <Case>' -ForEach @(
        @{ Case = 'it lacks administrator rights'; Set = { Mock Test-CompareAdministrator { $false } }; Reason = 'the check needs administrator rights; nothing was changed' }
        @{ Case = 'a VM runs'; Set = { Mock Get-CompareVmProcess { 'vmware-vmx.exe' } }; Reason = 'a VM runs on this PC*' }
        @{ Case = 'a write was left unfinished'; Set = { Write-TestFile -Path (Join-Path $script:stick 'VMware\Test VM.vmx.pvm-old') -Text 'x' }; Reason = '*left 1 .pvm-tmp or .pvm-old file(s); nothing was changed' }
        @{ Case = 'a deploy left Launcher.new'; Set = { $null = New-Item -ItemType Directory -Path (Join-Path $script:stick 'Launcher.new') }; Reason = '*left Launcher.new; nothing was changed' }
        @{ Case = 'the clone is not clean'; Set = { Mock Get-CompareClone { [pscustomobject]@{ Version = 'v2-dirty'; Problem = 'the clone has changes that are not committed' } } }; Reason = 'the clone has changes that are not committed; commit and push first. Nothing was changed' }
        @{ Case = 'the clone is not pushed'; Set = { Mock Get-CompareClone { [pscustomobject]@{ Version = 'v2'; Problem = 'the clone is not at its pushed commit' } } }; Reason = 'the clone is not at its pushed commit*' }
        @{ Case = 'the commit is on the stick already'; Set = { Mock Get-CompareClone { [pscustomobject]@{ Version = 'v1'; Problem = '' } } }; Reason = "the stick's Launcher holds the clone's commit already*" }
        @{ Case = 'the settings of a cut-off run wait to be put back'; Set = { Write-TestFile -Path (Join-Path $script:out $ComparePendingName) -Text 'other settings' }; Reason = 'an earlier run with -AlsoVirtualBox was cut off*' }
        @{ Case = 'an expected change has another form'; Set = { $script:extra = @{ ExpectChange = @('stick found') } }; Reason = "-ExpectChange 'stick found' is not of the form*" }
    ) {
        $script:extra = @{}
        & $Set
        $before = Get-TestStickState
        $result = Invoke-TestCompare -Arguments $script:extra
        $result.ExitCode | Should -Be 1
        $result.Lines[-1] | Should -BeLike "RESULT: FAILED - $Reason"
        Get-TestStickState | Should -BeExactly $before
        Should -Invoke Invoke-CompareLauncher -Times 0 -Exactly
        Should -Invoke Invoke-CompareDeploy -Times 0 -Exactly
    }

    It 'deploys nothing when the first dry run fails' {
        Mock Invoke-CompareLauncher { Add-TestRun -Target $Target; 1 }
        $before = Get-TestStickState
        $result = Invoke-TestCompare
        $result.Lines[-1] | Should -BeExactly 'RESULT: FAILED - the dry run (as configured) with the launcher on the stick ended with exit code 1; nothing was deployed'
        Get-TestStickState | Should -BeExactly $before
        Should -Invoke Invoke-CompareDeploy -Times 0 -Exactly
    }

    It 'fails without a second dry run when the deploy fails' {
        Write-TestFile -Path (Join-Path $script:stick 'Launcher.previous\notes.txt') -Text 'mine'
        $result = Invoke-TestCompare
        $result.Lines[-1] | Should -BeExactly 'RESULT: FAILED - the deploy did not pass'
        $result.Lines | Should -Contain '  deploy: exit code 1'
        Should -Invoke Invoke-CompareLauncher -Times 1 -Exactly
        Get-CompareFolderVersion -Folder (Join-Path $script:stick 'Launcher') | Should -BeExactly 'v1'
    }

    It 'fails when the second dry run fails' {
        $script:runEdit = { param($m) @($m[0..5]) + @('STOPPED: Kelda', '----- End (dry run): exit code 1 -----') }
        Mock Invoke-CompareLauncher { Add-TestRun -Target $Target; [int]([IO.File]::ReadAllText((Join-Path $Target 'Launcher\VERSION')).Trim() -eq 'v2') }
        $result = Invoke-TestCompare
        $result.ExitCode | Should -Be 1
        $result.Lines[-1] | Should -BeLike 'RESULT: FAILED - the dry runs (as configured) differ in 2 line(s) that no -ExpectChange names; the dry runs (as configured) ended with different exit codes'
        $result.Lines | Should -Contain "  as configured: unexpected change: 'end line (dry run), exit code 0 => STOPPED line'"
    }

    It 'fails on an unexpected difference, and passes it once -ExpectChange names it' {
        $script:runEdit = { param($m) $m[4] = 'stick.vmdk -> RW 2500000 FLAT "\\.\PhysicalDrive3" 0'; $m }
        $result = Invoke-TestCompare
        $result.Lines[-1] | Should -BeExactly 'RESULT: FAILED - the dry runs (as configured) differ in 1 line(s) that no -ExpectChange names'

        $result = Invoke-StickCompare -RepositoryPath $script:clone -Target $script:stick -OutputFolder $script:out -Folder $script:run `
            -ExpectChange 'descriptor already points at the stick => descriptor would be pointed at the stick'
        $result.Lines[-1] | Should -BeExactly "RESULT: FAILED - the stick's Launcher holds the clone's commit already, so there is nothing to compare; run the check once per commit. Nothing was changed"

        Mock Get-CompareClone { [pscustomobject]@{ Version = 'v3'; Problem = '' } }
        Mock Get-DeployVersion { 'v3' }
        $script:editVersion = 'v3'
        $script:runEdit = { param($m) $m[4] = 'stick.vmdk -> RW 1 FLAT "x" 0'; $m }
        $result = Invoke-TestCompare -Arguments @{ ExpectChange = @('descriptor already points at the stick => descriptor would be pointed at the stick') }
        $result.Lines[-1] | Should -BeExactly 'RESULT: PASSED - deployed v3; the dry runs show only the 1 expected change(s), and no other file changed'
    }

    It 'fails when a file outside the launcher folders changes, and names only its top-level label' {
        Mock Invoke-CompareDeploy {
            Write-TestFile -Path (Join-Path $Target 'Kelda Private\diary.txt') -Text 'changed'
            $done = Invoke-PvmDeploy -RepositoryPath $RepositoryPath -Target $Target
            [pscustomobject]@{ Exit = 0; Lines = @(Format-DeployReport -Result $done | ForEach-Object { "Deploy-PortableVM: $_" }) }
        }
        $result = Invoke-TestCompare
        $result.Lines[-1] | Should -BeExactly 'RESULT: FAILED - files outside the launcher folders changed, in: other folder 1'
    }

    It 'fails when the top-level folders after the deploy are not those of the listing' {
        Mock Invoke-CompareDeploy {
            $done = Invoke-PvmDeploy -RepositoryPath $RepositoryPath -Target $Target
            $null = New-Item -ItemType Directory -Path (Join-Path $Target 'Empty Kelda')
            [pscustomobject]@{ Exit = 0; Lines = @(Format-DeployReport -Result $done | ForEach-Object { "Deploy-PortableVM: $_" }) }
        }
        (Invoke-TestCompare).Lines[-1] | Should -BeExactly 'RESULT: FAILED - the top-level folders and files after the deploy are not those of the listing'
    }

    It 'fails when the dry runs before the deploy change a file other than the log' {
        Mock Invoke-CompareLauncher { Add-TestRun -Target $Target; Write-TestFile -Path (Join-Path $Target 'VMware\Test VM.vmx') -Text 'changed'; 0 }
        (Invoke-TestCompare).Lines[-1] | Should -BeExactly 'RESULT: FAILED - the dry runs with the launcher on the stick changed a file other than the log; nothing was deployed'
        Should -Invoke Invoke-CompareDeploy -Times 0 -Exactly
    }

    It 'with -AlsoVirtualBox runs a second pair with VirtualBox and puts the settings back byte for byte' {
        $settings = Join-Path $script:stick 'LauncherData\settings.psd1'
        $original = [IO.File]::ReadAllBytes($settings)
        $result = Invoke-TestCompare -Arguments @{ AlsoVirtualBox = $true }
        $result.Lines[-1] | Should -BeExactly 'RESULT: PASSED - deployed v2; the dry runs show no difference, and no other file changed'
        $script:hypervisors | Should -BeExactly @('Auto', 'VirtualBox', 'Auto', 'VirtualBox')
        $result.Lines | Should -Contain '    using VirtualBox'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($settings)) | Should -BeExactly ([Convert]::ToBase64String($original))
        Join-Path $script:out $ComparePendingName | Should -Not -Exist
        @(Get-ChildItem -LiteralPath $script:stick -Recurse -Force -Name | Where-Object { $_ -like '*.pvm-*' }) | Should -BeNullOrEmpty
    }

    It 'with -AlsoVirtualBox puts the settings back when the dry run fails' {
        $settings = Join-Path $script:stick 'LauncherData\settings.psd1'
        $original = [IO.File]::ReadAllBytes($settings)
        Mock Invoke-CompareLauncher {
            Add-TestRun -Target $Target
            if ($script:hypervisors[-1] -eq 'VirtualBox') { throw 'The dry run broke.' }
            0
        }
        $result = Invoke-TestCompare -Arguments @{ AlsoVirtualBox = $true }
        $result.ExitCode | Should -Be 1
        $result.Lines[-1] | Should -BeLike 'RESULT: FAILED - unexpected error*'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($settings)) | Should -BeExactly ([Convert]::ToBase64String($original))
        Join-Path $script:out $ComparePendingName | Should -Not -Exist
        Join-Path $script:run "$ComparePendingName.1" | Should -Exist
        Should -Invoke Invoke-CompareDeploy -Times 0 -Exactly
    }

    It 'after a cut-off -AlsoVirtualBox run, stops until the settings are back, then goes on' {
        $settings = Join-Path $script:stick 'LauncherData\settings.psd1'
        $original = [IO.File]::ReadAllBytes($settings)
        # A run cut off after its safe write: the bytes before are on the PC, the stick has VirtualBox.
        $null = Write-CompareHypervisor -SettingsPath $settings -PendingPath (Join-Path $script:out $ComparePendingName)
        [IO.File]::ReadAllText($settings) | Should -Match "Hypervisor = 'VirtualBox'"
        $result = Invoke-TestCompare
        $result.Lines[-1] | Should -BeLike 'RESULT: FAILED - an earlier run with -AlsoVirtualBox was cut off before it put the settings back. Copy virtualbox-settings.original*'
        [IO.File]::WriteAllBytes($settings, $original)
        $result = Invoke-TestCompare
        $result.Lines | Should -Contain '  the settings of an earlier -AlsoVirtualBox run were back in place already'
        $result.Lines[-1] | Should -BeLike 'RESULT: PASSED*'
        Join-Path $script:out $ComparePendingName | Should -Not -Exist
    }

    It 'with -ListOnly lists the stick and runs and changes nothing' {
        Mock Test-CompareAdministrator { $false }
        $before = Get-TestStickState
        $result = Invoke-TestCompare -Arguments @{ ListOnly = $true }
        $result.ExitCode | Should -Be 0
        $result.Lines[-1] | Should -BeExactly 'RESULT: PASSED - listed the stick; nothing was run or changed'
        $result.Lines | Should -Contain '  other folder 1: folder, 1 file(s): .txt 1'
        [IO.File]::ReadAllLines((Join-Path $script:run 'listing.txt')) | Should -BeExactly @($result.Lines | Where-Object { $_ -like '  *' })
        Get-TestStickState | Should -BeExactly $before
        Should -Invoke Invoke-CompareLauncher -Times 0 -Exactly
        Should -Invoke Invoke-CompareDeploy -Times 0 -Exactly
    }

    It 'finds the stick folder by itself one level below a drive''s root, and stops at none or two' {
        Mock Get-CompareDriveRoot { @($TestDrive) }
        $script:run = Join-Path $script:out 'found'
        $null = New-Item -ItemType Directory -Path $script:run
        $result = Invoke-StickCompare -RepositoryPath $script:clone -OutputFolder $script:out -Folder $script:run -ListOnly
        $result.Lines[0] | Should -BeExactly 'Compare-StickDryRun: the stick folder was found by its Launcher and LauncherData folders.'
        $result.ExitCode | Should -Be 0

        # A folder this account may not read is passed over; Test-Path reports an error for it, which
        # $ErrorActionPreference Stop would make a stop.
        $denied = Join-Path $TestDrive 'locked\Launcher'
        $null = New-Item -ItemType File -Path (Join-Path $denied 'Start-PortableVM.ps1') -Force
        $null = & icacls.exe $denied /deny "$($env:USERNAME):(OI)(CI)(RD,RA,REA)"
        try {
            { $null = Test-Path -LiteralPath (Join-Path $denied 'Start-PortableVM.ps1') -ErrorAction Stop } | Should -Throw
            (Invoke-StickCompare -RepositoryPath $script:clone -OutputFolder $script:out -Folder $script:run -ListOnly).Lines[-1] | Should -BeLike 'RESULT: PASSED*'
        } finally {
            $null = & icacls.exe $denied /remove:d "$($env:USERNAME)"
            $null = & icacls.exe (Join-Path $denied 'Start-PortableVM.ps1') /remove:d "$($env:USERNAME)"
        }

        Copy-Item -LiteralPath $script:stick -Destination (Join-Path $TestDrive 'cstick2') -Recurse
        $result = Invoke-StickCompare -RepositoryPath $script:clone -OutputFolder $script:out -Folder $script:run -ListOnly
        $result.Lines[-1] | Should -BeLike 'RESULT: FAILED - found 2 folders with Launcher and LauncherData*'
        # A refusal before the stick is known still saves its reason for the first window.
        [IO.File]::ReadAllLines((Join-Path $script:run 'output.txt'))[-1] | Should -BeExactly $result.Lines[-1]
        Remove-Item -LiteralPath (Join-Path $TestDrive 'cstick2') -Recurse -Force
    }

    It 'refuses an output folder on the stick or in the repository' {
        foreach ($out in @((Join-Path $script:stick 'checks'), (Join-Path $script:clone 'checks'))) {
            $null = New-Item -ItemType Directory -Path $out -Force
            $result = Invoke-StickCompare -RepositoryPath $script:clone -Target $script:stick -OutputFolder $out -Folder $out
            $result.Lines[-1] | Should -BeLike 'RESULT: FAILED - the output folder is on the stick or in the repository*'
            Join-Path $out 'output.txt' | Should -Not -Exist
            Should -Invoke Invoke-CompareLauncher -Times 0 -Exactly
            Remove-Item -LiteralPath $out -Recurse -Force
        }
    }
}

Describe 'Compare-StickDryRun: adapters' {
    It '<Name> throws when a test reaches it unmocked' -ForEach @(
        @{ Name = 'Test-CompareAdministrator'; Call = { Test-CompareAdministrator } }
        @{ Name = 'Get-CompareVmProcess'; Call = { Get-CompareVmProcess } }
        @{ Name = 'Get-CompareDriveRoot'; Call = { Get-CompareDriveRoot } }
        @{ Name = 'Invoke-CompareGit'; Call = { Invoke-CompareGit -RepositoryPath $TestDrive -Arguments 'status' } }
        @{ Name = 'Invoke-CompareLauncher'; Call = { Invoke-CompareLauncher -Target $TestDrive } }
        @{ Name = 'Invoke-CompareDeploy'; Call = { Invoke-CompareDeploy -RepositoryPath $TestDrive -Target $TestDrive } }
        @{ Name = 'Invoke-CompareElevated'; Call = { Invoke-CompareElevated -ScriptPath 'none.ps1' -Folder $TestDrive } }
    ) {
        $previous = $env:PVM_TEST
        $env:PVM_TEST = '1'
        try { $Call | Should -Throw "$Name reached this PC during a test; mock it." }
        finally { $env:PVM_TEST = $previous }
    }
}

Describe 'Compare-StickDryRun: parameters that look like expected changes' {
    It 'names <Names> when they look like expected changes' -ForEach @(
        @{ Target = 'line a => line b'; OutputFolder = ''; Names = '-Target' }
        @{ Target = ''; OutputFolder = '=> note: c'; Names = '-OutputFolder' }
        @{ Target = 'line a =>'; OutputFolder = '=> note: c'; Names = '-Target and -OutputFolder' }
        @{ Target = 'a => b'; OutputFolder = 'c => d'; RunFolder = 'e =>'; Names = '-Target, -OutputFolder and -RunFolder' }
        @{ Target = 'stick found=>stick found'; OutputFolder = ''; Names = '-Target' }
        @{ Target = 'a => b'; OutputFolder = 'c => d'; RunFolder = 'e =>'; Unbound = @('=> f'); Names = '-Target, -OutputFolder, -RunFolder and values that no parameter takes' }
    ) {
        $problem = Get-CompareArgumentProblem -Target $Target -OutputFolder $OutputFolder -RunFolder "$RunFolder" -Unbound @($Unbound | Where-Object { $_ })
        $problem | Should -BeLike "$Names look* like* expected change*"
        $problem | Should -BeLike "*powershell -File, -ExpectChange gets only the first*"
        $problem | Should -BeLike "*-Command `"& '<tool>' -ExpectChange 'a', 'b'`"*"
    }

    It 'names a mistyped parameter as such, not as an expected change' {
        Get-CompareArgumentProblem -Unbound @('-Taget', 'X:\') | Should -BeExactly 'the tool has no parameter -Taget; nothing was changed'
    }

    # A Windows path cannot hold '>', so any '=>' marks an expected change.
    It 'leaves real folders alone, and empty ones' {
        Get-CompareArgumentProblem -Target 'D:\' -OutputFolder 'C:\checks\a-b' -RunFolder 'C:\checks\run 2' | Should -BeExactly ''
        Get-CompareArgumentProblem -Target '' -OutputFolder '' -RunFolder '' | Should -BeExactly ''
    }
}

Describe 'Compare-StickDryRun as a script' -Tag 'WindowsOnly' {
    BeforeAll {
        # Run the tool as the owner does, in Windows PowerShell 5.1, with $Arguments, in a process
        # that reaches the PC: -ListOnly reads the stick folder and this clone's git state only.
        function Invoke-TestCompareScript {
            param([string[]]$Arguments)
            $previous = $env:PVM_TEST
            $env:PVM_TEST = ''
            try { $lines = @(& powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $script:repoRoot 'tools\Compare-StickDryRun.ps1') @Arguments 2>&1 | ForEach-Object { "$_" }) }
            finally { $env:PVM_TEST = $previous }
            [pscustomobject]@{ Exit = $LASTEXITCODE; Lines = $lines }
        }
        $script:listStick = Join-Path $TestDrive 'list stick'
        Write-TestFile -Path (Join-Path $script:listStick 'LauncherData\settings.psd1') -Text (Get-TestSchema2Text)
        Write-TestFile -Path (Join-Path $script:listStick 'Launcher\Start-PortableVM.ps1') -Text '# script'
    }

    It 'lists the stick with -ListOnly, saves the listing below -OutputFolder and exits 0' {
        $out = Join-Path $TestDrive 'list checks'
        $result = Invoke-TestCompareScript -Arguments @('-Target', $script:listStick, '-ListOnly', '-OutputFolder', $out)
        $result.Exit | Should -Be 0
        $result.Lines[-1] | Should -BeExactly 'RESULT: PASSED - listed the stick; nothing was run or changed'
        $runs = @(Get-ChildItem -LiteralPath $out -Directory)
        $runs.Count | Should -Be 1
        @(Get-ChildItem -LiteralPath $runs[0].FullName -Name | Sort-Object) | Should -BeExactly @('listing.txt', 'output.txt')
    }

    # Through -File, Windows PowerShell gives -ExpectChange only the first of several values and
    # binds the next ones by position, to -Target and -OutputFolder.
    It 'says plainly, before it creates anything, when -File put expected changes into -Target and -OutputFolder' {
        $before = @(Get-ChildItem -LiteralPath $TestDrive -Force -Name)
        Push-Location -LiteralPath $TestDrive
        try { $result = Invoke-TestCompareScript -Arguments @('-AlsoVirtualBox', '-ExpectChange', '=> note: a', 'line a => line b', '=> note: c') }
        finally { Pop-Location }
        $result.Exit | Should -Be 1
        $result.Lines[-1] | Should -BeLike "RESULT: FAILED - -Target and -OutputFolder look like expected changes*-Command*nothing was changed"
        @(Get-ChildItem -LiteralPath $TestDrive -Force -Name) | Should -BeExactly $before
    }

    It 'says plainly, too, when -File put a fourth expected change into -RunFolder' {
        $before = @(Get-ChildItem -LiteralPath $TestDrive -Force -Name)
        Push-Location -LiteralPath $TestDrive
        try { $result = Invoke-TestCompareScript -Arguments @('-AlsoVirtualBox', '-ExpectChange', '=> note: a', 'line a => line b', '=> note: c', 'line d =>') }
        finally { Pop-Location }
        $result.Exit | Should -Be 1
        $result.Lines[-1] | Should -BeLike "RESULT: FAILED - -Target, -OutputFolder and -RunFolder look like expected changes*-Command*nothing was changed"
        @(Get-ChildItem -LiteralPath $TestDrive -Force -Name) | Should -BeExactly $before
    }

    It 'says plainly, too, when -File left a fifth expected change without a parameter' {
        $before = @(Get-ChildItem -LiteralPath $TestDrive -Force -Name)
        Push-Location -LiteralPath $TestDrive
        try { $result = Invoke-TestCompareScript -Arguments @('-AlsoVirtualBox', '-ExpectChange', '=> note: a', 'line a => line b', '=> note: c', 'line d =>', '=> note: e') }
        finally { Pop-Location }
        $result.Exit | Should -Be 1
        $result.Lines[-1] | Should -BeLike "RESULT: FAILED - -Target, -OutputFolder, -RunFolder and values that no parameter takes look like expected changes*nothing was changed"
        @(Get-ChildItem -LiteralPath $TestDrive -Force -Name) | Should -BeExactly $before
    }

    It 'names a mistyped parameter as such, before it creates anything' {
        $out = Join-Path $TestDrive 'typo checks'
        $result = Invoke-TestCompareScript -Arguments @('-Taget', $script:listStick, '-ListOnly', '-OutputFolder', $out)
        $result.Exit | Should -Be 1
        $result.Lines[-1] | Should -BeExactly 'RESULT: FAILED - the tool has no parameter -Taget; nothing was changed'
        $out | Should -Not -Exist
    }

    It 'binds several expected changes when started with -Command, as its header shows' {
        $out = Join-Path $TestDrive 'command checks'
        $tool = Join-Path $script:repoRoot 'tools\Compare-StickDryRun.ps1'
        $previous = $env:PVM_TEST
        $env:PVM_TEST = ''
        try {
            $lines = @(& powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "& '$tool' -Target '$($script:listStick)' -ListOnly -OutputFolder '$out' -ExpectChange '=> note: a', 'line a => line b'" 2>&1 | ForEach-Object { "$_" })
        } finally { $env:PVM_TEST = $previous }
        $LASTEXITCODE | Should -Be 0
        $lines[-1] | Should -BeExactly 'RESULT: PASSED - listed the stick; nothing was run or changed'
    }

    It 'refuses an output folder in the repository before it creates anything' {
        $out = Join-Path $script:repoRoot ('checks-' + [Guid]::NewGuid().ToString('N'))
        $result = Invoke-TestCompareScript -Arguments @('-Target', $script:listStick, '-ListOnly', '-OutputFolder', $out)
        $result.Exit | Should -Be 1
        $result.Lines[-1] | Should -BeLike 'RESULT: FAILED - the output folder is on the stick or in the repository*'
        $out | Should -Not -Exist
    }
}

Describe 'Compare-StickDryRun: a full run with a stand-in for the PC' -Tag 'WindowsOnly' {
    BeforeAll {
        # Run git with $Arguments in the repository $Path; throw when it fails. A sample repository
        # gets no hooks or settings of this PC's other clones, since its remote is a local folder.
        function Invoke-TestGit {
            param([string]$Path, [string[]]$Arguments)
            $previous = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try { $output = & git -C $Path -c core.autocrlf=false -c commit.gpgsign=false -c user.name=Test -c user.email=test@example.com @Arguments 2>&1 }
            finally { $ErrorActionPreference = $previous }
            if ($LASTEXITCODE -ne 0) { throw "git $($Arguments[0]) failed: $output" }
        }

        # The clone: the real launcher code and .cmd, committed and pushed to a bare repository.
        $script:gitClone = Join-Path $TestDrive 'gitclone'
        $script:remote = Join-Path $TestDrive 'remote.git'
        $null = New-Item -ItemType Directory -Path (Join-Path $script:gitClone 'src') -Force
        foreach ($name in 'src\Start-PortableVM.ps1', 'src\PortableVM.psm1', 'Start VM.cmd', 'Start VM.desktop') {
            [IO.File]::Copy((Join-Path $script:repoRoot $name), (Join-Path $script:gitClone $name))
        }
        Invoke-TestGit -Path $TestDrive -Arguments @('init', '-q', '--bare', $script:remote)
        Invoke-TestGit -Path $script:gitClone -Arguments @('init', '-q', '-b', 'work')
        Invoke-TestGit -Path $script:gitClone -Arguments @('add', '-A')
        Invoke-TestGit -Path $script:gitClone -Arguments @('commit', '-q', '-m', 'first')
        Invoke-TestGit -Path $script:gitClone -Arguments @('remote', 'add', 'origin', $script:remote)
        Invoke-TestGit -Path $script:gitClone -Arguments @('push', '-q', '-u', 'origin', 'work')

        # The scratch stick, as the real one is shaped, with the first commit deployed.
        $script:fullStick = Join-Path $TestDrive 'fullstick'
        Write-TestFile -Path (Join-Path $script:fullStick 'LauncherData\settings.psd1') -Text ((@('@{', '    SchemaVersion = 2', "    Hypervisor = 'VMware'", "    StickMbrSignature = '5CA1AB1E'",
                    '    StickSectors = 4000000', '    VmSectors = 3900000', '    DataPartitionStart = 2500000', "    VirtualBoxVmUuid = '5ca1ab1e-0000-4000-8000-000000000001'",
                    "    VirtualBoxHome = 'VirtualBox'", "    VirtualBoxVbox = 'VirtualBox\Test VM\Test VM.vbox'", "    VirtualBoxDisk = 'VirtualBox\Test VM\stick.vmdk'",
                    "    VMwareVmx = 'VMware\Test VM.vmx'", "    VMwareDisk = 'VMware\stick.vmdk'", '}', '') -join "`r`n"))
        Write-TestFile -Path (Join-Path $script:fullStick 'VMware\Test VM.vmx') -Text ((@('.encoding = "windows-1252"', 'config.version = "8"', 'displayName = "Test VM"', 'uuid.action = "keep"', 'suspend.disabled = "TRUE"',
                    'scsi0:0.fileName = "stick.vmdk"', 'scsi0:0.present = "TRUE"', '') -join "`r`n"))
        $descriptor = @('# Disk DescriptorFile', 'version=1', 'encoding="windows-1252"', 'CID=fffffffe', 'parentCID=ffffffff', 'createType="fullDevice"', '', '# Extent description',
            'RW 2500000 FLAT "\\.\PhysicalDrive99" 0', 'RW 1400000 ZERO ', '', '# The Disk Data Base', '#DDB', '', 'ddb.adapterType = "ide"', '') -join "`r`n"
        Write-TestFile -Path (Join-Path $script:fullStick 'VMware\stick.vmdk') -Text $descriptor
        Write-TestFile -Path (Join-Path $script:fullStick 'VirtualBox\Test VM\stick.vmdk') -Text ($descriptor.Replace("`r`n", "`n"))
        $below = $script:fullStick.Substring(2)
        Write-TestFile -Path (Join-Path $script:fullStick 'VirtualBox\Test VM\Test VM.vbox') -Text ((@('<?xml version="1.0"?>', '<VirtualBox xmlns="http://www.virtualbox.org/" version="1.19-windows">',
                    '  <Machine uuid="{5ca1ab1e-0000-4000-8000-000000000001}" name="Test VM" OSType="Debian_64">', '    <MediaRegistry><HardDisks>',
                    "      <HardDisk uuid=`"{5ca1ab1e-0000-4000-8000-000000000002}`" location=`"Q:$below\VirtualBox\Test VM\stick.vmdk`" format=`"VMDK`"/>",
                    '    </HardDisks></MediaRegistry>', '    <Hardware><StorageControllers><StorageController name="SATA" type="AHCI" useHostIOCache="true">',
                    '      <AttachedDevice type="HardDisk" port="0" device="0"><Image uuid="{5ca1ab1e-0000-4000-8000-000000000002}"/></AttachedDevice>',
                    '    </StorageController></StorageControllers></Hardware>', '  </Machine>', '</VirtualBox>', '') -join "`n"))
        Write-TestFile -Path (Join-Path $script:fullStick 'VirtualBox\VirtualBox.xml') -Text ((@('<?xml version="1.0"?>', '<VirtualBox xmlns="http://www.virtualbox.org/" version="1.12-windows">', '  <Global><MachineRegistry>',
                    "    <MachineEntry uuid=`"{5ca1ab1e-0000-4000-8000-000000000001}`" src=`"Q:$($below.Replace('\', '/'))/VirtualBox/Test VM/Test VM.vbox`"/>",
                    '  </MachineRegistry></Global>', '</VirtualBox>', '') -join "`n"))
        $script:programs = Join-Path $TestDrive 'programs'
        Write-TestFile -Path (Join-Path $script:programs 'VMware\vmware.exe') -Text ''
        Write-TestFile -Path (Join-Path $script:programs 'VirtualBox\VBoxManage.exe') -Text ''
        Mock Get-DeployVmProcess { @() }
        $null = Invoke-PvmDeploy -RepositoryPath $script:gitClone -Target $script:fullStick

        # The stand-in launcher: the stick's own module, in Windows PowerShell 5.1, with every
        # adapter replaced by the synthetic PC: disk 99 is the stick, both programs are installed,
        # nothing runs, and starting a program is an error.
        $script:standIn = Join-Path $TestDrive 'stand-in.ps1'
        Write-TestFile -Path $script:standIn -Text (@'
param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Programs)
$ErrorActionPreference = 'Stop'
$module = Import-Module (Join-Path $Root 'Launcher\PortableVM.psm1') -PassThru -Force -DisableNameChecking
& $module {
    param($Programs)
    $script:TestPrograms = $Programs
    function script:Invoke-PvmTestAdministrator { $true }
    function script:Invoke-PvmEnterLock { param($Name) [pscustomobject]@{ State = 'Acquired'; Mutex = $null } }
    function script:Invoke-PvmExitLock { param($Lock) }
    function script:Invoke-PvmGetPartition { param($DriveLetter) [pscustomobject]@{ DiskNumber = 99; Offset = [uint64]2500000 * 512; Size = [uint64]1400000 * 512 } }
    function script:Invoke-PvmGetDiskPartition {
        param($Number)
        [pscustomobject]@{ DiskNumber = 99; Offset = [uint64]2048 * 512; Size = [uint64]997952 * 512 }
        [pscustomobject]@{ DiskNumber = 99; Offset = [uint64]2500000 * 512; Size = [uint64]1400000 * 512 }
    }
    function script:Invoke-PvmGetHostSize { [pscustomobject]@{ Cores = 8; Threads = 16; MemoryMB = 32768; FreeMB = 24576 } }
    function script:Invoke-PvmGetFreeSpace { param($Path) [int64]64GB }
    function script:Invoke-PvmGetDisk { param($Number) [pscustomobject]@{ Number = 99; PartitionStyle = 'MBR'; Signature = [uint32]0x5CA1AB1E; LogicalSectorSize = 512; Size = [uint64]4000000 * 512; IsBoot = $false; IsSystem = $false } }
    function script:Invoke-PvmGetProcess { param($Name) @() }
    function script:Invoke-PvmTestProcess { param($Name) $false }
    function script:Invoke-PvmGetDeviceGuard { $null }
    function script:Invoke-PvmGetRegistryValue {
        param($Path, $Name)
        if ($Path -like '*\Oracle\VirtualBox') { return (Join-Path $script:TestPrograms 'VirtualBox') }
        if ($Path -like '*\VMware Workstation' -and $Path -notlike '*WOW6432Node*') { return (Join-Path $script:TestPrograms 'VMware') }
        $null
    }
    function script:Invoke-PvmNative {
        param($FilePath, $ArgumentList)
        switch ($ArgumentList[0]) {
            'list' { [pscustomobject]@{ ExitCode = 0; Output = '"Test VM" {5ca1ab1e-0000-4000-8000-000000000001}' } }
            'showvminfo' { [pscustomobject]@{ ExitCode = 0; Output = "name=`"Test VM`"`nVMState=`"poweroff`"" } }
            '--version' { [pscustomobject]@{ ExitCode = 0; Output = '7.2.4r170995' } }
            default { throw "Unexpected VBoxManage call: $ArgumentList" }
        }
    }
    function script:Invoke-PvmStartProcess { param($FilePath, $ArgumentList) throw 'A dry run must start nothing.' }
    function script:Invoke-PvmSetEnvironment { param($Name, $Value) }
    function script:Invoke-PvmSleep { param($Seconds) }
    function script:Invoke-PvmGetSignature { param($Path) [pscustomobject]@{ Status = 'Valid'; Signer = $(if ($Path -like '*vmware.exe') { 'Broadcom Inc' } else { 'Oracle America, Inc.' }) } }
} $Programs
$result = Invoke-PortableVM -LauncherPath (Join-Path $Root 'Launcher') -DryRun
exit $result.ExitCode
'@)
    }

    BeforeEach {
        Mock Write-Host {}
        Mock Test-CompareAdministrator { $true }
        Mock Get-CompareVmProcess { @() }
        Mock Get-DeployVmProcess { @() }
        Mock Invoke-CompareGit {
            $previous = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try { $lines = @(& git -C $RepositoryPath @Arguments 2>&1 | ForEach-Object { "$_" }) }
            finally { $ErrorActionPreference = $previous }
            [pscustomobject]@{ Exit = $LASTEXITCODE; Lines = $lines }
        }
        Mock Invoke-CompareLauncher {
            $null = & powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $script:standIn -Root $Target -Programs $script:programs *>&1
            $LASTEXITCODE
        }
        Mock Invoke-CompareDeploy {
            try {
                $done = Invoke-PvmDeploy -RepositoryPath $RepositoryPath -Target $Target
                [pscustomobject]@{ Exit = 0; Lines = @(Format-DeployReport -Result $done | ForEach-Object { "Deploy-PortableVM: $_" }) }
            } catch {
                [pscustomobject]@{ Exit = 1; Lines = @("Deploy-PortableVM: $($_.Exception.Message)") }
            }
        }
        $script:fullOut = Join-Path $TestDrive 'fullchecks'
        $script:fullRun = Join-Path $script:fullOut ('run-' + [Guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $script:fullRun -Force
    }

    It 'reads whether the clone is clean at its pushed commit' {
        $clean = Get-CompareClone -RepositoryPath $script:gitClone
        $clean.Problem | Should -BeExactly ''
        $clean.Version | Should -Match '^[0-9a-f]{7,}$'
        Write-TestFile -Path (Join-Path $script:gitClone 'notes.txt') -Text 'x'
        (Get-CompareClone -RepositoryPath $script:gitClone).Problem | Should -BeExactly 'the clone has changes that are not committed'
        Invoke-TestGit -Path $script:gitClone -Arguments @('add', '-A')
        Invoke-TestGit -Path $script:gitClone -Arguments @('commit', '-q', '-m', 'notes')
        (Get-CompareClone -RepositoryPath $script:gitClone).Problem | Should -BeExactly 'the clone is not at its pushed commit'
        Invoke-TestGit -Path $script:gitClone -Arguments @('push', '-q')
        (Get-CompareClone -RepositoryPath $script:gitClone).Problem | Should -BeExactly ''
    }

    It 'passes on a scratch stick with the real launcher and deploy, in both programs' {
        Add-Content -LiteralPath (Join-Path $script:gitClone 'src\Start-PortableVM.ps1') -Value '# a later commit'
        Invoke-TestGit -Path $script:gitClone -Arguments @('commit', '-q', '-a', '-m', 'later')
        Invoke-TestGit -Path $script:gitClone -Arguments @('push', '-q')
        $previousVersion = Get-CompareFolderVersion -Folder (Join-Path $script:fullStick 'Launcher')
        $result = Invoke-StickCompare -RepositoryPath $script:gitClone -Target $script:fullStick -AlsoVirtualBox -OutputFolder $script:fullOut -Folder $script:fullRun
        $result.Lines[-1] | Should -BeLike 'RESULT: PASSED - deployed *; the dry runs show no difference, and no other file changed'
        $result.Lines | Should -Contain '    descriptor already points at the stick'
        $result.Lines | Should -Contain '    would start with VMware Workstation'
        $result.Lines | Should -Contain '    would start with VirtualBox'
        $result.Lines | Should -Not -Contain '    other line'
        Get-CompareFolderVersion -Folder (Join-Path $script:fullStick 'Launcher.previous') | Should -BeExactly $previousVersion
        Should -Invoke Invoke-CompareLauncher -Times 4 -Exactly
    }

    It 'fails when an expected change did not happen, after the deploy' {
        Add-Content -LiteralPath (Join-Path $script:gitClone 'src\Start-PortableVM.ps1') -Value '# another commit'
        Invoke-TestGit -Path $script:gitClone -Arguments @('commit', '-q', '-a', '-m', 'another')
        Invoke-TestGit -Path $script:gitClone -Arguments @('push', '-q')
        $result = Invoke-StickCompare -RepositoryPath $script:gitClone -Target $script:fullStick -ExpectChange 'stick found => stick found' -OutputFolder $script:fullOut -Folder $script:fullRun
        $result.ExitCode | Should -Be 1
        $result.Lines[-1] | Should -BeExactly "RESULT: FAILED - the expected change 'stick found => stick found' did not happen"
    }
}

Describe 'Test-StickState' -Tag 'WindowsOnly' {
    BeforeAll {
        # The launcher's module, whose adapters the stand-in PC below replaces; the deploy tests load
        # copies of it from their fake clones, and mocks need exactly one.
        Get-Module -Name PortableVM | Remove-Module -Force
        Import-Module -Name (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force -Global -DisableNameChecking

        # Write the scratch stick $Root as the real one is shaped, every file as a start leaves it:
        # both disk files point at disk 99, the synthetic stick.
        function Initialize-StateStick {
            param([string]$Root)
            Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue
            Write-TestFile -Path (Join-Path $Root 'LauncherData\settings.psd1') -Text ((@('@{', '    SchemaVersion = 2', "    Hypervisor = 'VMware'", "    StickMbrSignature = '5CA1AB1E'",
                        '    StickSectors = 4000000', '    VmSectors = 3900000', '    DataPartitionStart = 2500000', "    VirtualBoxVmUuid = '5ca1ab1e-0000-4000-8000-000000000001'",
                        "    VirtualBoxHome = 'VirtualBox'", "    VirtualBoxVbox = 'VirtualBox\Test VM\Test VM.vbox'", "    VirtualBoxDisk = 'VirtualBox\Test VM\stick.vmdk'",
                        "    VMwareVmx = 'VMware\Test VM.vmx'", "    VMwareDisk = 'VMware\stick.vmdk'", "    VmDisplayName = 'Kelda Box'", '}', '') -join "`r`n"))
            Write-TestFile -Path (Join-Path $Root 'VMware\Test VM.vmx') -Text ((@('.encoding = "windows-1252"', 'config.version = "8"', 'displayName = "Test VM"', 'uuid.action = "keep"', 'suspend.disabled = "TRUE"',
                        'scsi0:0.fileName = "stick.vmdk"', 'scsi0:0.present = "TRUE"', '') -join "`r`n"))
            # Disarmed, as a start leaves them once the VM has ended.
            Write-TestFile -Path (Join-Path $Root 'VMware\stick.vmdk') -Text (Get-StateDescriptorText -Extents 'RW 2500000 FLAT "\\.\PortableVM-disarmed" 0', 'RW 1400000 ZERO')
            Write-TestFile -Path (Join-Path $Root 'VirtualBox\Test VM\stick.vmdk') -Text (Get-StateDescriptorText -Extents 'RW 2500000 FLAT "\\.\PortableVM-disarmed" 0', 'RW 1400000 ZERO')
            Write-TestFile -Path (Join-Path $Root 'VirtualBox\Test VM\Test VM.vbox') -Text ((@('<?xml version="1.0"?>', '<VirtualBox xmlns="http://www.virtualbox.org/" version="1.19-windows">',
                        '  <Machine uuid="{5ca1ab1e-0000-4000-8000-000000000001}" name="Test VM" OSType="Debian_64">',
                        '    <MediaRegistry><HardDisks><HardDisk uuid="{5ca1ab1e-0000-4000-8000-000000000002}" location="stick.vmdk" format="VMDK"/></HardDisks></MediaRegistry>',
                        '    <Hardware><StorageControllers><StorageController name="SATA" type="AHCI" useHostIOCache="true">',
                        '      <AttachedDevice type="HardDisk" port="0" device="0"><Image uuid="{5ca1ab1e-0000-4000-8000-000000000002}"/></AttachedDevice>',
                        '    </StorageController></StorageControllers></Hardware>', '  </Machine>', '</VirtualBox>', '') -join "`n"))
            Write-TestFile -Path (Join-Path $Root 'VirtualBox\VirtualBox.xml') -Text ((@('<?xml version="1.0"?>', '<VirtualBox xmlns="http://www.virtualbox.org/" version="1.12-windows">', '</VirtualBox>', '') -join "`n"))
            Write-TestFile -Path (Join-Path $Root 'Launcher\Start-PortableVM.ps1') -Text '# script'
        }

        # Return a descriptor text with the extent lines $Extents and createType fullDevice.
        function Get-StateDescriptorText {
            param([string[]]$Extents)
            (@('# Disk DescriptorFile', 'version=1', 'createType="fullDevice"', '') + $Extents + @('', 'ddb.adapterType = "ide"', '')) -join "`r`n"
        }

        # Return a log line as the launcher writes it, at $Time by process $ProcessId.
        function Get-StateLogLine {
            param([string]$Message, [string]$Time = '2026-11-20T10:00:00.000+01:00', [int]$ProcessId = 4242)
            "$Time [$ProcessId]  $Message"
        }

        # Return every file below $Root with its hash, and every folder, as sorted lines.
        function Get-StateTree {
            param([string]$Root)
            @(Get-ChildItem -LiteralPath $Root -Recurse -Force | Sort-Object FullName | ForEach-Object {
                    if ($_.PSIsContainer) { "$($_.FullName)\" } else { "$($_.FullName) $((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash) $($_.LastWriteTimeUtc.Ticks)" }
                })
        }

        # Run the check on the scratch stick, at the time $Now; return its result.
        function Invoke-StateCheck {
            param([datetimeoffset]$Now = [datetimeoffset]::new(2026, 11, 23, 12, 0, 0, [TimeSpan]::FromHours(1)))
            Invoke-StickState -RepositoryPath $script:repoRoot -Target $script:stateStick -Now $Now
        }
    }

    BeforeEach {
        $script:stateStick = Join-Path $TestDrive 'state stick'
        Initialize-StateStick -Root $script:stateStick
        Mock Write-Host {}
        Mock Get-CompareVmProcess { @() }
        # The stand-in PC: the stick folder's partition is on disk 99, which is the stick.
        Mock -ModuleName PortableVM Invoke-PvmGetPartition { [pscustomobject]@{ DiskNumber = 99; Offset = [uint64]2500000 * 512; Size = [uint64]1400000 * 512 } }
        Mock -ModuleName PortableVM Invoke-PvmGetDisk { [pscustomobject]@{ Number = 99; PartitionStyle = 'MBR'; Signature = [uint32]0x5CA1AB1E; LogicalSectorSize = 512; Size = [uint64]4000000 * 512; IsBoot = $false; IsSystem = $false } }
        Mock -ModuleName PortableVM Invoke-PvmGetDiskPartition {
            [pscustomobject]@{ DiskNumber = 99; Offset = [uint64]2048 * 512; Size = [uint64]997952 * 512; DriveLetter = [char]0; AccessPaths = @() }
            [pscustomobject]@{ DiskNumber = 99; Offset = [uint64]2500000 * 512; Size = [uint64]1400000 * 512; DriveLetter = [char]'Q'; AccessPaths = @('Q:\') }
        }
    }

    It 'reports a stick as a start leaves it, and that nothing needs attention' {
        $result = Invoke-StateCheck
        $result.ExitCode | Should -Be 0
        $result.Lines[-1] | Should -BeExactly 'RESULT: OK - nothing needs attention'
        foreach ($line in @(
                '  settings pass the launcher''s checks: yes'
                '  the stick is the configured one: yes'
                '  writes that did not finish (.pvm-tmp or .pvm-old files): 0'
                '  the next start would ask about or stop at a write that did not finish: no'
                '  left by a deploy that did not finish: nothing'
                '  VMware disk file as the .vmx attaches it: yes'
                '  VirtualBox disk file and UUID as the .vbox has them: yes'
                '  VirtualBox host I/O cache on for the stick disk: yes'
                '  VirtualBox bandwidth group on the stick disk: none'
                '  partitions mounted in the VM''s part of the stick: 0'
                '  VMware disk file: found'
                '  VMware disk file points at the stick: no, it is disarmed: it names no disk until a start points it at the stick'
                '  VMware disk file, first copy: no'
                '  VMware disk file, copy of the version before the latest rewrite: no'
                '  VirtualBox disk file points at the stick: no, it is disarmed: it names no disk until a start points it at the stick'
                '  VirtualBox .vbox file: found'
                '  VirtualBox.xml: found'
                '  VMware saved state: no'
                '  VirtualBox saved state: no'
                '  VirtualBox''s VM list for Linux: missing; the first start on Linux makes it'
                '  record of the last start with VirtualBox names: none'
                '  last run in the log: none'
            )) { $result.Lines | Should -Contain $line }
        @($result.Lines | Where-Object { $_ -like '*may read and write the stick*' -or $_ -like '*partitions open in*' }) | Should -BeNullOrEmpty
    }

    It 'reports VirtualBox''s VM list for Linux and the record of the last start: <Case>' -ForEach @(
        @{ Case = 'a list that names the VM, a record with a version'; List = 'uuid="{5ca1ab1e-0000-4000-8000-000000000001}"'; Record = "linux 7.2`n"
            Lines = @('  VirtualBox''s VM list for Linux: found, and it names the VM', '  record of the last start with VirtualBox names: Linux, with VirtualBox''s main version') }
        @{ Case = 'a list without the VM, a record without a version'; List = ''; Record = 'windows'
            Lines = @('  VirtualBox''s VM list for Linux: found, but it does not name the VM; the next start on Linux adds it', '  record of the last start with VirtualBox names: Windows, without VirtualBox''s main version') }
        @{ Case = 'a damaged record'; List = $null; Record = 'kelda 9.9'
            Lines = @('  VirtualBox''s VM list for Linux: missing; the first start on Linux makes it', '  record of the last start with VirtualBox names: unknown, since it cannot be read or a write of it did not finish') }
    ) {
        if ($null -ne $List) {
            $entry = if ($List) { "    <MachineEntry $List src=`"/media/user/STICK/VirtualBox/Test VM/Test VM.vbox`"/>" } else { '' }
            Write-TestFile -Path (Join-Path $script:stateStick 'VirtualBox-linux\VirtualBox.xml') -Text ((@('<?xml version="1.0"?>', '<VirtualBox xmlns="http://www.virtualbox.org/" version="1.12-linux">',
                            '  <Global><MachineRegistry>', $entry, '  </MachineRegistry></Global>', '</VirtualBox>', '') -join "`n"))
        }
        Write-TestFile -Path (Join-Path $script:stateStick 'LauncherData\state\virtualbox.txt') -Text $Record
        $result = Invoke-StateCheck
        foreach ($line in $Lines) { $result.Lines | Should -Contain $line }
        $result.ExitCode | Should -Be 0
        ($result.Lines -join "`n") | Should -Not -MatchExactly 'kelda|9\.9|7\.2|5ca1ab1e|STICK'
    }

    Context 'on Linux, through the launcher''s Linux pieces' {
        BeforeEach {
            # The tool's own calls see Linux; the launcher's pieces below are its test doubles.
            Mock Test-PvmLinuxHost { $true }
            Mock Get-PvmStickLocation { [pscustomobject]@{ Kind = 'MountPoint'; Letter = ''; Path = $Root; Mount = '/media/user/STICK'; Source = '/dev/sdq3'; Device = '65:3'; FileSystem = 'ntfs3'; ReadOnly = $false } }
            Mock Get-PvmStickDevice { [pscustomobject]@{ Partition = [pscustomobject]@{ Offset = [int64]2500000 * 512; Size = [int64]1400000 * 512 }; Disk = [pscustomobject]@{ Number = 'sdq'; Sequence = '31' }; Device = '/dev/sdq' } }
            Mock Get-PvmStickProblem {}
            Mock Invoke-PvmTestDeviceAccess { $true }
            Mock Get-PvmLinuxVmPartitionUse { [pscustomobject]@{ Uses = @(); Open = 0; Problem = '' } }
            Mock Get-PvmMountedVmPartition { throw 'Windows only' }
        }

        It 'says that the next start asks for no password, and that no partition of the VM is open' {
            $result = Invoke-StateCheck
            foreach ($line in @(
                    '  the stick is the configured one: yes'
                    '  this user may read and write the stick''s disk: yes, so the next start asks for no password'
                    '  partitions open in the VM''s part of the stick: none'
                    '  VMware disk file points at the stick: not checked on Linux, where the launcher starts only VirtualBox'
                    '  VirtualBox''s VM list for Linux: missing; the first start on Linux makes it'
                )) { $result.Lines | Should -Contain $line }
            @($result.Lines | Where-Object { $_ -like '*partitions mounted in*' }) | Should -BeNullOrEmpty
            Should -Invoke Invoke-PvmTestDeviceAccess -Times 1 -Exactly -ParameterFilter { $Path -ceq '/dev/sdq' }
            Should -Invoke Get-PvmLinuxVmPartitionUse -Times 1 -Exactly -ParameterFilter { $DataPartitionStart -eq 2500000 -and $Disk.Number -ceq 'sdq' }
            ($result.Lines -join "`n") | Should -Not -MatchExactly 'sdq|STICK|65:3'
        }

        It 'says that the next start asks for the password, and needs attention for open partitions' {
            Mock Invoke-PvmTestDeviceAccess { $false }
            Mock Get-PvmLinuxVmPartitionUse { [pscustomobject]@{ Uses = @('mounted', 'used as swap'); Open = 2; Problem = '' } }
            $result = Invoke-StateCheck
            $result.Lines | Should -Contain '  this user may read and write the stick''s disk: no, so the next start asks for the administrator password'
            $result.Lines | Should -Contain '  partitions open in the VM''s part of the stick: mounted, used as swap'
            $result.ExitCode | Should -Be 1
            $result.Lines[-1] | Should -BeExactly 'RESULT: ATTENTION - a stick partition open in the VM''s part'
        }

        It 'says why it cannot tell: <Case>' -ForEach @(
            @{ Case = 'a folder on no disk that Linux mounted'; Setup = { Mock Get-PvmStickLocation { $null } }; Why = 'since the stick folder is not on a partition of a disk that Linux mounted' }
            @{ Case = 'Linux cannot say'; Setup = { Mock Get-PvmStickDevice { throw 'lsblk' } }; Why = 'since Linux did not say which disk the stick is' }
            @{ Case = 'another stick'; Setup = { Mock Get-PvmStickProblem { 'another stick' } }; Why = 'since the stick is not the configured one' }
        ) {
            & $Setup
            $result = Invoke-StateCheck
            $result.Lines | Should -Contain "  this user may read and write the stick's disk: unknown, $Why"
            $result.Lines | Should -Contain "  partitions open in the VM's part of the stick: unknown, $Why"
            Should -Invoke Invoke-PvmTestDeviceAccess -Times 0 -Exactly
        }

        It 'says when the stick was plugged in again, or the system''s program test is missing' {
            Mock Invoke-PvmTestDeviceAccess { throw 'This PC has no program test in /usr/bin or /bin.' }
            Mock Get-PvmLinuxVmPartitionUse { [pscustomobject]@{ Uses = @(); Open = 0; Problem = 'the stick was pulled out or plugged in again meanwhile' } }
            $result = Invoke-StateCheck
            $result.Lines | Should -Contain '  this user may read and write the stick''s disk: unknown, since this PC has no program test'
            $result.Lines | Should -Contain '  partitions open in the VM''s part of the stick: unknown, since the stick was pulled out or plugged in again meanwhile'
            $result.ExitCode | Should -Be 0
        }
    }

    It 'reports VM files that disagree with the settings, and VirtualBox storage settings that stop a start' {
        $settings = Join-Path $script:stateStick 'LauncherData\settings.psd1'
        [IO.File]::WriteAllText($settings, [IO.File]::ReadAllText($settings).Replace("VMwareDisk = 'VMware\stick.vmdk'", "VMwareDisk = 'VMware\other.vmdk'").Replace("VirtualBoxVmUuid = '5ca1ab1e-0000-4000-8000-000000000001'", "VirtualBoxVmUuid = '5ca1ab1e-0000-4000-8000-0000000000ff'"))
        $vbox = Join-Path $script:stateStick 'VirtualBox\Test VM\Test VM.vbox'
        [IO.File]::WriteAllText($vbox, [IO.File]::ReadAllText($vbox).Replace('useHostIOCache="true"', 'useHostIOCache="false"').Replace('<AttachedDevice type="HardDisk"', '<AttachedDevice type="HardDisk" bandwidthGroup="slow"'))
        Mock -ModuleName PortableVM Invoke-PvmGetDiskPartition {
            [pscustomobject]@{ DiskNumber = 99; Offset = [uint64]2048 * 512; Size = [uint64]100000 * 512; DriveLetter = [char]'K'; AccessPaths = @('K:\') }
            [pscustomobject]@{ DiskNumber = 99; Offset = [uint64]2500000 * 512; Size = [uint64]1400000 * 512; DriveLetter = [char]'Q'; AccessPaths = @('Q:\') }
        }
        $result = Invoke-StateCheck
        $result.ExitCode | Should -Be 1
        foreach ($line in @(
                '  VMware disk file as the .vmx attaches it: no, the settings name another file'
                '  VirtualBox disk file and UUID as the .vbox has them: no, the settings name another UUID'
                '  VirtualBox host I/O cache on for the stick disk: unknown'
                '  VirtualBox bandwidth group on the stick disk: unknown'
                '  partitions mounted in the VM''s part of the stick: 1'
            )) { $result.Lines | Should -Contain $line }
        $result.Lines[-1] | Should -BeLike 'RESULT: ATTENTION - *VM files that disagree with the settings*a stick partition mounted in the VM''s part*'
        ($result.Lines -join "`n") | Should -Not -Match 'Kelda|5ca1ab1e|other\.vmdk'
    }

    It 'reports VirtualBox storage settings that stop a VirtualBox start' {
        $vbox = Join-Path $script:stateStick 'VirtualBox\Test VM\Test VM.vbox'
        [IO.File]::WriteAllText($vbox, [IO.File]::ReadAllText($vbox).Replace('useHostIOCache="true"', 'useHostIOCache="false"').Replace('<AttachedDevice type="HardDisk"', '<AttachedDevice type="HardDisk" bandwidthGroup="slow"'))
        $result = Invoke-StateCheck
        $result.ExitCode | Should -Be 1
        $result.Lines | Should -Contain '  VirtualBox host I/O cache on for the stick disk: no'
        $result.Lines | Should -Contain '  VirtualBox bandwidth group on the stick disk: set'
        $result.Lines[-1] | Should -BeExactly 'RESULT: ATTENTION - VirtualBox storage settings'
    }

    It 'changes nothing on the stick, in any of these states' {
        $logLines = @((Get-StateLogLine '----- Start VM -----'), (Get-StateLogLine 'Using VMware'), (Get-StateLogLine '----- End: exit code 0 -----'))
        Write-TestFile -Path (Join-Path $script:stateStick 'LauncherData\logs\launcher.log') -Text (($logLines -join "`r`n") + "`r`n")
        Write-TestFile -Path (Join-Path $script:stateStick 'VMware\stick.vmdk.pvm-tmp') -Text 'x'
        Write-TestFile -Path (Join-Path $script:stateStick 'LauncherData\backups\VMware\stick.vmdk.orig') -Text (Get-StateDescriptorText -Extents 'RW 9 FLAT "\\.\PortableVM-disarmed" 0')
        Write-TestFile -Path (Join-Path $script:stateStick 'VirtualBox\Test VM\stick.vmdk') -Text (Get-StateDescriptorText -Extents 'RW 3900000 FLAT "\\.\PhysicalDrive1" 0')
        $before = Get-StateTree -Root $TestDrive
        $null = Invoke-StateCheck
        Get-StateTree -Root $TestDrive | Should -BeExactly $before
    }

    It 'counts writes that did not finish, but not what a guided fix put aside, and says the next start would ask about or stop at one' {
        Write-TestFile -Path (Join-Path $script:stateStick 'VMware\stick.vmdk.pvm-tmp') -Text 'x'
        Write-TestFile -Path (Join-Path $script:stateStick 'Other\notes.txt.pvm-old') -Text 'x'
        Write-TestFile -Path (Join-Path $script:stateStick 'LauncherData\backups\removed\20261112-101530\VMware\stick.vmdk.pvm-old') -Text 'x'
        $result = Invoke-StateCheck
        $result.Lines | Should -Contain '  writes that did not finish (.pvm-tmp or .pvm-old files): 2'
        $result.Lines | Should -Contain '  the next start would ask about or stop at a write that did not finish: yes'
        $result.ExitCode | Should -Be 1
        $result.Lines[-1] | Should -BeExactly 'RESULT: ATTENTION - writes that did not finish'
    }

    It 'names what a deploy that did not finish left' {
        $null = New-Item -ItemType Directory -Path (Join-Path $script:stateStick 'Launcher.new')
        $result = Invoke-StateCheck
        $result.Lines | Should -Contain '  left by a deploy that did not finish: Launcher.new'
        $result.Lines[-1] | Should -BeExactly 'RESULT: ATTENTION - what a deploy left'
    }

    It 'says why the next start rewrites a disk file that names another disk, which needs no attention' {
        Write-TestFile -Path (Join-Path $script:stateStick 'VirtualBox\Test VM\stick.vmdk') -Text (Get-StateDescriptorText -Extents 'RW 2500000 FLAT "\\.\PhysicalDrive7" 0', 'RW 1400000 ZERO')
        $result = Invoke-StateCheck
        $result.Lines | Should -Contain '  VirtualBox disk file points at the stick: no; the next start rewrites it because the disk device differs'
        $result.ExitCode | Should -Be 0
    }

    It 'needs attention for a disk file that points at the stick while no VM runs, and none while one runs' {
        Write-TestFile -Path (Join-Path $script:stateStick 'VMware\stick.vmdk') -Text (Get-StateDescriptorText -Extents 'RW 2500000 FLAT "\\.\PhysicalDrive99" 0', 'RW 1400000 ZERO')
        $result = Invoke-StateCheck
        $result.Lines | Should -Contain '  VMware disk file points at the stick: yes, although no VM runs'
        $result.Lines[-1] | Should -BeExactly 'RESULT: ATTENTION - a disk file that points at the stick while no VM runs'
        Mock Get-CompareVmProcess { 'vmware-vmx.exe' }
        $result = Invoke-StateCheck
        $result.Lines | Should -Contain '  VMware disk file points at the stick: yes, while a VM runs'
        $result.Lines[-1] | Should -BeExactly 'RESULT: OK - nothing needs attention'
    }

    It 'says that the next start rewrites a disk file in the layout of the earliest launchers, or with the read-only boot area of its first build' {
        # VMware: the layout of pull request 20 at e6c2cdd; VirtualBox: the layout of the earliest launchers.
        Write-TestFile -Path (Join-Path $script:stateStick 'VMware\stick.vmdk') -Text (Get-StateDescriptorText -Extents 'RDONLY 2048 FLAT "\\.\PhysicalDrive99" 0', 'RW 2497952 FLAT "\\.\PhysicalDrive99" 2048', 'RW 1400000 ZERO')
        Write-TestFile -Path (Join-Path $script:stateStick 'VirtualBox\Test VM\stick.vmdk') -Text (Get-StateDescriptorText -Extents 'RW 3900000 FLAT "\\.\PhysicalDrive99" 0')
        $result = Invoke-StateCheck
        $result.Lines | Should -Contain '  VMware disk file points at the stick: no; the next start rewrites it because a size, the access mode, the extent type and the number of extents differ'
        $result.Lines | Should -Contain '  VirtualBox disk file points at the stick: no; the next start rewrites it because a size and the number of extents differ'
        $result.Lines[-1] | Should -BeExactly 'RESULT: OK - nothing needs attention'
    }

    It 'says nothing about the boot area, and needs no attention, whatever ProtectBootArea says and wherever a partition starts' {
        $settings = Join-Path $script:stateStick 'LauncherData\settings.psd1'
        [IO.File]::WriteAllText($settings, [IO.File]::ReadAllText($settings).Replace('    SchemaVersion = 2', "    SchemaVersion = 2`r`n    ProtectBootArea = `$true"))
        Mock -ModuleName PortableVM Invoke-PvmGetDiskPartition {
            [pscustomobject]@{ DiskNumber = 99; Offset = [uint64]0; Size = [uint64]1000 * 512; DriveLetter = [char]0; AccessPaths = @() }
            [pscustomobject]@{ DiskNumber = 99; Offset = [uint64]2500000 * 512; Size = [uint64]1400000 * 512; DriveLetter = [char]'Q'; AccessPaths = @('Q:\') }
        }
        $result = Invoke-StateCheck
        @($result.Lines | Where-Object { $_ -like '*boot area*' }) | Should -BeNullOrEmpty
        $result.Lines | Should -Contain '  VMware disk file points at the stick: no, it is disarmed: it names no disk until a start points it at the stick'
        $result.Lines | Should -Contain '  VirtualBox disk file points at the stick: no, it is disarmed: it names no disk until a start points it at the stick'
        $result.Lines[-1] | Should -BeExactly 'RESULT: OK - nothing needs attention'
    }

    It 'says when the next start stops at a disk file it cannot read' {
        Write-TestFile -Path (Join-Path $script:stateStick 'VMware\stick.vmdk') -Text 'no descriptor'
        $result = Invoke-StateCheck
        $result.Lines | Should -Contain '  VMware disk file points at the stick: unknown; the launcher cannot read it, so the next start with VMware stops'
        $result.Lines[-1] | Should -BeExactly 'RESULT: ATTENTION - a disk file the launcher cannot read'
    }

    It 'reports a disk file it cannot read now, as while a program holds it, and goes on' {
        $held = [IO.File]::Open((Join-Path $script:stateStick 'VMware\stick.vmdk'), 'Open', 'Read', 'None')
        try { $result = Invoke-StateCheck }
        finally { $held.Dispose() }
        $result.Lines | Should -Contain '  VMware disk file points at the stick: unknown, since it cannot be read now'
        $result.Lines | Should -Contain '  VirtualBox disk file points at the stick: no, it is disarmed: it names no disk until a start points it at the stick'
        $result.Lines[-1] | Should -BeExactly 'RESULT: OK - nothing needs attention'
    }

    It 'answers unknown when it cannot tell whether the next start would stop, and goes on' {
        Mock Get-PvmLeftoverProblem { throw [IO.IOException]::new('The process cannot access the file.') }
        $result = Invoke-StateCheck
        $result.Lines | Should -Contain '  the next start would ask about or stop at a write that did not finish: unknown, since a file cannot be read now'
        $result.Lines[-1] | Should -BeExactly 'RESULT: OK - nothing needs attention'
    }

    It 'says when it could not read every folder for the count of writes that did not finish' {
        $locked = Join-Path $script:stateStick 'Locked'
        $null = New-Item -ItemType Directory -Path $locked
        $null = & icacls.exe $locked /deny "$($env:USERNAME):(OI)(CI)(RD)"
        try { $result = Invoke-StateCheck }
        finally { $null = & icacls.exe $locked /remove:d "$($env:USERNAME)" }
        $result.Lines | Should -Contain '  writes that did not finish (.pvm-tmp or .pvm-old files): 0, but some folders could not be read'
    }

    It 'says when a request or a stop without a run follows the last run' {
        $log = @(
            (Get-StateLogLine -Message '----- Start VM -----' -Time '2026-11-20T09:00:00.000+01:00' -ProcessId 10)
            (Get-StateLogLine -Message '----- End: exit code 0 -----' -Time '2026-11-20T09:00:05.000+01:00' -ProcessId 10)
            (Get-StateLogLine -Message 'Asking for administrator rights' -Time '2026-11-22T10:00:00.000+01:00' -ProcessId 11)
            (Get-StateLogLine -Message 'STOPPED: The request for administrator rights was declined.' -Time '2026-11-22T10:00:01.000+01:00' -ProcessId 11)
        )
        Write-TestFile -Path (Join-Path $script:stateStick 'LauncherData\logs\launcher.log') -Text (($log -join "`r`n") + "`r`n")
        $result = Invoke-StateCheck
        $result.Lines | Should -Contain '  after the last run, the log holds a request or a stop of no run: yes'
    }

    It 'reports the copies, and whether a disk file''s copies name no raw disk' {
        $copy = Join-Path $script:stateStick 'LauncherData\backups\VMware\stick.vmdk.orig'
        Write-TestFile -Path $copy -Text (Get-StateDescriptorText -Extents 'RW 2500000 FLAT "\\.\PortableVM-disarmed" 0', 'RW 1400000 ZERO')
        Write-TestFile -Path (Join-Path $script:stateStick 'LauncherData\backups\VMware\stick.vmdk.previous.orig') -Text (Get-StateDescriptorText -Extents 'RW 2500000 FLAT "\\.\PortableVM-disarmed" 0', 'RW 1400000 ZERO')
        Write-TestFile -Path (Join-Path $script:stateStick 'LauncherData\backups\VirtualBox\VirtualBox.xml.launcher-backup') -Text '<VirtualBox/>'
        $result = Invoke-StateCheck
        $result.Lines | Should -Contain '  VMware disk file, first copy: yes'
        $result.Lines | Should -Contain '  VMware disk file, copy of the version before the latest rewrite: yes'
        $result.Lines | Should -Contain '  VMware disk file, its copies name no raw disk: yes'
        $result.Lines | Should -Contain '  VirtualBox.xml, first copy: yes'
        $result.ExitCode | Should -Be 0

        Write-TestFile -Path $copy -Text (Get-StateDescriptorText -Extents 'RW 2500000 FLAT "\\.\PhysicalDrive99" 0', 'RW 1400000 ZERO')
        $result = Invoke-StateCheck
        $result.Lines | Should -Contain '  VMware disk file, its copies name no raw disk: no'
        $result.Lines[-1] | Should -BeExactly 'RESULT: ATTENTION - a copy that names a raw disk'
    }

    It 'says when the stick is not the configured one, or when Windows does not say' {
        Mock -ModuleName PortableVM Invoke-PvmGetDisk { [pscustomobject]@{ Number = 99; PartitionStyle = 'MBR'; Signature = [uint32]0x5CA1AB1F; LogicalSectorSize = 512; Size = [uint64]4000000 * 512; IsBoot = $false; IsSystem = $false } }
        $result = Invoke-StateCheck
        $result.Lines | Should -Contain '  the stick is the configured one: no'
        $result.Lines | Should -Contain '  VMware disk file points at the stick: unknown, since the stick is not the configured one'
        $result.Lines[-1] | Should -BeExactly 'RESULT: ATTENTION - not the configured stick'

        Mock -ModuleName PortableVM Invoke-PvmGetDisk { throw 'Access is denied.' }
        $result = Invoke-StateCheck
        $result.Lines | Should -Contain '  the stick is the configured one: unknown, since Windows did not say which disk it is'
        $result.ExitCode | Should -Be 0
    }

    It 'checks no VM file when the settings do not pass' {
        Write-TestFile -Path (Join-Path $script:stateStick 'LauncherData\settings.psd1') -Text "@{ SchemaVersion = 2; Hypervisor = 'VBox' }"
        $result = Invoke-StateCheck
        $result.Lines | Should -Contain '  settings pass the launcher''s checks: no'
        $result.Lines | Should -Contain '  the VM files: not checked, since the settings do not pass'
        $result.Lines[-1] | Should -BeExactly 'RESULT: ATTENTION - settings that do not pass'
        Should -Invoke -CommandName Invoke-PvmGetDisk -ModuleName PortableVM -Times 0 -Exactly
    }

    It 'reports a saved state' {
        Write-TestFile -Path (Join-Path $script:stateStick 'VMware\Test VM.vmx') -Text ((@('config.version = "8"', 'suspend.disabled = "TRUE"', 'checkpoint.vmState = "Test VM.vmss"',
                    'scsi0:0.fileName = "stick.vmdk"', 'scsi0:0.present = "TRUE"', '') -join "`r`n"))
        $result = Invoke-StateCheck
        $result.Lines | Should -Contain '  VMware saved state: yes'
        $result.Lines[-1] | Should -BeExactly 'RESULT: ATTENTION - a saved state'
    }

    It 'sums up the last run in the log by kinds, its program, its end and its age' {
        $log = @(
            (Get-StateLogLine -Message '----- Start VM -----' -Time '2026-11-18T09:00:00.000+01:00' -ProcessId 10)
            (Get-StateLogLine -Message '----- End: exit code 0 -----' -Time '2026-11-18T09:00:05.000+01:00' -ProcessId 10)
            (Get-StateLogLine -Message 'Asking for administrator rights' -Time '2026-11-20T10:00:00.000+01:00' -ProcessId 11)
            (Get-StateLogLine -Message '----- Start VM (dry run) -----' -Time '2026-11-20T10:00:01.000+01:00' -ProcessId 12)
            (Get-StateLogLine -Message 'Stick found: disk 99 (\\.\PhysicalDrive99), drive Q:, ID 5CA1AB1E' -Time '2026-11-20T10:00:02.000+01:00' -ProcessId 12)
            (Get-StateLogLine -Message 'Using VirtualBox' -Time '2026-11-20T10:00:02.100+01:00' -ProcessId 12)
            (Get-StateLogLine -Message 'DRY RUN - a real start would stop here: Kelda Box is gone' -Time '2026-11-20T10:00:02.200+01:00' -ProcessId 12)
            (Get-StateLogLine -Message '----- End (dry run): exit code 1 -----' -Time '2026-11-20T10:00:03.000+01:00' -ProcessId 12)
        )
        Write-TestFile -Path (Join-Path $script:stateStick 'LauncherData\logs\launcher.log') -Text (($log -join "`r`n") + "`r`n")
        $result = Invoke-StateCheck
        foreach ($line in @(
                '  last run in the log: a dry run, 3 day(s) ago'
                '  last run used: VirtualBox'
                '  last run ended: yes, with exit code 1'
                '  last run stopped, or a real start would have: yes'
                '    stick found'
                '    a real start would stop here'
            )) { $result.Lines | Should -Contain $line }
        $result.ExitCode | Should -Be 0
    }

    It 'says when the last run has no End line' {
        Write-TestFile -Path (Join-Path $script:stateStick 'LauncherData\logs\launcher.log') -Text ((Get-StateLogLine '----- Start VM -----') + "`r`n" + (Get-StateLogLine 'Using VMware') + "`r`n")
        $result = Invoke-StateCheck
        $result.Lines | Should -Contain '  last run in the log: a start, 3 day(s) ago'
        $result.Lines | Should -Contain '  last run ended: no; its End line is missing, as when it was cut off'
    }

    It 'prints nothing from the stick: no path, name, number or ID' {
        Write-TestFile -Path (Join-Path $script:stateStick 'LauncherData\logs\launcher.log') -Text ((Get-StateLogLine 'Stick found: disk 99 (\\.\PhysicalDrive99), drive Q:, ID 5CA1AB1E') + "`r`n" + (Get-StateLogLine 'STOPPED: Kelda Box is gone') + "`r`n")
        Write-TestFile -Path (Join-Path $script:stateStick 'VirtualBox\Test VM\stick.vmdk') -Text (Get-StateDescriptorText -Extents 'RW 3900000 FLAT "\\.\PhysicalDrive1" 0')
        $text = (Invoke-StateCheck).Lines -join "`n"
        foreach ($value in @($script:stateStick, 'Kelda', 'Test VM', '5CA1AB1E', 'PhysicalDrive', '3900000', 'Q:')) { $text.Contains($value) | Should -BeFalse -Because $value }
    }

    It 'finds the stick folder by itself, and fails with exit code 2 when it finds none' {
        Mock Get-CompareDriveRoot { @($TestDrive) }
        $result = Invoke-StickState -RepositoryPath $script:repoRoot -Now ([datetimeoffset]::Now)
        $result.Lines[0] | Should -BeExactly '  stick folder: found by its Launcher and LauncherData folders'
        Remove-Item -LiteralPath (Join-Path $script:stateStick 'Launcher') -Recurse -Force
        $result = Invoke-StickState -RepositoryPath $script:repoRoot -Now ([datetimeoffset]::Now)
        $result.ExitCode | Should -Be 2
        $result.Lines[-1] | Should -BeLike 'RESULT: FAILED - found 0 folders with Launcher and LauncherData*'
    }

    It 'runs as a script and exits with the check''s code' {
        Write-TestFile -Path (Join-Path $script:stateStick 'LauncherData\settings.psd1') -Text '@{ SchemaVersion = 2 }'
        $previous = $env:PVM_TEST
        $env:PVM_TEST = ''
        try { $lines = @(& powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $script:repoRoot 'tools\Test-StickState.ps1') -Target $script:stateStick 2>&1 | ForEach-Object { "$_" }) }
        finally { $env:PVM_TEST = $previous }
        $LASTEXITCODE | Should -Be 1
        $lines[-1] | Should -BeExactly 'RESULT: ATTENTION - settings that do not pass'
    }
}

Describe 'New-StickSettings' {
    BeforeAll {
        Get-Module -Name PortableVM | Remove-Module -Force
        Import-Module -Name (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force -Global -DisableNameChecking

        # Make the stand-in PC's stick: the stick folder's partition, Data, is on disk 99, which is
        # the stick, with the partition style $Style; with -System it holds the running system. On
        # Windows through the storage cmdlets, on Linux through findmnt's and lsblk's answers.
        function Use-SetupDisk {
            param([string]$Style = 'MBR', [switch]$System)
            if ($script:onWindows) {
                Mock -ModuleName PortableVM Invoke-PvmGetPartition { [pscustomobject]@{ DiskNumber = 99; Offset = [uint64]2500000 * 512; Size = [uint64]1400000 * 512 } }
                $disk = "[pscustomobject]@{ Number = 99; PartitionStyle = '$Style'; Signature = [uint32]0x5CA1AB1E; LogicalSectorSize = 512; Size = [uint64]4000000 * 512; IsBoot = `$$System; IsSystem = `$$System }"
                Mock -ModuleName PortableVM Invoke-PvmGetDisk ([scriptblock]::Create($disk))
                return
            }
            Mock -ModuleName PortableVM Get-PvmLinuxMount { [pscustomobject]@{ Target = '/media/user/STICK'; Source = '/dev/sdz2'; Device = '8:242'; FileSystem = 'ntfs3'; ReadOnly = $false } }
            $type = if ($Style -eq 'MBR') { 'dos' } else { $Style.ToLowerInvariant() }
            $root = if ($System) { '"/"' } else { 'null' }
            $json = '{"name":"sdz","kname":"sdz","path":"/dev/sdz","maj:min":"8:240","type":"disk","pttype":"' + $type + '","ptuuid":"5ca1ab1e","log-sec":512,"size":2048000000,' +
            '"start":null,"disk-seq":42,"mountpoints":[null],"children":[' +
            '{"name":"sdz1","kname":"sdz1","path":"/dev/sdz1","maj:min":"8:241","type":"part","start":2048,"size":1000000000,"mountpoints":[' + $root + ']},' +
            '{"name":"sdz2","kname":"sdz2","path":"/dev/sdz2","maj:min":"8:242","type":"part","start":2500000,"size":716800000,"mountpoints":["/media/user/STICK"]}]}'
            Mock -ModuleName PortableVM Get-PvmLinuxBlockDevice ([scriptblock]::Create("ConvertFrom-Json -InputObject '$json'"))
        }

        # Write a new stick in $Root: the launcher, both VMs and their disk files, no settings.
        function Initialize-SetupStick {
            param([string]$Root)
            Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue
            $descriptor = (@('# Disk DescriptorFile', 'version=1', 'createType="fullDevice"', '', 'RW 3900000 FLAT "\\.\PhysicalDrive99" 0', '', 'ddb.adapterType = "ide"', '') -join "`r`n")
            Write-TestFile -Path (Join-Path $Root 'Launcher\Start-PortableVM.ps1') -Text '# script'
            Write-TestFile -Path (Join-Path $Root 'VMware\Test VM.vmx') -Text ((@('.encoding = "windows-1252"', 'config.version = "8"', 'uuid.action = "keep"', 'suspend.disabled = "TRUE"',
                        'scsi0:0.fileName = "stick.vmdk"', 'scsi0:0.present = "TRUE"', '') -join "`r`n"))
            Write-TestFile -Path (Join-Path $Root 'VMware\stick.vmdk') -Text $descriptor
            Write-TestFile -Path (Join-Path $Root 'VirtualBox\Test VM\stick.vmdk') -Text $descriptor
            Write-TestFile -Path (Join-Path $Root 'VirtualBox\Test VM\Test VM.vbox') -Text ((@('<?xml version="1.0"?>', '<VirtualBox xmlns="http://www.virtualbox.org/" version="1.19-windows">',
                        '  <Machine uuid="{5ca1ab1e-0000-4000-8000-000000000001}" name="Test VM" OSType="Debian_64">',
                        '    <MediaRegistry><HardDisks><HardDisk uuid="{5ca1ab1e-0000-4000-8000-000000000002}" location="stick.vmdk" format="VMDK"/></HardDisks></MediaRegistry>',
                        '    <Hardware><StorageControllers><StorageController name="SATA" type="AHCI" useHostIOCache="true">',
                        '      <AttachedDevice type="HardDisk" port="0" device="0"><Image uuid="{5ca1ab1e-0000-4000-8000-000000000002}"/></AttachedDevice>',
                        '    </StorageController></StorageControllers></Hardware>', '  </Machine>', '</VirtualBox>', '') -join "`n"))
            Write-TestFile -Path (Join-Path $Root 'VirtualBox\VirtualBox.xml') -Text ((@('<?xml version="1.0"?>', '<VirtualBox xmlns="http://www.virtualbox.org/" version="1.12-windows"/>', '') -join "`n"))
        }

        # The settings the tool writes for that stick.
        $script:setupText = (@(
                '# Written by tools\New-StickSettings.ps1 from the stick and its VM files. Every setting is in'
                '# examples\settings.example.psd1. The launcher reads the disk files and the VM''s UUID from the'
                '# .vmx and the .vbox, so they are not set here.'
                '@{'
                '    SchemaVersion = 2'
                '    StickMbrSignature = ''5CA1AB1E'''
                '    StickSectors = 4000000'
                '    VmSectors = 3900000'
                '    DataPartitionStart = 2500000'
                '    VirtualBoxHome = ''VirtualBox'''
                '    VirtualBoxVbox = ''VirtualBox\Test VM\Test VM.vbox'''
                '    VMwareVmx = ''VMware\Test VM.vmx'''
                '}'
                ''
            ) -join "`r`n")

        # Return every file below $Root with its hash, and every folder, as sorted lines.
        function Get-SetupTree {
            param([string]$Root)
            @(Get-ChildItem -LiteralPath $Root -Recurse -Force | Sort-Object FullName | ForEach-Object {
                    if ($_.PSIsContainer) { "$($_.FullName)\" } else { "$($_.FullName) $((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)" }
                })
        }

        # Run the tool on the scratch stick; return its result.
        function Invoke-SetupCheck {
            param([switch]$Compare, [hashtable]$More = @{})
            Invoke-StickSetup -RepositoryPath $script:repoRoot -Target $script:setupStick -Compare:$Compare -OutputRoot $script:setupOut -Now ([datetimeoffset]::new(2026, 11, 27, 9, 30, 0, [TimeSpan]::FromHours(1))) @More
        }
    }

    BeforeEach {
        $script:setupStick = Join-Path $TestDrive 'setup stick'
        $script:setupOut = Join-Path $TestDrive 'setup out'
        Remove-Item -LiteralPath $script:setupOut -Recurse -Force -ErrorAction SilentlyContinue
        Initialize-SetupStick -Root $script:setupStick
        $script:settingsPath = Join-Path $script:setupStick 'LauncherData\settings.psd1'
        Mock Write-Host {}
        Use-SetupDisk
        # On Linux the tool runs as a normal user.
        Mock Get-PvmEffectiveUserId { '1000' }
        Mock -ModuleName PortableVM Sync-PvmFolder {}
    }

    It 'writes checked settings for a new stick, which pass the launcher''s check, and prints no value' {
        $result = Invoke-SetupCheck
        $result.ExitCode | Should -Be 0 -Because ($result.Lines -join "`n")
        $result.Lines[-1] | Should -BeExactly 'RESULT: WRITTEN - LauncherData\settings.psd1'
        [IO.File]::ReadAllText($script:settingsPath) | Should -BeExactly $script:setupText
        $settings = Import-PvmSetting -Path $script:settingsPath
        $settings['VMwareDisk'] | Should -BeNullOrEmpty
        foreach ($line in @(
                '  stick folder: given'
                '  .vmx files below the stick folder: 1'
                '  .vbox files below the stick folder: 1'
                '  VirtualBox.xml files below the stick folder: 1'
                '  VMware disk file as the .vmx attaches it: yes'
                '  VirtualBox disk file and UUID as the .vbox has them: yes'
                '  the settings pass the launcher''s checks: yes'
            )) { $result.Lines | Should -Contain $line }
        ($result.Lines -join "`n") | Should -Not -Match '5CA1AB1E|Test VM|4000000|3900000|2500000|5ca1ab1e|stick\.vmdk'
        Join-Path $script:setupOut '*' | Should -Not -Exist
    }

    It 'sets up a new stick that has no launcher yet, as the deploy tool needs the settings first' {
        Remove-Item -LiteralPath (Join-Path $script:setupStick 'Launcher') -Recurse
        $result = Invoke-SetupCheck
        $result.ExitCode | Should -Be 0 -Because ($result.Lines -join "`n")
        [IO.File]::ReadAllText($script:settingsPath) | Should -BeExactly $script:setupText
        Join-Path $script:setupStick 'Launcher' | Should -Not -Exist
    }

    It 'never replaces settings that are there, and changes nothing' {
        Write-TestFile -Path $script:settingsPath -Text 'x'
        $result = Invoke-SetupCheck
        $result.ExitCode | Should -Be 1
        $result.Lines[-1] | Should -BeExactly 'RESULT: NOT WRITTEN - LauncherData\settings.psd1 is there already, and the tool never replaces it; compare them with -Compare'
        [IO.File]::ReadAllText($script:settingsPath) | Should -BeExactly 'x'
    }

    It 'compares with the stick''s settings, writing only its own copy on the PC: <Case>' -ForEach @(
        @{ Case = 'the same, with keys of its own'; Change = { param($Text) $Text.Replace('    VMwareVmx', "    Hypervisor = 'VMware'`r`n    VMwareDisk = 'VMware\stick.vmdk'`r`n    VMwareVmx") }
            Code = 0; Last = 'RESULT: SAME - every key the tool would write equals the stick''s settings'; Differ = 'none'; Own = 'Hypervisor, VMwareDisk'
        }
        @{ Case = 'other sizes'; Change = { param($Text) $Text.Replace('StickSectors = 4000000', 'StickSectors = 3999999').Replace('VmSectors = 3900000', 'VmSectors = 3800000') }
            Code = 1; Last = 'RESULT: DIFFERENT - StickSectors, VmSectors'; Differ = 'StickSectors, VmSectors'; Own = 'none'
        }
        @{ Case = 'a path in another case and with /'; Change = { param($Text) $Text.Replace("'VMware\Test VM.vmx'", "'vmware/Test VM.VMX'") }
            Code = 0; Last = 'RESULT: SAME - every key the tool would write equals the stick''s settings'; Differ = 'none'; Own = 'none'
        }
        @{ Case = 'a disk file and a UUID that disagree with the VM''s files'; Change = {
                param($Text) $Text.Replace('    VMwareVmx', "    VMwareDisk = 'VMware\other.vmdk'`r`n    VirtualBoxVmUuid = '5ca1ab1e-0000-4000-8000-0000000000ff'`r`n    VMwareVmx")
            }
            Code = 1; Last = 'RESULT: DIFFERENT - VirtualBoxVmUuid, VMwareDisk'; Differ = 'VirtualBoxVmUuid, VMwareDisk'; Own = 'VirtualBoxVmUuid, VMwareDisk'
        }
    ) {
        Write-TestFile -Path $script:settingsPath -Text (& $Change $script:setupText)
        $before = Get-SetupTree -Root $script:setupStick
        $result = Invoke-SetupCheck -Compare
        $result.ExitCode | Should -Be $Code -Because ($result.Lines -join "`n")
        $result.Lines[-1] | Should -BeExactly $Last
        $result.Lines | Should -Contain "  keys that differ: $Differ"
        $result.Lines | Should -Contain "  keys set only in the stick's settings: $Own"
        Get-SetupTree -Root $script:setupStick | Should -BeExactly $before
        [IO.File]::ReadAllText((Join-Path $script:setupOut '20261127-093000\settings.psd1')) | Should -BeExactly $script:setupText
        ($result.Lines -join "`n") | Should -Not -Match '3999999|3800000|5ca1ab1e|other\.vmdk|Test VM'
    }

    It 'stops and writes nothing when <Case>' -ForEach @(
        @{ Case = 'two .vmx files lie below the stick folder'; Setup = { Write-TestFile -Path (Join-Path $script:setupStick 'VMware\Old\Old VM.vmx') -Text 'config.version = "8"' }
            Reason = 'found 2 .vmx files below the stick folder; name the VM''s with -VMwareVmx'
        }
        @{ Case = 'no VirtualBox.xml lies below the stick folder'; Setup = { Remove-Item -LiteralPath (Join-Path $script:setupStick 'VirtualBox\VirtualBox.xml') }
            Reason = 'found 0 VirtualBox.xml files below the stick folder; name VirtualBox''s home folder with -VirtualBoxHome'
        }
        @{ Case = 'the .vmx attaches no raw disk'; Setup = { Write-TestFile -Path (Join-Path $script:setupStick 'VMware\stick.vmdk') -Text 'RW 10 FLAT "stick-flat.vmdk" 0' }
            Reason = 'the VMware disk file as the .vmx attaches it: no raw-disk file is attached'
        }
        @{ Case = 'the .vbox attaches a disk that its media registry does not list'; Setup = {
                $vbox = Join-Path $script:setupStick 'VirtualBox\Test VM\Test VM.vbox'
                [IO.File]::WriteAllText($vbox, [IO.File]::ReadAllText($vbox).Replace('Image uuid="{5ca1ab1e-0000-4000-8000-000000000002}"', 'Image uuid="{5ca1ab1e-0000-4000-8000-000000000009}"'))
            }
            Reason = 'the VirtualBox disk file and UUID as the .vbox has them: it attaches a disk that its media registry does not list'
        }
        @{ Case = 'VirtualBox.xml lies in the stick folder itself'; Setup = {
                Move-Item -LiteralPath (Join-Path $script:setupStick 'VirtualBox\VirtualBox.xml') -Destination (Join-Path $script:setupStick 'VirtualBox.xml')
            }
            Reason = 'VirtualBox.xml lies in the stick folder itself; VirtualBox''s home must be a folder below it'
        }
        @{ Case = 'the stick is no MBR disk'; Setup = { Use-SetupDisk -Style 'GPT' }
            Reason = 'the stick is no MBR disk with 512-byte sectors, which the launcher needs'
        }
        @{ Case = 'the disk holds the PC''s own system'; Setup = { Use-SetupDisk -System }
            Reason = $(if ($onWindows) { 'the disk the folder is on is this PC''s Windows disk' } else { 'the disk the folder is on holds this PC''s running Linux system' })
        }
    ) {
        & $Setup
        $before = Get-SetupTree -Root $script:setupStick
        $result = Invoke-SetupCheck
        $result.ExitCode | Should -Be 1 -Because ($result.Lines -join "`n")
        $result.Lines[-1] | Should -BeExactly "RESULT: NOT WRITTEN - $Reason"
        Get-SetupTree -Root $script:setupStick | Should -BeExactly $before
    }

    Context 'with the VirtualBox home that a start on Linux makes beside the settings'' one' {
        BeforeEach {
            # A start on Linux writes VirtualBox's VM list for Linux there.
            Write-TestFile -Path (Join-Path $script:setupStick 'VirtualBox-linux\VirtualBox.xml') -Text ((@('<?xml version="1.0"?>', '<VirtualBox xmlns="http://www.virtualbox.org/" version="1.12-linux"/>', '') -join "`n"))
        }

        It 'leaves that home out and writes the settings'' home' {
            $result = Invoke-SetupCheck
            $result.ExitCode | Should -Be 0 -Because ($result.Lines -join "`n")
            [IO.File]::ReadAllText($script:settingsPath) | Should -BeExactly $script:setupText
            $result.Lines | Should -Contain '  VirtualBox.xml files below the stick folder: 2'
            $result.Lines | Should -Contain '  of them in the launcher''s own VirtualBox home for Linux, left out: 1'
        }

        It 'leaves that home out and compares, also when its name differs in case' {
            # Windows refuses a rename that changes only the case, so the folder is written anew.
            Remove-Item -LiteralPath (Join-Path $script:setupStick 'VirtualBox-linux') -Recurse
            Write-TestFile -Path (Join-Path $script:setupStick 'virtualbox-LINUX\VirtualBox.xml') -Text 'x'
            @(Get-ChildItem -LiteralPath $script:setupStick -Directory | Where-Object { $_.Name -like 'virtualbox-linux' } | ForEach-Object { $_.Name }) | Should -BeExactly @('virtualbox-LINUX')
            Write-TestFile -Path $script:settingsPath -Text $script:setupText
            $result = Invoke-SetupCheck -Compare
            $result.ExitCode | Should -Be 0 -Because ($result.Lines -join "`n")
            $result.Lines[-1] | Should -BeExactly 'RESULT: SAME - every key the tool would write equals the stick''s settings'
            $result.Lines | Should -Contain '  of them in the launcher''s own VirtualBox home for Linux, left out: 1'
        }

        It 'leaves it out also when the settings'' home lies one folder down' {
            $null = New-Item -ItemType Directory -Path (Join-Path $script:setupStick 'VMs')
            Move-Item -LiteralPath (Join-Path $script:setupStick 'VirtualBox') -Destination (Join-Path $script:setupStick 'VMs\VirtualBox')
            Move-Item -LiteralPath (Join-Path $script:setupStick 'VirtualBox-linux') -Destination (Join-Path $script:setupStick 'VMs\VirtualBox-linux')
            $result = Invoke-SetupCheck
            $result.ExitCode | Should -Be 0 -Because ($result.Lines -join "`n")
            [IO.File]::ReadAllText($script:settingsPath) | Should -BeExactly $script:setupText.Replace("'VirtualBox'", "'VMs\VirtualBox'").Replace("'VirtualBox\Test VM\Test VM.vbox'", "'VMs\VirtualBox\Test VM\Test VM.vbox'")
        }

        It 'still stops at a second home that is no such companion' {
            Move-Item -LiteralPath (Join-Path $script:setupStick 'VirtualBox-linux') -Destination (Join-Path $script:setupStick 'Other-linux')
            $result = Invoke-SetupCheck
            $result.ExitCode | Should -Be 1 -Because ($result.Lines -join "`n")
            $result.Lines[-1] | Should -BeExactly 'RESULT: NOT WRITTEN - found 2 VirtualBox.xml files below the stick folder; name VirtualBox''s home folder with -VirtualBoxHome'
            $result.Lines | Should -Contain '  of them in the launcher''s own VirtualBox home for Linux, left out: 0'
        }
    }

    It 'takes a VM file or the home by its path from the stick folder or in full: <Case>' -ForEach @(
        @{ Case = 'paths from the stick folder with \'; More = { @{ VirtualBoxHome = 'VirtualBox'; VirtualBoxVbox = 'VirtualBox\Test VM\Test VM.vbox'; VMwareVmx = 'VMware\Test VM.vmx' } } }
        @{ Case = 'paths from the stick folder with / and a / at the end of the folder'; More = { @{ VirtualBoxHome = 'VirtualBox/'; VirtualBoxVbox = 'VirtualBox/Test VM/Test VM.vbox'; VMwareVmx = 'VMware/Test VM.vmx' } } }
        @{ Case = 'full paths in this system''s form'; More = {
                @{ VirtualBoxHome = (Join-Path $script:setupStick 'VirtualBox'); VirtualBoxVbox = (Join-Path $script:setupStick 'VirtualBox\Test VM\Test VM.vbox'); VMwareVmx = (Join-Path $script:setupStick 'VMware\Test VM.vmx') }
            }
        }
        @{ Case = 'full paths with / and a separator at the end of the folder'; More = {
                $root = $script:setupStick.Replace('\', '/')
                @{ VirtualBoxHome = "$root/VirtualBox/"; VirtualBoxVbox = "$root/VirtualBox/Test VM/Test VM.vbox"; VMwareVmx = "$root/VMware/Test VM.vmx" }
            }
        }
    ) {
        # Two of each, so that only the named ones can be taken.
        Write-TestFile -Path (Join-Path $script:setupStick 'Other\VirtualBox.xml') -Text 'x'
        Write-TestFile -Path (Join-Path $script:setupStick 'Other\Old VM.vbox') -Text 'x'
        Write-TestFile -Path (Join-Path $script:setupStick 'Other\Old VM.vmx') -Text 'x'
        $result = Invoke-SetupCheck -More (& $More)
        $result.ExitCode | Should -Be 0 -Because ($result.Lines -join "`n")
        [IO.File]::ReadAllText($script:settingsPath) | Should -BeExactly $script:setupText
    }

    It 'refuses a VM file or the home that it does not find, and says what form the value takes: <Case>' -ForEach @(
        @{ Case = 'the home''s VirtualBox.xml for the home'; More = { @{ VirtualBoxHome = (Join-Path $script:setupStick 'VirtualBox\VirtualBox.xml') } }
            Reason = '-VirtualBoxHome names no folder with VirtualBox.xml below the stick folder; give the folder that holds VirtualBox.xml, by its path from the stick folder or in full'
        }
        @{ Case = 'a .vmx that is not there'; More = { @{ VMwareVmx = 'VMware\Other.vmx' } }
            Reason = '-VMwareVmx names no .vmx file below the stick folder; give the .vmx file, by its path from the stick folder or in full'
        }
        @{ Case = 'the stick folder itself'; More = { @{ VirtualBoxHome = $script:setupStick } }
            Reason = '-VirtualBoxHome names no folder with VirtualBox.xml below the stick folder; give the folder that holds VirtualBox.xml, by its path from the stick folder or in full'
        }
        @{ Case = 'a full path outside the stick folder'; More = { @{ VirtualBoxVbox = (Join-Path $TestDrive 'elsewhere\Test VM.vbox') } }
            Reason = '-VirtualBoxVbox names a path outside the stick folder; give the .vbox file below it, by its path from the stick folder or in full'
        }
        @{ Case = 'a full path in a folder whose name starts like the stick folder''s'; More = { @{ VirtualBoxHome = "$($script:setupStick)2$([IO.Path]::DirectorySeparatorChar)VirtualBox" } }
            Reason = '-VirtualBoxHome names a path outside the stick folder; give the folder that holds VirtualBox.xml below it, by its path from the stick folder or in full'
        }
        @{ Case = 'a path that climbs out of the stick folder'; More = { @{ VirtualBoxHome = '..\VirtualBox' } }
            Reason = '-VirtualBoxHome names no folder with VirtualBox.xml below the stick folder; give the folder that holds VirtualBox.xml, by its path from the stick folder or in full'
        }
    ) {
        $before = Get-SetupTree -Root $script:setupStick
        $result = Invoke-SetupCheck -More (& $More)
        $result.ExitCode | Should -Be 1 -Because ($result.Lines -join "`n")
        $result.Lines[-1] | Should -BeExactly "RESULT: NOT WRITTEN - $Reason"
        Get-SetupTree -Root $script:setupStick | Should -BeExactly $before
        ($result.Lines -join "`n") | Should -Not -Match ([regex]::Escape($script:setupStick))
    }

    It 'refuses a full path that the system cannot read as a path, as Windows PowerShell 5.1 does one with a forbidden character' {
        Mock Test-CompareBelow { throw [ArgumentException]::new('Illegal characters in path.') }
        $result = Invoke-SetupCheck -More @{ VMwareVmx = (Join-Path $script:setupStick 'VMware\Test VM.vmx') }
        $result.ExitCode | Should -Be 1 -Because ($result.Lines -join "`n")
        $result.Lines[-1] | Should -BeExactly 'RESULT: NOT WRITTEN - -VMwareVmx names no .vmx file below the stick folder; give the .vmx file, by its path from the stick folder or in full'
    }

    It 'compares without taking the stick''s disk key for the one raw disk the written settings need' {
        Write-TestFile -Path (Join-Path $script:setupStick 'VMware\Test VM.vmx') -Text ((@('config.version = "8"', 'uuid.action = "keep"', 'suspend.disabled = "TRUE"',
                    'scsi0:0.fileName = "stick.vmdk"', 'scsi0:0.present = "TRUE"', 'scsi0:1.fileName = "second.vmdk"', 'scsi0:1.present = "TRUE"', '') -join "`r`n"))
        Copy-Item -LiteralPath (Join-Path $script:setupStick 'VMware\stick.vmdk') -Destination (Join-Path $script:setupStick 'VMware\second.vmdk')
        Write-TestFile -Path $script:settingsPath -Text $script:setupText.Replace('    VMwareVmx', "    VMwareDisk = 'VMware\stick.vmdk'`r`n    VMwareVmx")
        $result = Invoke-SetupCheck -Compare
        $result.ExitCode | Should -Be 1 -Because ($result.Lines -join "`n")
        $result.Lines[-1] | Should -BeExactly 'RESULT: NOT WRITTEN - the VMware disk file as the .vmx attaches it: more than one raw-disk file is attached'
    }

    It 'says that settings are there already when they appear during the run' {
        Mock Write-PvmFile { throw (Get-PvmWriteException -Code 'Exists' -Message 'An item of that name is in the way.' -Detail 'x') }
        $result = Invoke-SetupCheck
        $result.ExitCode | Should -Be 1
        $result.Lines[-1] | Should -BeExactly 'RESULT: NOT WRITTEN - LauncherData\settings.psd1 is there already, and the tool never replaces it; compare them with -Compare'
    }

    It 'reports host I/O cache off for the stick disk and says how to switch it on, changing nothing in the .vbox' {
        $vbox = Join-Path $script:setupStick 'VirtualBox\Test VM\Test VM.vbox'
        [IO.File]::WriteAllText($vbox, [IO.File]::ReadAllText($vbox).Replace('useHostIOCache="true"', 'useHostIOCache="false"'))
        $before = [IO.File]::ReadAllText($vbox)
        $result = Invoke-SetupCheck
        $result.ExitCode | Should -Be 0 -Because ($result.Lines -join "`n")
        $result.Lines | Should -Contain '  VirtualBox host I/O cache on for the stick disk: no'
        $result.Lines[-1] | Should -BeExactly 'RESULT: WRITTEN - LauncherData\settings.psd1; host I/O cache is off for the stick disk, which -TurnOnHostIOCache switches on'
        [IO.File]::ReadAllText($vbox) | Should -BeExactly $before
    }

    It 'switches host I/O cache on with -TurnOnHostIOCache: that one setting, with the launcher''s copies, and once' {
        $vbox = Join-Path $script:setupStick 'VirtualBox\Test VM\Test VM.vbox'
        $on = [IO.File]::ReadAllText($vbox).Replace('<StorageController name="SATA"', '<StorageController name="IDE" type="PIIX4" useHostIOCache="false"/><StorageController name="SATA"')
        $off = $on.Replace('name="SATA" type="AHCI" useHostIOCache="true"', 'name="SATA" type="AHCI" useHostIOCache="false"')
        [IO.File]::WriteAllText($vbox, $off)
        Write-TestFile -Path $script:settingsPath -Text $script:setupText
        Mock -ModuleName PortableVM Invoke-PvmGetProcess { @() }
        Mock -ModuleName PortableVM Invoke-PvmTestProcess { $false }
        $result = Invoke-SetupCheck -Compare -More @{ TurnOnHostIOCache = $true }
        $result.ExitCode | Should -Be 0 -Because ($result.Lines -join "`n")
        $result.Lines | Should -Contain '  VirtualBox host I/O cache on for the stick disk: yes, switched on now'
        $result.Lines[-1] | Should -BeExactly 'RESULT: SAME - every key the tool would write equals the stick''s settings'
        [IO.File]::ReadAllText($vbox) | Should -BeExactly $on
        [IO.File]::ReadAllText((Join-Path $script:setupStick 'LauncherData\backups\VirtualBox\Test VM\Test VM.vbox.launcher-backup')) | Should -BeExactly $off
        Join-Path $script:setupStick 'LauncherData\backups\VirtualBox\Test VM\Test VM.vbox.previous.launcher-backup' | Should -Exist
        $again = Invoke-SetupCheck -Compare -More @{ TurnOnHostIOCache = $true }
        $again.Lines | Should -Contain '  VirtualBox host I/O cache on for the stick disk: yes'
        [IO.File]::ReadAllText($vbox) | Should -BeExactly $on
    }

    It 'does not switch host I/O cache on, and writes nothing, while <Case>' -ForEach @(
        @{ Case = 'VirtualBox runs'; Setup = { Mock -ModuleName PortableVM Invoke-PvmGetProcess { [pscustomobject]@{ Name = 'VirtualBox.exe'; CommandLine = $null } } -ParameterFilter { $Name -contains 'VirtualBox' } }
            Reason = 'host I/O cache: VirtualBox or its background service is running; close every VirtualBox window, wait a minute, then run the tool again'
        }
        @{ Case = 'VirtualBox''s background service runs'; Setup = { Mock -ModuleName PortableVM Invoke-PvmTestProcess { $true } -ParameterFilter { $Name -eq 'VBoxSVC' } }
            Reason = 'host I/O cache: VirtualBox or its background service is running; close every VirtualBox window, wait a minute, then run the tool again'
        }
        @{ Case = 'the VM has a saved state'; Setup = {
                $vbox = Join-Path $script:setupStick 'VirtualBox\Test VM\Test VM.vbox'
                [IO.File]::WriteAllText($vbox, [IO.File]::ReadAllText($vbox).Replace('OSType="Debian_64"', 'OSType="Debian_64" stateFile="Snapshots\x.sav"'))
            }
            Reason = 'host I/O cache: the VM has a saved state in VirtualBox, which needs the same hardware to resume'
        }
        @{ Case = 'the VM has snapshots'; Setup = {
                $vbox = Join-Path $script:setupStick 'VirtualBox\Test VM\Test VM.vbox'
                [IO.File]::WriteAllText($vbox, [IO.File]::ReadAllText($vbox).Replace('  </Machine>', '    <Snapshot uuid="{5ca1ab1e-0000-4000-8000-000000000005}" name="s"/>' + "`n" + '  </Machine>'))
            }
            Reason = 'host I/O cache: the VM has snapshots, which hold copies of the controller; switch it on in VirtualBox instead'
        }
    ) {
        $vbox = Join-Path $script:setupStick 'VirtualBox\Test VM\Test VM.vbox'
        [IO.File]::WriteAllText($vbox, [IO.File]::ReadAllText($vbox).Replace('useHostIOCache="true"', 'useHostIOCache="false"'))
        Mock -ModuleName PortableVM Invoke-PvmGetProcess { @() }
        Mock -ModuleName PortableVM Invoke-PvmTestProcess { $false }
        & $Setup
        $before = Get-SetupTree -Root $script:setupStick
        $result = Invoke-SetupCheck -More @{ TurnOnHostIOCache = $true }
        $result.ExitCode | Should -Be 1 -Because ($result.Lines -join "`n")
        $result.Lines[-1] | Should -BeExactly "RESULT: NOT WRITTEN - $Reason"
        Get-SetupTree -Root $script:setupStick | Should -BeExactly $before
    }

    It 'takes the .vmx and the .vbox it is given when there are more' {
        Write-TestFile -Path (Join-Path $script:setupStick 'VMware\Old\Old VM.vmx') -Text 'config.version = "8"'
        Write-TestFile -Path (Join-Path $script:setupStick 'VirtualBox\Old\Old.vbox') -Text '<VirtualBox/>'
        $result = Invoke-SetupCheck -More @{ VMwareVmx = 'VMware\Test VM.vmx'; VirtualBoxVbox = 'VirtualBox/Test VM/Test VM.vbox' }
        $result.ExitCode | Should -Be 0 -Because ($result.Lines -join "`n")
        [IO.File]::ReadAllText($script:settingsPath) | Should -BeExactly $script:setupText
    }

    It 'keeps the runs of -Compare below LOCALAPPDATA on Windows' -Tag 'WindowsOnly' {
        Get-SetupOutputRoot | Should -BeExactly (Join-Path $env:LOCALAPPDATA 'PortableVM\setup')
    }

    Context 'on Linux' -Tag 'LinuxOnly' {
        BeforeEach { $script:previousState = $env:XDG_STATE_HOME }
        AfterEach { $env:XDG_STATE_HOME = $script:previousState }

        It 'refuses to run <Case>, before it reads the stick, and writes nothing' -ForEach @(
            @{ Case = 'as root'; Uid = '0'; Reason = 'the tool runs as root; run it as your own user, so that the files it writes are yours' }
            @{ Case = 'for a user it cannot tell'; Uid = ''; Reason = 'the tool cannot tell which user runs it' }
        ) {
            Mock Get-PvmEffectiveUserId { $Uid }
            $before = Get-SetupTree -Root $script:setupStick
            $result = Invoke-SetupCheck
            $result.ExitCode | Should -Be 1 -Because ($result.Lines -join "`n")
            $result.Lines[-1] | Should -BeExactly "RESULT: NOT WRITTEN - $Reason"
            Get-SetupTree -Root $script:setupStick | Should -BeExactly $before
            Should -Invoke -ModuleName PortableVM Get-PvmLinuxMount -Times 0 -Exactly
        }

        It 'stops and writes nothing when <Case>' -ForEach @(
            @{ Case = 'the stick folder is on no disk that Linux mounted'; Setup = { Mock -ModuleName PortableVM Get-PvmLinuxMount { $null } }
                Reason = 'the stick folder is not on a partition of a disk that Linux mounted'
            }
            @{ Case = 'Linux cannot say which disk the folder is on'; Setup = { Mock -ModuleName PortableVM Get-PvmLinuxBlockDevice { throw 'lsblk failed.' } }
                Reason = 'Linux did not say which disk the folder is on; the tool needs Linux 5.15 and util-linux 2.38 or newer'
            }
            @{ Case = 'the launcher stops with a cause'; Setup = { Mock -ModuleName PortableVM Get-PvmLinuxBlockDevice { throw (Get-PvmStopException -Message 'The program lsblk failed. Nothing was started.') } }
                Reason = 'Linux did not say which disk the folder is on: The program lsblk failed.'
            }
        ) {
            & $Setup
            $before = Get-SetupTree -Root $script:setupStick
            $result = Invoke-SetupCheck
            $result.ExitCode | Should -Be 2 -Because ($result.Lines -join "`n")
            $result.Lines[-1] | Should -BeExactly "RESULT: FAILED - $Reason"
            Get-SetupTree -Root $script:setupStick | Should -BeExactly $before
        }

        It 'refuses a read-only Data partition when it would write, and compares there: <Case>' -ForEach @(
            @{ Case = 'a new settings file'; Compare = $false; More = @{}; Code = 1 }
            @{ Case = '-TurnOnHostIOCache'; Compare = $true; More = @{ TurnOnHostIOCache = $true }; Code = 1 }
            @{ Case = '-Compare alone'; Compare = $true; More = @{}; Code = 0 }
        ) {
            Mock -ModuleName PortableVM Get-PvmLinuxMount { [pscustomobject]@{ Target = '/media/user/STICK'; Source = '/dev/sdz2'; Device = '8:242'; FileSystem = 'ntfs3'; ReadOnly = $true } }
            if ($Compare) { Write-TestFile -Path $script:settingsPath -Text $script:setupText }
            $before = Get-SetupTree -Root $script:setupStick
            $result = Invoke-SetupCheck -Compare:$Compare -More $More
            $result.ExitCode | Should -Be $Code -Because ($result.Lines -join "`n")
            if ($Code) {
                # The launcher's stop gives the same steps.
                $result.Lines[-1] | Should -BeExactly ('RESULT: NOT WRITTEN - Linux opened the stick''s Data partition read-only, so the tool cannot write there. ' +
                    (Get-PvmReadOnlyAdvice -Again 'run the tool again'))
                $result.Lines[-1] | Should -BeLike '*With a Windows PC: plug the stick in*Without Windows: follow "A read-only Data partition"*Then run the tool again.'
            }
            else { $result.Lines[-1] | Should -BeLike 'RESULT: SAME*' }
            Get-SetupTree -Root $script:setupStick | Should -BeExactly $before
        }

        It 'keeps the runs of -Compare below <Case>' -ForEach @(
            @{ Case = 'XDG_STATE_HOME'; State = 'state home'; Below = 'state home' }
            @{ Case = '~/.local/state without XDG_STATE_HOME'; State = ''; Below = '' }
            @{ Case = '~/.local/state when XDG_STATE_HOME is not absolute'; State = 'relative/state'; Below = '' }
        ) {
            $env:XDG_STATE_HOME = if ($State -and $Below) { Join-Path $TestDrive $State } else { $State }
            $expected = if ($Below) { Join-Path (Join-Path $TestDrive $Below) 'PortableVM/setup' } else { Join-Path $HOME '.local/state/PortableVM/setup' }
            Get-SetupOutputRoot | Should -BeExactly $expected
        }

        It 'writes the run of -Compare below XDG_STATE_HOME when no -OutputRoot is given' {
            $env:XDG_STATE_HOME = Join-Path $TestDrive 'state'
            Write-TestFile -Path $script:settingsPath -Text $script:setupText
            $script:setupOut = ''
            $result = Invoke-SetupCheck -Compare
            $result.ExitCode | Should -Be 0 -Because ($result.Lines -join "`n")
            [IO.File]::ReadAllText((Join-Path $TestDrive 'state/PortableVM/setup/20261127-093000/settings.psd1')) | Should -BeExactly $script:setupText
        }
    }

    It 'runs as a script and exits with the result''s code' -Tag 'WindowsOnly' {
        $lines = @(& powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $script:repoRoot 'tools\New-StickSettings.ps1') -Target (Join-Path $TestDrive 'no such folder') -Compare 2>&1 | ForEach-Object { "$_" })
        $LASTEXITCODE | Should -Be 2
        $lines[-1] | Should -BeExactly 'RESULT: FAILED - the -Target folder does not exist'
    }
}
