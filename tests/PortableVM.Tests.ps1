# Characterisation tests of src\PortableVM.psm1: what the launcher decides, logs and writes, as it
# did before the redesign, apart from the changes CHANGELOG.md lists. The stick and the PC are
# synthetic: disks and partitions are PSCustomObjects, the stick's files live in TestDrive, with
# the settings and the log in LauncherData, every adapter is mocked, and $env:PVM_TEST makes an
# unmocked one throw. A test whose name says "known issue" pins behaviour that the phase it names
# changes. tests\Settings.Tests.ps1 tests the settings checks themselves.

BeforeAll {
    $script:previousTestFlag = $env:PVM_TEST
    $env:PVM_TEST = '1'
    $script:repoRoot = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force
    $script:utf8 = New-Object System.Text.UTF8Encoding $false
    $script:uuid = '5ca1ab1e-0000-4000-8000-000000000001'
    $script:onWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
    # These tests pin the launcher's decisions on Windows, so on another system the launcher takes
    # its Windows rules here too; the tests of a rule that differs mock the host either way.
    if (-not $script:onWindows) { Mock -ModuleName PortableVM Test-PvmWindowsHost { $true } }
    # The program names, without .exe, that the launcher's process checks ask for.
    $script:vmwareNames = 'vmware-vmx'
    $script:virtualBoxVmNames = 'VirtualBoxVM,VBoxHeadless'
    $script:virtualBoxOpenNames = 'VirtualBox,VirtualBoxVM,VBoxHeadless'

    # Return the system's ANSI code page, read from the registry, in which the launcher writes its
    # log: a test of the log checks the launcher's bytes against it, not against the launcher's
    # own choice of encoding. Outside Windows the log is UTF-8.
    function Get-TestAnsiEncoding {
        if (-not $script:onWindows) { return (New-Object System.Text.UTF8Encoding $false) }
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

    # Write $Text to the file $Path as UTF-8 without a BOM, creating its folder.
    function Write-TestFile {
        param([string]$Path, [string]$Text)
        $null = New-Item -ItemType Directory -Path (Split-Path $Path) -Force
        [IO.File]::WriteAllText($Path, $Text, $script:utf8)
    }

    # Return the stick's disk as the launcher reads it: disk 3, MBR, signature 5CA1AB1E and
    # 4000000 sectors of 512 bytes, with the properties in $Change replaced.
    function Get-TestDisk {
        param([hashtable]$Change = @{})
        $disk = [ordered]@{
            Number = 3; PartitionStyle = 'MBR'; Signature = [uint32]0x5CA1AB1E; LogicalSectorSize = 512
            Size = [uint64]4000000 * 512; IsBoot = $false; IsSystem = $false
        }
        foreach ($key in $Change.Keys) { $disk[$key] = $Change[$key] }
        [pscustomobject]$disk
    }

    # Return the Data partition the launcher runs from: sectors 2500000 to 3900000 of disk 3,
    # with the properties in $Change replaced.
    function Get-TestPartition {
        param([hashtable]$Change = @{})
        $partition = [ordered]@{ DiskNumber = 3; Offset = [uint64]2500000 * 512; Size = [uint64]1400000 * 512 }
        foreach ($key in $Change.Keys) { $partition[$key] = $Change[$key] }
        [pscustomobject]$partition
    }

    # Return the partitions of the synthetic stick, disk 3, as Windows lists them: partition 1,
    # FAT32 from sector 2048 without a drive letter, and the Data partition with the letter
    # $Letter.
    function Get-TestStickPartition {
        param([string]$Letter)
        Get-TestPartition -Change @{ PartitionNumber = 1; Offset = [uint64]2048 * 512; Size = [uint64]997952 * 512; DriveLetter = [char]0; AccessPaths = @() }
        Get-TestPartition -Change @{ PartitionNumber = 2; DriveLetter = [char]$Letter; AccessPaths = @("${Letter}:\") }
    }

    # Return the schema 2 settings of the synthetic stick, with the values in $Change replaced; a
    # $null in $Change leaves that key out.
    function Get-TestSettingTable {
        param([hashtable]$Change = @{})
        $settings = @{
            SchemaVersion = 2; Hypervisor = 'Auto'; VMwareView = 'Window'
            StickMbrSignature = '5CA1AB1E'; StickSectors = 4000000; VmSectors = 3900000; DataPartitionStart = 2500000
            VirtualBoxVmUuid = $script:uuid; VirtualBoxHome = 'VirtualBox'
            VirtualBoxVbox = 'VirtualBox\Test VM\Test VM.vbox'; VirtualBoxDisk = 'VirtualBox\Test VM\stick.vmdk'
            VMwareVmx = 'VMware\Test VM.vmx'; VMwareDisk = 'VMware\stick.vmdk'
        }
        foreach ($key in $Change.Keys) {
            if ($null -eq $Change[$key]) { $settings.Remove($key) } else { $settings[$key] = $Change[$key] }
        }
        $settings
    }

    # Return the hashtable $Settings as the text of a PowerShell data file, a key per line in
    # sorted order, with CRLF line endings.
    function ConvertTo-TestSettingsText {
        param([hashtable]$Settings)
        $lines = foreach ($key in ($Settings.Keys | Sort-Object)) {
            $value = $Settings[$key]
            $literal = if ($value -is [bool]) { "`$$value".ToLower() } elseif ($value -is [string]) { "'$($value.Replace("'", "''"))'" } else { "$value" }
            "    $key = $literal"
        }
        "@{`r`n" + ($lines -join "`r`n") + "`r`n}`r`n"
    }

    # Return the text of a descriptor whose one extent maps the whole VM range of disk 1, with the
    # line ending $Newline.
    function Get-TestDescriptorText {
        param([string]$Newline = "`r`n")
        @('# Disk DescriptorFile', 'version=1', 'encoding="windows-1252"', 'CID=fffffffe', 'parentCID=ffffffff',
            'createType="fullDevice"', '', '# Extent description', 'RW 3900000 FLAT "\\.\PhysicalDrive1" 0', '',
            '# The Disk Data Base', '#DDB', '', 'ddb.adapterType = "lsilogic"', '') -join $Newline
    }

    # Return the descriptor text that already points at the synthetic stick (disk 3): writable up
    # to the Data partition, and Data blanked. $ExtentEnd follows its first extent line and
    # $CreateTypeEnd its createType line, as VMware leaves a blank there when it writes the file;
    # $Newline ends each line.
    function Get-TestStickDescriptorText {
        param([string]$ExtentEnd = '', [string]$CreateTypeEnd = '', [string]$Newline = "`r`n")
        (Get-TestDescriptorText -Newline $Newline).Replace('createType="fullDevice"', "createType=`"fullDevice`"$CreateTypeEnd").
        Replace('RW 3900000 FLAT "\\.\PhysicalDrive1" 0', "RW 2500000 FLAT `"\\.\PhysicalDrive3`" 0$ExtentEnd${Newline}RW 1400000 ZERO")
    }

    # Return the text of the synthetic .vmx with CRLF line endings: complete, with uuid.action =
    # "keep" and suspend.disabled = "TRUE" unless $Without names their keys, and the lines in $Add.
    function Get-TestVmxText {
        param([string[]]$Without = @(), [string[]]$Add = @())
        $lines = @('.encoding = "windows-1252"', 'config.version = "8"', 'displayName = "Test VM"', 'scsi0:0.fileName = "stick.vmdk"',
            'scsi0:0.present = "TRUE"', 'numvcpus = "7"', 'cpuid.coresPerSocket = "7"', 'memsize = "16384"', 'uuid.action = "keep"', 'suspend.disabled = "TRUE"') | Where-Object { $Without -notcontains ($_ -split ' = ')[0] }
        (@($lines) + $Add + '') -join "`r`n"
    }

    # Create a synthetic stick in TestDrive\$Name and return its paths. Launcher is empty, as no
    # code runs from it in the tests, and LauncherData\settings.psd1 holds Get-TestSettingTable with
    # $Change applied, written as PowerShell data. The VMware folder holds the .vmx and a CRLF
    # descriptor; the VirtualBox home holds VirtualBox.xml and the VM with an LF descriptor, and
    # their paths on the stick carry the drive letter OldLetter. The two programs are empty files
    # below Programs. On Windows the stick's Letter and WindowsPath are those of TestDrive; on
    # another system, where the launcher finds no drive letter, they are made up as T:\TestDrive\
    # <Name>, and Set-TestPc gives the launcher that location.
    function Initialize-TestStick {
        param(
            [string]$Name = 'stick',
            [hashtable]$Change = @{}
        )
        $root = Join-Path $TestDrive $Name
        $windowsPath = if ($script:onWindows) { $root } else { "T:\TestDrive\$Name" }
        $stick = [pscustomobject]@{
            Root           = $root
            Launcher       = Join-Path $root 'Launcher'
            Data           = Join-Path $root 'LauncherData'
            Settings       = Join-Path $root 'LauncherData\settings.psd1'
            Log            = Join-Path $root 'LauncherData\logs\launcher.log'
            Backups        = Join-Path $root 'LauncherData\backups'
            Vmx            = Join-Path $root 'VMware\Test VM.vmx'
            VMwareDisk     = Join-Path $root 'VMware\stick.vmdk'
            Vbox           = Join-Path $root 'VirtualBox\Test VM\Test VM.vbox'
            VirtualBoxXml  = Join-Path $root 'VirtualBox\VirtualBox.xml'
            VirtualBoxDisk = Join-Path $root 'VirtualBox\Test VM\stick.vmdk'
            VMwareDir      = Join-Path $root 'Programs\VMware'
            VirtualBoxDir  = Join-Path $root 'Programs\VirtualBox'
            WindowsPath    = $windowsPath
            Letter         = $windowsPath.Substring(0, 1).ToUpper()
            OldLetter      = if ($windowsPath.Substring(0, 1).ToUpper() -eq 'Q') { 'R' } else { 'Q' }
        }
        $null = New-Item -ItemType Directory -Path $stick.Launcher -Force
        Write-TestFile -Path $stick.Settings -Text (ConvertTo-TestSettingsText -Settings (Get-TestSettingTable -Change $Change))
        Write-TestFile -Path (Join-Path $stick.VMwareDir 'vmware.exe') -Text ''
        Write-TestFile -Path (Join-Path $stick.VirtualBoxDir 'VBoxManage.exe') -Text ''
        Write-TestFile -Path $stick.Vmx -Text (Get-TestVmxText)
        Write-TestFile -Path $stick.VMwareDisk -Text (Get-TestDescriptorText)
        Write-TestFile -Path $stick.VirtualBoxDisk -Text (Get-TestDescriptorText -Newline "`n")
        $below = $windowsPath.Substring(2)
        Write-TestFile -Path $stick.Vbox -Text (@(
                '<?xml version="1.0"?>', '<VirtualBox xmlns="http://www.virtualbox.org/" version="1.19-windows">',
                "  <Machine uuid=`"{$script:uuid}`" name=`"Test VM`" OSType=`"Debian_64`">",
                '    <MediaRegistry><HardDisks>',
                "      <HardDisk uuid=`"{5ca1ab1e-0000-4000-8000-000000000002}`" location=`"$($stick.OldLetter):$below\VirtualBox\Test VM\stick.vmdk`" format=`"VMDK`"/>",
                '    </HardDisks></MediaRegistry>', '    <Hardware><CPU count="7"/><Memory RAMSize="16384"/><BIOS><IOAPIC enabled="true"/></BIOS><StorageControllers>',
                '      <StorageController name="SATA" type="AHCI" PortCount="1" useHostIOCache="true" Bootable="true">',
                '        <AttachedDevice type="HardDisk" hotpluggable="false" port="0" device="0"><Image uuid="{5ca1ab1e-0000-4000-8000-000000000002}"/></AttachedDevice>',
                '      </StorageController>', '    </StorageControllers></Hardware>', '  </Machine>', '</VirtualBox>', '') -join "`n")
        Write-TestFile -Path $stick.VirtualBoxXml -Text (@(
                '<?xml version="1.0"?>', '<VirtualBox xmlns="http://www.virtualbox.org/" version="1.12-windows">',
                '  <Global><MachineRegistry>',
                "    <MachineEntry uuid=`"{$script:uuid}`" src=`"$($stick.OldLetter):$($below.Replace('\', '/'))/VirtualBox/Test VM/Test VM.vbox`"/>",
                '  </MachineRegistry></Global>', '</VirtualBox>', '') -join "`n")
        $stick
    }

    # Return the lines of the log $Path without their prefix, each of which must hold this
    # process's ID, and without the Timings lines unless -Timings is given.
    function Get-TestLog {
        param([string]$Path, [switch]$Timings)
        $prefix = '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}[+-]\d\d:\d\d \[' + $PID + '\]  '
        @(foreach ($line in [IO.File]::ReadAllLines($Path, (Get-TestAnsiEncoding))) {
                if ($line -notmatch $prefix) { throw "A log line lacks the prefix: $line" }
                $message = $line -replace $prefix, ''
                if ($Timings -or -not $message.StartsWith('Timings: ')) { $message }
            })
    }

    # Return the error record that Get-Partition gives for a drive letter that no partition has.
    function Get-TestNoPartitionError {
        [System.Management.Automation.ErrorRecord]::new([Exception]::new('No MSFT_Partition objects found.'), 'CmdletizationQuery_NotFound_DriveLetter,Get-Partition', 'ObjectNotFound', $null)
    }

    # Return the decisions in the log lines $Lines of a run, so that a dry run and a real start of
    # the same case compare equal: the dry run's lines read as the real start's, a would-stop as the
    # stop, after which only the End line counts, and both starts as START.
    function ConvertTo-TestDecision {
        param([string[]]$Lines)
        $cut = $false
        foreach ($line in $Lines) {
            if ($line.StartsWith('----- End')) { $line.Replace('----- End (dry run):', '----- End:'); continue }
            if ($cut) { continue }
            if ($line -ceq '----- Start VM (dry run) -----') { '----- Start VM -----' }
            elseif ($line.StartsWith('DRY RUN - a real start would stop here: ')) { 'STOPPED: ' + $line.Substring(40); $cut = $true }
            elseif ($line.StartsWith('STOPPED: ')) { $line; $cut = $true }
            elseif ($line -match '\ADRY RUN - a real start would ask whether to resume the saved state in (\w+)\.\z') { "Resume of the saved state in $($Matches[1]) confirmed." }
            # A dry run ends at a fix it would ask about as a real start answered No.
            elseif ($line.StartsWith('DRY RUN - a real start would ask whether to set it right: ')) { 'STOPPED: ' + $line.Substring(58) + ' Nothing was started.'; $cut = $true }
            # What a real start does after the start, the watch and the disarm, a dry run cannot.
            elseif ($line.StartsWith('DRY RUN - would start ') -or $line.StartsWith('Started with ')) { 'START'; $cut = $true }
            elseif ($line.StartsWith('VirtualBox VM state: ')) { continue }
            else { $line }
        }
    }

    # Return a hashtable of every file below $Root, other than those below LauncherData\logs, with
    # its SHA-256 hash.
    function Get-TestTreeHash {
        param([string]$Root)
        $hashes = @{}
        foreach ($file in Get-ChildItem -LiteralPath $Root -Recurse -File | Where-Object { $_.FullName -notmatch '[\\/]LauncherData[\\/]logs[\\/]' }) {
            $hashes[$file.FullName] = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        }
        $hashes
    }

    # Return the processes in $script:testProcesses whose program names, without .exe, are among
    # $Name, as the launcher's process check would find them.
    function Get-TestProcess {
        param([string[]]$Name)
        @($script:testProcesses | Where-Object { $Name -ccontains ($_.Name -replace '\.exe\z', '') })
    }

    # Mock every adapter for a start on the synthetic stick $Stick: the partition with the stick's
    # letter is on disk 3, which is the stick; the processes in $script:testProcesses run, none at
    # first; and the hypervisors in $Installed ('VMware', 'VirtualBox') are installed. VBoxManage
    # lists the VM, reports it powered off and starts it. Outside Windows the stick's location is
    # its made-up drive letter (Initialize-TestStick).
    function Set-TestPc {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that only defines mocks.')]
        param($Stick, [string[]]$Installed = @('VMware', 'VirtualBox'))
        $script:testStick = $Stick
        $script:testInstalled = $Installed
        $script:testProcesses = @()
        Mock -ModuleName PortableVM Write-Host {}
        Mock -ModuleName PortableVM Invoke-PvmTestAdministrator { $true }
        Mock -ModuleName PortableVM Invoke-PvmEnterLock { [pscustomobject]@{ State = 'Acquired'; Mutex = $null } }
        Mock -ModuleName PortableVM Invoke-PvmExitLock {}
        Mock -ModuleName PortableVM Invoke-PvmGetPartition { throw "No partition has the drive letter $DriveLetter." }
        Mock -ModuleName PortableVM Invoke-PvmGetPartition { Get-TestPartition } -ParameterFilter { $DriveLetter -ceq $script:testStick.Letter }
        Mock -ModuleName PortableVM Invoke-PvmGetHostSize { [pscustomobject]@{ Cores = 8; Threads = 16; MemoryMB = 32768; FreeMB = 24576 } }
        Mock -ModuleName PortableVM Invoke-PvmGetFreeSpace { [int64]64GB }
        Mock -ModuleName PortableVM Invoke-PvmGetDiskPartition { throw "No disk has the number $Number." }
        Mock -ModuleName PortableVM Invoke-PvmGetDiskPartition { Get-TestStickPartition -Letter $script:testStick.Letter } -ParameterFilter { $Number -eq 3 }
        Mock -ModuleName PortableVM Invoke-PvmGetDisk { throw "No disk has the number $Number." }
        Mock -ModuleName PortableVM Invoke-PvmGetDisk { Get-TestDisk } -ParameterFilter { $Number -eq 3 }
        Mock -ModuleName PortableVM Invoke-PvmGetDeviceGuard { $null }
        Mock -ModuleName PortableVM Invoke-PvmGetProcess { Get-TestProcess -Name $Name }
        if (-not $script:onWindows) {
            Mock -ModuleName PortableVM Get-PvmStickLocation { [pscustomobject]@{ Kind = 'DriveLetter'; Letter = $script:testStick.Letter; Path = $script:testStick.WindowsPath } }
        }
        Mock -ModuleName PortableVM Invoke-PvmTestProcess { $false }
        Mock -ModuleName PortableVM Invoke-PvmGetSignature { [pscustomobject]@{ Status = 'Valid'; Signer = $(if ($Path -like '*vmware.exe') { 'Broadcom Inc' } else { 'Oracle America, Inc.' }) } }
        Mock -ModuleName PortableVM Invoke-PvmStartProcess {}
        Mock -ModuleName PortableVM Invoke-PvmSetEnvironment {}
        Mock -ModuleName PortableVM Invoke-PvmSleep {}
        # A started VM runs at the check after the start and has ended at the watch's first check,
        # so every start checks, watches once and points its disk file away again.
        $script:vmRunsNext = $true
        Mock -ModuleName PortableVM Test-PvmVmRunning { $answer = $script:vmRunsNext; $script:vmRunsNext = -not $answer; $answer }
        Mock -ModuleName PortableVM Invoke-PvmGetRegistryValue {
            if ($Path -like '*\Oracle\VirtualBox' -and $script:testInstalled -contains 'VirtualBox') { return $script:testStick.VirtualBoxDir }
            if ($Path -like '*\VMware Workstation' -and $Path -notlike '*WOW6432Node*' -and $script:testInstalled -contains 'VMware') { return $script:testStick.VMwareDir }
            $null
        }
        Mock -ModuleName PortableVM Invoke-PvmNative {
            switch ($ArgumentList[0]) {
                'list' { [pscustomobject]@{ ExitCode = 0; Output = "`"Test VM`" {$script:uuid}" } }
                'showvminfo' { [pscustomobject]@{ ExitCode = 0; Output = "name=`"Test VM`"`nVMState=`"poweroff`"" } }
                'startvm' { [pscustomobject]@{ ExitCode = 0; Output = 'VM has been successfully started.' } }
                '--version' { [pscustomobject]@{ ExitCode = 0; Output = '7.1.4r165100' } }
                default { throw "Unexpected VBoxManage call: $ArgumentList" }
            }
        }
    }
}

AfterAll {
    Remove-Module PortableVM -ErrorAction SilentlyContinue
    $env:PVM_TEST = $script:previousTestFlag
}

Describe 'Adapters' {
    It '<Name> throws when a test reaches it unmocked' -ForEach @(
        @{ Name = 'Invoke-PvmGetPartition'; Call = { Invoke-PvmGetPartition -DriveLetter 'Z' } }
        @{ Name = 'Invoke-PvmGetDisk'; Call = { Invoke-PvmGetDisk -Number 0 } }
        @{ Name = 'Invoke-PvmGetProcess'; Call = { Invoke-PvmGetProcess -Name 'none' } }
        @{ Name = 'Invoke-PvmTestProcess'; Call = { Invoke-PvmTestProcess -Name 'none' } }
        @{ Name = 'Invoke-PvmGetDeviceGuard'; Call = { Invoke-PvmGetDeviceGuard } }
        @{ Name = 'Invoke-PvmGetRegistryValue'; Call = { Invoke-PvmGetRegistryValue -Path 'HKLM:\SOFTWARE\None' -Name 'None' } }
        @{ Name = 'Invoke-PvmNative'; Call = { Invoke-PvmNative -FilePath 'none.exe' } }
        @{ Name = 'Invoke-PvmStartProcess'; Call = { Invoke-PvmStartProcess -FilePath 'none.exe' -ArgumentList 'none' } }
        @{ Name = 'Invoke-PvmSetEnvironment'; Call = { Invoke-PvmSetEnvironment -Name 'PVM_NONE' -Value 'none' } }
        @{ Name = 'Invoke-PvmSleep'; Call = { Invoke-PvmSleep -Seconds 1 } }
        @{ Name = 'Invoke-PvmTestAdministrator'; Call = { Invoke-PvmTestAdministrator } }
        @{ Name = 'Invoke-PvmEnterLock'; Call = { Invoke-PvmEnterLock -Name 'Local\x' } }
        @{ Name = 'Invoke-PvmExitLock'; Call = { Invoke-PvmExitLock -Lock ([pscustomobject]@{ State = 'Acquired'; Mutex = $null }) } }
        @{ Name = 'Invoke-PvmGetSignature'; Call = { Invoke-PvmGetSignature -Path 'none.exe' } }
    ) {
        $Call | Should -Throw -ExpectedMessage "$Name reached this PC during a test; mock it."
    }
}

Describe 'Stops' {
    It 'carry their message through to Get-PvmStopMessage' {
        $message = try { throw (Get-PvmStopException -Message 'stop here') } catch { Get-PvmStopMessage -ErrorRecord $_ }
        $message | Should -BeExactly 'stop here'
    }

    It 'are told apart from other errors' {
        $message = try { throw 'something else' } catch { Get-PvmStopMessage -ErrorRecord $_ }
        $message | Should -BeNullOrEmpty
    }
}

Describe 'Stick identity' {
    It 'accepts the configured stick' {
        Get-PvmStickProblem -Disk (Get-TestDisk) -Partition (Get-TestPartition) -Settings (Get-TestSettingTable) | Should -BeNullOrEmpty
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'a GPT disk'; Disk = @{ PartitionStyle = 'GPT' }; Partition = @{}; Message = 'This is not the expected USB stick (disk ID 5CA1AB1E, expected 5CA1AB1E). Nothing was started.' }
        @{ Case = 'another signature'; Disk = @{ Signature = [uint32]0x5CA1AB1F }; Partition = @{}; Message = 'This is not the expected USB stick (disk ID 5CA1AB1F, expected 5CA1AB1E). Nothing was started.' }
        @{ Case = 'a disk without a signature'; Disk = @{ Signature = [uint32]0 }; Partition = @{}; Message = 'This is not the expected USB stick (disk ID none, expected 5CA1AB1E). Nothing was started.' }
        @{ Case = '4096-byte sectors'; Disk = @{ LogicalSectorSize = 4096 }; Partition = @{}; Message = 'The USB stick has an unexpected size. Nothing was started.' }
        @{ Case = 'another size'; Disk = @{ Size = [uint64]4000001 * 512 }; Partition = @{}; Message = 'The USB stick has an unexpected size. Nothing was started.' }
        @{ Case = 'a moved Data partition'; Disk = @{}; Partition = @{ Offset = [uint64]2500001 * 512 }; Message = 'The partition layout of the USB stick has changed; settings.psd1 needs updating. Nothing was started.' }
        @{ Case = 'a resized Data partition'; Disk = @{}; Partition = @{ Size = [uint64]1400001 * 512 }; Message = 'The partition layout of the USB stick has changed; settings.psd1 needs updating. Nothing was started.' }
        @{ Case = "the PC's boot disk"; Disk = @{ IsBoot = $true }; Partition = @{}; Message = "Disk 3 is this PC's Windows disk. Nothing was started." }
        @{ Case = "the PC's system disk"; Disk = @{ IsSystem = $true }; Partition = @{}; Message = "Disk 3 is this PC's Windows disk. Nothing was started." }
    ) {
        Get-PvmStickProblem -Disk (Get-TestDisk -Change $Disk) -Partition (Get-TestPartition -Change $Partition) -Settings (Get-TestSettingTable) |
            Should -BeExactly $Message
    }

    It 'checks the signature before the size' {
        $disk = Get-TestDisk -Change @{ Signature = [uint32]0x5CA1AB1F; LogicalSectorSize = 4096 }
        Get-PvmStickProblem -Disk $disk -Partition (Get-TestPartition) -Settings (Get-TestSettingTable) | Should -BeLike 'This is not the expected USB stick*'
    }
}

Describe 'Host-neutral rules' {
    It 'take the host for Windows exactly where .NET says so' {
        # Another fact about the system than the one the function asks.
        Test-PvmWindowsHost | Should -Be ([IO.Path]::DirectorySeparatorChar -eq '\')
    }

    Context 'for paths' {
        It 'forbid in a name the characters Windows forbids, on every system' {
            $chars = Get-PvmForbiddenNameChar
            $chars | Should -BeOfType ([char])
            $codes = @($chars | ForEach-Object { [int]$_ } | Sort-Object)
            $codes | Should -Be @(@(0..31) + @(34, 42, 47, 58, 60, 62, 63, 92, 124))
            if ($script:onWindows) { $codes | Should -Be @([IO.Path]::GetInvalidFileNameChars() | ForEach-Object { [int]$_ } | Sort-Object) }
        }

        It 'join a path setting to the stick folder with this system''s separator: <Value>' -ForEach @(
            @{ Value = 'VMware\Test VM.vmx' }, @{ Value = 'VMware/Test VM.vmx' }, @{ Value = 'a b\c d/Test VM.vmx' }
        ) {
            $root = Join-Path $TestDrive 'stick'
            $joined = Join-PvmStickPath -Root $root -Path $Value
            # On Windows exactly what Join-Path gave before, so no path the launcher uses changes there.
            if ($script:onWindows) { $joined | Should -BeExactly (Join-Path $root $Value) }
            else { $joined | Should -BeExactly ($root + '/' + $Value.Replace('\', '/')) }
        }

        It 'keep a file''s first version below the stick folder only in the case its name has, where the system compares names so' {
            Mock -ModuleName PortableVM Test-PvmWindowsHost { $false }
            $root = Join-Path $TestDrive 'Stick'
            $backups = Join-Path $root 'LauncherData'
            { Get-PvmBackupPath -Root $root -Backups $backups -Path (Join-Path (Join-Path $TestDrive 'stick') 'x.vmdk') -Suffix '.orig' } | Should -Throw
            Get-PvmBackupPath -Root $root -Backups $backups -Path (Join-Path $root 'x.vmdk') -Suffix '.orig' | Should -BeExactly (Join-Path $backups 'x.vmdk.orig')
        }

        It 'keep a file''s first version below the stick folder in any case on Windows' {
            Mock -ModuleName PortableVM Test-PvmWindowsHost { $true }
            $root = Join-Path $TestDrive 'Stick'
            $backups = Join-Path $root 'LauncherData'
            $path = Join-Path (Join-Path $TestDrive 'stick') 'x.vmdk'
            Get-PvmBackupPath -Root $root -Backups $backups -Path $path -Suffix '.orig' | Should -BeExactly (Join-Path $backups 'x.vmdk.orig')
        }
    }

    Context 'for missing files' {
        It 'say on a system that compares names in case that the name must match in case: <Program>' -ForEach @(
            @{ Program = 'VMware'; File = 'none.vmx' }, @{ Program = 'VirtualBox'; File = 'none.vbox' }
        ) {
            Mock -ModuleName PortableVM Test-PvmWindowsHost { $false }
            $path = Join-Path $TestDrive $File
            $state = if ($Program -eq 'VMware') { Get-PvmVMwareState -Path $path } else { Get-PvmVirtualBoxState -Path $path }
            $state.Reason | Should -BeExactly 'the file does not exist, and on this system the name in settings.psd1 must match its case'
        }

        It 'say on Windows only that the file does not exist' {
            Mock -ModuleName PortableVM Test-PvmWindowsHost { $true }
            (Get-PvmVMwareState -Path (Join-Path $TestDrive 'none.vmx')).Reason | Should -BeExactly 'the file does not exist'
            (Get-PvmVirtualBoxState -Path (Join-Path $TestDrive 'none.vbox')).Reason | Should -BeExactly 'the file does not exist'
        }
    }

    Context 'for raw-disk descriptors' {
        It 'read a FLAT extent that names a device below /dev as a raw disk' {
            $lines = @(ConvertFrom-PvmDescriptorText -Text "createType=`"fullDevice`"`nRW 3900000 FLAT `"/dev/sdb`" 0`n")
            $extent = @($lines | Where-Object { $_.Kind -eq 'Extent' })
            $extent.Count | Should -Be 1
            $extent[0].Target | Should -BeExactly '/dev/sdb'
        }

        It 'refuse a FLAT extent that names <Target>, which is no device' -ForEach @(
            @{ Target = '/dev/' }, @{ Target = '/devices/sdb' }, @{ Target = 'dev/sdb' }, @{ Target = '/srv/vm/stick-flat.vmdk' }
            @{ Target = '/dev/../srv/vm' }, @{ Target = '/dev/./sdb' }, @{ Target = '/DEV/sdb' }
        ) {
            $thrown = try { $null = ConvertFrom-PvmDescriptorText -Text "RW 9 FLAT `"$Target`" 0" } catch { $_ }
            $thrown.Exception.Message | Should -BeExactly 'line 1 has a FLAT extent that names a file, not a raw disk'
        }

        It 'refuse a /dev path with <Shape>, which can lead out of /dev: <Target>' -ForEach @(
            @{ Shape = 'a .. in the middle'; Target = '/dev/sdb/../../srv/vm/stick-flat.vmdk' }
            @{ Shape = 'a .. after a device folder'; Target = '/dev/disk/by-id/../../../srv/vm/flat.vmdk' }
            @{ Shape = 'a trailing ..'; Target = '/dev/disk/..' }
            @{ Shape = 'a trailing .'; Target = '/dev/disk/.' }
            @{ Shape = 'a . in the middle'; Target = '/dev/disk/./sdb' }
            @{ Shape = 'a trailing separator'; Target = '/dev/sdb/' }
            @{ Shape = 'an empty name'; Target = '/dev//sdb' }
            @{ Shape = 'mixed separators with ..'; Target = '/dev/sdb\..\..\srv\vm\flat.vmdk' }
            @{ Shape = 'mixed separators'; Target = '/dev/disk\by-id/sdb' }
            @{ Shape = 'a backslash for the first separator'; Target = '/dev\sdb' }
        ) {
            Test-PvmRawDeviceTarget -Target $Target | Should -BeFalse
            $thrown = try { $null = ConvertFrom-PvmDescriptorText -Text "RW 9 FLAT `"$Target`" 0" } catch { $_ }
            $thrown.Exception.Message | Should -BeExactly 'line 1 has a FLAT extent that names a file, not a raw disk'
            # The disarm step leaves a target it does not take for a device as it is.
            ConvertTo-PvmDisarmedDescriptorText -Text "RW 9 FLAT `"$Target`" 0" | Should -BeExactly "RW 9 FLAT `"$Target`" 0"
        }

        It 'take a /dev path of names without . or .. as a raw disk: <Target>' -ForEach @(
            @{ Target = '/dev/sdb' }, @{ Target = '/dev/nvme0n1' }, @{ Target = '/dev/disk/by-id/usb-Synthetic_Stick-0:0' }, @{ Target = '/dev/mapper/..stick' }
        ) {
            Test-PvmRawDeviceTarget -Target $Target | Should -BeTrue
        }

        It 'name the disarmed device in the spelling of the device it replaces: <Target>' -ForEach @(
            @{ Target = '\\.\PhysicalDrive1'; Device = '\\.\PortableVM-disarmed' }
            @{ Target = '\\?\PhysicalDrive1'; Device = '\\.\PortableVM-disarmed' }
            @{ Target = '/dev/sdb'; Device = '/dev/PortableVM-disarmed' }
        ) {
            Get-PvmDisarmedDevice -Target $Target | Should -BeExactly $Device
        }

        It 'disarm a /dev target in its own spelling and leave both disarmed spellings as they are' {
            $text = "RW 10 FLAT `"/dev/sdb`" 0`r`nRW 2 FLAT `"\\.\PhysicalDrive1`" 0`nRW 3 FLAT `"/dev/PortableVM-disarmed`" 0`nRW 4 FLAT `"\\.\PortableVM-disarmed`" 0`nRW 1 FLAT `"/srv/vm/flat.vmdk`" 0`n"
            $disarmed = ConvertTo-PvmDisarmedDescriptorText -Text $text
            $disarmed | Should -BeExactly ("RW 10 FLAT `"/dev/PortableVM-disarmed`" 0`r`nRW 2 FLAT `"\\.\PortableVM-disarmed`" 0`nRW 3 FLAT `"/dev/PortableVM-disarmed`" 0`n" +
                "RW 4 FLAT `"\\.\PortableVM-disarmed`" 0`nRW 1 FLAT `"/srv/vm/flat.vmdk`" 0`n")
            ConvertTo-PvmDisarmedDescriptorText -Text $disarmed | Should -BeExactly $disarmed
        }

        It 'read as disarmed with the disarmed device in other letters, which a disarm keeps: <Target>' -ForEach @(@{ Target = '\\.\portablevm-DISARMED' }, @{ Target = '/dev/PORTABLEVM-disarmed' }) {
            $text = "createType=`"fullDevice`"`nRW 9 FLAT `"$Target`" 0`n"
            ConvertTo-PvmDisarmedDescriptorText -Text $text | Should -BeExactly $text
            $state = Get-PvmDescriptorBytesState -Bytes ([Text.Encoding]::ASCII.GetBytes($text))
            $state.Disarmed | Should -BeTrue
            $state.Armed | Should -BeFalse
        }

        It 'disarm every extent that the launcher reads as one that names a raw disk: <Case>' -ForEach @(
            @{ Case = 'a byte order mark before it'; Extent = ([string]::new([char[]](0xEF, 0xBB, 0xBF)) + 'RW 9 FLAT "\\.\PhysicalDrive3" 0') }
            @{ Case = 'a CR in its target'; Extent = "RW 9 FLAT `"\\.\Physical`rDrive3`" 0" }
        ) {
            $text = "$Extent`nRW 2 FLAT `"\\.\PhysicalDrive1`" 0`n"
            @(ConvertFrom-PvmDescriptorText -Text $text | Where-Object { $_.Kind -eq 'Extent' }).Count | Should -Be 2
            $disarmed = ConvertTo-PvmDisarmedDescriptorText -Text $text
            $disarmed | Should -Not -Match 'PhysicalDrive|Drive3'
            ConvertTo-PvmDisarmedDescriptorText -Text $disarmed | Should -BeExactly $disarmed
        }

        It 'come back byte for byte after a disarm and an arm, and disarm the same again: <Case>' -ForEach @(
            @{ Case = 'a Windows descriptor'; Device = '\\.\PhysicalDrive1'; Spelled = '\\.\PortableVM-disarmed' }
            @{ Case = 'a Linux descriptor'; Device = '/dev/sdb'; Spelled = '/dev/PortableVM-disarmed' }
        ) {
            $original = (Get-TestDescriptorText).Replace('\\.\PhysicalDrive1', $Device)
            $disarmed = ConvertTo-PvmDisarmedDescriptorText -Text $original
            $disarmed | Should -BeExactly ((Get-TestDescriptorText).Replace('\\.\PhysicalDrive1', $Spelled))
            $armed = ConvertTo-PvmDescriptorText -Text $disarmed -Layout @{ CreateType = 'fullDevice'; Extents = @("RW 3900000 FLAT `"$Device`" 0") }
            $armed | Should -BeExactly $original
            ConvertTo-PvmDisarmedDescriptorText -Text $armed | Should -BeExactly $disarmed
        }

        It 'arm a descriptor that names a /dev device for the stick''s raw disk on Windows' {
            $text = (Get-TestDescriptorText).Replace('\\.\PhysicalDrive1', '/dev/sdb')
            ConvertTo-PvmDescriptorText -Text $text -Layout @{ CreateType = 'fullDevice'; Extents = @('RW 3900000 FLAT "\\.\PhysicalDrive3" 0') } |
                Should -BeExactly ((Get-TestDescriptorText).Replace('PhysicalDrive1', 'PhysicalDrive3'))
        }
    }

    Context 'for the stick''s location' {
        It 'is the drive letter and the stick folder of a launcher on a drive: <Path>' -Tag 'WindowsOnly' -ForEach @(
            @{ Path = 'X:\Launcher'; Root = 'X:\'; Letter = 'X' }
            @{ Path = 'x:\Sticks\One\Launcher'; Root = 'x:\Sticks\One'; Letter = 'X' }
        ) {
            Mock -ModuleName PortableVM Test-PvmWindowsHost { $true }
            $location = Get-PvmStickLocation -LauncherPath $Path -Root $Root
            $location.Kind | Should -BeExactly 'DriveLetter'
            $location.Letter | Should -BeExactly $Letter
            $location.Path | Should -BeExactly $Root
        }

        It 'is none for a launcher without a drive letter: <Path>' -ForEach @(
            @{ Path = '\\server\share\Launcher'; Root = '\\server\share' }
            @{ Path = '\\?\X:\Launcher'; Root = '\\?\X:\' }
            @{ Path = 'X:Launcher'; Root = 'X:' }
        ) {
            Mock -ModuleName PortableVM Test-PvmWindowsHost { $true }
            Get-PvmStickLocation -LauncherPath $Path -Root $Root | Should -BeNullOrEmpty
        }

        It 'is none on a system other than Windows and Linux, for any path' -ForEach @(
            @{ Path = 'X:\Launcher'; Root = 'X:\' }, @{ Path = '/media/user/STICK/Launcher'; Root = '/media/user/STICK' }
        ) {
            Mock -ModuleName PortableVM Test-PvmWindowsHost { $false }
            Mock -ModuleName PortableVM Test-PvmLinuxHost { $false }
            Get-PvmStickLocation -LauncherPath $Path -Root $Root | Should -BeNullOrEmpty
        }

        It 'gives the partition, the disk and the raw device of a stick on a drive letter' {
            Mock -ModuleName PortableVM Invoke-PvmGetPartition { Get-TestPartition } -ParameterFilter { $DriveLetter -ceq 'E' }
            Mock -ModuleName PortableVM Invoke-PvmGetDisk { Get-TestDisk } -ParameterFilter { $Number -eq 3 }
            $stick = Get-PvmStickDevice -Location ([pscustomobject]@{ Kind = 'DriveLetter'; Letter = 'E'; Path = 'E:\' }) -Names @{ VM = 'the VM'; Guest = 'the guest' }
            $stick.Device | Should -BeExactly '\\.\PhysicalDrive3'
            $stick.Disk.Number | Should -Be 3
            $stick.Partition.Offset | Should -Be ([uint64]2500000 * 512)
        }

        It 'names the raw device of disk <Number> as Windows does' -ForEach @(@{ Number = 0 }, @{ Number = 3 }, @{ Number = 12 }) {
            Get-PvmRawDevice -Disk ([pscustomobject]@{ Number = [uint32]$Number }) | Should -BeExactly "\\.\PhysicalDrive$Number"
        }
    }

    Context 'for running programs' {
        It 'ask Windows for the processes of the program names <Names> as before, with .exe' -ForEach @(
            @{ Names = @('vmware-vmx'); Filter = "Name='vmware-vmx.exe'" }
            @{ Names = @('VirtualBoxVM', 'VBoxHeadless'); Filter = "Name='VirtualBoxVM.exe' OR Name='VBoxHeadless.exe'" }
            @{ Names = @('VirtualBox', 'VirtualBoxVM', 'VBoxHeadless'); Filter = "Name='VirtualBox.exe' OR Name='VirtualBoxVM.exe' OR Name='VBoxHeadless.exe'" }
        ) {
            ConvertTo-PvmProcessFilter -Name $Names | Should -BeExactly $Filter
        }
    }
}

Describe 'Safe writes' -Tag 'WindowsOnly' {
    BeforeAll {
        # Return the names in the test folder, hidden ones included.
        function Get-TestName { @(Get-ChildItem -LiteralPath $script:folder -Force -Name | Sort-Object) }

        # Return the code a refusal of Write-PvmFile carries, or the exception's type for another
        # error, from the script block $Write.
        function Get-TestWriteError {
            param([scriptblock]$Write)
            try { $null = & $Write; '' }
            catch {
                if ($_.Exception.Data['PvmWrite']) { $_.Exception.Data['PvmWrite'] } else { $_.Exception.GetType().Name }
            }
        }
    }

    BeforeEach {
        $script:folder = Join-Path $TestDrive 'writes'
        if (Test-Path -LiteralPath $script:folder) {
            Get-ChildItem -LiteralPath $script:folder -Force | ForEach-Object { $_.Attributes = 'Normal' }
            Remove-Item -LiteralPath $script:folder -Recurse -Force
        }
        $null = [IO.Directory]::CreateDirectory($script:folder)
        $script:file = Join-Path $script:folder 'stick.vmdk'
        $script:oldBytes = [Text.Encoding]::ASCII.GetBytes("old`r`n")
        $script:newBytes = [Text.Encoding]::ASCII.GetBytes("new text`r`n")
    }

    It 'create a new file with exactly the bytes, and leave nothing beside it' {
        Write-PvmFile -Path $script:file -Bytes $script:newBytes | Should -BeExactly ''
        Test-PvmSameContent -Left ([IO.File]::ReadAllBytes($script:file)) -Right $script:newBytes | Should -BeTrue
        Get-TestName | Should -BeExactly @('stick.vmdk')
    }

    It 'never replace an item in create mode: <Case>' -ForEach @(
        @{ Case = 'a file'; Setup = { [IO.File]::WriteAllBytes($script:file, $script:oldBytes) } }
        @{ Case = 'a folder'; Setup = { $null = [IO.Directory]::CreateDirectory($script:file) } }
    ) {
        & $Setup
        Get-TestWriteError { Write-PvmFile -Path $script:file -Bytes $script:newBytes } | Should -BeExactly 'Exists'
        Get-TestName | Should -BeExactly @('stick.vmdk')
    }

    It 'replace a file that still holds the bytes read, keeping its attributes and creation time, and leave nothing beside it' {
        [IO.File]::WriteAllBytes($script:file, $script:oldBytes)
        $created = [DateTime]::new(2020, 1, 2, 3, 4, 5, [DateTimeKind]::Utc)
        [IO.File]::SetCreationTimeUtc($script:file, $created)
        [IO.File]::SetAttributes($script:file, [IO.FileAttributes]'Hidden, Archive')
        Write-PvmFile -Path $script:file -Bytes $script:newBytes -Expected $script:oldBytes | Should -BeExactly ''
        Test-PvmSameContent -Left ([IO.File]::ReadAllBytes($script:file)) -Right $script:newBytes | Should -BeTrue
        [IO.File]::GetAttributes($script:file) -band [IO.FileAttributes]::Hidden | Should -Be ([IO.FileAttributes]::Hidden)
        [IO.File]::GetCreationTimeUtc($script:file) | Should -Be $created
        Get-TestName | Should -BeExactly @('stick.vmdk')
    }

    It 'replace an empty file and write an empty one' {
        [IO.File]::WriteAllBytes($script:file, [byte[]]@())
        Write-PvmFile -Path $script:file -Bytes $script:newBytes -Expected ([byte[]]@()) | Should -BeExactly ''
        Write-PvmFile -Path $script:file -Bytes ([byte[]]@()) -Expected $script:newBytes | Should -BeExactly ''
        [IO.File]::ReadAllBytes($script:file).Length | Should -Be 0
    }

    It 'refuse <Case>, and change nothing' -ForEach @(
        @{ Case = 'a missing file in replace mode'; Code = 'Missing'; Names = @(); Setup = {} }
        @{ Case = 'a folder in replace mode'; Code = 'NotAFile'; Names = @('stick.vmdk'); Setup = { $null = [IO.Directory]::CreateDirectory($script:file) } }
        @{ Case = 'a read-only file'; Code = 'ReadOnly'; Names = @('stick.vmdk'); Setup = {
                [IO.File]::WriteAllBytes($script:file, $script:oldBytes)
                [IO.File]::SetAttributes($script:file, [IO.FileAttributes]::ReadOnly)
            }
        }
        @{ Case = 'a file that changed since it was read'; Code = 'Changed'; Names = @('stick.vmdk'); Setup = {
                [IO.File]::WriteAllBytes($script:file, [Text.Encoding]::ASCII.GetBytes("changed`r`n"))
            }
        }
    ) {
        & $Setup
        $before = if ([IO.File]::Exists($script:file)) { [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:file)) } else { '' }
        Get-TestWriteError { Write-PvmFile -Path $script:file -Bytes $script:newBytes -Expected $script:oldBytes } | Should -BeExactly $Code
        Get-TestName | Should -BeExactly $Names
        $after = if ([IO.File]::Exists($script:file)) { [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:file)) } else { '' }
        $after | Should -BeExactly $before
    }

    It 'stop at a write that was cut off, with <Left> beside the file, and change nothing' -ForEach @(
        @{ Left = 'stick.vmdk.pvm-tmp' }
        @{ Left = 'stick.vmdk.pvm-old' }
    ) {
        [IO.File]::WriteAllBytes($script:file, $script:oldBytes)
        [IO.File]::WriteAllBytes((Join-Path $script:folder $Left), $script:newBytes)
        Get-TestWriteError { Write-PvmFile -Path $script:file -Bytes $script:newBytes -Expected $script:oldBytes } | Should -BeExactly 'Leftover'
        Get-TestWriteError { Write-PvmFile -Path (Join-Path $script:folder 'other.vmdk') -Bytes $script:newBytes } | Should -BeExactly ''
        Get-TestName | Should -BeExactly @(@('other.vmdk', 'stick.vmdk', $Left) | Sort-Object)
        Test-PvmSameContent -Left ([IO.File]::ReadAllBytes($script:file)) -Right $script:oldBytes | Should -BeTrue
    }

    It 'give its refusals a message that names no path, with the path in the details' {
        $thrown = try { Write-PvmFile -Path $script:file -Bytes $script:newBytes -Expected $script:oldBytes } catch { $_ }
        $thrown.Exception | Should -BeOfType ([System.Management.Automation.RuntimeException])
        $thrown.Exception.InnerException | Should -BeNullOrEmpty
        $thrown.Exception.Message.Contains($script:folder) | Should -BeFalse
        "$($thrown.Exception.Data['PvmDetail'])".Contains($script:file) | Should -BeTrue
    }

    It 'leave the file and remove its own new copy when the swap fails' {
        [IO.File]::WriteAllBytes($script:file, $script:oldBytes)
        Mock -ModuleName PortableVM Switch-PvmFile { throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020) }
        Get-TestWriteError { Write-PvmFile -Path $script:file -Bytes $script:newBytes -Expected $script:oldBytes } | Should -BeExactly 'IOException'
        Get-TestName | Should -BeExactly @('stick.vmdk')
        Test-PvmSameContent -Left ([IO.File]::ReadAllBytes($script:file)) -Right $script:oldBytes | Should -BeTrue
    }

    It 'keep both versions when the swap leaves the file missing, for the step by hand' {
        [IO.File]::WriteAllBytes($script:file, $script:oldBytes)
        # Windows' error 1177: the file went to its old name, but the new copy did not take its place.
        Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Move($Path, $Old); throw [IO.IOException]::new('Unable to move the replacement file.', [int]0x80070499) }
        Get-TestWriteError { Write-PvmFile -Path $script:file -Bytes $script:newBytes -Expected $script:oldBytes } | Should -BeExactly 'IOException'
        Get-TestName | Should -BeExactly @('stick.vmdk.pvm-old', 'stick.vmdk.pvm-tmp')
        Get-PvmLeftoverProblem -Path $script:file | Should -BeLike '*rename stick.vmdk.pvm-old back to stick.vmdk and remove stick.vmdk.pvm-tmp*'
    }

    It 'try three times, a second apart, to remove the old version, and return its name when it cannot, keeping the new one' {
        [IO.File]::WriteAllBytes($script:file, $script:oldBytes)
        Mock -ModuleName PortableVM Invoke-PvmSleep {}
        Mock -ModuleName PortableVM Remove-PvmWriteCopy { throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020) } -ParameterFilter { $Path -like '*.pvm-old' }
        Write-PvmFile -Path $script:file -Bytes $script:newBytes -Expected $script:oldBytes | Should -BeExactly "$script:file.pvm-old"
        Should -Invoke -CommandName Remove-PvmWriteCopy -ModuleName PortableVM -Times 3 -Exactly
        Should -Invoke -CommandName Invoke-PvmSleep -ModuleName PortableVM -Times 2 -Exactly -ParameterFilter { $Seconds -eq 1 }
        Test-PvmSameContent -Left ([IO.File]::ReadAllBytes($script:file)) -Right $script:newBytes | Should -BeTrue
        Get-TestName | Should -BeExactly @('stick.vmdk', 'stick.vmdk.pvm-old')
    }

    It 'remove the old version at a later try when something held it for a moment' {
        [IO.File]::WriteAllBytes($script:file, $script:oldBytes)
        Mock -ModuleName PortableVM Invoke-PvmSleep {}
        $script:tries = 0
        Mock -ModuleName PortableVM Remove-PvmWriteCopy {
            $script:tries++
            if ($script:tries -eq 1) { throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020) }
            [IO.File]::Delete($Path)
        }
        Write-PvmFile -Path $script:file -Bytes $script:newBytes -Expected $script:oldBytes | Should -BeExactly ''
        Get-TestName | Should -BeExactly @('stick.vmdk')
    }

    It 'keep both versions when the new one does not read back from its place, with the step that puts the version before back' {
        [IO.File]::WriteAllBytes($script:file, $script:oldBytes)
        # The swap works, but something changes the file before it is read back.
        Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Replace($Temp, $Path, $Old); [IO.File]::AppendAllText($Path, 'changed') }
        $thrown = try { Write-PvmFile -Path $script:file -Bytes $script:newBytes -Expected $script:oldBytes } catch { $_ }
        $thrown.Exception.Data['PvmWrite'] | Should -BeExactly 'ReadBack'
        "$($thrown.Exception.Data['PvmDetail'])" | Should -BeExactly ("$script:file did not read back as written after it took the file's place. A write of $script:file did not finish. " +
            'To set it right, remove stick.vmdk, then rename stick.vmdk.pvm-old back to stick.vmdk, which holds the version before the write.')
        Get-TestName | Should -BeExactly @('stick.vmdk', 'stick.vmdk.pvm-old')
        Test-PvmSameContent -Left ([IO.File]::ReadAllBytes("$script:file.pvm-old")) -Right $script:oldBytes | Should -BeTrue
    }

    It 'name, beside a copy put back whose swap stopped between its renames, the step that keeps the copy put back' {
        # The copy's name is free, its version before repeats the file as it is now, and the new copy is the one put back.
        [IO.File]::WriteAllBytes("$script:file.pvm-old", $script:newBytes)
        [IO.File]::WriteAllBytes("$script:file.pvm-tmp", $script:oldBytes)
        Get-PvmLeftoverProblem -Path $script:file -Current $script:newBytes | Should -BeExactly ("A write of $script:file did not finish. To set it right, rename stick.vmdk.pvm-tmp " +
            'to stick.vmdk and remove stick.vmdk.pvm-old, which holds a copy of the file as it is now.')
        Get-PvmLeftoverProblem -Path $script:file -Current $script:oldBytes |
            Should -BeExactly "A write of $script:file did not finish. To set it right, rename stick.vmdk.pvm-old back to stick.vmdk and remove stick.vmdk.pvm-tmp."
    }

    It 'name a step that needs no guess when the version before beside a copy cannot be read' {
        [IO.File]::WriteAllBytes($script:file, $script:oldBytes)
        [IO.File]::WriteAllBytes("$script:file.pvm-old", $script:newBytes)
        $held = [IO.File]::Open("$script:file.pvm-old", 'Open', 'Read', 'None')
        try { $problem = Get-PvmLeftoverProblem -Path $script:file -Current $script:newBytes }
        finally { $held.Dispose() }
        $problem | Should -BeExactly "A write of $script:file did not finish, and stick.vmdk.pvm-old beside it cannot be read. Close the program that holds it, then start again."
    }

    It 'name the one step that sets right a write that did not finish: <Case>' -ForEach @(
        @{ Case = 'nothing left'; Names = @('stick.vmdk'); Step = '' }
        @{ Case = 'a new copy beside the file'; Names = @('stick.vmdk', 'stick.vmdk.pvm-tmp'); Step = 'remove stick.vmdk.pvm-tmp; stick.vmdk itself is whole' }
        @{ Case = 'the version before beside the file'; Names = @('stick.vmdk', 'stick.vmdk.pvm-old')
            Step = 'remove stick.vmdk, then rename stick.vmdk.pvm-old back to stick.vmdk, which holds the version before the write'
        }
        @{ Case = 'both beside the file'; Names = @('stick.vmdk', 'stick.vmdk.pvm-old', 'stick.vmdk.pvm-tmp'); Step = 'remove stick.vmdk.pvm-tmp and stick.vmdk.pvm-old; stick.vmdk itself is whole' }
        @{ Case = 'the version before alone'; Names = @('stick.vmdk.pvm-old'); Step = 'rename stick.vmdk.pvm-old back to stick.vmdk' }
        @{ Case = 'the version before and a new copy'; Names = @('stick.vmdk.pvm-old', 'stick.vmdk.pvm-tmp'); Step = 'rename stick.vmdk.pvm-old back to stick.vmdk and remove stick.vmdk.pvm-tmp' }
        @{ Case = 'a new copy alone'; Names = @('stick.vmdk.pvm-tmp'); Step = 'remove stick.vmdk.pvm-tmp, which may be incomplete' }
    ) {
        foreach ($name in $Names) { [IO.File]::WriteAllBytes((Join-Path $script:folder $name), $script:oldBytes) }
        $problem = Get-PvmLeftoverProblem -Path $script:file
        if ($Step) { $problem | Should -BeExactly "A write of $script:file did not finish. To set it right, $Step." } else { $problem | Should -BeExactly '' }
    }
}

Describe 'Raw-disk descriptors' {
    It 'give the guest the stick writable up to the Data partition, and Data blanked, in one layout for both programs' {
        $layout = Get-PvmDiskLayout -Drive '\\.\PhysicalDrive3' -VmSectors 3900000 -DataPartitionStart 2500000
        $layout.CreateType | Should -BeExactly 'fullDevice'
        $layout.Extents | Should -BeExactly @('RW 2500000 FLAT "\\.\PhysicalDrive3" 0', 'RW 1400000 ZERO')
    }

    # With a read-only extent first, VirtualBox opened the device once, read-only, for both FLAT
    # extents, and refused every write of the guest (pull request 20's stick check).
    It 'name the stick in one extent only, and mark no part of it read-only' {
        $layout = Get-PvmDiskLayout -Drive '\\.\PhysicalDrive3' -VmSectors 3900000 -DataPartitionStart 2500000
        @($layout.Extents | Where-Object { $_ -match '^(RDONLY|NOACCESS) ' }) | Should -BeNullOrEmpty
        @($layout.Extents | Where-Object { $_ -like '*PhysicalDrive3*' }).Count | Should -Be 1
        (Get-Command -Name Get-PvmDiskLayout).Parameters.Keys | Should -Not -Contain 'BootSectors'
        Get-Command -Name Get-PvmBootArea -Module PortableVM -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }

    It 'read back through the launcher''s own descriptor reader, so a start can rewrite them again' {
        $layout = Get-PvmDiskLayout -Drive '\\.\PhysicalDrive3' -VmSectors 3900000 -DataPartitionStart 2500000
        $extents = @(ConvertFrom-PvmDescriptorText -Text (ConvertTo-PvmDescriptorText -Text (Get-TestDescriptorText) -Layout $layout) | Where-Object { $_.Kind -eq 'Extent' })
        @($extents | ForEach-Object { $_.Access }) | Should -BeExactly @('RW', 'RW')
        @($extents | ForEach-Object { $_.Sectors }) | Should -BeExactly @('2500000', '1400000')
        @($extents | ForEach-Object { $_.Offset }) | Should -BeExactly @('0', '')
    }

    It 'replace the extents and createType and keep every other line and CRLF' {
        $layout = @{ CreateType = 'partitionedDevice'; Extents = @('RW 2500000 FLAT "\\.\PhysicalDrive3" 0', 'RW 1400000 ZERO') }
        $new = ConvertTo-PvmDescriptorText -Text (Get-TestDescriptorText) -Layout $layout
        $new | Should -BeExactly (@('# Disk DescriptorFile', 'version=1', 'encoding="windows-1252"', 'CID=fffffffe', 'parentCID=ffffffff',
                'createType="partitionedDevice"', '', '# Extent description', 'RW 2500000 FLAT "\\.\PhysicalDrive3" 0', 'RW 1400000 ZERO', '',
                '# The Disk Data Base', '#DDB', '', 'ddb.adapterType = "lsilogic"', '') -join "`r`n")
    }

    It 'write all new extents where the old ones were, read in any case, and keep LF' {
        $text = "createType=`"x`"`nrw 10 flat `"\\.\PhysicalDrive1`" 0`nRDONLY 5 ZERO`nNOACCESS 2 FLAT `"\\?\PhysicalDrive2`" 7`nddb.x = `"1`""
        $layout = @{ CreateType = 'fullDevice'; Extents = @('RW 17 FLAT "\\.\PhysicalDrive3" 0') }
        ConvertTo-PvmDescriptorText -Text $text -Layout $layout |
            Should -BeExactly "createType=`"fullDevice`"`nRW 17 FLAT `"\\.\PhysicalDrive3`" 0`nddb.x = `"1`""
    }

    It 'keep the ending of each line, and give new lines the ending of the old extents' {
        $text = "version=1`r`ncreateType=`"fullDevice`"`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n# end`n"
        $layout = @{ CreateType = 'partitionedDevice'; Extents = @('RW 2 FLAT "\\.\PhysicalDrive3" 0', 'RW 7 ZERO') }
        ConvertTo-PvmDescriptorText -Text $text -Layout $layout |
            Should -BeExactly "version=1`r`ncreateType=`"partitionedDevice`"`nRW 2 FLAT `"\\.\PhysicalDrive3`" 0`r`nRW 7 ZERO`r`n# end`n"
    }

    It 'refuse a descriptor the launcher does not understand: <Case>' -ForEach @(
        @{ Case = 'no extent'; Text = "createType=`"fullDevice`""; Reason = 'no disk extent found' }
        @{ Case = 'a sparse extent'; Text = "createType=`"monolithicSparse`"`nRW 17 SPARSE `"disk.vmdk`""; Reason = 'line 2 has a SPARSE extent, and the launcher rewrites only FLAT and ZERO extents' }
        @{ Case = 'an extent line it cannot read'; Text = "RW 17 FLAT"; Reason = 'line 1 is an extent line the launcher cannot read' }
        @{ Case = 'a FLAT extent that names a file'; Text = "RW 63 FLAT `"stick-pt.vmdk`" 0"; Reason = 'line 1 has a FLAT extent that names a file, not a raw disk' }
        @{ Case = 'a FLAT extent without an offset'; Text = "RW 63 FLAT `"\\.\PhysicalDrive1`""; Reason = 'line 1 has a FLAT extent without an offset' }
        @{ Case = 'a ZERO extent with a target'; Text = "RW 63 ZERO `"\\.\PhysicalDrive1`" 0"; Reason = 'line 1 has a ZERO extent that names a target' }
        @{ Case = 'extents apart'; Text = "RW 9 FLAT `"\\.\PhysicalDrive1`" 0`n# between`nRW 2 ZERO"; Reason = 'line 3 is an extent apart from the others' }
        @{ Case = 'createType twice'; Text = "createType=`"fullDevice`"`ncreateType=`"fullDevice`"`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0"; Reason = 'line 2 sets createType a second time' }
        @{ Case = 'a line of no known kind'; Text = "RW 9 FLAT `"\\.\PhysicalDrive1`" 0`nthis is no descriptor"; Reason = 'line 2 is no descriptor line' }
    ) {
        $layout = @{ CreateType = 'fullDevice'; Extents = @('RW 17 FLAT "\\.\PhysicalDrive3" 0') }
        $thrown = try { $null = ConvertTo-PvmDescriptorText -Text $Text -Layout $layout } catch { $_ }
        $thrown.Exception | Should -BeOfType ([FormatException])
        $thrown.Exception.Message | Should -BeExactly $Reason
    }

    It 'insert a createType line where a descriptor has none: <Case>' -ForEach @(
        @{ Case = 'without a header'; Text = "RW 9 FLAT `"\\.\PhysicalDrive1`" 0"; New = "createType=`"fullDevice`"`nRW 17 FLAT `"\\.\PhysicalDrive3`" 0" }
        @{ Case = 'after the last header line'
            Text = "# Disk DescriptorFile`r`nversion=1`r`nCID=fffffffe`r`nparentCID=ffffffff`r`n`r`n# Extent description`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n"
            New = "# Disk DescriptorFile`r`nversion=1`r`nCID=fffffffe`r`nparentCID=ffffffff`r`ncreateType=`"fullDevice`"`r`n`r`n# Extent description`r`nRW 17 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
        }
    ) {
        $layout = @{ CreateType = 'fullDevice'; Extents = @('RW 17 FLAT "\\.\PhysicalDrive3" 0') }
        ConvertTo-PvmDescriptorText -Text $Text -Layout $layout | Should -BeExactly $New
    }

    It 'read descriptor bytes one character per byte, so a rewrite keeps every other byte' {
        $bytes = [byte[]](@(0xEF, 0xBB, 0xBF) + [Text.Encoding]::ASCII.GetBytes("# caf") + @(0xE9) + [Text.Encoding]::ASCII.GetBytes("`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n"))
        $text = ConvertFrom-PvmDescriptorData -Bytes $bytes
        $text.Length | Should -Be $bytes.Length
        $layout = @{ CreateType = 'fullDevice'; Extents = @('RW 9 FLAT "\\.\PhysicalDrive3" 0') }
        $new = [Text.Encoding]::GetEncoding(28591).GetBytes((ConvertTo-PvmDescriptorText -Text $text -Layout $layout))
        $expected = [byte[]](@(0xEF, 0xBB, 0xBF) + [Text.Encoding]::ASCII.GetBytes("# caf") + @(0xE9) +
            [Text.Encoding]::ASCII.GetBytes("`r`ncreateType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`r`n"))
        [Convert]::ToBase64String($new) | Should -BeExactly ([Convert]::ToBase64String($expected))
    }

    It 'refuse descriptor bytes that are no descriptor text: <Case>' -ForEach @(
        @{ Case = 'a sparse disk'; Bytes = [byte[]][char[]]'KDMV....'; Reason = 'it is a disk image, not a descriptor' }
        @{ Case = 'an old sparse disk'; Bytes = [byte[]][char[]]'COWD....'; Reason = 'it is a disk image, not a descriptor' }
        @{ Case = 'UTF-16 text'; Bytes = [byte[]](0xFF, 0xFE, 0x52, 0x00); Reason = 'it is UTF-16 or UTF-32 text, not descriptor text' }
        @{ Case = 'a NUL byte'; Bytes = [byte[]](0x52, 0x57, 0x00, 0x20); Reason = 'it holds a NUL byte, which descriptor text never has' }
    ) {
        $thrown = try { $null = ConvertFrom-PvmDescriptorData -Bytes $Bytes } catch { $_ }
        $thrown.Exception | Should -BeOfType ([FormatException])
        $thrown.Exception.Message | Should -BeExactly $Reason
    }

    It 'refuse descriptor bytes of 1 MiB or more' {
        $thrown = try { $null = ConvertFrom-PvmDescriptorData -Bytes (New-Object byte[] 1MB) } catch { $_ }
        $thrown.Exception.Message | Should -BeExactly 'it holds 1 MiB or more, which no descriptor does'
    }

    It 'are created for VMware with a fixed IDE disk database and CRLF' {
        $layout = @{ CreateType = 'fullDevice'; Extents = @('RW 2500000 FLAT "\\.\PhysicalDrive3" 0', 'RW 1400000 ZERO') }
        Get-PvmVMwareDescriptorText -Layout $layout | Should -BeExactly (@('# Disk DescriptorFile', 'version=1', 'encoding="windows-1252"',
                'CID=fffffffe', 'parentCID=ffffffff', 'createType="fullDevice"', '', '# Extent description',
                'RW 2500000 FLAT "\\.\PhysicalDrive3" 0', 'RW 1400000 ZERO', '', '# The Disk Data Base', '#DDB', '',
                'ddb.adapterType = "ide"', 'ddb.geometry.cylinders = "16383"', 'ddb.geometry.heads = "16"', 'ddb.geometry.sectors = "63"',
                'ddb.virtualHWVersion = "20"', '') -join "`r`n")
    }

    It 'disarm every FLAT extent that names a raw device, in any case, and keep every other line and line ending' {
        $text = ("createType=`"fullDevice`"`r`nRW 10 FLAT `"\\.\PhysicalDrive1`" 0`r`nrw 5 flat `"\\?\PhysicalDrive2`" 7`n" +
            "RDONLY 4 FLAT `"\\.\Harddisk3Partition1`" 0`r`nNOACCESS 3 FLAT `"\\?\GLOBALROOT\Device\Harddisk1\Partition0`" 0`r`n" +
            "RW 2 FLAT `"\\.\portablevm-disarmed`" 0`r`nRW 1 FLAT `"stick-flat.vmdk`" 0`r`nRW 6 ZERO`r`n# PhysicalDrive1`r`n")
        $disarmed = ConvertTo-PvmDisarmedDescriptorText -Text $text
        $disarmed | Should -BeExactly ("createType=`"fullDevice`"`r`nRW 10 FLAT `"\\.\PortableVM-disarmed`" 0`r`nrw 5 flat `"\\.\PortableVM-disarmed`" 7`n" +
            "RDONLY 4 FLAT `"\\.\PortableVM-disarmed`" 0`r`nNOACCESS 3 FLAT `"\\.\PortableVM-disarmed`" 0`r`n" +
            "RW 2 FLAT `"\\.\portablevm-disarmed`" 0`r`nRW 1 FLAT `"stick-flat.vmdk`" 0`r`nRW 6 ZERO`r`n# PhysicalDrive1`r`n")
        ConvertTo-PvmDisarmedDescriptorText -Text $disarmed | Should -BeExactly $disarmed
    }

    It 'arm a disarmed copy again when it is pointed at the stick' {
        $layout = @{ CreateType = 'fullDevice'; Extents = @('RW 3900000 FLAT "\\.\PhysicalDrive3" 0') }
        $disarmed = ConvertTo-PvmDisarmedDescriptorText -Text (Get-TestDescriptorText)
        ConvertTo-PvmDescriptorText -Text $disarmed -Layout $layout | Should -BeExactly ((Get-TestDescriptorText).Replace('PhysicalDrive1', 'PhysicalDrive3'))
    }

    # VMware ends an extent line with a blank when it writes the descriptor, and a rewrite only for
    # that would replace the copy of the version before it at every VMware start.
    It 'count descriptors as the same when they differ only in <Case>' -ForEach @(
        @{ Case = "VMware's blank at the end of a FLAT extent line"
            Old = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0 `r`n# end`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n# end`r`n"
        }
        @{ Case = 'blanks and tabs at the end of a FLAT extent line'
            Old = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0 `t `r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n"
        }
        @{ Case = 'a blank at the end of a ZERO extent line, with LF'
            Old = "createType=`"partitionedDevice`"`nRW 2 FLAT `"\\.\PhysicalDrive1`" 0`nRW 7 ZERO `nddb.x = `"1`"`n"
            New = "createType=`"partitionedDevice`"`nRW 2 FLAT `"\\.\PhysicalDrive1`" 0`nRW 7 ZERO`nddb.x = `"1`"`n"
        }
        @{ Case = 'a blank at the end of the createType line'
            Old = "createType=`"fullDevice`" `r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n"
        }
        @{ Case = 'a blank at the end of a last extent line without a line ending'
            Old = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0 "
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0"
        }
        @{ Case = 'case, as before the redesign'
            Old = "createType=`"fullDevice`"`r`nrw 9 flat `"\\.\physicaldrive1`" 0`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n"
        }
    ) {
        Test-PvmSameDescriptorText -Old $Old -New $New | Should -BeTrue
    }

    # {0} in Old stands at the end of the line that differs, and takes each of the blanks in turn.
    It 'never count descriptors as the same when they differ in <Case>, whatever blanks end the line' -ForEach @(
        @{ Case = 'the device target'
            Old = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0{0}`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
        }
        @{ Case = 'the size of a FLAT extent'
            Old = "createType=`"fullDevice`"`r`nRW 10 FLAT `"\\.\PhysicalDrive1`" 0{0}`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n"
        }
        @{ Case = 'the size of a ZERO extent'
            Old = "createType=`"partitionedDevice`"`r`nRW 2 FLAT `"\\.\PhysicalDrive1`" 0`r`nRW 8 ZERO{0}`r`n"
            New = "createType=`"partitionedDevice`"`r`nRW 2 FLAT `"\\.\PhysicalDrive1`" 0`r`nRW 7 ZERO`r`n"
        }
        @{ Case = 'the access mode'
            Old = "createType=`"fullDevice`"`r`nRDONLY 9 FLAT `"\\.\PhysicalDrive1`" 0{0}`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n"
        }
        @{ Case = 'the offset'
            Old = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 7{0}`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n"
        }
        @{ Case = 'the createType value'
            Old = "createType=`"partitionedDevice`"{0}`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n"
        }
        @{ Case = 'the number of extents'
            Old = "createType=`"fullDevice`"`r`nRW 2 FLAT `"\\.\PhysicalDrive1`" 0`r`nRW 7 ZERO{0}`r`n"
            New = "createType=`"fullDevice`"`r`nRW 2 FLAT `"\\.\PhysicalDrive1`" 0`r`n"
        }
        @{ Case = 'blanks before an extent line'
            Old = "createType=`"fullDevice`"`r`n RW 9 FLAT `"\\.\PhysicalDrive1`" 0{0}`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n"
        }
        @{ Case = 'blanks inside an extent line'
            Old = "createType=`"fullDevice`"`r`nRW  9 FLAT `"\\.\PhysicalDrive1`" 0{0}`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n"
        }
        @{ Case = 'the line ending'
            Old = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0{0}`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n"
        }
        @{ Case = 'blanks at the end of a line the launcher does not rewrite'
            Old = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n# end{0}`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n# end`r`n"
        }
    ) {
        foreach ($blank in @(' ', "`t", " `t ")) {
            Test-PvmSameDescriptorText -Old ($Old -f $blank) -New $New | Should -BeFalse -Because "the line ends with [$blank]"
        }
        if ($Case -ne 'blanks at the end of a line the launcher does not rewrite') {
            Test-PvmSameDescriptorText -Old ($Old -f '') -New $New | Should -BeFalse -Because 'no blank ends the line'
        }
    }

    It 'name why a rewrite is needed: <Case>' -ForEach @(
        @{ Case = 'a disarmed device'; Kinds = @('the disk device')
            Old = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PortableVM-disarmed`" 0`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
        }
        @{ Case = 'another disk number'; Kinds = @('the disk device')
            Old = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
        }
        @{ Case = 'a size'; Kinds = @('a size')
            Old = "createType=`"fullDevice`"`r`nRW 10 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
        }
        @{ Case = 'an offset'; Kinds = @('a start offset')
            Old = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive3`" 7`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
        }
        @{ Case = 'RW to RDONLY'; Kinds = @('the access mode')
            Old = "createType=`"fullDevice`"`r`nRDONLY 9 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
        }
        @{ Case = 'FLAT to ZERO'; Kinds = @('the extent type')
            Old = "createType=`"partitionedDevice`"`r`nRW 2 FLAT `"\\.\PhysicalDrive3`" 0`r`nRW 7 FLAT `"\\.\PhysicalDrive3`" 2`r`n"
            New = "createType=`"partitionedDevice`"`r`nRW 2 FLAT `"\\.\PhysicalDrive3`" 0`r`nRW 7 ZERO`r`n"
        }
        @{ Case = 'one extent more'; Kinds = @('the number of extents')
            Old = "createType=`"fullDevice`"`r`nRW 2 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
            New = "createType=`"fullDevice`"`r`nRW 2 FLAT `"\\.\PhysicalDrive3`" 0`r`nRW 7 ZERO`r`n"
        }
        @{ Case = 'one extent fewer'; Kinds = @('the number of extents')
            Old = "createType=`"fullDevice`"`r`nRW 2 FLAT `"\\.\PhysicalDrive3`" 0`r`nRW 7 ZERO`r`n"
            New = "createType=`"fullDevice`"`r`nRW 2 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
        }
        @{ Case = 'a missing createType'; Kinds = @('no createType line')
            Old = "version=1`r`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
            New = "version=1`r`ncreateType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
        }
        @{ Case = 'another createType'; Kinds = @('the createType line')
            Old = "createType=`"partitionedDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
        }
        @{ Case = 'a size and an offset written with leading zeros'; Kinds = @('other line content')
            Old = "createType=`"fullDevice`"`r`nRW 09 FLAT `"\\.\PhysicalDrive3`" 00`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
        }
        @{ Case = 'blanks inside an extent line'; Kinds = @('other line content')
            Old = "createType=`"fullDevice`"`r`nRW  9 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
        }
        @{ Case = 'two kinds at once, in a fixed order'; Kinds = @('the disk device', 'the createType line')
            Old = "createType=`"partitionedDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n"
            New = "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`r`n"
        }
        @{ Case = "the synthetic stick's VMware descriptor"; Kinds = @('the disk device', 'a size', 'the number of extents')
            Old = "createType=`"fullDevice`"`r`nRW 3900000 FLAT `"\\.\PhysicalDrive1`" 0`r`n"
            New = "createType=`"fullDevice`"`r`nRW 2500000 FLAT `"\\.\PhysicalDrive3`" 0`r`nRW 1400000 ZERO`r`n"
        }
    ) {
        @(Get-PvmDescriptorDifference -Old $Old -New $New) | Should -BeExactly $Kinds
    }

    It 'name no difference when the descriptors count as the same' {
        @(Get-PvmDescriptorDifference -Old "createType=`"fullDevice`" `r`nrw 9 flat `"\\.\physicaldrive3`" 0 `r`n" -New "createType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`r`n") |
            Should -BeNullOrEmpty
    }

    It 'word the reason as one sentence: <Kinds>' -ForEach @(
        @{ Kinds = @('the disk device'); Text = 'the disk device differs' }
        @{ Kinds = @('the disk device', 'the createType line'); Text = 'the disk device and the createType line differ' }
        @{ Kinds = @('the disk device', 'a size', 'the number of extents', 'the createType line'); Text = 'the disk device, a size, the number of extents and the createType line differ' }
        @{ Kinds = @('no createType line'); Text = 'the createType line is missing' }
        @{ Kinds = @('a size', 'no createType line'); Text = 'a size differs, and the createType line is missing' }
    ) {
        Format-PvmDescriptorReason -Kinds $Kinds | Should -BeExactly $Text
    }

    Context 'on disk' -Tag 'WindowsOnly' {
        BeforeEach {
            Mock -ModuleName PortableVM Write-Host {}
            $script:descriptor = Join-Path $TestDrive 'descriptor\stick.vmdk'
            $script:backup = Join-Path $TestDrive 'descriptor\backups\VMware\stick.vmdk.orig'
            $script:previous = Join-Path $TestDrive 'descriptor\backups\VMware\stick.vmdk.previous.orig'
            $script:log = Join-Path $TestDrive 'descriptor\launcher.log'
            if (Test-Path -LiteralPath $script:descriptor) { [IO.File]::SetAttributes($script:descriptor, 'Normal') }
            Write-TestFile -Path $script:descriptor -Text (Get-TestDescriptorText)
            Remove-Item -LiteralPath (Join-Path $TestDrive 'descriptor\backups') -Recurse -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath "$script:descriptor.orig", "$script:descriptor.pvm-tmp", "$script:descriptor.pvm-old", $script:log, (Join-Path $TestDrive 'descriptor\new.vmdk') -ErrorAction SilentlyContinue
            $script:layout = @{ CreateType = 'fullDevice'; Extents = @('RW 3900000 FLAT "\\.\PhysicalDrive3" 0') }
            $script:latin1 = [Text.Encoding]::GetEncoding(28591)
            $script:copies = @{ BackupPath = $script:backup; PreviousPath = $script:previous; LogPath = $script:log }
        }

        It 'are rewritten byte for byte, with the first version and the version before the latest rewrite kept, disarmed' {
            Set-PvmDiskDescriptor -Path $script:descriptor -Layout $script:layout @script:copies
            [IO.File]::ReadAllText($script:descriptor) | Should -BeExactly ((Get-TestDescriptorText).Replace('PhysicalDrive1', 'PhysicalDrive3'))
            $disarmed = (Get-TestDescriptorText).Replace('\\.\PhysicalDrive1', '\\.\PortableVM-disarmed')
            [IO.File]::ReadAllText($script:backup) | Should -BeExactly $disarmed
            [IO.File]::ReadAllText($script:previous) | Should -BeExactly $disarmed
            Get-TestLog -Path $script:log | Should -BeExactly @('stick.vmdk -> RW 3900000 FLAT "\\.\PhysicalDrive3" 0', 'stick.vmdk: rewritten because the disk device differs')

            # A change made between two rewrites is in the version before the latest one, not in the first.
            [IO.File]::AppendAllText($script:descriptor, "ddb.comment = `"edited`"`r`n")
            Set-PvmDiskDescriptor -Path $script:descriptor -Layout @{ CreateType = 'fullDevice'; Extents = @('RW 3900000 FLAT "\\.\PhysicalDrive4" 0') } @script:copies
            [IO.File]::ReadAllText($script:backup) | Should -BeExactly $disarmed
            [IO.File]::ReadAllText($script:previous) | Should -BeExactly ($disarmed + "ddb.comment = `"edited`"`r`n")
            @(Get-ChildItem -LiteralPath (Split-Path $script:descriptor) -Force -Name) | Should -BeExactly @('backups', 'launcher.log', 'stick.vmdk')
        }

        It 'keep every byte that does not change, a windows-1252 one and a byte order mark too' {
            $bytes = [byte[]](@(0xEF, 0xBB, 0xBF) + $script:latin1.GetBytes("# caf$([char]0xE9)`r`ncreateType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n"))
            [IO.File]::WriteAllBytes($script:descriptor, $bytes)
            Set-PvmDiskDescriptor -Path $script:descriptor -Layout @{ CreateType = 'fullDevice'; Extents = @('RW 9 FLAT "\\.\PhysicalDrive3" 0') } @script:copies
            $expected = [byte[]](@(0xEF, 0xBB, 0xBF) + $script:latin1.GetBytes("# caf$([char]0xE9)`r`ncreateType=`"fullDevice`"`r`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`r`n"))
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:descriptor)) | Should -BeExactly ([Convert]::ToBase64String($expected))
        }

        It 'are left alone when they already point at the stick' {
            Set-PvmDiskDescriptor -Path $script:descriptor -Layout @{ CreateType = 'fullDevice'; Extents = @('RW 3900000 FLAT "\\.\PhysicalDrive1" 0') } @script:copies
            $script:backup | Should -Not -Exist
            $script:previous | Should -Not -Exist
            Get-TestLog -Path $script:log | Should -BeExactly @('stick.vmdk already points at the stick')
        }

        It 'are left alone, byte for byte, when they point at the stick and differ only in <Case>' -ForEach @(
            @{ Case = "VMware's blank at the end of the extent line"; Find = 'PhysicalDrive1" 0'; Replace = 'PhysicalDrive1" 0 '; Layout = @{ CreateType = 'fullDevice'; Extents = @('RW 3900000 FLAT "\\.\PhysicalDrive1" 0') } }
            @{ Case = 'a tab at the end of the createType line'; Find = 'createType="fullDevice"'; Replace = "createType=`"fullDevice`"`t"; Layout = @{ CreateType = 'fullDevice'; Extents = @('RW 3900000 FLAT "\\.\PhysicalDrive1" 0') } }
            @{ Case = 'a blank at the end of a ZERO extent line'
                Find = "createType=`"fullDevice`"`r`n`r`n# Extent description`r`nRW 3900000 FLAT `"\\.\PhysicalDrive1`" 0"
                Replace = "createType=`"partitionedDevice`"`r`n`r`n# Extent description`r`nRW 2500000 FLAT `"\\.\PhysicalDrive1`" 0`r`nRW 1400000 ZERO "
                Layout = @{ CreateType = 'partitionedDevice'; Extents = @('RW 2500000 FLAT "\\.\PhysicalDrive1" 0', 'RW 1400000 ZERO') }
            }
        ) {
            $text = (Get-TestDescriptorText).Replace($Find, $Replace)
            $text | Should -Not -BeExactly (Get-TestDescriptorText)
            Write-TestFile -Path $script:descriptor -Text $text
            $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:descriptor))
            Set-PvmDiskDescriptor -Path $script:descriptor -Layout $Layout @script:copies -WhatIf
            Set-PvmDiskDescriptor -Path $script:descriptor -Layout $Layout @script:copies
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:descriptor)) | Should -BeExactly $before
            $script:backup | Should -Not -Exist
            $script:previous | Should -Not -Exist
            Get-TestLog -Path $script:log | Should -BeExactly @('stick.vmdk already points at the stick', 'stick.vmdk already points at the stick')
        }

        It 'are rewritten byte for byte as before when a real change comes with a blank at the end of the extent line' {
            $old = (Get-TestDescriptorText).Replace('PhysicalDrive1" 0', 'PhysicalDrive1" 0 ')
            Write-TestFile -Path $script:descriptor -Text $old
            Set-PvmDiskDescriptor -Path $script:descriptor -Layout $script:layout @script:copies
            $expected = $script:latin1.GetBytes((Get-TestDescriptorText).Replace('PhysicalDrive1', 'PhysicalDrive3'))
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:descriptor)) | Should -BeExactly ([Convert]::ToBase64String($expected))
            $disarmed = $script:latin1.GetBytes($old.Replace('\\.\PhysicalDrive1', '\\.\PortableVM-disarmed'))
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:backup)) | Should -BeExactly ([Convert]::ToBase64String($disarmed))
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:previous)) | Should -BeExactly ([Convert]::ToBase64String($disarmed))
            Get-TestLog -Path $script:log | Should -BeExactly @('stick.vmdk -> RW 3900000 FLAT "\\.\PhysicalDrive3" 0', 'stick.vmdk: rewritten because the disk device differs')
        }

        It 'say why they are rewritten, right after the new layout, naming no device, number or path' {
            Write-TestFile -Path $script:descriptor -Text (Get-TestDescriptorText).Replace('\\.\PhysicalDrive1', '\\.\PortableVM-disarmed')
            $layout = @{ CreateType = 'partitionedDevice'; Extents = @('RW 2500000 FLAT "\\.\PhysicalDrive3" 0', 'RW 1400000 ZERO') }
            Set-PvmDiskDescriptor -Path $script:descriptor -Layout $layout @script:copies
            $log = @(Get-TestLog -Path $script:log)
            $log[0] | Should -BeLike 'stick.vmdk -> *'
            $log[1] | Should -BeExactly 'stick.vmdk: rewritten because the disk device, a size, the number of extents and the createType line differ'
            $log.Count | Should -Be 2
            $log[1].Substring('stick.vmdk'.Length) | Should -Not -Match '\d|PhysicalDrive|disarmed|"'
        }

        It 'are only logged under -WhatIf' {
            Set-PvmDiskDescriptor -Path $script:descriptor -Layout $script:layout @script:copies -WhatIf
            [IO.File]::ReadAllText($script:descriptor) | Should -BeExactly (Get-TestDescriptorText)
            $script:backup | Should -Not -Exist
            $script:previous | Should -Not -Exist
            Get-TestLog -Path $script:log | Should -BeExactly @('stick.vmdk -> RW 3900000 FLAT "\\.\PhysicalDrive3" 0', 'stick.vmdk: rewritten because the disk device differs')
        }

        It 'stop the launcher when they hold no extent' {
            Write-TestFile -Path $script:descriptor -Text 'createType="fullDevice"'
            $message = try { Set-PvmDiskDescriptor -Path $script:descriptor -Layout $script:layout @script:copies } catch { Get-PvmStopMessage -ErrorRecord $_ }
            $message | Should -BeExactly "Unexpected content in $script:descriptor - no disk extent found. Nothing was started."
        }

        It 'stop the launcher, changing nothing, at <Case>' -ForEach @(
            @{ Case = 'a sparse extent'; Setup = { Write-TestFile -Path $script:descriptor -Text "createType=`"monolithicSparse`"`nRW 17 SPARSE `"disk.vmdk`"" }
                Message = 'Unexpected content in {0} - line 2 has a SPARSE extent, and the launcher rewrites only FLAT and ZERO extents. Nothing was started.'
            }
            @{ Case = 'a disk image'; Setup = { [IO.File]::WriteAllBytes($script:descriptor, [byte[]][char[]]'KDMV....') }
                Message = 'Unexpected content in {0} - it is a disk image, not a descriptor. Nothing was started.'
            }
            @{ Case = 'a read-only descriptor'; Setup = { [IO.File]::SetAttributes($script:descriptor, 'ReadOnly') }
                Message = '{0} is read-only, so the launcher does not rewrite it. Clear that attribute, then start again. Nothing was started.'
            }
            @{ Case = 'a cut-off write of it'; Setup = { [IO.File]::WriteAllText("$script:descriptor.pvm-tmp", 'x') }
                Message = 'A write of {0} did not finish. To set it right, remove stick.vmdk.pvm-tmp; stick.vmdk itself is whole. Nothing was started.'
            }
            @{ Case = 'a cut-off write of a copy'; Setup = { $null = [IO.Directory]::CreateDirectory((Split-Path $script:previous)); [IO.File]::WriteAllText("$script:previous.pvm-tmp", 'x') }
                Message = 'A write of {1} did not finish. To set it right, remove stick.vmdk.previous.orig.pvm-tmp, which may be incomplete. Nothing was started.'
            }
        ) {
            & $Setup
            $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:descriptor))
            $message = try { Set-PvmDiskDescriptor -Path $script:descriptor -Layout $script:layout @script:copies } catch { Get-PvmStopMessage -ErrorRecord $_ }
            $message | Should -BeExactly ($Message -f $script:descriptor, $script:previous)
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:descriptor)) | Should -BeExactly $before
            $script:backup | Should -Not -Exist
        }

        It 'stop the launcher when the rewrite fails, naming the cause, with the file unchanged and the details logged' {
            Mock -ModuleName PortableVM Switch-PvmFile { throw [IO.IOException]::new('The process cannot access the file because it is being used by another process.', [int]0x80070020) }
            $thrown = try { Set-PvmDiskDescriptor -Path $script:descriptor -Layout $script:layout @script:copies } catch { $_ }
            Get-PvmStopMessage -ErrorRecord $thrown | Should -BeExactly "The launcher could not rewrite $script:descriptor, because it is open in another program; the file is unchanged. Nothing was started."
            Get-PvmStopDetail -ErrorRecord $thrown | Should -BeLike '*being used by another process*'
            [IO.File]::ReadAllText($script:descriptor) | Should -BeExactly (Get-TestDescriptorText)
            @(Get-ChildItem -LiteralPath (Split-Path $script:descriptor) -Force -Name -Filter 'stick.vmdk*') | Should -BeExactly @('stick.vmdk')
        }

        It 'stop the launcher with the step that puts the version before back when the rewrite does not read back from its place' {
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Replace($Temp, $Path, $Old); [IO.File]::AppendAllText($Path, 'changed') }
            $thrown = try { Set-PvmDiskDescriptor -Path $script:descriptor -Layout $script:layout @script:copies } catch { $_ }
            Get-PvmStopMessage -ErrorRecord $thrown | Should -BeExactly ("A write of $script:descriptor did not finish. To set it right, remove stick.vmdk, then rename stick.vmdk.pvm-old back to stick.vmdk, " +
                'which holds the version before the write. Nothing was started.')
            Get-PvmStopDetail -ErrorRecord $thrown | Should -BeLike "$script:descriptor did not read back as written after it took the file's place.*"
            [IO.File]::ReadAllText("$script:descriptor.pvm-old") | Should -BeExactly (Get-TestDescriptorText)
        }

        It 'stop the launcher at a descriptor that another program changed after it was read, and leave that program''s version' {
            $change = Get-PvmDescriptorChange -Path $script:descriptor -Layout $script:layout @script:copies
            Write-TestFile -Path $script:descriptor -Text 'written by another program'
            $message = try { Save-PvmFileChange -Change $change -LogPath $script:log } catch { Get-PvmStopMessage -ErrorRecord $_ }
            $message | Should -BeExactly ("The launcher could not rewrite $script:descriptor, because another program changed it after the launcher read it; " +
                'the launcher left it as that program wrote it. Close that program, then start again. Nothing was started.')
            [IO.File]::ReadAllText($script:descriptor) | Should -BeExactly 'written by another program'
        }

        It 'keep the copy of the version before the latest rewrite as it was when a later rewrite fails' {
            Set-PvmDiskDescriptor -Path $script:descriptor -Layout $script:layout @script:copies
            Set-PvmDiskDescriptor -Path $script:descriptor -Layout @{ CreateType = 'fullDevice'; Extents = @('RW 3800000 FLAT "\\.\PhysicalDrive3" 0') } @script:copies
            $kept = [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:previous))
            # Only the descriptor's own swap fails; the copy's goes through.
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Replace($Temp, $Path, $Old) }
            Mock -ModuleName PortableVM Switch-PvmFile { throw [IO.IOException]::new('The process cannot access the file because it is being used by another process.', [int]0x80070020) } -ParameterFilter {
                $Path -eq $script:descriptor
            }
            $message = try { Set-PvmDiskDescriptor -Path $script:descriptor -Layout @{ CreateType = 'fullDevice'; Extents = @('RW 3700000 FLAT "\\.\PhysicalDrive3" 0') } @script:copies } catch { Get-PvmStopMessage -ErrorRecord $_ }
            $message | Should -BeExactly "The launcher could not rewrite $script:descriptor, because it is open in another program; the file is unchanged. Nothing was started."
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:previous)) | Should -BeExactly $kept
            @(Get-ChildItem -LiteralPath (Split-Path $script:previous) -Force -Name | Sort-Object) | Should -BeExactly @('stick.vmdk.orig', 'stick.vmdk.previous.orig')
        }

        It 'stop the launcher, with the step that puts the version before back, when the old version cannot be removed after the rewrite' {
            Set-PvmDiskDescriptor -Path $script:descriptor -Layout @{ CreateType = 'fullDevice'; Extents = @('RW 3800000 FLAT "\\.\PhysicalDrive3" 0') } @script:copies
            $kept = [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:previous))
            Mock -ModuleName PortableVM Invoke-PvmSleep {}
            Mock -ModuleName PortableVM Remove-PvmWriteCopy { [IO.File]::Delete($Path) }
            Mock -ModuleName PortableVM Remove-PvmWriteCopy { throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020) } -ParameterFilter { $Path -eq "$script:descriptor.pvm-old" }
            $stop = try { Set-PvmDiskDescriptor -Path $script:descriptor -Layout @{ CreateType = 'fullDevice'; Extents = @('RW 3700000 FLAT "\\.\PhysicalDrive3" 0') } @script:copies } catch { Get-PvmStopMessage -ErrorRecord $_ }
            $stop | Should -BeExactly ("A write of $script:descriptor did not finish. To set it right, remove stick.vmdk, then rename stick.vmdk.pvm-old back to stick.vmdk, " +
                'which holds the version before the write. Nothing was started.')
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:previous)) | Should -BeExactly $kept
        }

        It 'stop the launcher before the rewrite, with the step for the copy, when the copy''s own old version cannot be removed' {
            Set-PvmDiskDescriptor -Path $script:descriptor -Layout @{ CreateType = 'fullDevice'; Extents = @('RW 3800000 FLAT "\\.\PhysicalDrive3" 0') } @script:copies
            $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:descriptor))
            Mock -ModuleName PortableVM Invoke-PvmSleep {}
            Mock -ModuleName PortableVM Remove-PvmWriteCopy { [IO.File]::Delete($Path) }
            Mock -ModuleName PortableVM Remove-PvmWriteCopy { throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020) } -ParameterFilter { $Path -eq "$script:previous.pvm-old" }
            $stop = try { Set-PvmDiskDescriptor -Path $script:descriptor -Layout @{ CreateType = 'fullDevice'; Extents = @('RW 3700000 FLAT "\\.\PhysicalDrive3" 0') } @script:copies } catch { Get-PvmStopMessage -ErrorRecord $_ }
            $stop | Should -BeExactly ("A write of $script:previous did not finish. To set it right, remove stick.vmdk.previous.orig, then rename stick.vmdk.previous.orig.pvm-old back to " +
                'stick.vmdk.previous.orig, which holds the version before the write. Nothing was started.')
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:descriptor)) | Should -BeExactly $before
        }

        It 'name, after the file''s step, the step that keeps the copy put back when its old version could not be removed either' {
            Set-PvmDiskDescriptor -Path $script:descriptor -Layout @{ CreateType = 'fullDevice'; Extents = @('RW 3800000 FLAT "\\.\PhysicalDrive3" 0') } @script:copies
            $kept = [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:previous))
            Mock -ModuleName PortableVM Invoke-PvmSleep {}
            $script:held = $false
            Mock -ModuleName PortableVM Remove-PvmWriteCopy { [IO.File]::Delete($Path) }
            Mock -ModuleName PortableVM Remove-PvmWriteCopy { $script:held = $true; throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020) } -ParameterFilter {
                $Path -eq "$script:descriptor.pvm-old"
            }
            # The copy's own old version goes at the copy's write, but not after the copy is put back.
            Mock -ModuleName PortableVM Remove-PvmWriteCopy {
                if ($script:held) { throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020) }
                [IO.File]::Delete($Path)
            } -ParameterFilter { $Path -eq "$script:previous.pvm-old" }
            $layout = @{ CreateType = 'fullDevice'; Extents = @('RW 3700000 FLAT "\\.\PhysicalDrive3" 0') }
            $stop = try { Set-PvmDiskDescriptor -Path $script:descriptor -Layout $layout @script:copies } catch { Get-PvmStopMessage -ErrorRecord $_ }
            $stop | Should -BeLike "A write of $script:descriptor did not finish.*"
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:previous)) | Should -BeExactly $kept
            # The owner takes the file's step.
            [IO.File]::Delete($script:descriptor)
            [IO.File]::Move("$script:descriptor.pvm-old", $script:descriptor)
            $stop = try { Set-PvmDiskDescriptor -Path $script:descriptor -Layout $layout @script:copies } catch { Get-PvmStopMessage -ErrorRecord $_ }
            $stop | Should -BeExactly ("A write of $script:previous did not finish. To set it right, remove stick.vmdk.previous.orig.pvm-old, which holds a copy of the file " +
                'as it is now; stick.vmdk.previous.orig itself is whole. Nothing was started.')
        }

        It 'stop the launcher, naming both, when the old version cannot be removed and the file is gone too' {
            Mock -ModuleName PortableVM Invoke-PvmSleep {}
            Mock -ModuleName PortableVM Remove-PvmWriteCopy { [IO.File]::Delete($Path) }
            # As when the stick is pulled during the tries.
            Mock -ModuleName PortableVM Remove-PvmWriteCopy { [IO.File]::Delete($script:descriptor); [IO.File]::Delete($Path); throw [IO.IOException]::new('The device is not ready.', [int]0x80070015) } -ParameterFilter {
                $Path -eq "$script:descriptor.pvm-old"
            }
            $stop = try { Set-PvmDiskDescriptor -Path $script:descriptor -Layout $script:layout @script:copies } catch { Get-PvmStopMessage -ErrorRecord $_ }
            $stop | Should -BeExactly "The launcher could not remove $script:descriptor.pvm-old after it rewrote $script:descriptor. Check both, then start again. Nothing was started."
        }

        It 'stop the launcher with the cause when the file cannot be read any more after it was prepared' {
            $change = Get-PvmDescriptorChange -Path $script:descriptor -Layout $script:layout @script:copies
            $held = [IO.File]::Open($script:descriptor, 'Open', 'Read', 'None')
            try { $stop = try { Save-PvmFileChange -Change $change -LogPath $script:log } catch { Get-PvmStopMessage -ErrorRecord $_ } }
            finally { $held.Dispose() }
            $stop | Should -BeExactly ("The launcher could not rewrite $script:descriptor, because it is open in another program; check the file against its copies " +
                'below LauncherData\backups. Nothing was started.')
            [IO.File]::ReadAllText($script:descriptor) | Should -BeExactly (Get-TestDescriptorText)
        }

        It 'stop the launcher, naming the first copy, when it cannot be written' {
            $null = [IO.Directory]::CreateDirectory($script:backup)
            $stop = try { Set-PvmDiskDescriptor -Path $script:descriptor -Layout $script:layout @script:copies } catch { Get-PvmStopMessage -ErrorRecord $_ }
            $stop | Should -BeExactly "The launcher could not write the copy $script:backup, because an item of that name is in the way, so it did not rewrite $script:descriptor. Nothing was started."
        }

        It 'stop the launcher, a dry run too, at a read-only copy of the version before the latest rewrite, naming that copy' {
            Set-PvmDiskDescriptor -Path $script:descriptor -Layout @{ CreateType = 'fullDevice'; Extents = @('RW 3800000 FLAT "\\.\PhysicalDrive3" 0') } @script:copies
            [IO.File]::SetAttributes($script:previous, 'ReadOnly')
            try {
                foreach ($whatIf in $true, $false) {
                    $stop = try { Set-PvmDiskDescriptor -Path $script:descriptor -Layout @{ CreateType = 'fullDevice'; Extents = @('RW 3700000 FLAT "\\.\PhysicalDrive3" 0') } @script:copies -WhatIf:$whatIf } catch { Get-PvmStopMessage -ErrorRecord $_ }
                    $stop | Should -BeExactly "$script:previous is read-only, so the launcher does not rewrite it. Clear that attribute, then start again. Nothing was started."
                }
            } finally {
                [IO.File]::SetAttributes($script:previous, 'Normal')
            }
        }

        It 'stop the launcher, naming the copy, when a copy cannot be written, and leave the file as it was' {
            Set-PvmDiskDescriptor -Path $script:descriptor -Layout @{ CreateType = 'fullDevice'; Extents = @('RW 3800000 FLAT "\\.\PhysicalDrive3" 0') } @script:copies
            $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:descriptor))
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Replace($Temp, $Path, $Old) }
            Mock -ModuleName PortableVM Switch-PvmFile { throw [IO.IOException]::new('The process cannot access the file because it is being used by another process.', [int]0x80070020) } -ParameterFilter {
                $Path -eq $script:previous
            }
            $stop = try { Set-PvmDiskDescriptor -Path $script:descriptor -Layout @{ CreateType = 'fullDevice'; Extents = @('RW 3700000 FLAT "\\.\PhysicalDrive3" 0') } @script:copies } catch { Get-PvmStopMessage -ErrorRecord $_ }
            $stop | Should -BeExactly "The launcher could not write the copy $script:previous, because it is open in another program, so it did not rewrite $script:descriptor. Nothing was started."
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:descriptor)) | Should -BeExactly $before
        }

        It 'stop the launcher with the cause or the step also when the path holds braces: <Case>' -ForEach @(
            @{ Case = 'a failed swap'; Swap = { throw [IO.IOException]::new('The process cannot access the file because it is being used by another process.', [int]0x80070020) }
                Message = 'The launcher could not rewrite <path>, because it is open in another program; the file is unchanged. Nothing was started.'
            }
            @{ Case = 'a swap that left the file missing'; Swap = { [IO.File]::Move($Path, $Old); throw [IO.IOException]::new('Unable to move the replacement file.', [int]0x80070499) }
                Message = 'A write of <path> did not finish. To set it right, rename stick.vmdk.pvm-old back to stick.vmdk and remove stick.vmdk.pvm-tmp. Nothing was started.'
            }
        ) {
            $folder = Join-Path $TestDrive "braces {$([guid]::NewGuid().ToString('N').Substring(0, 8))}"
            $path = Join-Path $folder 'stick.vmdk'
            Write-TestFile -Path $path -Text (Get-TestDescriptorText)
            Mock -ModuleName PortableVM Switch-PvmFile $Swap
            $copies = @{ BackupPath = (Join-Path $folder 'backups\stick.vmdk.orig'); PreviousPath = (Join-Path $folder 'backups\stick.vmdk.previous.orig'); LogPath = $script:log }
            # Not $message: variable names ignore case, so it would be the row's Message.
            $stop = try { Set-PvmDiskDescriptor -Path $path -Layout $script:layout @copies } catch { Get-PvmStopMessage -ErrorRecord $_ }
            $stop | Should -BeExactly $Message.Replace('<path>', $path)
        }

        It 'are not created in a missing folder, which the stop names as the cause, under -WhatIf too' {
            $new = Join-Path $TestDrive 'descriptor\missing\new.vmdk'
            foreach ($whatIf in $true, $false) {
                $message = try { New-PvmVMwareDescriptor -Path $new -Layout $script:layout -LogPath $script:log -WhatIf:$whatIf } catch { Get-PvmStopMessage -ErrorRecord $_ }
                $message | Should -BeExactly "The launcher could not create $new, because its folder is missing. Nothing was started."
            }
            Split-Path $new | Should -Not -Exist
        }

        It 'are created for VMware as ASCII without a BOM, but not under -WhatIf' {
            $new = Join-Path $TestDrive 'descriptor\new.vmdk'
            New-PvmVMwareDescriptor -Path $new -Layout $script:layout -LogPath $script:log -WhatIf
            $new | Should -Not -Exist
            New-PvmVMwareDescriptor -Path $new -Layout $script:layout -LogPath $script:log
            $bytes = [IO.File]::ReadAllBytes($new)
            $bytes | Should -Be ([Text.Encoding]::ASCII.GetBytes((Get-PvmVMwareDescriptorText -Layout $script:layout)))
            Get-TestLog -Path $script:log | Should -BeExactly @('Creating new.vmdk -> RW 3900000 FLAT "\\.\PhysicalDrive3" 0', 'Creating new.vmdk -> RW 3900000 FLAT "\\.\PhysicalDrive3" 0')
        }
    }
}

Describe 'Backups of rewritten files' {
    BeforeEach {
        $script:folder = Join-Path $TestDrive 'copies'
        Remove-Item -LiteralPath $script:folder -Recurse -Force -ErrorAction SilentlyContinue
        $script:first = Join-Path $script:folder 'backups\VMware\stick.vmdk.orig'
        $script:previous = Join-Path $script:folder 'backups\VMware\stick.vmdk.previous.orig'
        $script:latin1 = [Text.Encoding]::GetEncoding(28591)
        $script:one = $script:latin1.GetBytes("RW 9 FLAT `"\\.\PhysicalDrive1`" 0`r`n")
        $script:two = $script:latin1.GetBytes("RW 9 FLAT `"\\.\PhysicalDrive2`" 0`r`n")
        $script:disarmed = $script:latin1.GetBytes("RW 9 FLAT `"\\.\PortableVM-disarmed`" 0`r`n")
    }

    It 'keep the first version once, disarmed, creating its folder, and never replace it' {
        Save-PvmFirstCopy -Bytes $script:one -BackupPath $script:first -Disarm
        Test-PvmSameContent -Left ([IO.File]::ReadAllBytes($script:first)) -Right $script:disarmed | Should -BeTrue
        Save-PvmFirstCopy -Bytes ([Text.Encoding]::ASCII.GetBytes('other')) -BackupPath $script:first -Disarm
        Test-PvmSameContent -Left ([IO.File]::ReadAllBytes($script:first)) -Right $script:disarmed | Should -BeTrue
    }

    It 'keep the version before the latest rewrite, replaced at each rewrite' {
        Save-PvmPreviousCopy -Bytes $script:one -BackupPath $script:previous
        Test-PvmSameContent -Left ([IO.File]::ReadAllBytes($script:previous)) -Right $script:one | Should -BeTrue
        Save-PvmPreviousCopy -Bytes $script:two -BackupPath $script:previous
        Test-PvmSameContent -Left ([IO.File]::ReadAllBytes($script:previous)) -Right $script:two | Should -BeTrue
        @(Get-ChildItem -LiteralPath (Split-Path $script:previous) -Force -Name) | Should -BeExactly @('stick.vmdk.previous.orig')
    }

    It 'leave the previous version alone when it holds the bytes already, and disarm a descriptor''s' {
        Save-PvmPreviousCopy -Bytes $script:one -BackupPath $script:previous -Disarm
        $written = [IO.File]::GetLastWriteTimeUtc($script:previous)
        [IO.File]::SetLastWriteTimeUtc($script:previous, $written.AddDays(-1))
        Save-PvmPreviousCopy -Bytes $script:two -BackupPath $script:previous -Disarm
        Test-PvmSameContent -Left ([IO.File]::ReadAllBytes($script:previous)) -Right $script:disarmed | Should -BeTrue
        [IO.File]::GetLastWriteTimeUtc($script:previous) | Should -Be $written.AddDays(-1)
    }
}

Describe 'Drive letters' {
    It 'move every quoted path below the root to the new letter, for both separators' {
        $text = '<a src="Q:\Portable\Stick\VirtualBox\x.vbox"/><b location="Q:/Portable/Stick/VirtualBox/x.vmdk"/><c path="Q:\Other\x"/>'
        ConvertTo-PvmDriveLetterText -Text $text -Root 'D:\Portable\Stick' -Letter 'E' |
            Should -BeExactly '<a src="E:\Portable\Stick\VirtualBox\x.vbox"/><b location="E:/Portable/Stick/VirtualBox/x.vmdk"/><c path="Q:\Other\x"/>'
    }

    It 'move, at a drive root, only the paths on the stick''s old letter, which the paths to the VM''s own files show' {
        $text = '<a src="Q:\VirtualBox\x.vbox"/><b src="C:\ISOs\y.iso"/><c src="q:/Other/z"/><d src="C:\VirtualBox\g.iso"/>'
        ConvertTo-PvmDriveLetterText -Text $text -Root 'D:\' -Letter 'E' -Known 'D:\virtualbox\X.vbox' |
            Should -BeExactly '<a src="E:\VirtualBox\x.vbox"/><b src="C:\ISOs\y.iso"/><c src="E:/Other/z"/><d src="C:\VirtualBox\g.iso"/>'
    }

    It 'move nothing at a drive root when no path to the VM''s own files shows the old letter' {
        $text = '<a src="Q:\VirtualBox\x.vbox"/><b location="disk.vmdk"/>'
        ConvertTo-PvmDriveLetterText -Text $text -Root 'D:\' -Letter 'E' -Known 'D:\VirtualBox\Test VM\disk.vmdk' | Should -BeExactly $text
        ConvertTo-PvmDriveLetterText -Text $text -Root 'D:\' -Letter 'E' | Should -BeExactly $text
    }

    It 'match the folders in any case and keep their spelling' {
        ConvertTo-PvmDriveLetterText -Text '<a src="Q:\portable\stick\x.vbox"/>' -Root 'D:\Portable\Stick' -Letter 'E' | Should -BeExactly '<a src="E:\portable\stick\x.vbox"/>'
    }

    It 'take a $ in a folder name literally, and match an & only as XML writes it' {
        ConvertTo-PvmDriveLetterText -Text '<a src="Q:\A$&amp;B\x"/>' -Root 'D:\A$&B' -Letter 'E' | Should -BeExactly '<a src="E:\A$&amp;B\x"/>'
        # A folder named x&amp;y is written as x&amp;amp;y, so a host folder x&y stays.
        $text = '<a src="Q:\x&amp;y\host.iso"/><b src="Q:\x&amp;amp;y\stick.vmdk"/>'
        ConvertTo-PvmDriveLetterText -Text $text -Root 'D:\x&amp;y' -Letter 'E' | Should -BeExactly '<a src="Q:\x&amp;y\host.iso"/><b src="E:\x&amp;amp;y\stick.vmdk"/>'
    }

    It 'learn the old letter at a drive root from a path to the VM''s own files with an &, as XML writes it' {
        $text = '<MachineEntry src="G:\VMs &amp; Co\VM.vbox"/><Image location="G:\ISOs\a.iso"/><Image location="C:\ISOs\b.iso"/>'
        ConvertTo-PvmDriveLetterText -Text $text -Root 'E:\' -Letter 'F' -Known 'E:\VMs & Co\VM.vbox' |
            Should -BeExactly '<MachineEntry src="F:\VMs &amp; Co\VM.vbox"/><Image location="F:\ISOs\a.iso"/><Image location="C:\ISOs\b.iso"/>'
    }

    It 'leave a folder whose name only starts like the stick folder' {
        $text = '<a src="Q:\Portable\StickOld\x"/><b src="Q:\Portable\Stick"/>'
        ConvertTo-PvmDriveLetterText -Text $text -Root 'D:\Portable\Stick' -Letter 'E' | Should -BeExactly $text
    }

    Context 'in a file' -Tag 'WindowsOnly' {
        BeforeEach {
            Mock -ModuleName PortableVM Write-Host {}
            $script:file = Join-Path $TestDrive 'letters\VirtualBox.xml'
            $script:backup = Join-Path $TestDrive 'letters\backups\VirtualBox\VirtualBox.xml.launcher-backup'
            $script:previous = Join-Path $TestDrive 'letters\backups\VirtualBox\VirtualBox.xml.previous.launcher-backup'
            $script:log = Join-Path $TestDrive 'letters\launcher.log'
            Write-TestFile -Path $script:file -Text '<e src="Q:\Portable\Stick\x.vbox"/>'
            Remove-Item -LiteralPath (Join-Path $TestDrive 'letters\backups') -Recurse -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $script:log -ErrorAction SilentlyContinue
            $script:change = @{ Path = $script:file; Root = 'D:\Portable\Stick'; BackupPath = $script:backup; PreviousPath = $script:previous; LogPath = $script:log }
        }

        It 'are rewritten, with copies of the first version and of the version before the latest rewrite' {
            Set-PvmDriveLetterInFile @script:change -Letter 'E'
            [IO.File]::ReadAllText($script:file) | Should -BeExactly '<e src="E:\Portable\Stick\x.vbox"/>'
            Set-PvmDriveLetterInFile @script:change -Letter 'F'
            [IO.File]::ReadAllText($script:file) | Should -BeExactly '<e src="F:\Portable\Stick\x.vbox"/>'
            [IO.File]::ReadAllText($script:backup) | Should -BeExactly '<e src="Q:\Portable\Stick\x.vbox"/>'
            [IO.File]::ReadAllText($script:previous) | Should -BeExactly '<e src="E:\Portable\Stick\x.vbox"/>'
            "$script:file.launcher-backup" | Should -Not -Exist
            Get-TestLog -Path $script:log | Should -BeExactly @('VirtualBox.xml: paths moved to drive E:', 'VirtualBox.xml: paths moved to drive F:')
        }

        It 'keep a byte order mark and every byte but the letter' {
            $utf8 = New-Object System.Text.UTF8Encoding $false
            $bytes = [byte[]](@(0xEF, 0xBB, 0xBF) + $utf8.GetBytes("<e src=`"Q:\Portable\Stick\caf$([char]0xE9).vbox`"/>`r`n"))
            [IO.File]::WriteAllBytes($script:file, $bytes)
            Set-PvmDriveLetterInFile @script:change -Letter 'E'
            $expected = [byte[]](@(0xEF, 0xBB, 0xBF) + $utf8.GetBytes("<e src=`"E:\Portable\Stick\caf$([char]0xE9).vbox`"/>`r`n"))
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:file)) | Should -BeExactly ([Convert]::ToBase64String($expected))
        }

        It 'stop the launcher, changing nothing, at <Case>' -ForEach @(
            @{ Case = 'a read-only file'; Setup = { [IO.File]::SetAttributes($script:file, 'ReadOnly') }
                Message = '<file> is read-only, so the launcher does not rewrite it. Clear that attribute, then start again. Nothing was started.'
            }
            @{ Case = 'a write of its copy that did not finish'; Setup = { $null = [IO.Directory]::CreateDirectory((Split-Path $script:previous)); [IO.File]::WriteAllText("$script:previous.pvm-tmp", 'x') }
                Message = 'A write of <copy> did not finish. To set it right, remove VirtualBox.xml.previous.launcher-backup.pvm-tmp, which may be incomplete. Nothing was started.'
            }
            @{ Case = 'a read-only copy of the version before the latest rewrite'; Setup = {
                    Write-TestFile -Path $script:previous -Text '<e src="P:\Portable\Stick\x.vbox"/>'
                    [IO.File]::SetAttributes($script:previous, 'ReadOnly')
                }
                Message = '<copy> is read-only, so the launcher does not rewrite it. Clear that attribute, then start again. Nothing was started.'
            }
        ) {
            & $Setup
            try {
                $before = [IO.File]::ReadAllText($script:file)
                foreach ($whatIf in $true, $false) {
                    $stop = try { Set-PvmDriveLetterInFile @script:change -Letter 'E' -WhatIf:$whatIf } catch { Get-PvmStopMessage -ErrorRecord $_ }
                    $stop | Should -BeExactly $Message.Replace('<file>', $script:file).Replace('<copy>', $script:previous)
                }
                [IO.File]::ReadAllText($script:file) | Should -BeExactly $before
            } finally {
                [IO.File]::SetAttributes($script:file, 'Normal')
                if ([IO.File]::Exists($script:previous)) { [IO.File]::SetAttributes($script:previous, 'Normal') }
                Remove-Item -LiteralPath "$script:previous.pvm-tmp" -ErrorAction SilentlyContinue
            }
        }

        It 'stop the launcher at a file that is not UTF-8, and change nothing' {
            $bytes = [byte[]]([Text.Encoding]::ASCII.GetBytes('<e src="Q:\Portable\Stick\caf') + @(0xE9) + [Text.Encoding]::ASCII.GetBytes('.vbox"/>'))
            [IO.File]::WriteAllBytes($script:file, $bytes)
            $message = try { Set-PvmDriveLetterInFile @script:change -Letter 'E' } catch { Get-PvmStopMessage -ErrorRecord $_ }
            $message | Should -BeExactly "$script:file is not UTF-8 text, as VirtualBox writes it, so the launcher does not change its drive letters. Nothing was started."
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:file)) | Should -BeExactly ([Convert]::ToBase64String($bytes))
        }

        It 'move the stick''s old letter at a drive root, which a path to the VM''s own file shows' {
            Write-TestFile -Path $script:file -Text '<e src="Q:\VirtualBox\x.vbox"/><f src="C:\ISOs\y.iso"/>'
            Set-PvmDriveLetterInFile -Path $script:file -Root 'D:\' -Known 'D:\VirtualBox\x.vbox' -BackupPath $script:backup -PreviousPath $script:previous -LogPath $script:log -Letter 'E'
            [IO.File]::ReadAllText($script:file) | Should -BeExactly '<e src="E:\VirtualBox\x.vbox"/><f src="C:\ISOs\y.iso"/>'
        }

        It 'are left alone when the letter already fits, also in another case' {
            Set-PvmDriveLetterInFile @script:change -Letter 'q'
            $script:backup | Should -Not -Exist
            Get-TestLog -Path $script:log | Should -BeExactly @('VirtualBox.xml: drive letter OK')
        }

        It 'are only logged under -WhatIf' {
            Set-PvmDriveLetterInFile @script:change -Letter 'E' -WhatIf
            [IO.File]::ReadAllText($script:file) | Should -BeExactly '<e src="Q:\Portable\Stick\x.vbox"/>'
            $script:backup | Should -Not -Exist
            Get-TestLog -Path $script:log | Should -BeExactly @('VirtualBox.xml: paths moved to drive E:')
        }
    }
}

Describe 'Running VMs' {
    # -ForEach data is built before BeforeAll runs, so it spells the UUID out.
    It 'count a VirtualBox process as this VM when <Case>' -ForEach @(
        @{ Case = 'its command line names the UUID'; CommandLine = 'VirtualBoxVM.exe --startvm 5ca1ab1e-0000-4000-8000-000000000001'; Expected = $true }
        @{ Case = 'it names the UUID in braces and upper case'; CommandLine = 'VirtualBoxVM.exe --startvm {5CA1AB1E-0000-4000-8000-000000000001}'; Expected = $true }
        @{ Case = 'the UUID is in a comment beside another GUID'; CommandLine = 'VirtualBoxVM.exe --comment "copy of 5ca1ab1e-0000-4000-8000-000000000001" --startvm 5ca1ab1e-0000-4000-8000-000000000009'; Expected = $true }
        @{ Case = 'its command line cannot be read'; CommandLine = $null; Expected = $true }
        @{ Case = 'it names another VM, which it is not'; CommandLine = 'VirtualBoxVM.exe --startvm 5ca1ab1e-0000-4000-8000-000000000009'; Expected = $false }
        @{ Case = 'it holds the UUID only as part of a longer value, which it is not'; CommandLine = 'VirtualBoxVM.exe --startvm 15ca1ab1e-0000-4000-8000-0000000000012'; Expected = $false }
    ) {
        Test-PvmVirtualBoxVmProcess -Process ([pscustomobject]@{ CommandLine = $CommandLine }) -VmUuid '5ca1ab1e-0000-4000-8000-000000000001' | Should -Be $Expected
    }

    It 'find a VM in the VirtualBox list only by the UUID in braces at the end of its line: <Case>' -ForEach @(
        @{ Case = 'listed'; Output = "`"Other`" {5ca1ab1e-0000-4000-8000-000000000009}`r`n`"Test VM`" {5CA1AB1E-0000-4000-8000-000000000001}`r`n"; Expected = $true }
        @{ Case = 'only in another VM''s name'; Output = "`"Copy of {5ca1ab1e-0000-4000-8000-000000000001}`" {5ca1ab1e-0000-4000-8000-000000000009}"; Expected = $false }
        @{ Case = 'not listed'; Output = "`"Other`" {5ca1ab1e-0000-4000-8000-000000000009}"; Expected = $false }
        @{ Case = 'an empty list'; Output = ''; Expected = $false }
    ) {
        Test-PvmVirtualBoxVmListed -Output $Output -VmUuid '5ca1ab1e-0000-4000-8000-000000000001' | Should -Be $Expected
    }

    It 'count a VMware process as this VM when <Case>' -ForEach @(
        @{ Case = 'its command line names the .vmx in another case'; CommandLine = '"vmware-vmx.exe" -s x "D:\VMWARE\TEST VM.VMX"'; Expected = $true }
        @{ Case = 'its command line cannot be read'; CommandLine = $null; Expected = $true }
        @{ Case = 'it runs another .vmx, which it is not'; CommandLine = '"vmware-vmx.exe" "D:\VMware\Other.vmx"'; Expected = $false }
    ) {
        Test-PvmVMwareVmProcess -Process ([pscustomobject]@{ CommandLine = $CommandLine }) -Vmx 'D:\VMware\Test VM.vmx' | Should -Be $Expected
    }
}

Describe 'Saved states' {
    It 'read the .vmx settings: the last of two values counts, quotes are optional, comments are skipped' {
        $values = ConvertFrom-PvmVmxText -Text "Suspend.Disabled = `"FALSE`"`r`nsuspend.disabled=`"TRUE`" # set by hand`r`n# uuid.action = `"create`"`r`nuuid.action = keep # note`r`nno equals sign"
        $values['suspend.disabled'] | Should -BeExactly 'TRUE'
        $values['uuid.action'] | Should -BeExactly 'keep'
        $values.Count | Should -Be 2
    }

    It 'count a .vmx that cannot be read as unknown' {
        $path = Join-Path $TestDrive 'locked.vmx'
        Write-TestFile -Path $path -Text 'config.version = "8"'
        $lock = [IO.File]::Open($path, 'Open', 'Read', 'None')
        try { $state = Get-PvmVMwareState -Path $path } finally { $lock.Dispose() }
        $state.State | Should -BeExactly 'Unknown'
        $state.Reason | Should -BeLike 'the file cannot be read (*'
    }

    It 'are told from a .vmx: <Case>' -ForEach @(
        @{ Case = 'suspended'; Text = "config.version = `"8`"`r`ncheckpoint.vmState = `"Test VM.vmss`""; State = 'Saved' }
        @{ Case = 'resumed, with an empty checkpoint'; Text = "config.version = `"8`"`r`ncheckpoint.vmState = `"`""; State = 'NotSaved' }
        @{ Case = 'commented out'; Text = "config.version = `"8`"`r`n# checkpoint.vmState = `"Test VM.vmss`""; State = 'NotSaved' }
        @{ Case = 'never suspended'; Text = 'config.version = "8"'; State = 'NotSaved' }
        @{ Case = 'without config.version'; Text = 'checkpoint.vmState = "x.vmss"'; State = 'Unknown' }
        @{ Case = 'with checkpoint.vmState set twice'; Text = "config.version = `"8`"`r`ncheckpoint.vmState = `"x.vmss`"`r`ncheckpoint.vmState = `"`""; State = 'Unknown' }
        @{ Case = 'empty'; Text = ''; State = 'Unknown' }
    ) {
        $path = Join-Path $TestDrive 'state.vmx'
        Write-TestFile -Path $path -Text $Text
        (Get-PvmVMwareState -Path $path).State | Should -BeExactly $State
    }

    It 'are told from a .vbox: <Case>' -ForEach @(
        @{ Case = 'saved'; Text = '<VirtualBox xmlns="http://www.virtualbox.org/"><Machine uuid="{x}" stateFile="Snapshots\x.sav"/></VirtualBox>'; State = 'Saved' }
        @{ Case = 'not saved'; Text = '<VirtualBox xmlns="http://www.virtualbox.org/"><Machine uuid="{x}" stateFile=""/></VirtualBox>'; State = 'NotSaved' }
        @{ Case = 'saved only in a snapshot'; Text = '<VirtualBox xmlns="http://www.virtualbox.org/"><Machine uuid="{x}"><Snapshot stateFile="x.sav"/></Machine></VirtualBox>'; State = 'NotSaved' }
        @{ Case = 'no XML'; Text = '<VirtualBox><Machine'; State = 'Unknown' }
        @{ Case = 'without a Machine'; Text = '<VirtualBox xmlns="http://www.virtualbox.org/"/>'; State = 'Unknown' }
        @{ Case = 'with a DTD'; Text = '<!DOCTYPE x [<!ENTITY e "x">]><VirtualBox><Machine uuid="{x}"/></VirtualBox>'; State = 'Unknown' }
    ) {
        $path = Join-Path $TestDrive 'state.vbox'
        Write-TestFile -Path $path -Text $Text
        (Get-PvmVirtualBoxState -Path $path).State | Should -BeExactly $State
    }

    It 'count a missing file as unknown, saying so' {
        $vmware = Get-PvmVMwareState -Path (Join-Path $TestDrive 'missing.vmx')
        $vmware.State | Should -BeExactly 'Unknown'
        $vmware.Reason | Should -BeExactly 'the file does not exist'
        (Get-PvmVirtualBoxState -Path (Join-Path $TestDrive 'missing.vbox')).State | Should -BeExactly 'Unknown'
    }
}

Describe 'Hypervisor choice' {
    It 'picks <Expected> for setting "<Setting>", VMware <VMware>, VirtualBox <VirtualBox>, suspended <Suspended>, saved <Saved>, .vmx <Vmx>' -ForEach @(
        @{ Setting = 'VMware'; VMware = $false; VirtualBox = $true; Suspended = $false; Saved = $true; Vmx = $false; Expected = 'VMware' }
        @{ Setting = 'vmware'; VMware = $false; VirtualBox = $true; Suspended = $false; Saved = $true; Vmx = $false; Expected = 'VMware' }
        @{ Setting = 'VirtualBox'; VMware = $true; VirtualBox = $false; Suspended = $true; Saved = $false; Vmx = $true; Expected = 'VirtualBox' }
        @{ Setting = 'Auto'; VMware = $true; VirtualBox = $true; Suspended = $true; Saved = $true; Vmx = $true; Expected = 'VMware' }
        @{ Setting = 'Auto'; VMware = $false; VirtualBox = $true; Suspended = $true; Saved = $true; Vmx = $true; Expected = 'VirtualBox' }
        @{ Setting = 'Auto'; VMware = $true; VirtualBox = $true; Suspended = $false; Saved = $true; Vmx = $true; Expected = 'VirtualBox' }
        @{ Setting = 'Auto'; VMware = $true; VirtualBox = $false; Suspended = $false; Saved = $true; Vmx = $true; Expected = 'VMware' }
        @{ Setting = 'Auto'; VMware = $true; VirtualBox = $true; Suspended = $false; Saved = $false; Vmx = $true; Expected = 'VMware' }
        @{ Setting = 'Auto'; VMware = $true; VirtualBox = $true; Suspended = $false; Saved = $false; Vmx = $false; Expected = 'VirtualBox' }
        @{ Setting = 'Auto'; VMware = $false; VirtualBox = $false; Suspended = $false; Saved = $false; Vmx = $false; Expected = 'VirtualBox' }
        @{ Setting = 'VBox'; VMware = $true; VirtualBox = $true; Suspended = $false; Saved = $false; Vmx = $true; Expected = 'VMware' }
        @{ Setting = ''; VMware = $true; VirtualBox = $true; Suspended = $false; Saved = $false; Vmx = $true; Expected = 'VMware' }
    ) {
        $choice = @{
            Setting = $Setting; VMwareInstalled = $VMware; VirtualBoxInstalled = $VirtualBox
            VMwareSuspended = $Suspended; VirtualBoxSaved = $Saved; VMwareVmxExists = $Vmx
        }
        Select-PvmHypervisor @choice | Should -BeExactly $Expected
    }

    It 'finds VMware Workstation in the native key first, then the 32-bit one, and only with vmware.exe' {
        $native = Join-Path $TestDrive 'programs\vmware'
        $wow = Join-Path $TestDrive 'programs\vmware32'
        Write-TestFile -Path (Join-Path $native 'vmware.exe') -Text ''
        Write-TestFile -Path (Join-Path $wow 'vmware.exe') -Text ''
        Mock -ModuleName PortableVM Invoke-PvmGetRegistryValue { Join-Path $TestDrive 'programs\vmware32' } -ParameterFilter { $Path -like '*WOW6432Node*' }
        Mock -ModuleName PortableVM Invoke-PvmGetRegistryValue { Join-Path $TestDrive 'programs\vmware' } -ParameterFilter { $Path -notlike '*WOW6432Node*' }
        Get-PvmVMwareDir | Should -BeExactly $native
        Should -Invoke -CommandName Invoke-PvmGetRegistryValue -ModuleName PortableVM -Times 1 -Exactly

        Mock -ModuleName PortableVM Invoke-PvmGetRegistryValue { Join-Path $TestDrive 'programs\none' } -ParameterFilter { $Path -notlike '*WOW6432Node*' }
        Get-PvmVMwareDir | Should -BeExactly $wow
    }

    It 'finds no VirtualBox without VBoxManage.exe in its folder' {
        Mock -ModuleName PortableVM Invoke-PvmGetRegistryValue { Join-Path $TestDrive 'programs\none' }
        Get-PvmVirtualBoxDir | Should -BeNullOrEmpty
    }

    It 'reads the VirtualBox VM state from showvminfo' {
        Get-PvmVirtualBoxVmState -Output "name=`"x`"`nVMState=`"saved`"`nVMStateChangeTime=`"x`"" | Should -BeExactly '"saved"'
        Get-PvmVirtualBoxVmState -Output 'name="x"' | Should -BeNullOrEmpty
    }

    It 'waits for VBoxSVC up to the timeout, once a second' {
        $script:clock = [datetime]'2026-01-01T00:00:00'
        Mock -ModuleName PortableVM Get-Date { $script:clock = $script:clock.AddSeconds(10); $script:clock }
        Mock -ModuleName PortableVM Invoke-PvmTestProcess { $true }
        Mock -ModuleName PortableVM Invoke-PvmSleep {}
        Wait-PvmProcessExit -Name 'VBoxSVC' -TimeoutSeconds 30
        Should -Invoke -CommandName Invoke-PvmSleep -ModuleName PortableVM -Times 2 -Exactly -ParameterFilter { $Seconds -eq 1 }
    }
}

Describe 'Start decision' {
    BeforeAll {
        # Return a snapshot (Get-PvmStartSnapshot) with both programs installed and signed by their
        # makers, the .vmx there, no saved state and nothing running, changed by $Change.
        function Get-TestSnapshot {
            param([hashtable]$Change = @{})
            $snapshot = [ordered]@{
                VMwareDir = 'V:\VMware'; VirtualBoxDir = 'V:\VirtualBox'; VMwareSigned = $true; VirtualBoxSigned = $true
                VMwareSaved = $false; VirtualBoxSaved = $false; VmxExists = $true; RunningInVMware = $false; RunningInVirtualBox = $false
            }
            foreach ($key in $Change.Keys) { $snapshot[$key] = $Change[$key] }
            [pscustomobject]$snapshot
        }
    }

    It 'decides <Case>' -ForEach @(
        @{ Case = 'VMware when nothing is in the way'; Setting = 'Auto'; Change = @{}; Use = 'VMware'; Stop = ''; Running = $false; Stops = @() }
        @{ Case = 'nothing when both programs hold a saved state'; Setting = 'Auto'; Change = @{ VMwareSaved = $true; VirtualBoxSaved = $true }; Use = ''; Stop = 'BothSaved'; Running = $false; Stops = @() }
        @{ Case = 'nothing when both hold a saved state, also with a fixed program'; Setting = 'VirtualBox'; Change = @{ VMwareSaved = $true; VirtualBoxSaved = $true }; Use = ''; Stop = 'BothSaved'; Running = $false; Stops = @() }
        @{ Case = 'that the VM runs in VMware already'; Setting = 'Auto'; Change = @{ RunningInVMware = $true; VMwareSigned = $false }; Use = 'VMware'; Stop = ''; Running = $true; Stops = @() }
        @{ Case = 'a stop for a vmware.exe not signed by its maker'; Setting = 'Auto'; Change = @{ VMwareSigned = $false }; Use = 'VMware'; Stop = ''; Running = $false; Stops = @('Unsigned') }
        @{ Case = 'the VMware stops in order'; Setting = 'VMware'; Change = @{ VMwareSigned = $false; RunningInVirtualBox = $true; VirtualBoxSaved = $true }; Use = 'VMware'; Stop = ''; Running = $false; Stops = @('Unsigned', 'VirtualBoxVmRunning', 'VirtualBoxSaved') }
        @{ Case = 'VirtualBox for its saved state'; Setting = 'Auto'; Change = @{ VirtualBoxSaved = $true }; Use = 'VirtualBox'; Stop = ''; Running = $false; Stops = @() }
        @{ Case = 'the VirtualBox stops in order'; Setting = 'VirtualBox'; Change = @{ VirtualBoxSigned = $false; RunningInVMware = $true; VMwareSaved = $true }; Use = 'VirtualBox'; Stop = ''; Running = $false; Stops = @('Unsigned', 'VMwareRunning', 'VMwareSaved') }
        @{ Case = 'no VirtualBox stop for a VirtualBox VM process, which VirtualBox itself is asked about'; Setting = 'VirtualBox'; Change = @{ RunningInVirtualBox = $true }; Use = 'VirtualBox'; Stop = ''; Running = $false; Stops = @() }
        @{ Case = 'that VirtualBox is missing when the setting names it'; Setting = 'VirtualBox'; Change = @{ VirtualBoxDir = $null; VirtualBoxSigned = $false }; Use = 'VirtualBox'; Stop = 'VirtualBoxNotInstalled'; Running = $false; Stops = @() }
        @{ Case = 'that VMware is missing when the setting names it'; Setting = 'VMware'; Change = @{ VMwareDir = $null; VMwareSigned = $false }; Use = 'VMware'; Stop = 'VMwareNotInstalled'; Running = $false; Stops = @() }
        @{ Case = 'that neither program is installed'; Setting = 'Auto'; Change = @{ VMwareDir = $null; VirtualBoxDir = $null; VMwareSigned = $false; VirtualBoxSigned = $false }; Use = 'VirtualBox'; Stop = 'NoneInstalled'; Running = $false; Stops = @() }
        @{ Case = 'VirtualBox when VMware is not installed'; Setting = 'Auto'; Change = @{ VMwareDir = $null; VMwareSigned = $false }; Use = 'VirtualBox'; Stop = ''; Running = $false; Stops = @() }
    ) {
        $decision = Get-PvmStartDecision -Setting $Setting -Snapshot (Get-TestSnapshot -Change $Change)
        $decision.Use | Should -BeExactly $Use
        $decision.Stop | Should -BeExactly $Stop
        $decision.AlreadyRunning | Should -Be $Running
        @($decision.Stops) | Should -BeExactly $Stops
    }

    It 'trusts a program signed by its maker only: <Case>' -ForEach @(
        @{ Case = 'VMware by Broadcom'; Program = 'VMware'; Signature = @{ Status = 'Valid'; Signer = 'Broadcom Inc' }; Signed = $true; Why = '' }
        @{ Case = 'VMware by VMware'; Program = 'VMware'; Signature = @{ Status = 'Valid'; Signer = 'VMware, Inc.' }; Signed = $true; Why = '' }
        @{ Case = 'VirtualBox by Oracle'; Program = 'VirtualBox'; Signature = @{ Status = 'Valid'; Signer = 'Oracle America, Inc.' }; Signed = $true; Why = '' }
        @{ Case = 'VMware by another publisher'; Program = 'VMware'; Signature = @{ Status = 'Valid'; Signer = 'Oracle America, Inc.' }; Signed = $false; Why = 'it is signed by Oracle America, Inc.' }
        @{ Case = 'no signature'; Program = 'VirtualBox'; Signature = @{ Status = 'NotSigned'; Signer = '' }; Signed = $false; Why = 'Windows reports its signature as NotSigned' }
        @{ Case = 'a changed file'; Program = 'VMware'; Signature = @{ Status = 'HashMismatch'; Signer = 'Broadcom Inc' }; Signed = $false; Why = 'Windows reports its signature as HashMismatch' }
    ) {
        $script:testSignature = [pscustomobject]$Signature
        Mock -ModuleName PortableVM Invoke-PvmGetSignature { $script:testSignature }
        $result = Test-PvmSignedProgram -Program $Program -Path 'V:\x.exe'
        $result.Signed | Should -Be $Signed
        $result.Why | Should -BeExactly $Why
    }

    It 'names VirtualBox as missing by what the setting says: <Setting>' -ForEach @(
        @{ Setting = 'VirtualBox'; Message = "VirtualBox is not installed on this PC, and Hypervisor in settings.psd1 is 'VirtualBox'. Install VirtualBox, or set Hypervisor to 'Auto' to use VMware Workstation." }
        @{ Setting = 'Auto'; Message = "VirtualBox is not installed on this PC, and VMware Workstation cannot start the VM, since its .vmx is missing: VMwareVmx in settings.psd1 names {Vmx}." }
    ) {
        $context = [pscustomobject]@{ Names = @{ VM = 'the VM'; Guest = 'the guest' }; Root = $TestDrive; Settings = @{ Hypervisor = $Setting; VMwareVmx = 'VMware\Test VM.vmx' } }
        $expected = $Message.Replace('{Vmx}', (Join-PvmStickPath -Root $TestDrive -Path 'VMware\Test VM.vmx'))
        Get-PvmDecisionMessage -Kind 'VirtualBoxNotInstalled' -Context $context -Snapshot (Get-TestSnapshot) -Use 'VirtualBox' | Should -BeExactly $expected
    }

    # VirtualBox on Windows writes the .vbox's stateFile with backslashes, and the same stick is read on Linux.
    It 'finds a state file named with <Case>, on any system' -ForEach @(
        @{ Case = 'backslashes'; Name = 'Snapshots\x.sav' }
        @{ Case = 'slashes'; Name = 'Snapshots/x.sav' }
    ) {
        $folder = Join-Path $TestDrive 'separators'
        $vmss = [IO.Path]::Combine($folder, 'Test VM.vmss')
        $sav = [IO.Path]::Combine($folder, 'Snapshots', 'x.sav')
        foreach ($file in $vmss, $sav) { Write-TestFile -Path $file -Text 'state' }
        [IO.File]::SetLastWriteTimeUtc($vmss, [datetime]::new(2026, 11, 10, 0, 0, 0, [DateTimeKind]::Utc))
        [IO.File]::SetLastWriteTimeUtc($sav, [datetime]::new(2026, 11, 20, 0, 0, 0, [DateTimeKind]::Utc))
        $context = [pscustomobject]@{
            Root = $TestDrive; Settings = @{ VMwareVmx = 'separators\Test VM.vmx'; VirtualBoxVbox = 'separators\Test VM.vbox' }
            VMwareState = [pscustomobject]@{ Values = @{ 'checkpoint.vmState' = 'Test VM.vmss' } }; VirtualBoxState = [pscustomobject]@{ StateFile = $Name }
        }
        Get-PvmNewerSave -Context $context | Should -BeExactly 'VirtualBox'
    }

    It 'cannot tell which saved state is newer when a state file''s name is no path' {
        $vmx = Join-Path $TestDrive 'newer\Test VM.vmx'
        Write-TestFile -Path $vmx -Text ''
        $context = [pscustomobject]@{
            Root = $TestDrive; Settings = @{ VMwareVmx = 'newer\Test VM.vmx'; VirtualBoxVbox = 'newer\Test VM.vbox' }
            VMwareState = [pscustomobject]@{ Values = @{ 'checkpoint.vmState' = 'Test VM.vmss' } }; VirtualBoxState = [pscustomobject]@{ StateFile = "x`0|.sav" }
        }
        Get-PvmNewerSave -Context $context | Should -BeExactly ''
    }

    It 'trusts no program whose signature cannot be read' {
        Mock -ModuleName PortableVM Invoke-PvmGetSignature { throw 'The file cannot be read.' }
        $result = Test-PvmSignedProgram -Program 'VMware' -Path 'V:\x.exe'
        $result.Signed | Should -BeFalse
        $result.Why | Should -BeExactly 'Windows could not read its signature'
    }

    It 'reads what VirtualBox says the VM does: <State> is <Activity>' -ForEach @(
        @{ State = '"running"'; Activity = 'Running' }
        @{ State = '"paused"'; Activity = 'Running' }
        @{ State = '"starting"'; Activity = 'Running' }
        @{ State = '"restoring"'; Activity = 'Running' }
        @{ State = '"saving"'; Activity = 'Busy' }
        @{ State = '"stopping"'; Activity = 'Busy' }
        @{ State = '"snapshotting"'; Activity = 'Busy' }
        @{ State = '"livesnapshotting"'; Activity = 'Busy' }
        @{ State = '"onlinesnapshotting"'; Activity = 'Busy' }
        @{ State = '"teleporting"'; Activity = 'Busy' }
        @{ State = '"teleportingpausedvm"'; Activity = 'Busy' }
        @{ State = '"teleportingin"'; Activity = 'Busy' }
        @{ State = '"deletingsnapshot"'; Activity = 'Busy' }
        @{ State = '"deletingsnapshotlive"'; Activity = 'Busy' }
        @{ State = '"deletingsnapshotlivepaused"'; Activity = 'Busy' }
        @{ State = '"restoringsnapshot"'; Activity = 'Busy' }
        @{ State = '"settingup"'; Activity = 'Busy' }
        @{ State = '"stuck"'; Activity = 'Stuck' }
        @{ State = '"gurumeditation"'; Activity = 'Stuck' }
        @{ State = '"poweroff"'; Activity = 'Off' }
        @{ State = '"saved"'; Activity = 'Off' }
        @{ State = '"aborted"'; Activity = 'Off' }
        @{ State = '"aborted-saved"'; Activity = 'Off' }
        @{ State = ''; Activity = 'Unknown' }
        @{ State = '"weird"'; Activity = 'Unknown' }
    ) {
        Get-PvmVirtualBoxActivity -State $State | Should -BeExactly $Activity
    }

    It 'tells a listed VM from an inaccessible and a missing one: <Case>' -ForEach @(
        @{ Case = 'listed'; Output = "`"Test VM`" {5ca1ab1e-0000-4000-8000-000000000001}"; Expected = 'Listed' }
        @{ Case = 'inaccessible'; Output = "`"<inaccessible>`" {5ca1ab1e-0000-4000-8000-000000000001}"; Expected = 'Inaccessible' }
        @{ Case = 'missing'; Output = "`"Other`" {5ca1ab1e-0000-4000-8000-000000000009}"; Expected = 'Missing' }
    ) {
        Get-PvmVirtualBoxListing -Output $Output -VmUuid '5ca1ab1e-0000-4000-8000-000000000001' | Should -BeExactly $Expected
    }
}

Describe 'A start' {
    Context 'in VMware Workstation' {
        BeforeEach {
            $script:stick = Initialize-TestStick -Name 'vmware-stick'
            Set-TestPc -Stick $script:stick -Installed 'VMware'
        }
        AfterEach { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force }

        It 'finds the stick by its drive letter, points the descriptor at it with Data blanked, starts the VM and logs each step' {
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0
            $result.Message | Should -BeNullOrEmpty
            # Once to find the stick, once more right before its disk file is pointed at it.
            Should -Invoke -CommandName Invoke-PvmGetPartition -ModuleName PortableVM -Times 2 -Exactly -ParameterFilter { $DriveLetter -ceq $script:stick.Letter }
            Should -Invoke -CommandName Invoke-PvmGetDisk -ModuleName PortableVM -Times 2 -Exactly -ParameterFilter { $Number -eq 3 }
            Should -Invoke -CommandName Invoke-PvmGetProcess -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { ($Name -join ',') -ceq $script:vmwareNames }
            Should -Invoke -CommandName Invoke-PvmGetProcess -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { ($Name -join ',') -ceq $script:virtualBoxVmNames }
            # Armed for the start, and pointed away from the stick again once the VM ended.
            [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeLike '*RW 2500000 FLAT "\\.\PortableVM-disarmed" 0*RW 1400000 ZERO*'
            [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeLike '*createType="fullDevice"*'
            [IO.File]::ReadAllText((Join-Path $script:stick.Backups 'VMware\stick.vmdk.orig')) |
                Should -BeExactly ((Get-TestDescriptorText).Replace('\\.\PhysicalDrive1', '\\.\PortableVM-disarmed'))
            "$($script:stick.VMwareDisk).orig" | Should -Not -Exist
            @(Get-ChildItem -LiteralPath $script:stick.Launcher -Force) | Should -BeNullOrEmpty
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter {
                $FilePath -eq (Join-Path $script:stick.VMwareDir 'vmware.exe') -and ($ArgumentList -join ' ') -ceq "-n -q -x `"$($script:stick.Vmx)`""
            }
            Get-TestLog -Path $script:stick.Log | Should -BeExactly @(
                '----- Start VM -----'
                'Launcher version unknown'
                "Stick found: disk 3 (\\.\PhysicalDrive3), drive $($script:stick.Letter):, ID 5CA1AB1E"
                'Using VMware'
                'VM size OK: 7 CPUs, 16384 MB'
                'stick.vmdk -> RW 2500000 FLAT "\\.\PhysicalDrive3" 0 | RW 1400000 ZERO'
                'stick.vmdk: rewritten because the disk device, a size and the number of extents differ'
                "Started with VMware Workstation ($($script:stick.VMwareDir))"
                'Running in VMware; the launcher watches the VM and points its disk file away from the stick when it ends'
                'The VM has ended, after 0 min'
                'stick.vmdk: pointed away from the stick'
                '----- End: exit code 0 -----'
            )
        }

        It 'changes and starts nothing in a dry run, and logs what it would do' {
            $before = Get-TestTreeHash -Root $script:stick.Root
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun
            $result.ExitCode | Should -Be 0
            $after = Get-TestTreeHash -Root $script:stick.Root
            @($after.Keys | Sort-Object) | Should -BeExactly @($before.Keys | Sort-Object)
            foreach ($path in $before.Keys) { $after[$path] | Should -BeExactly $before[$path] }
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
            Get-TestLog -Path $script:stick.Log | Should -BeExactly @(
                '----- Start VM (dry run) -----'
                'Launcher version unknown'
                "Stick found: disk 3 (\\.\PhysicalDrive3), drive $($script:stick.Letter):, ID 5CA1AB1E"
                'Using VMware'
                'VM size OK: 7 CPUs, 16384 MB'
                'stick.vmdk -> RW 2500000 FLAT "\\.\PhysicalDrive3" 0 | RW 1400000 ZERO'
                'stick.vmdk: rewritten because the disk device, a size and the number of extents differ'
                "DRY RUN - would start $($script:stick.Vmx) with VMware Workstation ($($script:stick.VMwareDir))"
                '----- End (dry run): exit code 0 -----'
            )
        }

        # A start path that compared the descriptor another way would rewrite it, and replace the
        # copy of the version before it, at every VMware start.
        It 'leaves a descriptor that points at the stick and ends a line with <Case> alone, byte for byte, through a whole start' -ForEach @(
            @{ Case = "VMware's blank on the extent line"; ExtentEnd = ' '; CreateTypeEnd = '' }
            @{ Case = 'a tab on the createType line'; ExtentEnd = ''; CreateTypeEnd = "`t" }
        ) {
            # Without the blank the file is left alone too, so the fixture points at the stick.
            foreach ($text in (Get-TestStickDescriptorText), (Get-TestStickDescriptorText -ExtentEnd $ExtentEnd -CreateTypeEnd $CreateTypeEnd)) {
                Write-TestFile -Path $script:stick.VMwareDisk -Text $text
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
                $result.ExitCode | Should -Be 0
                # The arm left the file alone; the disarm after the VM ended changed only the
                # device name, so the blank or the tab stays.
                [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeExactly $text.Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed')
                @(Get-TestLog -Path $script:stick.Log | Select-Object -Last 8) | Should -Contain 'stick.vmdk already points at the stick'
                Get-TestLog -Path $script:stick.Log | Where-Object { $_ -like 'stick.vmdk*rewritten*' -or $_ -like 'stick.vmdk ->*' } | Should -BeNullOrEmpty
            }
        }

        It 'creates no missing descriptor in a dry run' {
            Remove-Item -LiteralPath $script:stick.VMwareDisk
            $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun
            $script:stick.VMwareDisk | Should -Not -Exist
            Get-TestLog -Path $script:stick.Log | Should -Contain 'Creating stick.vmdk -> RW 2500000 FLAT "\\.\PhysicalDrive3" 0 | RW 1400000 ZERO'
        }

        It 'gives the one layout whatever ProtectBootArea says, and notes that the setting is no longer used (<Value>)' -ForEach @(
            @{ Value = $true }
            @{ Value = $false }
            # A key that is no longer used stops no start, whatever its type.
            @{ Value = 'off' }
            @{ Value = 0 }
        ) {
            $script:stick = Initialize-TestStick -Name 'vmware-stick' -Change @{ ProtectBootArea = $Value }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            $log = Get-TestLog -Path $script:stick.Log
            @($log | Where-Object { $_ -like 'Note: ProtectBootArea*' }) |
                Should -BeExactly @('Note: ProtectBootArea is no longer used: in VMware and in VirtualBox, the guest can write the stick''s boot area, as before phase 8.')
            $log | Should -Contain 'stick.vmdk -> RW 2500000 FLAT "\\.\PhysicalDrive3" 0 | RW 1400000 ZERO'
            @($log | Where-Object { $_ -like 'Note: HideDataPartition*' }) | Should -BeNullOrEmpty
        }

        It 'notes nothing about the boot area when the settings do not name ProtectBootArea' {
            $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            @(Get-TestLog -Path $script:stick.Log | Where-Object { $_ -like '*ProtectBootArea*' -or $_ -like '*boot area*' }) | Should -BeNullOrEmpty
        }

        It 'starts, a dry run too, whatever partitions Windows lists, since the layout no longer depends on where they start' {
            Mock -ModuleName PortableVM Invoke-PvmGetDiskPartition { Get-TestPartition -Change @{ Offset = [uint64]0; Size = [uint64]1000 * 512 }; Get-TestPartition } -ParameterFilter { $Number -eq 3 }
            foreach ($dryRun in $true, $false) {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$dryRun
                $result.ExitCode | Should -Be 0 -Because $result.Message
            }
            [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeExactly (Get-TestStickDescriptorText).Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed')
        }

        It 'starts in full screen when VMwareView is FullScreen' {
            $script:stick = Initialize-TestStick -Name 'vmware-stick' -Change @{ VMwareView = 'FullScreen' }
            $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter {
                ($ArgumentList -ccontains '-X') -and -not ($ArgumentList -ccontains '-x')
            }
        }

        It 'creates a missing descriptor' {
            Remove-Item -LiteralPath $script:stick.VMwareDisk
            $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeLike '*ddb.adapterType = "lsilogic"*'
            Get-TestLog -Path $script:stick.Log | Should -Contain 'Creating stick.vmdk -> RW 2500000 FLAT "\\.\PhysicalDrive3" 0 | RW 1400000 ZERO'
        }

        It 'stops, rather than create a descriptor, when a rewrite of it was cut off, and starts nothing' {
            Rename-Item -LiteralPath $script:stick.VMwareDisk -NewName 'stick.vmdk.pvm-old'
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly "A write of $($script:stick.VMwareDisk) did not finish. To set it right, rename stick.vmdk.pvm-old back to stick.vmdk. Nothing was started."
            $script:stick.VMwareDisk | Should -Not -Exist
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'stops without guessing, a dry run too, when <Case>' -Tag 'WindowsOnly' -ForEach @(
            @{ Case = 'the version before beside a copy cannot be read'; Held = 'old'
                Message = 'A write of <copy> did not finish, and Test VM.vbox.previous.launcher-backup.pvm-old beside it cannot be read. Close the program that holds it, then start again. Nothing was started.'
            }
            @{ Case = 'the file of a copy with its version before beside it cannot be read'; Held = 'file'
                Message = ('A write of <copy> did not finish, and the launcher cannot read <vbox> to tell which version of the copy to keep. Make <vbox> readable again, ' +
                    'for example by closing the program that holds it, then start again. Nothing was started.')
            }
        ) {
            $copy = Join-Path $script:stick.Backups 'VirtualBox\Test VM\Test VM.vbox.previous.launcher-backup'
            Write-TestFile -Path $copy -Text '<VirtualBox old="1"/>'
            [IO.File]::Copy($script:stick.Vbox, "$copy.pvm-old")
            $target = if ($Held -eq 'old') { "$copy.pvm-old" } else { $script:stick.Vbox }
            $handle = [IO.File]::Open($target, 'Open', 'Read', 'None')
            try {
                foreach ($dryRun in $false, $true) {
                    $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$dryRun
                    $result.ExitCode | Should -Be 1
                    $result.Message | Should -BeExactly $Message.Replace('<copy>', $copy).Replace('<vbox>', $script:stick.Vbox)
                }
            } finally {
                $handle.Dispose()
            }
        }

        It 'asks, a dry run too, for the file of a copy with its version before beside it to be put back when <Case>' -ForEach @(
            @{ Case = 'it is missing'; Folder = $false
                Message = ('A write of <copy> did not finish, and <file>, which it is a copy of, is missing, so the launcher cannot tell which version of the copy to keep. ' +
                    'Put <file> back, for example from its copies below LauncherData\backups, then start again. Nothing was started.')
            }
            @{ Case = 'a folder has its name'; Folder = $true
                Message = ('A write of <copy> did not finish, and a folder has the name of <file>, which it is a copy of, so the launcher cannot tell which version of the copy ' +
                    'to keep. Move that folder away and put <file> back, then start again. Nothing was started.')
            }
        ) {
            $copy = Join-Path $script:stick.Backups 'VMware\stick.vmdk.previous.orig'
            Write-TestFile -Path $copy -Text 'RW 1 FLAT "\\.\PortableVM-disarmed" 0'
            Write-TestFile -Path "$copy.pvm-old" -Text 'RW 2 FLAT "\\.\PortableVM-disarmed" 0'
            Remove-Item -LiteralPath $script:stick.VMwareDisk
            if ($Folder) { $null = New-Item -ItemType Directory -Path $script:stick.VMwareDisk }
            foreach ($dryRun in $false, $true) {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$dryRun
                $result.ExitCode | Should -Be 1
                $result.Message | Should -BeExactly $Message.Replace('<copy>', $copy).Replace('<file>', $script:stick.VMwareDisk)
            }
        }

        It 'names, a dry run too, the step for a copy whose step needs no look at its missing file' {
            $copy = Join-Path $script:stick.Backups 'VMware\stick.vmdk.previous.orig'
            Write-TestFile -Path "$copy.pvm-old" -Text 'RW 2 FLAT "\\.\PortableVM-disarmed" 0'
            Remove-Item -LiteralPath $script:stick.VMwareDisk
            $expected = "A write of $copy did not finish. To set it right, rename stick.vmdk.previous.orig.pvm-old back to stick.vmdk.previous.orig. Nothing was started."
            foreach ($dryRun in $false, $true) {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$dryRun
                $result.ExitCode | Should -Be 1
                $result.Message | Should -BeExactly $expected
            }
        }

        It 'keeps, a dry run too, the descriptor''s copy put back whose swap stopped between its renames, comparing the disarmed descriptor' {
            $copy = Join-Path $script:stick.Backups 'VMware\stick.vmdk.previous.orig'
            Write-TestFile -Path "$copy.pvm-old" -Text (Get-TestDescriptorText).Replace('\\.\PhysicalDrive1', '\\.\PortableVM-disarmed')
            Write-TestFile -Path "$copy.pvm-tmp" -Text (Get-TestDescriptorText).Replace('\\.\PhysicalDrive1', '\\.\PortableVM-disarmed').Replace('3900000', '3800000')
            $expected = ("A write of $copy did not finish. To set it right, rename stick.vmdk.previous.orig.pvm-tmp to stick.vmdk.previous.orig and remove " +
                'stick.vmdk.previous.orig.pvm-old, which holds a copy of the file as it is now. Nothing was started.')
            foreach ($dryRun in $false, $true) {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$dryRun
                $result.ExitCode | Should -Be 1
                $result.Message | Should -BeExactly $expected
            }
        }

        It 'names the step, in a start and a dry run, when a write of the .vbox did not finish and left it missing, and starts nothing' {
            Rename-Item -LiteralPath $script:stick.Vbox -NewName 'Test VM.vbox.pvm-old'
            [IO.File]::WriteAllText("$($script:stick.Vbox).pvm-tmp", '<VirtualBox/>')
            $message = "A write of $($script:stick.Vbox) did not finish. To set it right, rename Test VM.vbox.pvm-old back to Test VM.vbox and remove Test VM.vbox.pvm-tmp. Nothing was started."
            foreach ($dryRun in $false, $true) {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$dryRun
                $result.ExitCode | Should -Be 1
                $result.Message | Should -BeExactly $message
            }
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'stops, a dry run too, at a write that did not finish of <Case>, although a VMware start does not change it' -ForEach @(
            @{ Case = 'the .vbox, which it left unreadable'; Setup = {
                    Copy-Item -LiteralPath $script:stick.Vbox -Destination "$($script:stick.Vbox).pvm-old"
                    [IO.File]::WriteAllBytes($script:stick.Vbox, (New-Object byte[] 64))
                }
                Step = '<vbox> did not finish. To set it right, remove Test VM.vbox, then rename Test VM.vbox.pvm-old back to Test VM.vbox, which holds the version before the write.'
            }
            @{ Case = 'VirtualBox.xml'; Setup = {
                    Rename-Item -LiteralPath $script:stick.VirtualBoxXml -NewName 'VirtualBox.xml.pvm-old'
                    [IO.File]::WriteAllText("$($script:stick.VirtualBoxXml).pvm-tmp", '<VirtualBox/>')
                }
                Step = '<xml> did not finish. To set it right, rename VirtualBox.xml.pvm-old back to VirtualBox.xml and remove VirtualBox.xml.pvm-tmp.'
            }
            @{ Case = 'a copy below LauncherData\backups'; Setup = {
                    Write-TestFile -Path (Join-Path $script:stick.Backups 'VirtualBox\Test VM\stick.vmdk.previous.orig.pvm-tmp') -Text 'x'
                }
                Step = '<copy> did not finish. To set it right, remove stick.vmdk.previous.orig.pvm-tmp, which may be incomplete.'
            }
            @{ Case = 'a first copy below LauncherData\backups'; Setup = {
                    Write-TestFile -Path (Join-Path $script:stick.Backups 'VirtualBox\VirtualBox.xml.launcher-backup') -Text '<VirtualBox/>'
                    Write-TestFile -Path (Join-Path $script:stick.Backups 'VirtualBox\VirtualBox.xml.launcher-backup.pvm-old') -Text '<VirtualBox old="1"/>'
                }
                Step = '<first> did not finish. To set it right, remove VirtualBox.xml.launcher-backup, then rename VirtualBox.xml.launcher-backup.pvm-old back to VirtualBox.xml.launcher-backup, which holds the version before the write.'
            }
        ) {
            & $Setup
            $copy = Join-Path $script:stick.Backups 'VirtualBox\Test VM\stick.vmdk.previous.orig'
            $first = Join-Path $script:stick.Backups 'VirtualBox\VirtualBox.xml.launcher-backup'
            $stop = 'A write of ' + $Step.Replace('<vbox>', $script:stick.Vbox).Replace('<xml>', $script:stick.VirtualBoxXml).Replace('<copy>', $copy).Replace('<first>', $first)
            $expected = $stop + ' Nothing was started.'
            foreach ($dryRun in $false, $true) {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$dryRun
                $result.ExitCode | Should -Be 1
                $result.Message | Should -BeExactly $expected
            }
            Get-TestLog -Path $script:stick.Log | Should -Contain "DRY RUN - a real start would ask whether to set it right: $stop"
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'keeps the first version of the descriptor and the version before the latest rewrite below LauncherData\backups' {
            $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $folder = Join-Path $script:stick.Backups 'VMware'
            @(Get-ChildItem -LiteralPath $folder -Name | Sort-Object) | Should -BeExactly @('stick.vmdk.orig', 'stick.vmdk.previous.orig')
            [IO.File]::ReadAllText((Join-Path $folder 'stick.vmdk.previous.orig')) | Should -BeLike '*"\\.\PortableVM-disarmed"*'
            @(Get-ChildItem -LiteralPath (Split-Path $script:stick.VMwareDisk) -Name -Filter '*.pvm-*') | Should -BeNullOrEmpty
        }

        It 'reports a VM that already runs in VMware' {
            $script:testProcesses = @([pscustomobject]@{ Name = 'vmware-vmx.exe'; CommandLine = "vmware-vmx.exe `"$($script:stick.Vmx)`"" })
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0
            $result.Message | Should -BeExactly 'The VM is already running.'
            $result.Icon | Should -BeExactly 'Information'
            (Get-TestLog -Path $script:stick.Log)[-2] | Should -BeExactly 'Already running in VMware.'
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'stops while a VirtualBox VM runs that may be this one: <Case>' -ForEach @(
            @{ Case = 'VirtualBoxVM.exe without a readable command line'; Process = @{ Name = 'VirtualBoxVM.exe'; CommandLine = $null } }
            @{ Case = 'VBoxHeadless.exe naming the UUID'; Process = @{ Name = 'VBoxHeadless.exe'; CommandLine = 'VBoxHeadless.exe --startvm 5ca1ab1e-0000-4000-8000-000000000001' } }
        ) {
            $script:testProcesses = @([pscustomobject]$Process)
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly 'A VirtualBox VM is running, possibly this one. Close it before starting the VM in VMware - the stick must never be used by two VMs at once.'
            $result.Icon | Should -BeExactly 'Error'
        }

        It 'starts while a VirtualBox VM runs another VM' {
            $script:testProcesses = @([pscustomobject]@{ Name = 'VBoxHeadless.exe'; CommandLine = 'VBoxHeadless.exe --startvm 5ca1ab1e-0000-4000-8000-000000000009' })
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).ExitCode | Should -Be 0
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 1 -Exactly
        }

        It 'stops while VirtualBox holds a saved state, but a dry run carries on' {
            [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('OSType="Debian_64"', 'OSType="Debian_64" stateFile="Snapshots\x.sav"'))
            $message = 'The VM has a saved state in VirtualBox. Resume it in VirtualBox (on a PC with VirtualBox) and shut the guest down normally before starting it in VMware - otherwise the guest''s disk can get corrupted.'
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly $message
            Get-TestLog -Path $script:stick.Log | Should -Contain 'Saved state found: saved in VirtualBox'
            (Get-TestLog -Path $script:stick.Log)[-2] | Should -BeExactly "STOPPED: $message"

            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly $message
            Get-TestLog -Path $script:stick.Log | Should -Contain "DRY RUN - a real start would stop here: $message"
        }
    }

    Context 'in VirtualBox' {
        BeforeEach {
            $script:stick = Initialize-TestStick -Name 'virtualbox-stick'
            Set-TestPc -Stick $script:stick -Installed 'VirtualBox'
        }
        AfterEach { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force }

        It 'names the step, in a start and a dry run, when a write of the .vbox did not finish and left it missing, and starts nothing' {
            Rename-Item -LiteralPath $script:stick.Vbox -NewName 'Test VM.vbox.pvm-old'
            [IO.File]::WriteAllText("$($script:stick.Vbox).pvm-tmp", '<VirtualBox/>')
            $message = "A write of $($script:stick.Vbox) did not finish. To set it right, rename Test VM.vbox.pvm-old back to Test VM.vbox and remove Test VM.vbox.pvm-tmp. Nothing was started."
            foreach ($dryRun in $false, $true) {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$dryRun
                $result.ExitCode | Should -Be 1
                $result.Message | Should -BeExactly $message
            }
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
        }

        It 'stops at a write of the VMware descriptor that did not finish, although a VirtualBox start does not change it' {
            [IO.File]::WriteAllText("$($script:stick.VMwareDisk).pvm-tmp", 'x')
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly "A write of $($script:stick.VMwareDisk) did not finish. To set it right, remove stick.vmdk.pvm-tmp; stick.vmdk itself is whole. Nothing was started."
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
        }

        It 'starts nothing when the old version of a rewritten file cannot be removed, and names the step that puts it back' {
            # The disk file is disarmed, as at rest, so the stop has nothing to say about it.
            Write-TestFile -Path $script:stick.VirtualBoxDisk -Text (Get-TestStickDescriptorText -Newline "`n").Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed')
            Mock -ModuleName PortableVM Remove-PvmWriteCopy { [IO.File]::Delete($Path) }
            Mock -ModuleName PortableVM Remove-PvmWriteCopy { throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020) } -ParameterFilter { (Split-Path $Path -Leaf) -eq 'Test VM.vbox.pvm-old' }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly ("A write of $($script:stick.Vbox) did not finish. To set it right, remove Test VM.vbox, then rename Test VM.vbox.pvm-old back to Test VM.vbox, " +
                'which holds the version before the write. Nothing was started.')
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
        }

        It 'gives the drive-letter rule the paths to the VM''s own files, which a stick folder at a drive root needs' {
            Mock -ModuleName PortableVM Get-PvmDriveLetterChange { $null }
            $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            Should -Invoke -CommandName Get-PvmDriveLetterChange -ModuleName PortableVM -Times 2 -Exactly -ParameterFilter {
                ($Known -join '|') -ceq "$($script:stick.Vbox)|$($script:stick.VirtualBoxDisk)"
            }
        }

        It 'leaves the .vbox as it was when VirtualBox.xml is read-only' -Tag 'WindowsOnly' {
            $vbox = [IO.File]::ReadAllText($script:stick.Vbox)
            [IO.File]::SetAttributes($script:stick.VirtualBoxXml, 'ReadOnly')
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly "$($script:stick.VirtualBoxXml) is read-only, so the launcher does not rewrite it. Clear that attribute, then start again. Nothing was started."
            [IO.File]::ReadAllText($script:stick.Vbox) | Should -BeExactly $vbox
        }

        It 'checks every file before it changes the first one, so a refused descriptor leaves the others as they were' {
            Write-TestFile -Path $script:stick.VirtualBoxDisk -Text "createType=`"monolithicSparse`"`r`nRW 17 SPARSE `"disk.vmdk`"`r`n"
            $before = Get-TestTreeHash -Root $script:stick.Root
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike "Unexpected content in $($script:stick.VirtualBoxDisk) - line 2 has a SPARSE extent*"
            $after = Get-TestTreeHash -Root $script:stick.Root
            @($before.Keys | Where-Object { $after[$_] -ne $before[$_] }) | Should -BeNullOrEmpty
            @($after.Keys).Count | Should -Be @($before.Keys).Count
            $log = Get-TestLog -Path $script:stick.Log
            $log | Should -Contain ('Test VM.vbox: paths moved to drive ' + $script:stick.Letter + ':')
        }

        It 'fixes the drive letter, points the descriptor at the stick, starts the VM and logs each step' {
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0
            # The .vbox names the stick by its Windows path, which off Windows is made up.
            $below = $script:stick.WindowsPath.Substring(2)
            [IO.File]::ReadAllText($script:stick.Vbox) | Should -BeLike "*location=`"$($script:stick.Letter):$below\VirtualBox\Test VM\stick.vmdk`"*"
            [IO.File]::ReadAllText($script:stick.VirtualBoxXml) | Should -BeLike "*src=`"$($script:stick.Letter):$($below.Replace('\', '/'))/VirtualBox/Test VM/Test VM.vbox`"*"
            Join-Path $script:stick.Backups 'VirtualBox\Test VM\Test VM.vbox.launcher-backup' | Should -Exist
            Join-Path $script:stick.Backups 'VirtualBox\VirtualBox.xml.launcher-backup' | Should -Exist
            Join-Path $script:stick.Backups 'VirtualBox\Test VM\stick.vmdk.orig' | Should -Exist
            "$($script:stick.Vbox).launcher-backup" | Should -Not -Exist
            "$($script:stick.VirtualBoxXml).launcher-backup" | Should -Not -Exist
            [IO.File]::ReadAllText($script:stick.VirtualBoxDisk) | Should -BeExactly (Get-TestStickDescriptorText -Newline "`n").Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed')
            Should -Invoke -CommandName Invoke-PvmGetProcess -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { ($Name -join ',') -ceq $script:vmwareNames }
            Should -Invoke -CommandName Invoke-PvmGetProcess -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { ($Name -join ',') -ceq $script:virtualBoxOpenNames }
            Should -Invoke -CommandName Invoke-PvmSetEnvironment -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter {
                $Name -eq 'VBOX_USER_HOME' -and $Value -eq (Join-Path $script:stick.Root 'VirtualBox')
            }
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { ($ArgumentList -join ' ') -eq "startvm $script:uuid --type gui" }
            Get-TestLog -Path $script:stick.Log | Should -BeExactly @(
                '----- Start VM -----'
                'Launcher version unknown'
                "Stick found: disk 3 (\\.\PhysicalDrive3), drive $($script:stick.Letter):, ID 5CA1AB1E"
                'Using VirtualBox'
                "Test VM.vbox: paths moved to drive $($script:stick.Letter):"
                'VM size OK: 7 CPUs, 16384 MB'
                "VirtualBox.xml: paths moved to drive $($script:stick.Letter):"
                'stick.vmdk -> RW 2500000 FLAT "\\.\PhysicalDrive3" 0 | RW 1400000 ZERO'
                'stick.vmdk: rewritten because the disk device, a size and the number of extents differ'
                'VirtualBox VM state: "poweroff"'
                'Started with VirtualBox 7.1.4r165100'
                'Running in VirtualBox; the launcher watches the VM and points its disk file away from the stick when it ends'
                'The VM has ended, after 0 min'
                'stick.vmdk: pointed away from the stick'
                '----- End: exit code 0 -----'
            )
        }

        It 'gives VirtualBox the layout VMware gets whatever HideDataPartition says, and notes that the setting is no longer used (<Value>)' -ForEach @(
            @{ Value = $true }
            @{ Value = $false }
        ) {
            $script:stick = Initialize-TestStick -Name 'virtualbox-stick' -Change @{ HideDataPartition = $Value }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            [IO.File]::ReadAllText($script:stick.VirtualBoxDisk) | Should -BeExactly (Get-TestStickDescriptorText -Newline "`n").Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed')
            @(Get-TestLog -Path $script:stick.Log | Where-Object { $_ -like 'Note: HideDataPartition*' }) |
                Should -BeExactly @('Note: HideDataPartition is no longer used: in VMware and in VirtualBox, the guest sees the Data partition as zeros.')
        }

        It 'gives VirtualBox the one layout whatever ProtectBootArea says, and notes that the setting is no longer used (<Value>)' -ForEach @(
            @{ Value = $true }
            @{ Value = $false }
        ) {
            $script:stick = Initialize-TestStick -Name 'virtualbox-stick' -Change @{ ProtectBootArea = $Value }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            [IO.File]::ReadAllText($script:stick.VirtualBoxDisk) | Should -BeExactly (Get-TestStickDescriptorText -Newline "`n").Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed')
            @(Get-TestLog -Path $script:stick.Log | Where-Object { $_ -like 'Note: ProtectBootArea*' }) |
                Should -BeExactly @('Note: ProtectBootArea is no longer used: in VMware and in VirtualBox, the guest can write the stick''s boot area, as before phase 8.')
        }

        It 'changes and starts nothing in a dry run, and asks VBoxManage for its version only' {
            $before = Get-TestTreeHash -Root $script:stick.Root
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun
            $result.ExitCode | Should -Be 0
            $after = Get-TestTreeHash -Root $script:stick.Root
            @($after.Keys | Sort-Object) | Should -BeExactly @($before.Keys | Sort-Object)
            foreach ($path in $before.Keys) { $after[$path] | Should -BeExactly $before[$path] }
            # The version stop (a main version that differs from the other system's) needs it.
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 1 -Exactly
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $ArgumentList[0] -eq '--version' }
            Get-TestLog -Path $script:stick.Log | Should -BeExactly @(
                '----- Start VM (dry run) -----'
                'Launcher version unknown'
                "Stick found: disk 3 (\\.\PhysicalDrive3), drive $($script:stick.Letter):, ID 5CA1AB1E"
                'Using VirtualBox'
                "Test VM.vbox: paths moved to drive $($script:stick.Letter):"
                'VM size OK: 7 CPUs, 16384 MB'
                "VirtualBox.xml: paths moved to drive $($script:stick.Letter):"
                'stick.vmdk -> RW 2500000 FLAT "\\.\PhysicalDrive3" 0 | RW 1400000 ZERO'
                'stick.vmdk: rewritten because the disk device, a size and the number of extents differ'
                "DRY RUN - would start VM {$script:uuid} with VirtualBox ($($script:stick.VirtualBoxDir))"
                '----- End (dry run): exit code 0 -----'
            )
        }

        It 'reports a VM that already runs while VirtualBox is open' {
            $script:testProcesses = @([pscustomobject]@{ Name = 'VirtualBox.exe'; CommandLine = $null })
            Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = 0; Output = 'VMState="running"' } } -ParameterFilter { $ArgumentList[0] -eq 'showvminfo' }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.Message | Should -BeExactly 'The VM is already running.'
            (Get-TestLog -Path $script:stick.Log)[-2] | Should -BeExactly 'Already running in VirtualBox.'
        }

        It 'stops while VirtualBox is open with another VM, but a dry run carries on' {
            $script:testProcesses = @([pscustomobject]@{ Name = 'VirtualBox.exe'; CommandLine = $null })
            $message = 'VirtualBox is already open on this PC. Close all VirtualBox windows, then start the VM again.'
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -BeExactly $message
            $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun
            Get-TestLog -Path $script:stick.Log | Should -Contain "DRY RUN - a real start would stop here: $message"
        }

        It 'stops while VBoxSVC still runs after the wait' {
            Mock -ModuleName PortableVM Wait-PvmProcessExit {}
            Mock -ModuleName PortableVM Invoke-PvmTestProcess { $true } -ParameterFilter { $Name -eq 'VBoxSVC' }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.Message | Should -BeExactly "VirtualBox's background service (VBoxSVC) is still running in this Windows session. Close every VirtualBox window, wait until it has ended, which can take a few minutes, then start the VM again."
            Should -Invoke -CommandName Wait-PvmProcessExit -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $Name -eq 'VBoxSVC' -and $TimeoutSeconds -eq 30 }
        }

        It 'waits for VBoxSVC in a dry run as in a real start, and logs the wait' {
            Mock -ModuleName PortableVM Wait-PvmProcessExit { $script:waits++ }
            Mock -ModuleName PortableVM Invoke-PvmTestProcess { $true } -ParameterFilter { $Name -eq 'VBoxSVC' }
            foreach ($dry in $false, $true) {
                $script:waits = 0
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$dry
                $result.ExitCode | Should -Be 1
                $result.Message | Should -BeExactly "VirtualBox's background service (VBoxSVC) is still running in this Windows session. Close every VirtualBox window, wait until it has ended, which can take a few minutes, then start the VM again."
                $script:waits | Should -Be 1
            }
            @(Get-TestLog -Path $script:stick.Log | Where-Object { $_ -ceq "Waiting up to 30 s for VirtualBox's background service (VBoxSVC) to end" }).Count | Should -Be 2
        }

        It 'does not wait for VBoxSVC in a dry run that found a stop before the wait' {
            $script:testProcesses = @([pscustomobject]@{ Name = 'VirtualBox.exe'; CommandLine = $null })
            Mock -ModuleName PortableVM Wait-PvmProcessExit { $script:waits++ }
            Mock -ModuleName PortableVM Invoke-PvmTestProcess { $true } -ParameterFilter { $Name -eq 'VBoxSVC' }
            $script:waits = 0
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly 'VirtualBox is already open on this PC. Close all VirtualBox windows, then start the VM again.'
            $script:waits | Should -Be 0
        }

        It 'stops when <Case>' -ForEach @(
            @{ Case = 'VirtualBox lists the VM as inaccessible'; Native = @{ list = @{ ExitCode = 0; Output = '"<inaccessible>" {5ca1ab1e-0000-4000-8000-000000000001}' } }
                Message = "VirtualBox lists the VM as inaccessible, so it cannot read the VM's .vbox file. Open VirtualBox to see why, then start the VM again."
            }
            @{ Case = 'VirtualBox cannot list its VMs'; Native = @{ list = @{ ExitCode = 1; Output = 'VBoxManage: error: x' } }
                Message = "VirtualBox could not list its VMs:`n`nVBoxManage: error: x"
            }
            @{ Case = 'VirtualBox cannot tell the VM''s state'; Native = @{ showvminfo = @{ ExitCode = 1; Output = 'VBoxManage: error: y' } }
                Message = "VirtualBox could not tell the VM's state:`n`nVBoxManage: error: y"
            }
            @{ Case = 'VirtualBox is still busy with the VM'; Native = @{ showvminfo = @{ ExitCode = 0; Output = 'VMState="saving"' } }
                Message = 'VirtualBox is still busy with the VM (saving). Wait until it is done, then start the VM again.'
            }
            @{ Case = 'VirtualBox reports the VM as stuck'; Native = @{ showvminfo = @{ ExitCode = 0; Output = 'VMState="stuck"' } }
                Message = 'VirtualBox reports the VM as stuck (stuck). Power it off in VirtualBox, then start the VM again.'
            }
            @{ Case = 'VirtualBox reports a state the launcher does not know'; Native = @{ showvminfo = @{ ExitCode = 0; Output = 'VMState="weird"' } }
                Message = 'VirtualBox reports a state of the VM that the launcher does not know (weird). Close VirtualBox, then start the VM again.'
            }
        ) {
            foreach ($command in $Native.Keys) {
                $script:testNative = [pscustomobject]$Native[$command]
                Mock -ModuleName PortableVM Invoke-PvmNative { $script:testNative } -ParameterFilter ([scriptblock]::Create("`$ArgumentList[0] -eq '$command'"))
            }
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -BeExactly $Message
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
        }

        It 'says VirtualBox is busy, not open, when VirtualBox is open and busy with the VM' {
            $script:testProcesses = @([pscustomobject]@{ Name = 'VirtualBox.exe'; CommandLine = $null })
            Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = 0; Output = 'VMState="stopping"' } } -ParameterFilter { $ArgumentList[0] -eq 'showvminfo' }
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -BeExactly 'VirtualBox is still busy with the VM (stopping). Wait until it is done, then start the VM again.'
        }

        It 'runs no VBoxManage that is not signed by its maker, also in a dry run' {
            $script:testProcesses = @([pscustomobject]@{ Name = 'VirtualBox.exe'; CommandLine = $null })
            Mock -ModuleName PortableVM Invoke-PvmGetSignature { [pscustomobject]@{ Status = 'Valid'; Signer = 'Someone Else' } } -ParameterFilter { $Path -like '*VBoxManage.exe' }
            $message = "VirtualBox's VBoxManage.exe is not signed by its maker: it is signed by Someone Else. The launcher would run it with administrator rights, so it starts nothing. Reinstall VirtualBox from its maker, then start the VM again."
            foreach ($dry in $false, $true) {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$dry
                $result.Message | Should -BeExactly $message
            }
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'stops when the VM list lacks the VM' {
            Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = 0; Output = '"Other" {5ca1ab1e-0000-4000-8000-000000000009}' } } -ParameterFilter { $ArgumentList[0] -eq 'list' }
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message |
                Should -BeExactly "VirtualBox did not find the VM in the stick's VM list:`n`n`"Other`" {5ca1ab1e-0000-4000-8000-000000000009}"
        }

        It 'watches a VM that runs by the time VBoxManage asks, without the window note, since it runs from the armed file' {
            Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = 0; Output = 'VMState="paused"' } } -ParameterFilter { $ArgumentList[0] -eq 'showvminfo' }
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -BeNullOrEmpty
            $log = @(Get-TestLog -Path $script:stick.Log)
            $state = [array]::IndexOf($log, 'VirtualBox VM state: "paused"')
            $state | Should -BeGreaterThan -1
            $log[$state + 1] | Should -BeExactly 'Already running in VirtualBox.'
            $log | Should -Contain 'stick.vmdk: pointed away from the stick'
        }

        It 'stops with VBoxManage''s output when the start fails' {
            Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = 1; Output = 'error: the raw disk is locked' } } -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly "VirtualBox could not start the VM:`n`nerror: the raw disk is locked"
        }

        It 'stops while the VM runs in VMware' {
            $script:testProcesses = @([pscustomobject]@{ Name = 'vmware-vmx.exe'; CommandLine = $null })
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -BeExactly 'The VM is running in VMware. Close it before starting it in VirtualBox.'
        }

        It 'stops while the VM is suspended in VMware, but a dry run carries on' {
            Add-Content -LiteralPath $script:stick.Vmx -Value 'checkpoint.vmState = "Test VM.vmss"'
            $message = 'The VM is suspended in VMware. Resume it in VMware (on a PC with VMware Workstation) and shut the guest down normally before starting it in VirtualBox - otherwise the guest''s disk can get corrupted.'
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly $message
            (Get-TestLog -Path $script:stick.Log)[-2] | Should -BeExactly "STOPPED: $message"
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly

            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly $message
            Get-TestLog -Path $script:stick.Log | Should -Contain "DRY RUN - a real start would stop here: $message"
        }
    }

    Context 'that chooses between the two' {
        BeforeEach {
            $script:stick = Initialize-TestStick -Name 'both-stick'
            Set-TestPc -Stick $script:stick -Installed 'VMware', 'VirtualBox'
        }
        AfterEach { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force }

        It 'stops at saved states in both programs, says which one is newer and discards neither: <Case>' -ForEach @(
            @{ Case = 'the VMware one is newer'; VMwareDay = 20; VirtualBoxDay = 10; Newer = 'The one in VMware is newer.' }
            @{ Case = 'the VirtualBox one is newer'; VMwareDay = 10; VirtualBoxDay = 20; Newer = 'The one in VirtualBox is newer.' }
            @{ Case = 'neither file is there'; VMwareDay = 0; VirtualBoxDay = 0; Newer = 'The launcher cannot tell which one is newer.' }
        ) {
            Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Add 'checkpoint.vmState = "Test VM.vmss"')
            [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('OSType="Debian_64"', 'OSType="Debian_64" stateFile="Snapshots\x.sav"'))
            $vmss = Join-Path (Split-Path $script:stick.Vmx) 'Test VM.vmss'
            $sav = Join-Path (Split-Path $script:stick.Vbox) 'Snapshots\x.sav'
            if ($VMwareDay) {
                Write-TestFile -Path $vmss -Text 'state'
                [IO.File]::SetLastWriteTimeUtc($vmss, [datetime]::new(2026, 11, $VMwareDay, 0, 0, 0, [DateTimeKind]::Utc))
                Write-TestFile -Path $sav -Text 'state'
                [IO.File]::SetLastWriteTimeUtc($sav, [datetime]::new(2026, 11, $VirtualBoxDay, 0, 0, 0, [DateTimeKind]::Utc))
            }
            $before = Get-TestTreeHash -Root $script:stick.Root
            $message = "The VM has a saved state in VMware and one in VirtualBox, and only one of them can match the guest's disk; resuming the other can corrupt it. $Newer Discard the saved state you do not want in the program that holds it (in VirtualBox: Discard Saved State), then start the VM again. The launcher discards neither. Nothing was started."
            foreach ($dry in $false, $true) {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$dry -AskResume { throw 'Nothing must be asked.' }
                $result.ExitCode | Should -Be 1
                # The whole message, since the comparison shows only a few characters around the first difference.
                $result.Message | Should -BeExactly $message -Because "the message was: $($result.Message)"
            }
            $after = Get-TestTreeHash -Root $script:stick.Root
            @($before.Keys | Where-Object { $after[$_] -ne $before[$_] }) | Should -BeNullOrEmpty
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
            Get-TestLog -Path $script:stick.Log | Should -Not -Contain 'Using VMware'
        }

        It 'starts no vmware.exe that is not signed by its maker' {
            Mock -ModuleName PortableVM Invoke-PvmGetSignature { [pscustomobject]@{ Status = 'NotSigned'; Signer = '' } } -ParameterFilter { $Path -like '*vmware.exe' }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.Message | Should -BeExactly "VMware Workstation's vmware.exe is not signed by its maker: Windows reports its signature as NotSigned. The launcher would run it with administrator rights, so it starts nothing. Reinstall VMware Workstation from its maker, then start the VM again."
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'names VirtualBox as missing when the setting names it and only VMware is installed' {
            $script:stick = Initialize-TestStick -Name 'both-stick' -Change @{ Hypervisor = 'VirtualBox' }
            $script:testInstalled = @('VMware')
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message |
                Should -BeExactly "VirtualBox is not installed on this PC, and Hypervisor in settings.psd1 is 'VirtualBox'. Install VirtualBox, or set Hypervisor to 'Auto' to use VMware Workstation."
        }

        It 'resumes a VMware suspend in VMware, after a Yes' {
            Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Add 'checkpoint.vmState = "Test VM.vmss"')
            $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskResume { $true }
            Get-TestLog -Path $script:stick.Log | Should -Contain 'Saved state found: suspended in VMware'
            Get-TestLog -Path $script:stick.Log | Should -Contain 'Using VMware'
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 1 -Exactly
        }

        It 'resumes a VirtualBox save in VirtualBox, after a Yes' {
            [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('OSType="Debian_64"', 'OSType="Debian_64" stateFile="Snapshots\x.sav"'))
            $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskResume { $true }
            Get-TestLog -Path $script:stick.Log | Should -Contain 'Using VirtualBox'
            Get-TestLog -Path $script:stick.Log | Should -Contain 'Resume of the saved state in VirtualBox confirmed.'
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
        }

        It 'stops, rather than use VirtualBox, when the .vmx is missing' {
            Remove-Item -LiteralPath $script:stick.Vmx
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).ExitCode | Should -Be 1
            Get-TestLog -Path $script:stick.Log | Should -Not -Contain 'Using VirtualBox'
        }

        It 'uses VirtualBox when the setting says so' {
            $script:stick = Initialize-TestStick -Name 'both-stick' -Change @{ Hypervisor = 'VirtualBox' }
            $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            Get-TestLog -Path $script:stick.Log | Should -Contain 'Using VirtualBox'
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
        }
    }

    Context 'that cannot begin' {
        BeforeEach {
            $script:stick = Initialize-TestStick -Name 'other-stick'
            Set-TestPc -Stick $script:stick -Installed 'VMware', 'VirtualBox'
        }
        AfterEach { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force }

        It 'stops on another disk and logs why' {
            Mock -ModuleName PortableVM Invoke-PvmGetDisk { Get-TestDisk -Change @{ Signature = [uint32]0x5CA1AB1F } } -ParameterFilter { $Number -eq 3 }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly 'This is not the expected USB stick (disk ID 5CA1AB1F, expected 5CA1AB1E). Nothing was started.'
            (Get-TestLog -Path $script:stick.Log)[-2] | Should -BeExactly "STOPPED: $($result.Message)"
        }

        It 'stops at once on a missing settings file, naming it' {
            Remove-Item -LiteralPath $script:stick.Settings
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly "LauncherData\settings.psd1 is missing. Copy examples\settings.example.psd1 there and fill it in.`n`nNothing was started."
            # The message spans lines, each with its prefix, so the log is compared as text.
            ((Get-TestLog -Path $script:stick.Log) -join "`n").EndsWith("STOPPED: $($result.Message)`n----- End: exit code 1 -----") | Should -BeTrue
            Should -Invoke -CommandName Invoke-PvmGetPartition -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'stops before it reads the PC on settings with problems, naming each bad key and no value' {
            $script:stick = Initialize-TestStick -Name 'other-stick' -Change @{ Hypervisor = 'VBox'; StickSectors = '4000000'; VMwareVmx = '..\Test VM.vmx' }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly ("LauncherData\settings.psd1 has 3 problems:`n" +
                "- Hypervisor: must be 'Auto', 'VMware' or 'VirtualBox'`n" +
                "- StickSectors: must be a whole number above 0`n" +
                "- VMwareVmx: must name a .vmx file below the folder that holds Launcher and LauncherData, without a drive, '.' or '..'`n`nNothing was started.")
            Should -Invoke -CommandName Invoke-PvmGetPartition -ModuleName PortableVM -Times 0 -Exactly
            Should -Invoke -CommandName Invoke-PvmGetProcess -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'stops on schema 1 settings, saying how to fix them' {
            Write-TestFile -Path $script:stick.Settings -Text (ConvertTo-TestSettingsText -Settings (Get-TestSettingTable -Change @{ SchemaVersion = $null }))
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message |
                Should -BeExactly "LauncherData\settings.psd1 has 1 problem:`n- SchemaVersion: missing; add SchemaVersion = 2 (see examples\settings.example.psd1)`n`nNothing was started."
        }

        It 'stops while Launcher holds a settings file, which it no longer reads' {
            Write-TestFile -Path (Join-Path $script:stick.Launcher 'settings.psd1') -Text (ConvertTo-TestSettingsText -Settings (Get-TestSettingTable))
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike 'Launcher\settings.psd1 is there, but the launcher reads its settings from LauncherData\settings.psd1.*'
            Should -Invoke -CommandName Invoke-PvmGetPartition -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'stops without LauncherData, creating and logging nothing, and names the migration when the old settings are there' {
            Remove-Item -LiteralPath $script:stick.Data -Recurse
            $before = @(Get-ChildItem -LiteralPath $script:stick.Root -Recurse -Force | ForEach-Object { $_.FullName })
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Caption | Should -BeExactly 'Portable VM'
            $result.Message | Should -BeLike 'LauncherData, the folder beside Launcher that holds the settings and the log, is missing.*'
            @(Get-ChildItem -LiteralPath $script:stick.Root -Recurse -Force | ForEach-Object { $_.FullName }) | Should -BeExactly $before
            Should -Invoke -CommandName Invoke-PvmGetPartition -ModuleName PortableVM -Times 0 -Exactly
            Should -Invoke -CommandName Invoke-PvmTestAdministrator -ModuleName PortableVM -Times 0 -Exactly
            Should -Invoke -CommandName Invoke-PvmEnterLock -ModuleName PortableVM -Times 0 -Exactly

            Write-TestFile -Path (Join-Path $script:stick.Launcher 'settings.psd1') -Text (ConvertTo-TestSettingsText -Settings (Get-TestSettingTable -Change @{ SchemaVersion = $null }))
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun).Message | Should -BeLike '*tools\Deploy-PortableVM.ps1 -MigrateSettings*'
            $script:stick.Data | Should -Not -Exist
        }

        It 'says so when the launcher''s own folder is gone, as when the stick was pulled' {
            $result = Invoke-PortableVM -LauncherPath (Join-Path $script:stick.Root 'gone\Launcher')
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly 'The launcher''s own folder cannot be found any more, as when the USB stick was removed. Plug the stick in, then start the VM again. Nothing was started.'
            Should -Invoke -CommandName Invoke-PvmTestAdministrator -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'creates the logs folder when it is missing, also in a dry run' {
            $script:stick.Log | Should -Not -Exist
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun).ExitCode | Should -Be 0
            (Get-TestLog -Path $script:stick.Log)[0] | Should -BeExactly '----- Start VM (dry run) -----'
        }

        It 'stops when neither hypervisor is installed' {
            $script:testInstalled = @()
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -BeExactly 'Neither VMware Workstation nor VirtualBox is installed on this PC.'
        }

        It 'stops when the chosen VMware Workstation is not installed' {
            $script:stick = Initialize-TestStick -Name 'other-stick' -Change @{ Hypervisor = 'VMware' }
            $script:testInstalled = @('VirtualBox')
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -BeExactly 'VMware Workstation is not installed on this PC.'
        }

        It 'logs a VMware suspend before the .vbox can fail' {
            # The .vbox is a folder, which cannot be read as a file.
            Remove-Item -LiteralPath $script:stick.Vbox
            $null = New-Item -ItemType Directory -Path $script:stick.Vbox
            Add-Content -LiteralPath $script:stick.Vmx -Value 'checkpoint.vmState = "Test VM.vmss"'
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $log = Get-TestLog -Path $script:stick.Log
            $log[-3] | Should -BeExactly 'Saved state found: suspended in VMware'
            $log[-2] | Should -BeLike 'STOPPED: The launcher cannot tell whether the VM has a saved state in VirtualBox, because the path is a folder, not a file: VirtualBoxVbox in settings.psd1 names *'
        }

        It 'logs the version from VERSION and the note on Memory Integrity' {
            Write-TestFile -Path (Join-Path $script:stick.Launcher 'VERSION') -Text "v0.2.0`n"
            Mock -ModuleName PortableVM Invoke-PvmGetDeviceGuard { [pscustomobject]@{ SecurityServicesRunning = @(1, 2) } }
            $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            Get-TestLog -Path $script:stick.Log | Should -Contain 'Launcher version v0.2.0'
            Get-TestLog -Path $script:stick.Log | Should -Contain 'Note: Memory Integrity is on, so the VM runs on top of Hyper-V (slower than native).'
        }

        It 'starts although VERSION cannot be read' -Tag 'WindowsOnly' {
            $version = Join-Path $script:stick.Launcher 'VERSION'
            Write-TestFile -Path $version -Text "v0.2.0`n"
            $lock = [IO.File]::Open($version, 'Open', 'Read', 'None')
            try { $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher }
            finally { $lock.Dispose() }
            $result.ExitCode | Should -Be 0
            Get-TestLog -Path $script:stick.Log | Should -Contain 'Launcher version unreadable'
        }
    }

    Context 'that guards against a suspend' {
        BeforeEach {
            $script:stick = Initialize-TestStick -Name 'guard-stick'
            Set-TestPc -Stick $script:stick -Installed 'VMware', 'VirtualBox'
            $script:suspended = Get-TestVmxText -Add 'checkpoint.vmState = "Test VM.vmss"'
        }
        AfterEach { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force }

        It 'stops a VMware start without <Key>, naming the line to add, but a dry run carries on' -ForEach @(
            @{ Key = 'suspend.disabled'; Message = 'The VM''s .vmx lacks suspend.disabled = "TRUE", *' }
            @{ Key = 'uuid.action'; Message = 'The VM''s .vmx lacks uuid.action = "keep", *' }
        ) {
            Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without $Key)
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskResume { $true }
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike $Message
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike $Message
            @(Get-TestLog -Path $script:stick.Log | Where-Object { $_ -like "DRY RUN - a real start would stop here: $Message" }).Count | Should -Be 1
        }

        It 'asks before it resumes a VMware suspend, and logs the Yes' {
            Write-TestFile -Path $script:stick.Vmx -Text $script:suspended
            $script:question = $null
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskResume { param($Question) $script:question = $Question; $true }
            $result.ExitCode | Should -Be 0
            $script:question | Should -BeExactly "The VM is suspended in VMware. Resume it only if the stick has not been booted any other way since the suspend; otherwise the resume can corrupt the guest's disk.`n`nResume the VM now?"
            Get-TestLog -Path $script:stick.Log | Should -Contain 'Resume of the saved state in VMware confirmed.'
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 1 -Exactly
        }

        It 'resumes nothing after a No, without a way to ask, or with SavedStatePolicy Refuse' {
            Write-TestFile -Path $script:stick.Vmx -Text $script:suspended
            $notResumed = 'The saved state in VMware was not resumed. Nothing was started. Start the VM again to be asked again*'
            foreach ($answer in { $false }, { 'No' }, { $false; $false }, { $true; $true }) {
                (Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskResume $answer).Message | Should -BeLike $notResumed
            }
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -BeLike $notResumed
            (Get-TestLog -Path $script:stick.Log)[-2] | Should -BeLike "STOPPED: $notResumed"
            $script:stick = Initialize-TestStick -Name 'guard-stick' -Change @{ SavedStatePolicy = 'Refuse' }
            Write-TestFile -Path $script:stick.Vmx -Text $script:suspended
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskResume { $true }).Message |
                Should -BeLike "The VM has a saved state in VMware, and SavedStatePolicy in settings.psd1 is 'Refuse', so the launcher does not resume it.*"
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'stops a suspended VM whose .vmx lacks suspend.disabled, saying it still resumes with the line' {
            Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'suspend.disabled' -Add 'checkpoint.vmState = "Test VM.vmss"')
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskResume { $true }
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike '*a VM that is suspended now still resumes with the line*'
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'names a wrong value of suspend.disabled' {
            Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'suspend.disabled' -Add 'suspend.disabled = "FALSE"')
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -BeLike 'The VM''s .vmx has suspend.disabled = "FALSE" instead of "TRUE", *'
        }

        It 'asks before it resumes a VirtualBox save, and resumes nothing after a No' {
            [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('OSType="Debian_64"', 'OSType="Debian_64" stateFile="Snapshots\x.sav"'))
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskResume { $false }).Message | Should -BeLike 'The saved state in VirtualBox was not resumed. Nothing was started.*'
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskResume { $true }).ExitCode | Should -Be 0
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
        }

        It 'only logs the question in a dry run' {
            [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('OSType="Debian_64"', 'OSType="Debian_64" stateFile="Snapshots\x.sav"'))
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun -AskResume { throw 'A dry run must not ask.' }
            $result.ExitCode | Should -Be 0
            Get-TestLog -Path $script:stick.Log | Should -Contain 'DRY RUN - a real start would ask whether to resume the saved state in VirtualBox.'
        }

        It 'stops when it cannot tell a saved state: <Case>' -ForEach @(
            @{ Case = 'a missing .vmx'; Setup = { Remove-Item -LiteralPath $script:stick.Vmx }; Message = 'The launcher cannot tell whether the VM is suspended in VMware, because the file does not exist: VMwareVmx in settings.psd1 names *' }
            @{ Case = 'a .vmx without config.version'; Setup = { Write-TestFile -Path $script:stick.Vmx -Text 'displayName = "Test VM"' }; Message = 'The launcher cannot tell whether the VM is suspended in VMware, because the file is no complete .vmx*' }
            @{ Case = 'a .vmx that sets suspend.disabled twice'; Setup = { Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Add 'suspend.disabled = "TRUE"') }; Message = 'The launcher cannot tell whether the VM is suspended in VMware, because the file sets suspend.disabled more than once*' }
            @{ Case = 'a .vbox that is no XML'; Setup = { Write-TestFile -Path $script:stick.Vbox -Text '<VirtualBox' }; Message = 'The launcher cannot tell whether the VM has a saved state in VirtualBox, because the file is no valid XML*' }
        ) {
            & $Setup
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskResume { $true }
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike $Message
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
        }
    }

    Context 'with display names' {
        BeforeEach {
            $script:stick = Initialize-TestStick -Name 'names-stick' -Change @{ VmDisplayName = 'Test VM'; GuestName = 'Test OS' }
            Set-TestPc -Stick $script:stick -Installed 'VMware', 'VirtualBox'
        }
        AfterEach { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force }

        It 'names the VM and the guest in a stop and uses the VM''s name as the title' {
            $script:stick = Initialize-TestStick -Name 'names-stick' -Change @{ VmDisplayName = 'Test VM'; GuestName = 'Test OS'; Hypervisor = 'VMware' }
            [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('OSType="Debian_64"', 'OSType="Debian_64" stateFile="Snapshots\x.sav"'))
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.Message | Should -BeExactly 'Test VM has a saved state in VirtualBox. Resume it in VirtualBox (on a PC with VirtualBox) and shut Test OS down normally before starting it in VMware - otherwise Test OS''s disk can get corrupted.'
            $result.Caption | Should -BeExactly 'Test VM'
        }

        It 'names the VM in the already-running message' {
            $script:testProcesses = @([pscustomobject]@{ Name = 'vmware-vmx.exe'; CommandLine = "vmware-vmx.exe `"$($script:stick.Vmx)`"" })
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.Message | Should -BeExactly 'Test VM is already running.'
            $result.Caption | Should -BeExactly 'Test VM'
        }

        It 'asks with the names in the question and the VM''s name as the title' {
            Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Add 'checkpoint.vmState = "Test VM.vmss"')
            $script:asked = $null
            $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskResume { param($Question, $Caption) $script:asked = @($Question, $Caption); $true }
            $script:asked[0] | Should -BeExactly "Test VM is suspended in VMware. Resume it only if the stick has not been booted any other way since the suspend; otherwise the resume can corrupt Test OS's disk.`n`nResume Test VM now?"
            $script:asked[1] | Should -BeExactly 'Test VM'
        }

        It 'keeps the neutral words and the title Portable VM with the default names' {
            $script:stick = Initialize-TestStick -Name 'names-stick' -Change @{ VmDisplayName = 'The VM' }
            $script:testProcesses = @([pscustomobject]@{ Name = 'vmware-vmx.exe'; CommandLine = "vmware-vmx.exe `"$($script:stick.Vmx)`"" })
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.Message | Should -BeExactly 'The VM is already running.'
            $result.Caption | Should -BeExactly 'Portable VM'
        }
    }
}

Describe 'The log' -Tag 'WindowsOnly' {
    BeforeEach {
        Mock -ModuleName PortableVM Write-Host {}
        & (Get-Module PortableVM) { $script:PvmLogProblem = '' }
        $script:logFolder = Join-Path $TestDrive 'log'
        Remove-Item -LiteralPath $script:logFolder -Recurse -Force -ErrorAction SilentlyContinue
        $null = New-Item -ItemType Directory -Path $script:logFolder
        $script:log = Join-Path $script:logFolder 'launcher.log'
        $script:time = [DateTimeOffset]::new(2026, 11, 12, 10, 15, 30, 123, [TimeSpan]::FromHours(1))
    }

    It 'prefixes every line of a message with the time, its UTC offset and the process ID' {
        Format-PvmLogText -Time $script:time -ProcessId 4242 -Message "a`r`nb`nc`rd" | Should -BeExactly (@(
                '2026-11-12T10:15:30.123+01:00 [4242]  a', '2026-11-12T10:15:30.123+01:00 [4242]  b',
                '2026-11-12T10:15:30.123+01:00 [4242]  c', '2026-11-12T10:15:30.123+01:00 [4242]  d') -join "`r`n")
        Format-PvmLogText -Time $script:time -ProcessId 4242 -Message '' | Should -BeExactly '2026-11-12T10:15:30.123+01:00 [4242]  '
        Format-PvmLogText -Time ([DateTimeOffset]::new(2026, 11, 12, 10, 15, 30, 123, [TimeSpan]::FromHours(-5))) -ProcessId 4242 -Message 'x' |
            Should -BeExactly '2026-11-12T10:15:30.123-05:00 [4242]  x'
    }

    It 'writes the same prefix under a culture with <Case>' -ForEach @(
        @{ Case = 'another time separator'; CultureName = 'fi-FI'; LocalText = '2026 10.15.30' }
        @{ Case = 'another calendar'; CultureName = 'th-TH'; LocalText = '2569 10:15:30' }
    ) {
        $previous = [Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::new($CultureName)
            $script:time.ToString('yyyy HH:mm:ss') | Should -BeExactly $LocalText
            Format-PvmLogText -Time $script:time -ProcessId 4242 -Message 'x' | Should -BeExactly '2026-11-12T10:15:30.123+01:00 [4242]  x'
        } finally {
            [Threading.Thread]::CurrentThread.CurrentCulture = $previous
        }
    }

    It 'keeps the message after the first two consecutive spaces, in the format before phase 4 too' {
        '2026-11-12T10:15:30.123+01:00 [4242]  a  b' -replace '^.*?  ', '' | Should -BeExactly 'a  b'
        '2026-11-12 10:15:30  a  b' -replace '^.*?  ', '' | Should -BeExactly 'a  b'
    }

    # tests\Repo.Tests.ps1 pins the one write; this test shows the lines staying together while
    # another writer holds the log open for appending.
    It 'appends a message with its lines together while another writer holds the log open' {
        $other = Open-PvmAppendStream -Path $script:log
        try {
            $bytes = [Text.Encoding]::ASCII.GetBytes("other 1`r`n")
            $other.Write($bytes, 0, $bytes.Length)
            $other.Flush()
            Write-PvmLog -Path $script:log -Message "x`ny"
            $bytes = [Text.Encoding]::ASCII.GetBytes("other 2`r`n")
            $other.Write($bytes, 0, $bytes.Length)
            $other.Flush()
        } finally {
            $other.Dispose()
        }
        $lines = [IO.File]::ReadAllLines($script:log)
        $lines.Count | Should -Be 4
        $lines[0] | Should -BeExactly 'other 1'
        $lines[1] | Should -Match ('\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}[+-]\d\d:\d\d \[' + $PID + '\]  x\z')
        $lines[2] | Should -Match ('\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}[+-]\d\d:\d\d \[' + $PID + '\]  y\z')
        $lines[3] | Should -BeExactly 'other 2'
    }

    It 'writes in the system''s ANSI code page, as Windows PowerShell 5.1 always has, also under PowerShell 7' {
        (Get-PvmAnsiEncoding).CodePage | Should -Be (Get-TestAnsiEncoding).CodePage
        Write-PvmLog -Path $script:log -Message "caf$([char]0xE9)"
        $bytes = [IO.File]::ReadAllBytes($script:log)
        $expected = (Get-TestAnsiEncoding).GetBytes("caf$([char]0xE9)`r`n")
        [Convert]::ToBase64String($bytes, $bytes.Length - $expected.Length, $expected.Length) | Should -BeExactly ([Convert]::ToBase64String($expected))
    }

    It 'shows each message on the console, in the log''s format, as it writes it' {
        Mock -ModuleName PortableVM Get-PvmNow { [DateTimeOffset]::new(2026, 11, 12, 10, 15, 30, 123, [TimeSpan]::FromHours(1)) }
        $script:shown = Format-PvmLogText -Time $script:time -ProcessId $PID -Message "x`ny"
        Write-PvmLog -Path $script:log -Message "x`ny"
        Should -Invoke -CommandName Write-Host -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { "$Object" -ceq $script:shown }
        [IO.File]::ReadAllText($script:log) | Should -BeExactly "$script:shown`r`n"
    }

    It 'names a missing part of a long file path as a path that is too long: <Case>' -ForEach @(
        @{ Case = 'a path of 260 characters'; Length = 260; HResult = 0x80070003; Cause = 'a path is too long' }
        @{ Case = 'a path of 259 characters'; Length = 259; HResult = 0x80070003; Cause = 'it is missing' }
        @{ Case = 'a long path held by another program'; Length = 300; HResult = 0x80070020; Cause = 'it is open in another program' }
    ) {
        $record = [System.Management.Automation.ErrorRecord]::new([IO.IOException]::new('x', [int]$HResult), 'Test', 'NotSpecified', $null)
        Get-PvmPathCause -Path ('X:\' + 'a' * ($Length - 3)) -ErrorRecord $record | Should -BeExactly $Cause
    }

    It 'words a cause for the place after "because": <Cause>' -ForEach @(
        @{ Cause = 'it is open in another program'; Text = 'it is open in another program' }
        @{ Cause = 'an error of type IOException'; Text = 'of an error of type IOException' }
    ) {
        Format-PvmBecause -Cause $Cause | Should -BeExactly $Text
    }

    It 'never throws, and says once on the console why the log cannot be written' {
        $null = New-Item -ItemType Directory -Path $script:log
        { foreach ($n in 1..3) { Write-PvmLog -Path $script:log -Message "line $n" } } | Should -Not -Throw
        Get-PvmLogProblem | Should -BeExactly 'it is a folder, not a file'
        Should -Invoke -CommandName Write-Host -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { "$Object" -ceq 'launcher.log could not be written: it is a folder, not a file' }
    }
}

Describe 'Log rotation' {
    BeforeEach {
        Mock -ModuleName PortableVM Write-Host {}
        & (Get-Module PortableVM) { $script:PvmLogProblem = '' }
        $script:logFolder = Join-Path $TestDrive 'rotation'
        Remove-Item -LiteralPath $script:logFolder -Recurse -Force -ErrorAction SilentlyContinue
        $null = New-Item -ItemType Directory -Path $script:logFolder
        $script:log = Join-Path $script:logFolder 'launcher.log'
        $script:time = [DateTimeOffset]::new(2026, 11, 12, 10, 15, 30, 123, [TimeSpan]::FromHours(1))
        $script:moved = Join-Path $script:logFolder 'launcher-20261112-101530.log'
    }

    It 'leaves a missing, an empty and a small log in the format alone' {
        Move-PvmOldLog -Path $script:log -Time $script:time | Should -BeNullOrEmpty
        [IO.File]::WriteAllText($script:log, '')
        Move-PvmOldLog -Path $script:log -Time $script:time | Should -BeNullOrEmpty
        [IO.File]::WriteAllText($script:log, (Format-PvmLogText -Time $script:time -ProcessId 1 -Message 'line') + "`r`n")
        Move-PvmOldLog -Path $script:log -Time $script:time | Should -BeNullOrEmpty
        # A time west of UTC and the longest process ID give the longest prefix, 44 characters.
        $west = [DateTimeOffset]::new(2026, 11, 12, 10, 15, 30, 123, [TimeSpan]::FromHours(-5))
        [IO.File]::WriteAllText($script:log, (Format-PvmLogText -Time $west -ProcessId ([int]::MaxValue) -Message 'line') + "`r`n")
        Move-PvmOldLog -Path $script:log -Time $script:time | Should -BeNullOrEmpty
        @(Get-ChildItem -LiteralPath $script:logFolder -Name) | Should -BeExactly @('launcher.log')
    }

    It 'moves a log of 1 MiB aside under the time, unchanged' {
        [IO.File]::WriteAllBytes($script:log, (New-Object byte[] 1MB))
        $hash = (Get-FileHash -LiteralPath $script:log -Algorithm SHA256).Hash
        $result = Move-PvmOldLog -Path $script:log -Time $script:time
        $result.Name | Should -BeExactly 'launcher-20261112-101530.log'
        $result.Problem | Should -BeExactly ''
        (Get-FileHash -LiteralPath $script:moved -Algorithm SHA256).Hash | Should -BeExactly $hash
        $script:log | Should -Not -Exist
    }

    It 'moves a log in the format aside once it holds 1 MiB, and not a byte before' {
        $head = [Text.Encoding]::ASCII.GetBytes((Format-PvmLogText -Time $script:time -ProcessId 1 -Message 'line') + "`r`n")
        foreach ($case in @(@{ Size = 1MB - 1; Name = $null }, @{ Size = 1MB; Name = 'launcher-20261112-101530.log' })) {
            $bytes = New-Object byte[] $case.Size
            [Array]::Copy($head, $bytes, $head.Length)
            [IO.File]::WriteAllBytes($script:log, $bytes)
            $result = Move-PvmOldLog -Path $script:log -Time $script:time
            if ($null -eq $case.Name) { $result | Should -BeNullOrEmpty } else { $result.Name | Should -BeExactly $case.Name }
        }
        @(Get-ChildItem -LiteralPath $script:logFolder -Name) | Should -BeExactly @('launcher-20261112-101530.log')
    }

    It 'names the moved log by the time in the Gregorian calendar under a culture with another one' {
        $culture = [Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::new('th-TH')
            $script:time.ToString('yyyy') | Should -BeExactly '2569'
            [IO.File]::WriteAllBytes($script:log, (New-Object byte[] 1MB))
            (Move-PvmOldLog -Path $script:log -Time $script:time).Name | Should -BeExactly 'launcher-20261112-101530.log'
        } finally {
            [Threading.Thread]::CurrentThread.CurrentCulture = $culture
        }
    }

    It 'moves a small log in the format before phase 4 aside' {
        [IO.File]::WriteAllText($script:log, "2026-11-12 10:15:30  old line`r`n")
        (Move-PvmOldLog -Path $script:log -Time $script:time).Name | Should -BeExactly 'launcher-20261112-101530.log'
        [IO.File]::ReadAllText($script:moved) | Should -BeExactly "2026-11-12 10:15:30  old line`r`n"
    }

    It 'replaces no file and gives the cause when a log of the new name exists already' {
        # The cause comes from the system's own error, so the module must know which system it is on.
        Mock -ModuleName PortableVM Test-PvmWindowsHost { $script:onWindows }
        [IO.File]::WriteAllText($script:log, "2026-11-12 10:15:30  old line`r`n")
        [IO.File]::WriteAllText($script:moved, 'earlier')
        $result = Move-PvmOldLog -Path $script:log -Time $script:time
        $result.Name | Should -BeExactly ''
        $result.Problem | Should -BeExactly 'an item of that name exists already'
        [IO.File]::ReadAllLines($script:log)[0] | Should -BeExactly '2026-11-12 10:15:30  old line'
        [IO.File]::ReadAllText($script:moved) | Should -BeExactly 'earlier'
    }

    # Only Windows keeps an open file from being moved; elsewhere the move goes through.
    It 'replaces no file and gives the cause when a program holds the log' -Tag 'WindowsOnly' {
        [IO.File]::WriteAllText($script:log, "2026-11-12 10:15:30  old line`r`n")
        $holder = [IO.File]::Open($script:log, 'Open', 'Read', 'ReadWrite')
        try {
            $result = Move-PvmOldLog -Path $script:log -Time $script:time
            # A program that shares writing holds back the move, not the log's next line.
            Write-PvmLog -Path $script:log -Message 'still written'
        } finally {
            $holder.Dispose()
        }
        $result.Name | Should -BeExactly ''
        $result.Problem | Should -BeExactly 'it is open in another program'
        [IO.File]::ReadAllLines($script:log)[0] | Should -BeExactly '2026-11-12 10:15:30  old line'
        Get-PvmLogProblem | Should -BeExactly ''
        [IO.File]::ReadAllLines($script:log)[-1] | Should -BeLike '*  still written'
    }

    Context 'in a run' -Tag 'WindowsOnly' {
        BeforeEach {
            $script:stick = Initialize-TestStick -Name 'rotation-stick'
            Set-TestPc -Stick $script:stick -Installed 'VMware'
            Mock -ModuleName PortableVM Get-PvmNow { [DateTimeOffset]::new(2026, 11, 12, 10, 15, 30, 123, [TimeSpan]::FromHours(1)) }
            $null = New-Item -ItemType Directory -Path (Split-Path $script:stick.Log) -Force
            # A full log in the format: a line of an earlier run, then padding up to 1 MiB.
            $bytes = New-Object byte[] 1MB
            $script:oldHead = (Format-PvmLogText -Time ([DateTimeOffset]::new(2026, 11, 11, 9, 0, 0, 0, [TimeSpan]::FromHours(1))) -ProcessId 7 -Message 'an earlier run') + "`r`n"
            $head = [Text.Encoding]::ASCII.GetBytes($script:oldHead)
            [Array]::Copy($head, $bytes, $head.Length)
            [IO.File]::WriteAllBytes($script:stick.Log, $bytes)
            $script:oldHash = (Get-FileHash -LiteralPath $script:stick.Log -Algorithm SHA256).Hash
            $script:movedLog = Join-Path (Split-Path $script:stick.Log) 'launcher-20261112-101530.log'
        }
        AfterEach { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force }

        It 'moves a full log aside before its first line and says where the earlier lines are' {
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0
            (Get-FileHash -LiteralPath $script:movedLog -Algorithm SHA256).Hash | Should -BeExactly $script:oldHash
            (Get-TestLog -Path $script:stick.Log)[0..2] | Should -BeExactly @(
                '----- Start VM -----', 'Launcher version unknown', 'Note: the earlier lines of the log are in launcher-20261112-101530.log.')
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 1 -Exactly
        }

        It 'moves nothing in a run that does not hold the lock: <Case>' -ForEach @(
            @{ Case = 'another run holds it'; Admin = $true; State = 'Busy' }
            @{ Case = 'no administrator rights'; Admin = $false; State = 'Acquired' }
        ) {
            $script:admin = $Admin
            $script:state = $State
            Mock -ModuleName PortableVM Invoke-PvmTestAdministrator { $script:admin }
            Mock -ModuleName PortableVM Invoke-PvmEnterLock { [pscustomobject]@{ State = $script:state; Mutex = $null } }
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).ExitCode | Should -Be 1
            $script:movedLog | Should -Not -Exist
            # The earlier run's line still comes first.
            [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($script:stick.Log), 0, $script:oldHead.Length) | Should -BeExactly $script:oldHead
        }

        It 'says so and adds to the log when it cannot move it aside' {
            $holder = [IO.File]::Open($script:stick.Log, 'Open', 'Read', 'ReadWrite')
            try { $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher }
            finally { $holder.Dispose() }
            $result.ExitCode | Should -Be 0
            $script:movedLog | Should -Not -Exist
            (Get-TestAnsiEncoding).GetString([IO.File]::ReadAllBytes($script:stick.Log)) |
                Should -BeLike '*  Note: the log could not be moved aside, because it is open in another program; this run adds to it.*'
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 1 -Exactly
        }
    }
}

Describe 'Log failures' -Tag 'WindowsOnly' {
    BeforeEach {
        $script:stick = Initialize-TestStick -Name 'log-stick'
        Set-TestPc -Stick $script:stick -Installed 'VMware'
        $script:blocker = $null
    }
    AfterEach { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force }

    It 'stops before it reads the PC when the log cannot be written: <Case>' -ForEach @(
        @{ Case = 'a program holds it'; Because = 'it is open in another program'; Hold = $true; Setup = {} }
        @{ Case = 'a file is named logs'; Because = 'LauncherData\logs is a file, not a folder'; Hold = $false; Setup = {
                [IO.File]::WriteAllText((Split-Path $script:stick.Log), 'not a folder')
            }
        }
        @{ Case = 'a folder is named launcher.log'; Because = 'it is a folder, not a file'; Hold = $false; Setup = {
                $null = New-Item -ItemType Directory -Path $script:stick.Log -Force
            }
        }
        @{ Case = 'an error the launcher has no words for'; Because = 'of an error of type IOException'; Hold = $true; Setup = {
                Mock -ModuleName PortableVM Get-PvmPathCause { 'an error of type IOException' }
            }
        }
    ) {
        $holder = $null
        if ($Hold) {
            $null = New-Item -ItemType Directory -Path (Split-Path $script:stick.Log) -Force
            [IO.File]::WriteAllText($script:stick.Log, '')
            $holder = [IO.File]::Open($script:stick.Log, 'Open', 'Read', 'Read')
        }
        & $Setup
        try { $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher }
        finally { if ($holder) { $holder.Dispose() } }
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly "The launcher cannot write its log, LauncherData\logs\launcher.log, because $Because. Nothing was started."
        Should -Invoke -CommandName Invoke-PvmGetPartition -ModuleName PortableVM -Times 0 -Exactly
        Should -Invoke -CommandName Invoke-PvmExitLock -ModuleName PortableVM -Times 1 -Exactly
    }

    It 'takes the same decision when the log fails later, and adds that the log is incomplete' {
        Mock -ModuleName PortableVM Invoke-PvmGetDisk {
            if (-not $script:blocker) { $script:blocker = [IO.File]::Open($script:stick.Log, 'Open', 'Read', 'Read') }
            Get-TestDisk -Change @{ Signature = [uint32]0x5CA1AB1F }
        } -ParameterFilter { $Number -eq 3 }
        try { $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher }
        finally { if ($script:blocker) { $script:blocker.Dispose() } }
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly ("This is not the expected USB stick (disk ID 5CA1AB1F, expected 5CA1AB1E). Nothing was started.`n`n" +
            'The launcher could not write all of this run to its log, LauncherData\logs\launcher.log, because it is open in another program.')
        $result.Icon | Should -BeExactly 'Error'
    }

    It 'starts, and warns that the log is incomplete, when the log fails later' {
        Mock -ModuleName PortableVM Invoke-PvmGetDisk {
            if (-not $script:blocker) { $script:blocker = [IO.File]::Open($script:stick.Log, 'Open', 'Read', 'Read') }
            Get-TestDisk
        } -ParameterFilter { $Number -eq 3 }
        try { $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher }
        finally { if ($script:blocker) { $script:blocker.Dispose() } }
        Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 1 -Exactly
        $result.ExitCode | Should -Be 0
        $result.Message | Should -BeExactly "The VM was started.`n`nThe launcher could not write all of this run to its log, LauncherData\logs\launcher.log, because it is open in another program."
        $result.Icon | Should -BeExactly 'Warning'
    }

    It 'says that a dry run found no stop, and warns that the log is incomplete, when the log fails later' {
        Mock -ModuleName PortableVM Invoke-PvmGetDisk {
            if (-not $script:blocker) { $script:blocker = [IO.File]::Open($script:stick.Log, 'Open', 'Read', 'Read') }
            Get-TestDisk
        } -ParameterFilter { $Number -eq 3 }
        try { $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun }
        finally { if ($script:blocker) { $script:blocker.Dispose() } }
        Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
        $result.ExitCode | Should -Be 0
        $result.Message | Should -BeExactly "The dry run found nothing that would stop a start.`n`nThe launcher could not write all of this run to its log, LauncherData\logs\launcher.log, because it is open in another program."
        $result.Icon | Should -BeExactly 'Warning'
    }
}

Describe 'Single instance' -Tag 'WindowsOnly' {
    BeforeEach {
        $script:stick = Initialize-TestStick -Name 'lock-stick'
        Set-TestPc -Stick $script:stick -Installed 'VMware'
    }
    AfterEach { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force }

    It 'takes the lock by its name before the log has a line' {
        $script:logBefore = $null
        Mock -ModuleName PortableVM Invoke-PvmEnterLock {
            $script:logBefore = Test-Path -LiteralPath $script:stick.Log
            [pscustomobject]@{ State = 'Acquired'; Mutex = $null }
        }
        $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher
        Should -Invoke -CommandName Invoke-PvmEnterLock -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $Name -ceq 'Global\PortableVM-Launcher' }
        $script:logBefore | Should -BeFalse
    }

    It 'releases the lock once, after the End line: <Case>' -ForEach @(
        @{ Case = 'a start'; Dry = $false; Setup = {} }
        @{ Case = 'a stop'; Dry = $false; Setup = { Mock -ModuleName PortableVM Invoke-PvmGetDisk { Get-TestDisk -Change @{ Signature = [uint32]0x5CA1AB1F } } -ParameterFilter { $Number -eq 3 } } }
        @{ Case = 'an unexpected error'; Dry = $false; Setup = { Mock -ModuleName PortableVM Invoke-PvmGetDisk { throw 'boom' } -ParameterFilter { $Number -eq 3 } } }
        @{ Case = 'a VM that runs already'; Dry = $false; Setup = { $script:testProcesses = @([pscustomobject]@{ Name = 'vmware-vmx.exe'; CommandLine = "vmware-vmx.exe `"$($script:stick.Vmx)`"" }) } }
        @{ Case = 'a dry run'; Dry = $true; Setup = {} }
    ) {
        & $Setup
        $script:releases = @()
        Mock -ModuleName PortableVM Invoke-PvmExitLock { $script:releases += @((Get-TestLog -Path $script:stick.Log)[-1]) }
        $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$Dry
        $script:releases.Count | Should -Be 1
        $script:releases[0] | Should -BeLike '----- End*: exit code ? -----'
    }

    It 'notes after the End line when it cannot release the lock, and keeps the result' {
        Mock -ModuleName PortableVM Invoke-PvmExitLock { throw 'no release' }
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
        $result.ExitCode | Should -Be 0
        $result.Message | Should -BeExactly ''
        $result.Icon | Should -BeExactly ''
        $log = Get-TestLog -Path $script:stick.Log
        $log[-2] | Should -BeExactly '----- End: exit code 0 -----'
        $log[-1] | Should -BeExactly 'Note: the launcher could not release its lock (no release); Windows releases it when this process ends.'
        Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 1 -Exactly
    }

    It 'keeps the lock while it asks whether to resume' {
        Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Add 'checkpoint.vmState = "Test VM.vmss"')
        $script:released = $false
        $script:releasedWhileAsking = $null
        Mock -ModuleName PortableVM Invoke-PvmExitLock { $script:released = $true }
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskResume { $script:releasedWhileAsking = $script:released; $true }
        $result.ExitCode | Should -Be 0
        $script:releasedWhileAsking | Should -BeFalse
        $script:released | Should -BeTrue
    }

    It 'stops at once while another run holds the lock, reading nothing: dry run <Dry>' -ForEach @(@{ Dry = $false }, @{ Dry = $true }) {
        Mock -ModuleName PortableVM Invoke-PvmEnterLock { [pscustomobject]@{ State = 'Busy'; Mutex = $null } }
        Mock -ModuleName PortableVM Import-PvmSetting { throw 'The settings must not be read.' }
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$Dry
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly (Get-PvmBusyMessage)
        $result.Icon | Should -BeExactly 'Error'
        $result.Caption | Should -BeExactly 'Portable VM'
        $run = if ($Dry) { ' (dry run)' } else { '' }
        Get-TestLog -Path $script:stick.Log | Should -BeExactly @("----- Start VM$run -----", 'Launcher version unknown', "STOPPED: $(Get-PvmBusyMessage)", "----- End$($run): exit code 1 -----")
        Should -Invoke -CommandName Invoke-PvmExitLock -ModuleName PortableVM -Times 0 -Exactly
        Should -Invoke -CommandName Invoke-PvmGetPartition -ModuleName PortableVM -Times 0 -Exactly
        Should -Invoke -CommandName Import-PvmSetting -ModuleName PortableVM -Times 0 -Exactly
    }

    It 'takes over a lock that an earlier run left, and says so' {
        Mock -ModuleName PortableVM Invoke-PvmEnterLock { [pscustomobject]@{ State = 'Abandoned'; Mutex = $null } }
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
        $result.ExitCode | Should -Be 0
        (Get-TestLog -Path $script:stick.Log)[2] | Should -BeExactly 'Note: an earlier run of the launcher ended without releasing its lock; this run took the lock over.'
        Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 1 -Exactly
        Should -Invoke -CommandName Invoke-PvmExitLock -ModuleName PortableVM -Times 1 -Exactly
    }

    It 'stops without administrator rights before it takes the lock: dry run <Dry>' -ForEach @(
        @{ Dry = $false; Message = 'The launcher needs administrator rights, because the VM boots this USB stick directly.' }
        @{ Dry = $true; Message = 'A dry run needs administrator rights, as a real start has them, so that its checks see what a real start sees. Run it from an elevated PowerShell. Nothing was started.' }
    ) {
        Mock -ModuleName PortableVM Invoke-PvmTestAdministrator { $false }
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$Dry
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly $Message
        $run = if ($Dry) { ' (dry run)' } else { '' }
        Get-TestLog -Path $script:stick.Log | Should -BeExactly @("----- Start VM$run -----", 'Launcher version unknown', "STOPPED: $Message", "----- End$($run): exit code 1 -----")
        Should -Invoke -CommandName Invoke-PvmEnterLock -ModuleName PortableVM -Times 0 -Exactly
        Should -Invoke -CommandName Invoke-PvmGetPartition -ModuleName PortableVM -Times 0 -Exactly
    }
}

Describe 'The lock''s mutex' -Tag 'WindowsOnly' {
    BeforeAll {
        # Run $Script with $Arguments in a runspace of its own on a new thread, wait for it and
        # return its output. Disposing the runspace ends that thread.
        function Invoke-TestOnOtherThread {
            param([scriptblock]$Script, [object[]]$Arguments)
            $runspace = [runspacefactory]::CreateRunspace()
            $runspace.ThreadOptions = 'UseNewThread'
            $runspace.Open()
            $shell = [PowerShell]::Create()
            $shell.Runspace = $runspace
            try {
                $null = $shell.AddScript($Script.ToString())
                foreach ($argument in $Arguments) { $null = $shell.AddArgument($argument) }
                $shell.Invoke()
            } finally {
                $shell.Dispose()
                $runspace.Dispose()
            }
        }
    }

    # Only unique Local\ names, never the launcher's own lock.
    BeforeEach { $script:name = "Local\PortableVM-Test-$([guid]::NewGuid())" }

    It 'is taken when it is free, and free for another thread after its release' {
        $lock = Enter-PvmMutex -Name $script:name
        $lock.State | Should -BeExactly 'Acquired'
        $lock.Mutex | Should -BeOfType ([System.Threading.Mutex])
        # A second handle keeps the mutex while the lock's own handle closes.
        $keep = [System.Threading.Mutex]::OpenExisting($script:name)
        try {
            Exit-PvmMutex -Lock $lock
            $free = Invoke-TestOnOtherThread -Arguments $script:name -Script {
                param($Name)
                $mutex = [System.Threading.Mutex]::OpenExisting($Name)
                try {
                    $taken = $mutex.WaitOne(0)
                    if ($taken) { $mutex.ReleaseMutex() }
                    $taken
                } finally {
                    $mutex.Dispose()
                }
            }
        } finally {
            $keep.Dispose()
        }
        $free | Should -BeTrue
    }

    It 'is busy while another thread holds it' {
        $ready = [System.Threading.ManualResetEvent]::new($false)
        $done = [System.Threading.ManualResetEvent]::new($false)
        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.ThreadOptions = 'UseNewThread'
        $runspace.Open()
        $shell = [PowerShell]::Create()
        $shell.Runspace = $runspace
        try {
            $holder = {
                param($Name, $Ready, $Done)
                $mutex = [System.Threading.Mutex]::new($false, $Name)
                $null = $mutex.WaitOne()
                $null = $Ready.Set()
                $null = $Done.WaitOne(10000)
                $mutex.ReleaseMutex()
                $mutex.Dispose()
            }
            $null = $shell.AddScript($holder.ToString()).AddArgument($script:name).AddArgument($ready).AddArgument($done)
            $async = $shell.BeginInvoke()
            $ready.WaitOne(10000) | Should -BeTrue
            $lock = Enter-PvmMutex -Name $script:name
            $lock.State | Should -BeExactly 'Busy'
            $lock.Mutex | Should -BeNullOrEmpty
        } finally {
            $null = $done.Set()
            if ($async) { $null = $shell.EndInvoke($async) }
            $shell.Dispose()
            $runspace.Dispose()
            $ready.Dispose()
            $done.Dispose()
        }
    }

    It 'is busy when this process may not open it, as when an elevated run holds it' {
        $holder = New-TestDeniedMutex -Name $script:name
        try {
            $lock = Enter-PvmMutex -Name $script:name
            $lock.State | Should -BeExactly 'Busy'
            $lock.Mutex | Should -BeNullOrEmpty
        } finally {
            $holder.Dispose()
        }
    }

    It 'fails, rather than report busy, when an object of another kind holds its name' {
        $squatter = [System.Threading.EventWaitHandle]::new($false, [System.Threading.EventResetMode]::ManualReset, $script:name)
        try {
            $thrown = $null
            try { $null = Enter-PvmMutex -Name $script:name } catch { $thrown = $_ }
            $thrown | Should -Not -BeNullOrEmpty
            $exception = $thrown.Exception
            while ($exception -is [System.Management.Automation.MethodInvocationException] -and $null -ne $exception.InnerException) { $exception = $exception.InnerException }
            $exception | Should -BeOfType ([System.Threading.WaitHandleCannotBeOpenedException])
        } finally {
            $squatter.Dispose()
        }
    }

    It 'is taken over when its holder ended without releasing it' {
        # The test's own handle keeps the mutex, which Windows then marks abandoned.
        $keep = [System.Threading.Mutex]::new($false, $script:name)
        try {
            $null = Invoke-TestOnOtherThread -Arguments $script:name -Script {
                param($Name)
                $mutex = [System.Threading.Mutex]::new($false, $Name)
                $null = $mutex.WaitOne()
            }
            # Windows marks the mutex abandoned once the holder's thread has ended, which can come
            # a moment after the runspace is gone on a busy PC.
            $deadline = [DateTime]::UtcNow.AddSeconds(10)
            do {
                $lock = Enter-PvmMutex -Name $script:name
                if ($lock.State -eq 'Busy') { Start-Sleep -Milliseconds 20 }
            } while ($lock.State -eq 'Busy' -and [DateTime]::UtcNow -lt $deadline)
            $lock.State | Should -BeExactly 'Abandoned'
            { Exit-PvmMutex -Lock $lock } | Should -Not -Throw
        } finally {
            $keep.Dispose()
        }
    }
}

Describe 'Unexpected errors' -Tag 'WindowsOnly' {
    BeforeEach {
        $script:stick = Initialize-TestStick -Name 'error-stick'
        Set-TestPc -Stick $script:stick -Installed 'VMware', 'VirtualBox'
        $script:ask = { $true }
    }
    AfterEach { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force }

    It 'name the step they happened in: <Text>' -ForEach @(
        @{ Text = 'starting the launcher'; Releases = 0; Setup = { Mock -ModuleName PortableVM Invoke-PvmEnterLock { throw 'boom' } } }
        @{ Text = 'starting the launcher'; Releases = 0; Setup = { Mock -ModuleName PortableVM Invoke-PvmTestAdministrator { throw 'boom' } } }
        @{ Text = 'reading the settings'; Releases = 1; Setup = { Mock -ModuleName PortableVM Import-PvmSetting { throw 'boom' } } }
        @{ Text = 'finding the stick'; Releases = 1; Setup = { Mock -ModuleName PortableVM Invoke-PvmGetDisk { throw 'boom' } -ParameterFilter { $Number -eq 3 } } }
        # Only the error of a missing drive letter becomes a stop; another error of Get-Partition does not.
        @{ Text = 'finding the stick'; Releases = 1; Setup = {
                Mock -ModuleName PortableVM Invoke-PvmGetPartition {
                    throw ([System.Management.Automation.ErrorRecord]::new([Exception]::new('boom'), 'CmdletizationQuery_NotFound_DiskNumber,Get-Partition', 'ObjectNotFound', $null))
                } -ParameterFilter { $DriveLetter -ceq $script:stick.Letter }
            }
        }
        @{ Text = 'checking this PC and the saved states'; Releases = 1; Setup = { Mock -ModuleName PortableVM Invoke-PvmGetDeviceGuard { throw 'boom' } } }
        # The snapshot reads the VM processes while it checks this PC; VirtualBox's own check of its
        # open windows comes with the checks for running VMs.
        @{ Text = 'checking this PC and the saved states'; Releases = 1; Setup = { Mock -ModuleName PortableVM Invoke-PvmGetProcess { throw 'boom' } } }
        @{ Text = 'checking for running VMs'; Releases = 1; Setup = {
                $script:testInstalled = @('VirtualBox')
                Mock -ModuleName PortableVM Invoke-PvmGetProcess { throw 'boom' } -ParameterFilter { ($Name -join ',') -eq 'VirtualBox,VirtualBoxVM,VBoxHeadless' }
            }
        }
        @{ Text = 'asking whether to resume the saved state'; Releases = 1; Setup = {
                Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Add 'checkpoint.vmState = "Test VM.vmss"')
                $script:ask = { throw 'boom' }
            }
        }
        @{ Text = "waiting for VirtualBox's background service to end"; Releases = 1; Setup = {
                $script:testInstalled = @('VirtualBox')
                Mock -ModuleName PortableVM Invoke-PvmTestProcess { $true } -ParameterFilter { $Name -eq 'VBoxSVC' }
                Mock -ModuleName PortableVM Wait-PvmProcessExit { throw 'boom' }
            }
        }
        @{ Text = 'pointing the VM files at the stick'; Releases = 1; Setup = {
                # The disk file is disarmed, as at rest, so the error has nothing to say about it.
                Write-TestFile -Path $script:stick.VMwareDisk -Text (Get-TestStickDescriptorText).Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed')
                Mock -ModuleName PortableVM Save-PvmFirstCopy { throw 'boom' }
            }
        }
        @{ Text = 'starting the VM'; Releases = 1; Setup = { Mock -ModuleName PortableVM Invoke-PvmStartProcess { throw 'boom' } } }
        @{ Text = 'starting the VM'; Releases = 1; Setup = {
                $script:testInstalled = @('VirtualBox')
                Mock -ModuleName PortableVM Invoke-PvmNative { throw 'boom' } -ParameterFilter { $ArgumentList[0] -eq 'list' }
            }
        }
    ) {
        & $Setup
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskResume $script:ask
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly "Unexpected error while ${Text}: boom"
        $result.Icon | Should -BeExactly 'Error'
        $log = Get-TestLog -Path $script:stick.Log
        # Every run begins with its start and version lines, a run that fails in its setup too.
        $log[0] | Should -BeExactly '----- Start VM -----'
        $log[1] | Should -BeExactly 'Launcher version unknown'
        $log | Should -Contain "STOPPED: Unexpected error while ${Text}: boom"
        $detail = @($log | Where-Object { $_.StartsWith('Error detail: ') })
        $detail.Count | Should -BeGreaterOrEqual 1
        @($detail | Where-Object { $_.EndsWith('Exception: boom') }).Count | Should -BeGreaterOrEqual 1
        @($log | Where-Object { $_.StartsWith('Error ID: ') }).Count | Should -Be 1
        $traces = @($log | Where-Object { $_.StartsWith('Error trace: ') }).Count
        $traces | Should -BeGreaterOrEqual 1
        $traces | Should -BeLessOrEqual 10
        $log[-1] | Should -BeExactly '----- End: exit code 1 -----'
        Should -Invoke -CommandName Invoke-PvmExitLock -ModuleName PortableVM -Times $Releases -Exactly
    }

    It 'are described by at most four of their exceptions, each on one line' {
        $exception = [Exception]::new('level 5')
        foreach ($level in 4, 3, 2) { $exception = [Exception]::new("level $level", $exception) }
        $exception = [Exception]::new("level 1`r`n  second line", $exception)
        $record = [System.Management.Automation.ErrorRecord]::new($exception, 'Test', 'NotSpecified', $null)
        @(Format-PvmErrorDetail -ErrorRecord $record) | Should -BeExactly @(
            'Error detail: System.Exception: level 1 second line', 'Error detail: System.Exception: level 2',
            'Error detail: System.Exception: level 3', 'Error detail: System.Exception: level 4', 'Error ID: Test')
    }

    It 'name the innermost error of a .NET method, and log the ones around it' {
        $script:missing = Join-Path $TestDrive 'none\x.txt'
        Mock -ModuleName PortableVM Invoke-PvmGetDisk { [IO.File]::ReadAllText($script:missing) } -ParameterFilter { $Number -eq 3 }
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
        $result.Message | Should -BeLike 'Unexpected error while finding the stick: *'
        $result.Message | Should -Not -BeLike '*ReadAllText*'
        $result.Message.Contains((Split-Path $script:missing)) | Should -BeTrue
        $detail = @(Get-TestLog -Path $script:stick.Log | Where-Object { $_.StartsWith('Error detail: ') })
        $detail[0] | Should -BeLike 'Error detail: System.Management.Automation.MethodInvocationException: *'
        $detail[1] | Should -BeLike 'Error detail: System.IO.DirectoryNotFoundException: *'
    }

    It 'leave a stop as it is, adding the system''s message about a settings file that cannot be opened' {
        $holder = [IO.File]::Open($script:stick.Settings, 'Open', 'Read', 'None')
        try { $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher }
        finally { $holder.Dispose() }
        $result.Message | Should -BeExactly "LauncherData\settings.psd1 cannot be read: it is open in another program.`n`nNothing was started."
        $log = Get-TestLog -Path $script:stick.Log
        $log[-2].StartsWith('Error detail: ') | Should -BeTrue
        $log[-2].Contains($script:stick.Settings) | Should -BeTrue
        @($log | Where-Object { $_.StartsWith('Error ID: ') }).Count | Should -Be 0
    }
}

Describe 'The drive letter' {
    It 'is the root of a path with a drive letter, in upper case: <Path>' -Tag 'WindowsOnly' -ForEach @(
        @{ Path = 'X:\Launcher'; Letter = 'X' }
        @{ Path = 'x:\Folder\Launcher'; Letter = 'X' }
        @{ Path = '\\server\share\Launcher'; Letter = $null }
        @{ Path = '\\?\X:\Launcher'; Letter = $null }
        @{ Path = '\\.\X:\Launcher'; Letter = $null }
        @{ Path = 'X:Launcher'; Letter = $null }
    ) {
        # String work only; no such path reaches Invoke-PortableVM.
        Get-PvmDriveLetter -Path $Path | Should -BeExactly $Letter
    }

    Context 'in a run' {
        BeforeEach {
            $script:stick = Initialize-TestStick -Name 'letter-stick'
            Set-TestPc -Stick $script:stick -Installed 'VMware'
        }
        AfterEach { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force }

        It 'stops when the launcher does not run from a drive letter' -Tag 'WindowsOnly' {
            Mock -ModuleName PortableVM Get-PvmDriveLetter { $null }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly "The launcher runs from $($script:stick.Launcher), which is not on a drive with a letter, so it cannot tell which disk is the USB stick. Start it with Start VM.cmd on the stick's own drive. Nothing was started."
            Should -Invoke -CommandName Invoke-PvmGetPartition -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'stops when no partition has the drive letter' {
            Mock -ModuleName PortableVM Invoke-PvmGetPartition { throw (Get-TestNoPartitionError) } -ParameterFilter { $DriveLetter -ceq $script:stick.Letter }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly "Windows has no partition with the drive letter $($script:stick.Letter):, so the launcher cannot tell which disk is the USB stick; a network drive or a drive made with subst has none. Start it with Start VM.cmd on the stick's own drive. Nothing was started."
            Should -Invoke -CommandName Invoke-PvmGetDisk -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'stops with the Windows message when Windows finds no location for the stick' {
            Mock -ModuleName PortableVM Get-PvmStickLocation { $null }
            Mock -ModuleName PortableVM Test-PvmWindowsHost { $true }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.Message | Should -BeExactly "The launcher runs from $($script:stick.Launcher), which is not on a drive with a letter, so it cannot tell which disk is the USB stick. Start it with Start VM.cmd on the stick's own drive. Nothing was started."
        }

        It 'stops before it reads a disk on a system where it cannot find the stick yet' {
            Mock -ModuleName PortableVM Get-PvmStickLocation { $null }
            Mock -ModuleName PortableVM Test-PvmWindowsHost { $false }
            Mock -ModuleName PortableVM Test-PvmLinuxHost { $false }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly 'On this system the launcher cannot tell which disk is the USB stick; it starts the VM on Windows and Linux only. Nothing was started.'
            Should -Invoke -CommandName Invoke-PvmGetPartition -ModuleName PortableVM -Times 0 -Exactly
            Should -Invoke -CommandName Invoke-PvmGetDisk -ModuleName PortableVM -Times 0 -Exactly
            (Get-TestLog -Path $script:stick.Log) | Should -Contain 'STOPPED: On this system the launcher cannot tell which disk is the USB stick; it starts the VM on Windows and Linux only. Nothing was started.'
        }

        It 'stops with the plain message before the rights check and the lock on a system other than Windows and Linux, where the rights check throws: dry run <DryRun>' -ForEach @(
            @{ DryRun = $false; Start = '----- Start VM -----'; End = '----- End: exit code 1 -----' }
            @{ DryRun = $true; Start = '----- Start VM (dry run) -----'; End = '----- End (dry run): exit code 1 -----' }
        ) {
            Mock -ModuleName PortableVM Test-PvmWindowsHost { $false }
            Mock -ModuleName PortableVM Test-PvmLinuxHost { $false }
            Mock -ModuleName PortableVM Invoke-PvmTestAdministrator { throw [PlatformNotSupportedException]::new('Windows Principal functionality is not supported on this platform.') }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$DryRun
            $stop = 'On this system the launcher cannot tell which disk is the USB stick; it starts the VM on Windows and Linux only. Nothing was started.'
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly $stop
            $result.Icon | Should -BeExactly 'Error'
            Should -Invoke -CommandName Invoke-PvmTestAdministrator -ModuleName PortableVM -Times 0 -Exactly
            Should -Invoke -CommandName Invoke-PvmEnterLock -ModuleName PortableVM -Times 0 -Exactly
            Should -Invoke -CommandName Invoke-PvmGetPartition -ModuleName PortableVM -Times 0 -Exactly
            $log = Get-TestLog -Path $script:stick.Log
            $log | Should -BeExactly @($Start, 'Launcher version unknown', "STOPPED: $stop", $End)
        }
    }
}

Describe 'Timings' {
    It 'list each step in milliseconds, and the total' {
        Format-PvmTiming -Times ([ordered]@{ setup = 14; settings = 31; stick = 1409 }) | Should -BeExactly 'Timings: setup 14 ms, settings 31 ms, stick 1409 ms, total 1454 ms'
    }

    It 'add up the time of a step entered again, with the clock restarted for each step' {
        # A clock that only moves when the test says so, and that Restart sets back to 0.
        $clock = [pscustomobject]@{ ElapsedMilliseconds = [int64]0 }
        $clock | Add-Member -MemberType ScriptMethod -Name Restart -Value { $this.ElapsedMilliseconds = [int64]0 }
        $context = [pscustomobject]@{ Step = 'setup'; Clock = $clock; Times = [ordered]@{} }
        foreach ($stretch in @(@{ Spent = 5; Next = 'a' }, @{ Spent = 7; Next = 'b' }, @{ Spent = 11; Next = 'a' }, @{ Spent = 13; Next = '' })) {
            $clock.ElapsedMilliseconds += $stretch.Spent
            Enter-PvmStep -Context $context -Name $stretch.Next
        }
        $context.Step | Should -BeExactly ''
        Format-PvmTiming -Times $context.Times | Should -BeExactly 'Timings: setup 5 ms, a 20 ms, b 11 ms, total 36 ms'
    }

    Context 'in a run' {
        BeforeEach {
            $script:stick = Initialize-TestStick -Name 'timing-stick'
            Set-TestPc -Stick $script:stick -Installed 'VMware', 'VirtualBox'
        }
        AfterEach { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force }

        It 'come before the End line of a start in VMware' {
            $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $log = Get-TestLog -Path $script:stick.Log -Timings
            $log[-2] | Should -Match '^Timings: setup \d+ ms, settings \d+ ms, stick \d+ ms, choice \d+ ms, checks \d+ ms, files \d+ ms, start \d+ ms, verify \d+ ms, watch \d+ ms, disarm \d+ ms, total \d+ ms$'
            $log[-1] | Should -BeExactly '----- End: exit code 0 -----'
        }

        It 'show the wait and the question of a start in VirtualBox' {
            $script:stick = Initialize-TestStick -Name 'timing-stick' -Change @{ Hypervisor = 'VirtualBox' }
            [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('OSType="Debian_64"', 'OSType="Debian_64" stateFile="Snapshots\x.sav"'))
            $script:svc = 0
            Mock -ModuleName PortableVM Invoke-PvmTestProcess { $script:svc++ -lt 1 } -ParameterFilter { $Name -eq 'VBoxSVC' }
            Mock -ModuleName PortableVM Wait-PvmProcessExit {}
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskResume { $true }).ExitCode | Should -Be 0
            (Get-TestLog -Path $script:stick.Log -Timings)[-2] |
                Should -Match '^Timings: setup \d+ ms, settings \d+ ms, stick \d+ ms, choice \d+ ms, checks \d+ ms, wait \d+ ms, question \d+ ms, files \d+ ms, start \d+ ms, verify \d+ ms, watch \d+ ms, disarm \d+ ms, total \d+ ms$'
        }

        It 'end with the stick on a stop on another disk' {
            Mock -ModuleName PortableVM Invoke-PvmGetDisk { Get-TestDisk -Change @{ Signature = [uint32]0x5CA1AB1F } } -ParameterFilter { $Number -eq 3 }
            $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            (Get-TestLog -Path $script:stick.Log -Timings)[-2] | Should -Match '^Timings: setup \d+ ms, settings \d+ ms, stick \d+ ms, total \d+ ms$'
        }
    }
}

Describe 'A guided fix after a cut-off write' {
    BeforeEach {
        $script:stick = Initialize-TestStick -Name 'fix-stick'
        Set-TestPc -Stick $script:stick -Installed 'VMware'
        Mock -ModuleName PortableVM Get-PvmNow { [DateTimeOffset]::new(2026, 11, 12, 10, 15, 30, 123, [TimeSpan]::FromHours(1)) }
        $script:xml = $script:stick.VirtualBoxXml
        $script:copy = Join-Path $script:stick.Backups 'VirtualBox\VirtualBox.xml.previous.launcher-backup'
        $script:removed = Join-Path $script:stick.Backups 'removed\20261112-101530-123'
        $script:now = [IO.File]::ReadAllText($script:xml)
        $script:before = $script:now.Replace('version="1.12-windows"', 'version="1.12-windows" before="1"')
        $script:new = $script:now.Replace('version="1.12-windows"', 'version="1.12-windows" new="1"')
        $script:questions = [Collections.Generic.List[string]]::new()
    }
    AfterEach { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force }

    BeforeAll {
        # Return the text of each file in $Paths, '-' for one that is missing.
        function Get-TestFileText {
            param([string[]]$Paths)
            foreach ($path in $Paths) { if ([IO.File]::Exists($path)) { [IO.File]::ReadAllText($path) } else { '-' } }
        }
    }

    It 'asks about <Case> with what a Yes puts aside, does exactly the step on Yes, keeps what it removes and starts the VM' -ForEach @(
        @{ Case = 'a new version beside a whole file'; File = 'xml'; Setup = @{ Tmp = 'new' }
            Step = 'remove VirtualBox.xml.pvm-tmp; VirtualBox.xml itself is whole'
            PutAside = 'VirtualBox.xml stays as it is.'
            After = @{ File = 'now'; Tmp = '-'; Old = '-' }; Removed = @{ Tmp = 'new' }
        }
        @{ Case = 'both copies beside a whole file'; File = 'xml'; Setup = @{ Tmp = 'new'; Old = 'before' }
            Step = 'remove VirtualBox.xml.pvm-tmp and VirtualBox.xml.pvm-old; VirtualBox.xml itself is whole'
            PutAside = 'VirtualBox.xml stays as it is.'
            After = @{ File = 'now'; Tmp = '-'; Old = '-' }; Removed = @{ Tmp = 'new'; Old = 'before' }
        }
        @{ Case = 'the version before beside the file'; File = 'xml'; Setup = @{ Old = 'before' }
            Step = 'remove VirtualBox.xml, then rename VirtualBox.xml.pvm-old back to VirtualBox.xml, which holds the version before the write'
            PutAside = 'A Yes puts aside VirtualBox.xml as it is now, with all that was written to it since that write.'
            After = @{ File = 'before'; Tmp = '-'; Old = '-' }; Removed = @{ File = 'now' }
        }
        @{ Case = 'the version before and a new version without the file'; File = 'xml'; Setup = @{ File = $null; Tmp = 'new'; Old = 'before' }
            Step = 'rename VirtualBox.xml.pvm-old back to VirtualBox.xml and remove VirtualBox.xml.pvm-tmp'
            PutAside = 'A Yes puts aside VirtualBox.xml.pvm-tmp, the new version that was not in place yet.'
            After = @{ File = 'before'; Tmp = '-'; Old = '-' }; Removed = @{ Tmp = 'new' }
        }
        @{ Case = 'the version before alone'; File = 'xml'; Setup = @{ File = $null; Old = 'before' }
            Step = 'rename VirtualBox.xml.pvm-old back to VirtualBox.xml'
            PutAside = 'Nothing is put aside.'
            After = @{ File = 'before'; Tmp = '-'; Old = '-' }; Removed = @{}
        }
        @{ Case = 'a new version alone'; File = 'xml'; Setup = @{ File = $null; Tmp = 'new' }
            Step = 'remove VirtualBox.xml.pvm-tmp, which may be incomplete'
            PutAside = 'A Yes puts aside VirtualBox.xml.pvm-tmp, which may be incomplete; VirtualBox.xml stays missing.'
            After = @{ File = '-'; Tmp = '-'; Old = '-' }; Removed = @{ Tmp = 'new' }
        }
        @{ Case = 'a version before beside a copy that equals a copy made now'; File = 'copy'; Setup = @{ File = 'before'; Old = 'now' }
            Step = 'remove VirtualBox.xml.previous.launcher-backup.pvm-old, which holds a copy of the file as it is now; VirtualBox.xml.previous.launcher-backup itself is whole'
            PutAside = 'VirtualBox.xml.previous.launcher-backup stays as it is.'
            After = @{ File = 'before'; Tmp = '-'; Old = '-' }; Removed = @{ Old = 'now' }
        }
        @{ Case = 'a copy put back whose swap stopped between the two renames'; File = 'copy'; Setup = @{ File = $null; Tmp = 'before'; Old = 'now' }
            Step = 'rename VirtualBox.xml.previous.launcher-backup.pvm-tmp to VirtualBox.xml.previous.launcher-backup and remove VirtualBox.xml.previous.launcher-backup.pvm-old, which holds a copy of the file as it is now'
            PutAside = 'A Yes puts aside VirtualBox.xml.previous.launcher-backup.pvm-old, which holds the same as a copy of VirtualBox.xml made now.'
            After = @{ File = 'before'; Tmp = '-'; Old = '-' }; Removed = @{ Old = 'now' }
        }
    ) {
        $path = if ($File -eq 'xml') { $script:xml } else { $script:copy }
        $paths = @{ File = $path; Tmp = "$path.pvm-tmp"; Old = "$path.pvm-old" }
        $texts = @{ now = $script:now; before = $script:before; new = $script:new }
        if ($File -eq 'copy' -and -not $Setup.ContainsKey('File')) { throw 'A copy case names its file.' }
        foreach ($key in 'File', 'Tmp', 'Old') {
            if (-not $Setup.ContainsKey($key)) { continue }
            if ($null -eq $Setup[$key]) { Remove-Item -LiteralPath $paths[$key] -ErrorAction SilentlyContinue }
            else { Write-TestFile -Path $paths[$key] -Text $texts[$Setup[$key]] }
        }
        $problem = "A write of $path did not finish. To set it right, $Step."
        $relative = $path.Substring($script:stick.Root.Length + 1)
        $aside = if ($Removed.Count) { " A Yes moves each file it removes to $script:removed rather than delete it." } else { '' }

        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskFix { param($Question, $Caption) $script:questions.Add("$Caption|$Question"); $true }

        $result.ExitCode | Should -Be 0 -Because $result.Message
        @($script:questions) | Should -BeExactly @("Portable VM|$problem`n`n$PutAside$aside`n`nDo it now?")
        foreach ($key in 'File', 'Tmp', 'Old') {
            $expected = if ($After[$key] -eq '-') { '-' } else { $texts[$After[$key]] }
            Get-TestFileText -Paths $paths[$key] | Should -BeExactly $expected -Because "$key after the fix"
        }
        $kept = @(if (Test-Path -LiteralPath $script:removed) { Get-ChildItem -LiteralPath $script:removed -Recurse -File | ForEach-Object { $_.FullName.Substring($script:removed.Length + 1) } })
        $names = @{ File = $relative; Tmp = "$relative.pvm-tmp"; Old = "$relative.pvm-old" }
        @($kept | Sort-Object) | Should -BeExactly @($Removed.Keys | ForEach-Object { $names[$_] } | Sort-Object)
        foreach ($key in $Removed.Keys) { Get-TestFileText -Paths (Join-Path $script:removed $names[$key]) | Should -BeExactly $texts[$Removed[$key]] }
        $log = Get-TestLog -Path $script:stick.Log
        $log | Should -Contain "Fix confirmed: $problem"
        foreach ($key in $Removed.Keys) { $log | Should -Contain "Moved aside: $($paths[$key]) -> $(Join-Path $script:removed $names[$key])" }
        Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 1 -Exactly
    }

    It 'stops as before and changes nothing when the answer is <Case>' -ForEach @(
        @{ Case = 'No'; Ask = { $false } }
        @{ Case = 'a closed box'; Ask = { $null } }
        @{ Case = 'a stray text'; Ask = { 'yes' } }
        @{ Case = 'two Yes'; Ask = { $true; $true } }
        @{ Case = 'missing, as there is no way to ask'; Ask = $null }
    ) {
        Write-TestFile -Path "$script:xml.pvm-old" -Text $script:before
        $tree = Get-TestTreeHash -Root $script:stick.Root
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskFix $Ask
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly ("A write of $script:xml did not finish. To set it right, remove VirtualBox.xml, then rename VirtualBox.xml.pvm-old back to VirtualBox.xml, " +
            'which holds the version before the write. Nothing was started.')
        $after = Get-TestTreeHash -Root $script:stick.Root
        @($after.Keys | Sort-Object) | Should -BeExactly @($tree.Keys | Sort-Object)
        foreach ($key in $tree.Keys) { $after[$key] | Should -BeExactly $tree[$key] }
        Get-TestLog -Path $script:stick.Log | Where-Object { $_ -like 'Fix confirmed*' -or $_ -like 'Moved aside*' -or $_ -like 'Renamed*' } | Should -BeNullOrEmpty
        Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
    }

    It 'asks nothing and changes nothing, a dry run too, while <Case> runs' -ForEach @(
        @{ Case = 'a VM in VMware'; Setup = { $script:testProcesses = @([pscustomobject]@{ Name = 'vmware-vmx.exe'; CommandLine = $null }) } }
        @{ Case = 'VMware Workstation'; Setup = { $script:testProcesses = @([pscustomobject]@{ Name = 'vmware.exe'; CommandLine = $null }) } }
        @{ Case = 'VirtualBox'; Setup = { $script:testProcesses = @([pscustomobject]@{ Name = 'VirtualBox.exe'; CommandLine = $null }) } }
        @{ Case = 'a VM in VirtualBox'; Setup = { $script:testProcesses = @([pscustomobject]@{ Name = 'VBoxHeadless.exe'; CommandLine = $null }) } }
        @{ Case = 'VirtualBox''s background service'; Setup = { Mock -ModuleName PortableVM Invoke-PvmTestProcess { $true } -ParameterFilter { $Name -eq 'VBoxSVC' } } }
    ) {
        & $Setup
        Write-TestFile -Path "$script:xml.pvm-old" -Text $script:before
        $tree = Get-TestTreeHash -Root $script:stick.Root
        $expected = ("A write of $script:xml did not finish. To set it right, remove VirtualBox.xml, then rename VirtualBox.xml.pvm-old back to VirtualBox.xml, " +
            'which holds the version before the write. The launcher offers to do this only while VMware and VirtualBox are closed. Nothing was started.')
        foreach ($dryRun in $false, $true) {
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$dryRun -AskFix { throw 'Nothing must be asked.' }
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly $expected
        }
        $after = Get-TestTreeHash -Root $script:stick.Root
        @($after.Keys | Sort-Object) | Should -BeExactly @($tree.Keys | Sort-Object)
        foreach ($key in $tree.Keys) { $after[$key] | Should -BeExactly $tree[$key] }
        Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
    }

    It 'puts back the version before of the VMware descriptor on Yes, then points it at the stick and keeps its copies in the same start' {
        $disarmed = (Get-TestDescriptorText).Replace('\\.\PhysicalDrive1', '\\.\PortableVM-disarmed')
        Rename-Item -LiteralPath $script:stick.VMwareDisk -NewName 'stick.vmdk.pvm-old'
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskFix { $true }
        $result.ExitCode | Should -Be 0 -Because $result.Message
        "$($script:stick.VMwareDisk).pvm-old" | Should -Not -Exist
        [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeLike '*RW 2500000 FLAT "\\.\PortableVM-disarmed" 0*'
        [IO.File]::ReadAllText((Join-Path $script:stick.Backups 'VMware\stick.vmdk.orig')) | Should -BeExactly $disarmed
        # The disarm after the VM ended kept the armed version as the version before, disarmed.
        [IO.File]::ReadAllText((Join-Path $script:stick.Backups 'VMware\stick.vmdk.previous.orig')) | Should -BeExactly (Get-TestStickDescriptorText).Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed')
        $log = Get-TestLog -Path $script:stick.Log
        $log | Should -Contain "Renamed: $($script:stick.VMwareDisk).pvm-old -> $($script:stick.VMwareDisk)"
        $log | Should -Contain 'stick.vmdk: rewritten because the disk device, a size and the number of extents differ'
        Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 1 -Exactly
    }

    It 'asks once for each leftover, in order, and stops at the first No with that one''s step' {
        Write-TestFile -Path "$($script:stick.VMwareDisk).pvm-tmp" -Text 'x'
        Write-TestFile -Path "$script:xml.pvm-tmp" -Text $script:new
        $script:answers = [Collections.Generic.Queue[bool]]::new([bool[]]@($true, $false))
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskFix { param($Question) $script:questions.Add($Question); $script:answers.Dequeue() }
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly "A write of $script:xml did not finish. To set it right, remove VirtualBox.xml.pvm-tmp; VirtualBox.xml itself is whole. Nothing was started."
        $script:questions.Count | Should -Be 2
        $script:questions[0] | Should -BeLike "A write of $($script:stick.VMwareDisk) did not finish.*"
        $script:questions[1] | Should -BeLike "A write of $script:xml did not finish.*"
        "$($script:stick.VMwareDisk).pvm-tmp" | Should -Not -Exist
        Join-Path $script:removed 'VMware\stick.vmdk.pvm-tmp' | Should -Exist
        "$script:xml.pvm-tmp" | Should -Exist
        Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly

        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskFix { $true }
        $result.ExitCode | Should -Be 0 -Because $result.Message
        "$script:xml.pvm-tmp" | Should -Not -Exist
        Join-Path $script:removed 'VirtualBox\VirtualBox.xml.pvm-tmp' | Should -Exist
        Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 1 -Exactly
    }

    It 'checks the copies of a file against the file as the fix left it' {
        # The version before goes back in place of VirtualBox.xml; its copy below the backups
        # holds that version, so the copy's step is to remove the old version beside it.
        Write-TestFile -Path "$script:xml.pvm-old" -Text $script:before
        Write-TestFile -Path $script:copy -Text $script:new
        Write-TestFile -Path "$script:copy.pvm-old" -Text $script:before
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskFix { param($Question) $script:questions.Add($Question); $true }
        $result.ExitCode | Should -Be 0 -Because $result.Message
        $script:questions.Count | Should -Be 2
        $script:questions[1] | Should -BeLike "A write of $script:copy did not finish. To set it right, remove VirtualBox.xml.previous.launcher-backup.pvm-old, which holds a copy of the file as it is now;*"
        [IO.File]::ReadAllText($script:xml) | Should -BeExactly $script:before
        [IO.File]::ReadAllText($script:copy) | Should -BeExactly $script:new
        "$script:copy.pvm-old" | Should -Not -Exist
    }

    It 'asks nothing in a dry run, changes nothing, logs that a real start would ask and ends with the step as a No would' {
        Write-TestFile -Path "$script:xml.pvm-old" -Text $script:before
        $tree = Get-TestTreeHash -Root $script:stick.Root
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun -AskFix { throw 'A dry run must not ask.' }
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly ("A write of $script:xml did not finish. To set it right, remove VirtualBox.xml, then rename VirtualBox.xml.pvm-old back to VirtualBox.xml, " +
            'which holds the version before the write. Nothing was started.')
        $after = Get-TestTreeHash -Root $script:stick.Root
        @($after.Keys | Sort-Object) | Should -BeExactly @($tree.Keys | Sort-Object)
        foreach ($key in $tree.Keys) { $after[$key] | Should -BeExactly $tree[$key] }
        Get-TestLog -Path $script:stick.Log | Should -Contain ("DRY RUN - a real start would ask whether to set it right: A write of $script:xml did not finish. To set it right, " +
            'remove VirtualBox.xml, then rename VirtualBox.xml.pvm-old back to VirtualBox.xml, which holds the version before the write.')
        Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
    }

    It 'stops with the step that is left when the fix fails halfway, and the next start offers that step' {
        Write-TestFile -Path "$script:xml.pvm-old" -Text $script:before
        $script:failRename = $true
        Mock -ModuleName PortableVM Move-PvmLeftoverFile {
            if ($script:failRename -and $Destination -eq $script:xml) { throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020) }
            [IO.File]::Move($Path, $Destination)
        }
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskFix { $true }
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly ("The launcher could not finish setting right the write of $script:xml, because it is open in another program. " +
            "A write of $script:xml did not finish. To set it right, rename VirtualBox.xml.pvm-old back to VirtualBox.xml. Nothing was started.")
        $script:xml | Should -Not -Exist
        Join-Path $script:removed 'VirtualBox\VirtualBox.xml' | Should -Exist
        Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly

        $script:failRename = $false
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskFix { param($Question) $script:questions.Add($Question); $true }
        $result.ExitCode | Should -Be 0 -Because $result.Message
        $script:questions[0] | Should -BeExactly "A write of $script:xml did not finish. To set it right, rename VirtualBox.xml.pvm-old back to VirtualBox.xml.`n`nNothing is put aside.`n`nDo it now?"
        [IO.File]::ReadAllText($script:xml) | Should -BeExactly $script:before
        Get-TestLog -Path $script:stick.Log | Should -Contain "Renamed: $script:xml.pvm-old -> $script:xml"
    }

    It 'asks nothing, a dry run too, when it cannot tell which version to keep: <Case>' -ForEach @(
        @{ Case = 'the file of a copy is missing'; Setup = {
                Write-TestFile -Path $script:copy -Text $script:new
                Write-TestFile -Path "$script:copy.pvm-old" -Text $script:before
                Remove-Item -LiteralPath $script:xml
            }
            Message = 'A write of <copy> did not finish, and <xml>, which it is a copy of, is missing, so the launcher cannot tell which version of the copy to keep.*'
        }
        @{ Case = 'a folder has the name of the file of a copy'; Setup = {
                Write-TestFile -Path $script:copy -Text $script:new
                Write-TestFile -Path "$script:copy.pvm-old" -Text $script:before
                Remove-Item -LiteralPath $script:xml
                $null = New-Item -ItemType Directory -Path $script:xml
            }
            Message = 'A write of <copy> did not finish, and a folder has the name of <xml>, which it is a copy of,*'
        }
    ) {
        & $Setup
        $expected = $Message.Replace('<copy>', $script:copy).Replace('<xml>', $script:xml)
        foreach ($dryRun in $false, $true) {
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$dryRun -AskFix { throw 'Nothing must be asked.' }
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike $expected
        }
        Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
    }

    It 'refuses a step that would touch any file but the one written and its two copies' {
        Write-TestFile -Path "$script:xml.pvm-tmp" -Text $script:new
        $other = Join-Path $script:stick.Root 'VMware\Test VM.vmx'
        $tree = Get-TestTreeHash -Root $script:stick.Root
        InModuleScope PortableVM -Parameters @{ Stick = $script:stick; Xml = $script:xml; Other = $other } {
            param($Stick, $Xml, $Other)
            $context = [pscustomobject]@{ Root = $Stick.Root; Backups = $Stick.Backups; LogPath = $Stick.Log; RemovedFolder = '' }
            foreach ($action in @([pscustomobject]@{ Do = 'Remove'; Path = $Other; To = '' }, [pscustomobject]@{ Do = 'Rename'; Path = "$Xml.pvm-tmp"; To = $Other })) {
                $step = [pscustomobject]@{ Path = $Xml; Problem = 'x'; PutAside = 'x'; Actions = @($action) }
                { Repair-PvmLeftover -Context $context -Step $step } | Should -Throw '*touches only*'
            }
        }
        $after = Get-TestTreeHash -Root $script:stick.Root
        @($after.Keys | Sort-Object) | Should -BeExactly @($tree.Keys | Sort-Object)
    }
}

Describe 'The VM''s own files' {
    Context 'in the .vmx' {
        It 'reads the attached disk files: <Case>' -ForEach @(
            @{ Case = 'a present SCSI disk'; Lines = @('scsi0.virtualDev = "lsisas1068"', 'scsi0:0.fileName = "stick.vmdk"', 'scsi0:0.present = "TRUE"'); Expect = @('scsi0:0|scsi|lsisas1068|<folder>stick.vmdk') }
            @{ Case = 'a disk that is not present'; Lines = @('sata0:0.fileName = "stick.vmdk"', 'sata0:0.present = "FALSE"'); Expect = @() }
            @{ Case = 'a disk without a present line'; Lines = @('sata0:0.fileName = "stick.vmdk"'); Expect = @() }
            @{ Case = 'a disk on a controller that is switched off'; Lines = @('sata0.present = "FALSE"', 'sata0:0.fileName = "stick.vmdk"', 'sata0:0.present = "TRUE"'); Expect = @() }
            @{ Case = 'a CD drive'; Lines = @('ide1:0.fileName = "disc.vmdk"', 'ide1:0.present = "TRUE"', 'ide1:0.deviceType = "cdrom-image"'); Expect = @() }
            @{ Case = 'an image that is no .vmdk'; Lines = @('sata0:1.fileName = "disc.iso"', 'sata0:1.present = "TRUE"'); Expect = @() }
            @{ Case = 'disks on SATA, NVMe and IDE, in any case'; Lines = @('SATA0:0.fileName = "a.vmdk"', 'sata0:0.present = "true"', 'nvme0:0.fileName = "b.VMDK"', 'nvme0:0.present = "TRUE"',
                    'ide0:1.fileName = "c.vmdk"', 'ide0:1.present = "TRUE"')
                Expect = @('ide0:1|ide||<folder>c.vmdk', 'nvme0:0|nvme||<folder>b.VMDK', 'sata0:0|sata||<folder>a.vmdk')
            }
            @{ Case = 'a path in a folder below'; Lines = @('scsi0:0.fileName = "disks\stick.vmdk"', 'scsi0:0.present = "TRUE"'); Expect = @('scsi0:0|scsi||<folder>disks<sep>stick.vmdk') }
        ) {
            $vmx = Join-Path $TestDrive 'vmx\Test VM.vmx'
            $values = ConvertFrom-PvmVmxText -Text ((@($Lines) + '') -join "`r`n")
            $separator = [string][IO.Path]::DirectorySeparatorChar
            $folder = (Split-Path $vmx) + $separator
            @(Get-PvmVmxDisk -Values $values -Vmx $vmx | ForEach-Object { "$($_.Key)|$($_.Bus)|$($_.VirtualDev)|$($_.Path)" }) |
                Should -BeExactly @($Expect | ForEach-Object { $_.Replace('<folder>', $folder).Replace('<sep>', $separator) })
        }
    }

    Context 'in the .vbox' {
        # A stick folder at a drive root: E: now, and the .vbox may still name the letter of
        # another PC. A path counts as on the stick when it has the stick's letter now, or when
        # its file is there; any other path on another drive stays where it is.
        It 'reads a location with a drive letter, the stick folder being a drive root: <Case>' -ForEach @(
            @{ Case = 'the old letter of a file on the stick'; Location = 'Q:\VirtualBox\Test VM\stick.vmdk'; OnStick = $true }
            @{ Case = 'the stick''s letter now, file missing'; Location = 'E:\VirtualBox\Test VM\new.vmdk'; OnStick = $true }
            @{ Case = 'another drive, no such file on the stick'; Location = 'C:\VMs\stick.vmdk'; OnStick = $false }
        ) {
            $root = Join-Path $TestDrive 'root-stick'
            $vbox = Join-Path $root 'VirtualBox\Test VM\Test VM.vbox'
            Write-TestFile -Path (Join-Path $root 'VirtualBox\Test VM\stick.vmdk') -Text (Get-TestDescriptorText)
            $document = New-Object System.Xml.XmlDocument
            $document.LoadXml((@('<VirtualBox xmlns="http://www.virtualbox.org/"><Machine uuid="{5ca1ab1e-0000-4000-8000-000000000001}">',
                        "<MediaRegistry><HardDisks><HardDisk uuid=`"{5ca1ab1e-0000-4000-8000-000000000002}`" location=`"$Location`"/></HardDisks></MediaRegistry>",
                        '<StorageControllers><StorageController name="SATA" useHostIOCache="true"><AttachedDevice type="HardDisk"><Image uuid="{5ca1ab1e-0000-4000-8000-000000000002}"/></AttachedDevice>',
                        '</StorageController></StorageControllers></Machine></VirtualBox>') -join ''))
            $read = Get-PvmVboxDisk -Document $document -Vbox $vbox -Root $root -Location ([pscustomobject]@{ Kind = 'DriveLetter'; Letter = 'E'; Path = 'E:\' })
            $read.Reason | Should -BeNullOrEmpty
            @($read.Disks).Count | Should -Be 1
            Test-PvmBelowStick -Root $root -Path $read.Disks[0].Path | Should -Be $OnStick
            if ($OnStick) { $read.Disks[0].Path | Should -BeExactly (Join-PvmStickPath -Root $root -Path $Location.Substring(3)) }
        }
    }

    Context 'in a disk file' {
        It 'takes <Target> for a raw disk: <Raw>' -ForEach @(
            @{ Target = '\\.\PhysicalDrive2'; Raw = $true }
            @{ Target = '\\?\PhysicalDrive2'; Raw = $true }
            @{ Target = '\\.\PortableVM-disarmed'; Raw = $true }
            @{ Target = '\\?\Volume{5ca1ab1e-0000-4000-8000-000000000003}'; Raw = $true }
            @{ Target = '\\?\C:\disks\stick.img'; Raw = $false }
            @{ Target = '\\.\c:\disks\stick.img'; Raw = $false }
            @{ Target = '\\?\UNC\server\share\stick.img'; Raw = $false }
        ) {
            Test-PvmRawDeviceTarget -Target $Target | Should -Be $Raw
        }
    }

    Context 'in a start' {
        AfterEach { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force }

        It 'takes the disk file from the <Program> file when the settings leave it out, and points it at the stick' -ForEach @(
            @{ Program = 'VMware'; Change = @{ VMwareDisk = $null } }
            @{ Program = 'VirtualBox'; Change = @{ VirtualBoxDisk = $null; VirtualBoxVmUuid = $null } }
        ) {
            $script:stick = Initialize-TestStick -Name 'own-files' -Change $Change
            Set-TestPc -Stick $script:stick -Installed $Program
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            $disk = if ($Program -eq 'VMware') { $script:stick.VMwareDisk } else { $script:stick.VirtualBoxDisk }
            [IO.File]::ReadAllText($disk) | Should -BeLike '*FLAT "\\.\PortableVM-disarmed" 0*'
            if ($Program -eq 'VirtualBox') {
                Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'startvm' -and $ArgumentList[1] -eq $script:uuid }
            } else {
                Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 1 -Exactly
            }
        }

        It 'stops, a dry run too, and writes nothing, when <Case>' -ForEach @(
            @{ Case = 'VMwareDisk names a file that the .vmx does not attach'; Installed = 'VMware'; Change = @{ VMwareDisk = 'VMware\other.vmdk' }; Setup = {}
                Message = 'VMwareDisk in settings.psd1 names <root>\VMware\other.vmdk, but the VM''s VMware file <vmx> does not attach it; it attaches <vmwaredisk>. Correct VMwareDisk, or remove it so that the launcher takes the disk file from <vmx>. Nothing was started.'
            }
            @{ Case = 'the .vmx attaches two raw disks and VMwareDisk is not set'; Installed = 'VMware'; Change = @{ VMwareDisk = $null }; Setup = {
                    Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Add 'scsi0:1.fileName = "second.vmdk"', 'scsi0:1.present = "TRUE"')
                    Write-TestFile -Path (Join-Path (Split-Path $script:stick.VMwareDisk) 'second.vmdk') -Text (Get-TestDescriptorText)
                }
                Message = 'The VM''s VMware file <vmx> attaches more than one raw-disk file (<vmwaredisk>, <root>\VMware\second.vmdk). Set VMwareDisk in settings.psd1 to the one the launcher should point at the stick. Nothing was started.'
            }
            @{ Case = 'the .vmx attaches no raw disk and VMwareDisk is not set'; Installed = 'VMware'; Change = @{ VMwareDisk = $null }; Setup = {
                    Write-TestFile -Path $script:stick.VMwareDisk -Text (Get-TestDescriptorText).Replace('"\\.\PhysicalDrive1"', '"stick-flat.vmdk"')
                }
                Message = 'The VM''s VMware file <vmx> attaches no raw-disk file, so the launcher cannot tell which file to point at the stick; it attaches <vmwaredisk>. Attach the stick''s disk file in VMware, then start the VM again. Nothing was started.'
            }
            @{ Case = 'the .vmx attaches a disk file outside the stick folder'; Installed = 'VMware'; Change = @{ VMwareDisk = $null }; Setup = {
                    Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'scsi0:0.fileName' -Add "scsi0:0.fileName = `"$(Join-Path $TestDrive 'elsewhere\stick.vmdk')`"")
                }
                Message = 'The VM''s VMware file <vmx> attaches the disk file <testdrive>\elsewhere\stick.vmdk, which is not below the stick folder <root>, so the launcher does not point it at the stick. Attach the stick''s disk file from below the stick folder in VMware, then start the VM again. Nothing was started.'
            }
            @{ Case = 'VirtualBoxVmUuid differs from the .vbox''s UUID'; Installed = 'VirtualBox'; Change = @{ VirtualBoxVmUuid = '5ca1ab1e-0000-4000-8000-0000000000ff' }; Setup = {}
                Message = 'VirtualBoxVmUuid in settings.psd1 is 5ca1ab1e-0000-4000-8000-0000000000ff, but the VM''s .vbox file <vbox> has the UUID 5ca1ab1e-0000-4000-8000-000000000001. Correct VirtualBoxVmUuid, or remove it so that the launcher takes the UUID from the .vbox file. Nothing was started.'
            }
            @{ Case = 'VirtualBoxDisk names a file that the .vbox does not attach'; Installed = 'VirtualBox'; Change = @{ VirtualBoxDisk = 'VirtualBox\Test VM\other.vmdk' }; Setup = {}
                Message = 'VirtualBoxDisk in settings.psd1 names <root>\VirtualBox\Test VM\other.vmdk, but the VM''s VirtualBox file <vbox> does not attach it; it attaches <vboxdisk>. Correct VirtualBoxDisk, or remove it so that the launcher takes the disk file from <vbox>. Nothing was started.'
            }
            @{ Case = 'the .vbox attaches a disk that its media registry does not list'; Installed = 'VirtualBox'; Change = @{}; Setup = {
                    [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('<Image uuid="{5ca1ab1e-0000-4000-8000-000000000002}"/>', '<Image uuid="{5ca1ab1e-0000-4000-8000-000000000009}"/>'))
                }
                Message = 'The launcher cannot tell which disk file the VM''s .vbox file <vbox> uses, because it attaches a hard disk that its media registry does not list. Nothing was started.'
            }
            @{ Case = 'host I/O cache is off'; Installed = 'VirtualBox'; Change = @{}; Setup = {
                    [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('useHostIOCache="true"', 'useHostIOCache="false"'))
                }
                Message = 'Host I/O cache is off for the storage controller SATA in VirtualBox, which holds the VM''s stick disk. Then VirtualBox takes the stick''s volumes away from Windows, the launcher''s own folder too. Turn on "Use Host I/O Cache" for that controller in the VM''s storage settings in VirtualBox, then start the VM again. Nothing was started.'
            }
            @{ Case = 'the .vbox does not say whether host I/O cache is on'; Installed = 'VirtualBox'; Change = @{}; Setup = {
                    [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace(' useHostIOCache="true"', ''))
                }
                Message = 'Host I/O cache is off for the storage controller SATA in VirtualBox, which holds the VM''s stick disk. Then VirtualBox takes the stick''s volumes away from Windows, the launcher''s own folder too. Turn on "Use Host I/O Cache" for that controller in the VM''s storage settings in VirtualBox, then start the VM again. Nothing was started.'
            }
            @{ Case = 'the stick disk has a bandwidth group'; Installed = 'VirtualBox'; Change = @{}; Setup = {
                    [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('<AttachedDevice type="HardDisk"', '<AttachedDevice type="HardDisk" bandwidthGroup="slow"'))
                }
                Message = 'The VM''s stick disk in VirtualBox has the bandwidth group slow, with which VirtualBox takes the stick''s volumes away from Windows. Set its bandwidth group to none in VirtualBox, then start the VM again. Nothing was started.'
            }
            @{ Case = 'Windows has mounted a partition in the VM''s part of the stick'; Installed = 'VirtualBox'; Change = @{}; Setup = {
                    Mock -ModuleName PortableVM Invoke-PvmGetDiskPartition {
                        Get-TestPartition -Change @{ Offset = [uint64]2048 * 512; Size = [uint64]100000 * 512; DriveLetter = [char]'K'; AccessPaths = @('K:\', '\\?\Volume{5ca1ab1e-0000-4000-8000-000000000008}\') }
                        Get-TestPartition -Change @{ Offset = [uint64]102048 * 512; Size = [uint64]100000 * 512; DriveLetter = [char]0; AccessPaths = @('\\?\Volume{5ca1ab1e-0000-4000-8000-000000000007}\') }
                        Get-TestPartition -Change @{ DriveLetter = [char]$script:testStick.Letter; AccessPaths = @("$($script:testStick.Letter):\") }
                    } -ParameterFilter { $Number -eq 3 }
                }
                Message = 'Windows has mounted a partition in the part of the stick that the VM uses (K:\). VirtualBox would take it away from Windows, or the guest would write into it while Windows uses it. Remove its drive letter or folder path in Disk Management, then start the VM again. Nothing was started.'
            }
            @{ Case = 'Windows has mounted a partition in the VM''s part of the stick, in a VMware start'; Installed = 'VMware'; Change = @{}; Setup = {
                    Mock -ModuleName PortableVM Invoke-PvmGetDiskPartition {
                        Get-TestPartition -Change @{ Offset = [uint64]2048 * 512; Size = [uint64]100000 * 512; DriveLetter = [char]'K'; AccessPaths = @('K:\', '\\?\Volume{5ca1ab1e-0000-4000-8000-000000000008}\') }
                        Get-TestPartition -Change @{ DriveLetter = [char]$script:testStick.Letter; AccessPaths = @("$($script:testStick.Letter):\") }
                    } -ParameterFilter { $Number -eq 3 }
                }
                Message = 'Windows has mounted a partition in the part of the stick that the VM uses (K:\), and the guest could not write to it while Windows uses it. Remove its drive letter or folder path in Disk Management, then start the VM again. Nothing was started.'
            }
            @{ Case = 'the stick''s partitions cannot be read, in a VMware start'; Installed = 'VMware'; Change = @{}; Setup = {
                    Mock -ModuleName PortableVM Invoke-PvmGetDiskPartition { throw [UnauthorizedAccessException]::new('Access denied.') } -ParameterFilter { $Number -eq 3 }
                }
                Message = 'The launcher cannot tell which partitions of the stick Windows has mounted, because access is denied. Nothing was started.'
            }
            @{ Case = 'the stick''s partitions cannot be read'; Installed = 'VirtualBox'; Change = @{}; Setup = {
                    Mock -ModuleName PortableVM Invoke-PvmGetDiskPartition { throw [UnauthorizedAccessException]::new('Access denied.') } -ParameterFilter { $Number -eq 3 }
                }
                Message = 'The launcher cannot tell which partitions of the stick Windows has mounted, because access is denied. Nothing was started.'
            }
        ) {
            $script:stick = Initialize-TestStick -Name 'own-files' -Change $Change
            Set-TestPc -Stick $script:stick -Installed $Installed
            & $Setup
            $expected = $Message.Replace('<root>', $script:stick.Root).Replace('<vmx>', $script:stick.Vmx).Replace('<vbox>', $script:stick.Vbox).Replace('<vmwaredisk>', $script:stick.VMwareDisk).
            Replace('<vboxdisk>', $script:stick.VirtualBoxDisk).Replace('<testdrive>', "$TestDrive").Replace('\', [string][IO.Path]::DirectorySeparatorChar)
            if ($Case -like '*partition*') { $expected = $Message }
            $tree = Get-TestTreeHash -Root $script:stick.Root
            foreach ($dryRun in $false, $true) {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$dryRun -AskResume { $true }
                $result.ExitCode | Should -Be 1
                $result.Message | Should -BeExactly $expected
            }
            $after = Get-TestTreeHash -Root $script:stick.Root
            @($after.Keys | Sort-Object) | Should -BeExactly @($tree.Keys | Sort-Object)
            foreach ($key in $tree.Keys) { $after[$key] | Should -BeExactly $tree[$key] }
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
        }

        It 'creates a missing VMware disk file where the .vmx names it, with the adapter type of its <Case>' -ForEach @(
            @{ Case = 'SCSI controller'; Lines = @('scsi0:0.fileName = "stick.vmdk"', 'scsi0:0.present = "TRUE"'); Adapter = 'lsilogic' }
            @{ Case = 'BusLogic controller'; Lines = @('scsi0.virtualDev = "buslogic"', 'scsi0:0.fileName = "stick.vmdk"', 'scsi0:0.present = "TRUE"'); Adapter = 'buslogic' }
            @{ Case = 'SATA controller'; Lines = @('sata0:0.fileName = "stick.vmdk"', 'sata0:0.present = "TRUE"'); Adapter = 'ide' }
        ) {
            $script:stick = Initialize-TestStick -Name 'own-files' -Change @{ VMwareDisk = $null }
            Set-TestPc -Stick $script:stick -Installed 'VMware'
            Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'scsi0:0.fileName', 'scsi0:0.present' -Add $Lines)
            Remove-Item -LiteralPath $script:stick.VMwareDisk
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeLike "*ddb.adapterType = `"$Adapter`"*"
            Get-TestLog -Path $script:stick.Log | Should -Contain 'Creating stick.vmdk -> RW 2500000 FLAT "\\.\PhysicalDrive3" 0 | RW 1400000 ZERO'
        }

        It 'stops, a dry run too, at a disk file whose extent names a file through a drive letter' {
            $script:stick = Initialize-TestStick -Name 'own-files'
            Set-TestPc -Stick $script:stick -Installed 'VMware'
            Write-TestFile -Path $script:stick.VMwareDisk -Text (Get-TestDescriptorText).Replace('"\\.\PhysicalDrive1"', '"\\?\C:\disks\stick.img"')
            $before = [IO.File]::ReadAllText($script:stick.VMwareDisk)
            foreach ($dryRun in $false, $true) {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$dryRun
                $result.ExitCode | Should -Be 1
                $result.Message | Should -BeLike '*names a file, not a raw disk*'
            }
            [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeExactly $before
        }
    }
}

Describe 'The VM''s size' {
    Context 'by the rule' {
        It 'gives <Cores> cores, <Threads> threads and <MemoryMB> MB <Expect>' -ForEach @(
            @{ Cores = 4; Threads = 8; MemoryMB = 16384; Max = @{}; Expect = '3 CPUs, 8192 MB' }
            @{ Cores = 8; Threads = 16; MemoryMB = 32768; Max = @{}; Expect = '7 CPUs, 16384 MB' }
            @{ Cores = 2; Threads = 4; MemoryMB = 8192; Max = @{}; Expect = '2 CPUs, 4096 MB, small' }
            @{ Cores = 16; Threads = 32; MemoryMB = 65536; Max = @{}; Expect = '8 CPUs, 16384 MB' }
            @{ Cores = 16; Threads = 32; MemoryMB = 65536; Max = @{ MaxCpus = 12; MaxMemoryGB = 32 }; Expect = '12 CPUs, 32768 MB' }
            @{ Cores = 1; Threads = 2; MemoryMB = 4096; Max = @{}; Expect = '2 CPUs, 4096 MB, small' }
            @{ Cores = 1; Threads = 1; MemoryMB = 8192; Max = @{}; Expect = '1 CPUs, 4096 MB, small' }
            @{ Cores = 6; Threads = 6; MemoryMB = 12288; Max = @{}; Expect = '4 CPUs, 6144 MB' }
            @{ Cores = 4; Threads = 8; MemoryMB = 10000; Max = @{}; Expect = '3 CPUs, 4096 MB, small' }
            @{ Cores = 8; Threads = 16; MemoryMB = 20000; Max = @{}; Expect = '7 CPUs, 9984 MB' }
            @{ Cores = 24; Threads = 48; MemoryMB = 262144; Max = @{}; Expect = '8 CPUs, 16384 MB' }
        ) {
            $size = Get-PvmVmSize -Cores $Cores -Threads $Threads -MemoryMB $MemoryMB @Max
            "$($size.Cpus) CPUs, $($size.MemoryMB) MB$(if ($size.Small) { ', small' })" | Should -BeExactly $Expect
        }
    }

    Context 'in the .vmx' {
        It 'sets the size and changes nothing else: <Case>' -ForEach @(
            @{ Case = 'values, a comment after one, CRLF'; Newline = "`r`n"
                Lines = @('config.version = "8"', 'numvcpus = "6"', 'cpuid.coresPerSocket = "6"', 'memsize = "12288" # note', 'displayName = "Test VM"')
                Expect = @('config.version = "8"', 'numvcpus = "7"', 'cpuid.coresPerSocket = "7"', 'memsize = "16384" # note', 'displayName = "Test VM"')
            }
            @{ Case = 'keys missing, LF'; Newline = "`n"
                Lines = @('config.version = "8"', 'displayName = "Test VM"')
                Expect = @('config.version = "8"', 'displayName = "Test VM"', 'numvcpus = "7"', 'cpuid.coresPerSocket = "7"', 'memsize = "16384"')
            }
            @{ Case = 'keys in another case and spacing'; Newline = "`r`n"
                Lines = @('NUMVCPUS="2"', 'memSize   =   "4096"', 'cpuid.corespersocket = "1"')
                Expect = @('NUMVCPUS="7"', 'memSize   =   "16384"', 'cpuid.corespersocket = "7"')
            }
        ) {
            $text = (@($Lines) + '') -join $Newline
            $result = ConvertTo-PvmVmxSizeText -Text $text -Cpus 7 -MemoryMB 16384
            $result.Problem | Should -BeNullOrEmpty
            $result.Text | Should -BeExactly ((@($Expect) + '') -join $Newline)
        }

        It 'leaves a .vmx that sets a size key twice' {
            $result = ConvertTo-PvmVmxSizeText -Text "numvcpus = `"2`"`r`nmemsize = `"4096`"`r`nmemsize = `"8192`"`r`n" -Cpus 7 -MemoryMB 16384
            $result.Problem | Should -BeExactly 'the .vmx sets memsize more than once'
        }
    }

    Context 'in the .vbox' {
        It 'sets the size and changes nothing else: <Case>' -ForEach @(
            @{ Case = 'count and RAMSize there'; Before = '<Hardware><CPU count="6"><PAE enabled="true"/></CPU><Memory RAMSize="12288"/><BIOS><IOAPIC enabled="true"/></BIOS></Hardware>'
                After = '<Hardware><CPU count="7"><PAE enabled="true"/></CPU><Memory RAMSize="16384"/><BIOS><IOAPIC enabled="true"/></BIOS></Hardware>'
            }
            @{ Case = 'no count, as VirtualBox writes one CPU'; Before = '<Hardware><CPU><PAE enabled="true"/></CPU><Memory RAMSize="2048"/><BIOS><IOAPIC enabled="true"/></BIOS></Hardware>'
                After = '<Hardware><CPU count="7"><PAE enabled="true"/></CPU><Memory RAMSize="16384"/><BIOS><IOAPIC enabled="true"/></BIOS></Hardware>'
            }
            @{ Case = 'an empty CPU element'; Before = '<Hardware><CPU/><Memory RAMSize="2048"/><IOAPIC enabled="true"/></Hardware>'
                After = '<Hardware><CPU count="7"/><Memory RAMSize="16384"/><IOAPIC enabled="true"/></Hardware>'
            }
        ) {
            $result = ConvertTo-PvmVboxSizeText -Text "<VirtualBox><Machine>$Before</Machine></VirtualBox>`n" -Cpus 7 -MemoryMB 16384
            $result.Problem | Should -BeNullOrEmpty
            $result.Text | Should -BeExactly "<VirtualBox><Machine>$After</Machine></VirtualBox>`n"
        }

        It 'leaves a .vbox <Case>' -ForEach @(
            @{ Case = 'with snapshots'; Text = '<Machine><Hardware><CPU count="2"/><Memory RAMSize="2048"/><IOAPIC enabled="true"/></Hardware><Snapshot><Hardware><CPU count="2"/><Memory RAMSize="2048"/></Hardware></Snapshot></Machine>'
                Problem = 'the .vbox holds snapshots, whose hardware the launcher leaves as it is'
            }
            @{ Case = 'with IOAPIC off, for more than one CPU'; Text = '<Machine><Hardware><CPU count="1"/><Memory RAMSize="2048"/><BIOS><IOAPIC enabled="false"/></BIOS></Hardware></Machine>'
                Problem = 'IOAPIC is off in the .vbox, which more than one CPU needs'
            }
            @{ Case = 'without a Memory element'; Text = '<Machine><Hardware><CPU count="1"/><IOAPIC enabled="true"/></Hardware></Machine>'
                Problem = 'the .vbox has no CPU or Memory element of its own'
            }
        ) {
            (ConvertTo-PvmVboxSizeText -Text $Text -Cpus 7 -MemoryMB 16384).Problem | Should -BeExactly $Problem
        }
    }

    Context 'in a start' {
        AfterEach { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force }

        It 'sets a VMware VM''s size where it differs, keeps the .vmx as it was in its copy, logs it and starts the VM' {
            $script:stick = Initialize-TestStick -Name 'size-stick'
            Set-TestPc -Stick $script:stick -Installed 'VMware'
            $before = Get-TestVmxText -Without 'numvcpus', 'cpuid.coresPerSocket', 'memsize' -Add 'numvcpus = "6"', 'cpuid.coresPerSocket = "6"', 'memsize = "12288"'
            Write-TestFile -Path $script:stick.Vmx -Text $before
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            [IO.File]::ReadAllText($script:stick.Vmx) | Should -BeExactly $before.Replace('numvcpus = "6"', 'numvcpus = "7"').Replace('cpuid.coresPerSocket = "6"', 'cpuid.coresPerSocket = "7"').Replace('memsize = "12288"', 'memsize = "16384"')
            [IO.File]::ReadAllText((Join-Path $script:stick.Backups 'VMware\Test VM.vmx.launcher-backup')) | Should -BeExactly $before
            Get-TestLog -Path $script:stick.Log | Should -Contain 'VM size: 6 CPUs, 12288 MB -> 7 CPUs, 16384 MB (this PC: 8 cores, 16 threads, 32768 MB)'
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 1 -Exactly
        }

        It 'leaves a VMware VM of the right size alone, byte for byte, and says so' {
            $script:stick = Initialize-TestStick -Name 'size-stick'
            Set-TestPc -Stick $script:stick -Installed 'VMware'
            $written = [IO.File]::GetLastWriteTimeUtc($script:stick.Vmx)
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            [IO.File]::GetLastWriteTimeUtc($script:stick.Vmx) | Should -Be $written
            Get-TestLog -Path $script:stick.Log | Should -Contain 'VM size OK: 7 CPUs, 16384 MB'
        }

        It 'shows the change in a dry run and changes nothing' {
            $script:stick = Initialize-TestStick -Name 'size-stick'
            Set-TestPc -Stick $script:stick -Installed 'VMware'
            $before = Get-TestVmxText -Without 'numvcpus', 'cpuid.coresPerSocket', 'memsize' -Add 'numvcpus = "6"', 'cpuid.coresPerSocket = "6"', 'memsize = "12288"'
            Write-TestFile -Path $script:stick.Vmx -Text $before
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun
            $result.ExitCode | Should -Be 0 -Because $result.Message
            [IO.File]::ReadAllText($script:stick.Vmx) | Should -BeExactly $before
            Join-Path $script:stick.Backups 'VMware\Test VM.vmx.launcher-backup' | Should -Not -Exist
            Get-TestLog -Path $script:stick.Log | Should -Contain 'VM size: 6 CPUs, 12288 MB -> 7 CPUs, 16384 MB (this PC: 8 cores, 16 threads, 32768 MB)'
        }

        It 'sets the size from the settings with VmSizing Fixed' {
            $script:stick = Initialize-TestStick -Name 'size-stick' -Change @{ VmSizing = 'Fixed'; VmCpus = 4; VmMemoryGB = 6 }
            Set-TestPc -Stick $script:stick -Installed 'VMware'
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            [IO.File]::ReadAllText($script:stick.Vmx) | Should -BeLike '*numvcpus = "4"*cpuid.coresPerSocket = "4"*memsize = "6144"*'
            Get-TestLog -Path $script:stick.Log | Should -Contain 'VM size: 7 CPUs, 16384 MB -> 4 CPUs, 6144 MB (VmSizing Fixed)'
        }

        It 'notes a PC that is small for the VM, and still sets the floors' {
            $script:stick = Initialize-TestStick -Name 'size-stick'
            Set-TestPc -Stick $script:stick -Installed 'VMware'
            Mock -ModuleName PortableVM Invoke-PvmGetHostSize { [pscustomobject]@{ Cores = 2; Threads = 4; MemoryMB = 8192; FreeMB = 6000 } }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            $log = Get-TestLog -Path $script:stick.Log
            $log | Should -Contain 'VM size: 7 CPUs, 16384 MB -> 2 CPUs, 4096 MB (this PC: 2 cores, 4 threads, 8192 MB)'
            $log | Should -Contain 'Note: this PC is small for the VM; with it running, the PC keeps less than 6 GB of memory or no core of its own.'
        }

        It 'notes little free memory, <Free> MB' -ForEach @(@{ Free = 10000 }, @{ Free = 0 }) {
            $script:stick = Initialize-TestStick -Name 'size-stick'
            Set-TestPc -Stick $script:stick -Installed 'VMware'
            $script:free = $Free
            Mock -ModuleName PortableVM Invoke-PvmGetHostSize { [pscustomobject]@{ Cores = 8; Threads = 16; MemoryMB = 32768; FreeMB = $script:free } }
            $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            Get-TestLog -Path $script:stick.Log | Should -Contain 'Note: this PC has less free memory than the VM''s size and 2 GB more; close other programs if the VM is slow.'
        }

        It 'leaves a VMware VM''s size as it is, starting the VM, when <Case>' -ForEach @(
            @{ Case = 'VmSizing is Off'; Change = @{ VmSizing = 'Off' }; Setup = {}; Reason = 'VmSizing in settings.psd1 is Off' }
            @{ Case = 'this PC''s numbers cannot be read'; Change = @{}; Setup = { Mock -ModuleName PortableVM Invoke-PvmGetHostSize { throw 'No CIM.' } }
                Reason = 'this PC''s cores and memory cannot be read'
            }
            @{ Case = 'VMware Workstation is open'; Change = @{}; Setup = { $script:testProcesses = @([pscustomobject]@{ Name = 'vmware.exe'; CommandLine = $null }) }
                Reason = 'VMware Workstation is open and could write its own copy of the .vmx back'
            }
            @{ Case = 'the VM has a saved state, resumed'; Change = @{}; Setup = { Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'numvcpus' -Add 'numvcpus = "6"', 'checkpoint.vmState = "Test VM.vmss"') }
                Reason = 'the VM has a saved state, which needs the same hardware to resume'
            }
            @{ Case = 'the .vmx is read-only'; Change = @{}; Setup = {
                    Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'numvcpus' -Add 'numvcpus = "6"')
                    Set-ItemProperty -LiteralPath $script:stick.Vmx -Name IsReadOnly -Value $true
                }
                Reason = 'the .vmx, or its copy below LauncherData\backups, is read-only or a link, which the launcher does not rewrite'
            }
            @{ Case = 'the .vmx sets a size key twice'; Change = @{}; Setup = { Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'numvcpus' -Add 'numvcpus = "6"', 'numvcpus = "5"') }
                Reason = 'the .vmx sets numvcpus more than once'
            }
            @{ Case = 'the stick has no room for VMware''s memory file of the larger size'; Change = @{}; Setup = {
                    Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'memsize' -Add 'memsize = "4096"')
                    Mock -ModuleName PortableVM Invoke-PvmGetFreeSpace { [int64]8GB }
                }
                Reason = 'the stick has too little free space for VMware''s memory file of the larger size'
            }
        ) {
            $script:stick = Initialize-TestStick -Name 'size-stick' -Change $Change
            Set-TestPc -Stick $script:stick -Installed 'VMware'
            & $Setup
            $before = [IO.File]::ReadAllText($script:stick.Vmx)
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskResume { $true }
            $result.ExitCode | Should -Be 0 -Because $result.Message
            [IO.File]::ReadAllText($script:stick.Vmx) | Should -BeExactly $before
            Get-TestLog -Path $script:stick.Log | Should -Contain "VM size left as it is, because $Reason."
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 1 -Exactly
            Set-ItemProperty -LiteralPath $script:stick.Vmx -Name IsReadOnly -Value $false
        }

        It 'sets a VirtualBox VM''s size in the same write as the drive letters, with one copy of the .vbox as it was' {
            $script:stick = Initialize-TestStick -Name 'size-stick'
            Set-TestPc -Stick $script:stick -Installed 'VirtualBox'
            $vbox = [IO.File]::ReadAllText($script:stick.Vbox).Replace('<CPU count="7"/>', '<CPU count="6"/>').Replace('RAMSize="16384"', 'RAMSize="12288"')
            [IO.File]::WriteAllText($script:stick.Vbox, $vbox)
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            $after = [IO.File]::ReadAllText($script:stick.Vbox)
            $after | Should -BeLike '*<CPU count="7"/>*RAMSize="16384"*'
            $after | Should -BeLike "*location=`"$($script:stick.Letter):*"
            [IO.File]::ReadAllText((Join-Path $script:stick.Backups 'VirtualBox\Test VM\Test VM.vbox.launcher-backup')) | Should -BeExactly $vbox
            Get-TestLog -Path $script:stick.Log | Should -Contain 'VM size: 6 CPUs, 12288 MB -> 7 CPUs, 16384 MB (this PC: 8 cores, 16 threads, 32768 MB)'
        }

        It 'leaves a VirtualBox VM''s size as it is when IOAPIC is off, starting the VM' {
            $script:stick = Initialize-TestStick -Name 'size-stick'
            Set-TestPc -Stick $script:stick -Installed 'VirtualBox'
            [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('<CPU count="7"/>', '<CPU count="6"/>').Replace('<IOAPIC enabled="true"/>', '<IOAPIC enabled="false"/>'))
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            [IO.File]::ReadAllText($script:stick.Vbox) | Should -BeLike '*<CPU count="6"/>*'
            Get-TestLog -Path $script:stick.Log | Should -Contain 'VM size left as it is, because IOAPIC is off in the .vbox, which more than one CPU needs.'
        }

        It 'offers to set right a cut-off write of the .vmx, as of any file a start writes' {
            $script:stick = Initialize-TestStick -Name 'size-stick'
            Set-TestPc -Stick $script:stick -Installed 'VMware'
            Write-TestFile -Path "$($script:stick.Vmx).pvm-tmp" -Text 'x'
            $script:asked = ''
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskFix { param($Question) $script:asked = $Question; $false }
            $result.ExitCode | Should -Be 1
            $script:asked | Should -BeLike "A write of $($script:stick.Vmx) did not finish. To set it right, remove Test VM.vmx.pvm-tmp; Test VM.vmx itself is whole.*"
        }
    }
}

Describe 'Arm, verify, watch' -Tag 'WindowsOnly' {
    AfterEach { if ($script:stick) { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force -ErrorAction SilentlyContinue } }

    Context 'in VMware' {
        BeforeEach {
            $script:stick = Initialize-TestStick -Name 'arm-stick'
            Set-TestPc -Stick $script:stick -Installed 'VMware'
            $script:disarmed = (Get-TestStickDescriptorText).Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed')
        }

        It 'arms the disk file for the start, watches the VM while it runs and points the file away from the stick when it ends' {
            $script:runs = 0
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:runs++; $script:runs -le 4 }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            # One check after the start, three while it runs, one that finds it ended.
            Should -Invoke -CommandName Test-PvmVmRunning -ModuleName PortableVM -Times 5 -Exactly -ParameterFilter { $Program -eq 'VMware' -and $Vmx -eq $script:stick.Vmx }
            Should -Invoke -CommandName Invoke-PvmSleep -ModuleName PortableVM -Times 3 -Exactly -ParameterFilter { $Seconds -eq 5 }
            [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeExactly $script:disarmed
            $log = @(Get-TestLog -Path $script:stick.Log)
            $arm = [array]::IndexOf($log, 'stick.vmdk -> RW 2500000 FLAT "\\.\PhysicalDrive3" 0 | RW 1400000 ZERO')
            $start = [array]::IndexOf($log, "Started with VMware Workstation ($($script:stick.VMwareDir))")
            $disarm = [array]::IndexOf($log, 'stick.vmdk: pointed away from the stick')
            $arm | Should -BeGreaterThan -1
            $start | Should -BeGreaterThan $arm
            $disarm | Should -BeGreaterThan $start
        }

        It 'keeps checking when a check whether the VM runs fails, and says so once per row of failures' {
            # The check after the start fails once, then finds the VM; the watch fails twice in a
            # row, then finds it running, then ended.
            $script:answers = [Collections.Generic.Queue[object]]::new([object[]]@('fail', $true, 'fail', 'fail', $true, $false))
            Mock -ModuleName PortableVM Test-PvmVmRunning {
                $answer = $script:answers.Dequeue()
                if ($answer -is [string]) { throw 'Call cancelled' }
                $answer
            }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            $script:answers.Count | Should -Be 0
            $log = @(Get-TestLog -Path $script:stick.Log)
            @($log | Where-Object { $_ -eq 'Note: the launcher could not check whether the VM runs, so it checks again: Call cancelled' }).Count | Should -Be 2
            [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeExactly $script:disarmed
        }

        It 'stops watching, and says so, when the check whether the VM runs fails for 60 s in a row' {
            # The check after the start finds the VM; every check while it runs fails.
            $script:checks = 0
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -eq 1) { return $true }; throw 'Call cancelled' }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly "For 60 s the launcher could not check whether the VM still runs, so it stopped watching it. stick.vmdk names the stick's disk until the next start through the launcher sets it right.`n`nCall cancelled"
            # The check after the start, then 13 failed checks with 12 sleeps of 5 s between them.
            Should -Invoke -CommandName Test-PvmVmRunning -ModuleName PortableVM -Times 14 -Exactly
            Should -Invoke -CommandName Invoke-PvmSleep -ModuleName PortableVM -Times 12 -Exactly -ParameterFilter { $Seconds -eq 5 }
            @(Get-TestLog -Path $script:stick.Log | Where-Object { $_ -like 'Note: the launcher could not check whether the VM runs*' }).Count | Should -Be 1
        }

        It 'arms a disarmed file again at the next start, and disarms it after' {
            Write-TestFile -Path $script:stick.VMwareDisk -Text $script:disarmed
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            $log = Get-TestLog -Path $script:stick.Log
            $log | Should -Contain 'stick.vmdk -> RW 2500000 FLAT "\\.\PhysicalDrive3" 0 | RW 1400000 ZERO'
            $log | Should -Contain 'stick.vmdk: rewritten because the disk device differs'
            [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeExactly $script:disarmed
        }

        It 'points the file away from the stick and stops when the VM does not start' {
            Mock -ModuleName PortableVM Test-PvmVmRunning { $false }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly "The VM did not start in VMware within 60 s, so the launcher pointed its disk file away from the stick again. VMware's window may say why; then start the VM again."
            [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeExactly $script:disarmed
            # A check every 2 s for 60 s.
            Should -Invoke -CommandName Invoke-PvmSleep -ModuleName PortableVM -Times 30 -Exactly -ParameterFilter { $Seconds -eq 2 }
        }

        It 'points the file away from the stick when the start itself fails' {
            Mock -ModuleName PortableVM Invoke-PvmStartProcess { throw [ComponentModel.Win32Exception]::new(2) }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeExactly $script:disarmed
            Get-TestLog -Path $script:stick.Log | Should -Contain 'stick.vmdk: pointed away from the stick'
        }

        It 'arms nothing and starts nothing when the stick changed during the checks' {
            $script:disks = 0
            Mock -ModuleName PortableVM Invoke-PvmGetDisk {
                $script:disks++
                if ($script:disks -eq 1) { Get-TestDisk } else { Get-TestDisk -Change @{ Signature = [uint32]0x5CA1AB1F } }
            } -ParameterFilter { $Number -eq 3 }
            $before = [IO.File]::ReadAllText($script:stick.VMwareDisk)
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike "The stick changed while the launcher checked it, so no disk file was pointed at it. This is not the expected USB stick*`n`nNothing was started."
            $result.Message | Should -Not -BeLike '*Nothing was started.*Nothing was started.*'
            [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeExactly $before
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'arms nothing and starts nothing when the stick''s drive is on another disk by then' {
            $script:partitions = 0
            Mock -ModuleName PortableVM Invoke-PvmGetPartition {
                $script:partitions++
                if ($script:partitions -eq 1) { Get-TestPartition } else { Get-TestPartition -Change @{ DiskNumber = 4 } }
            } -ParameterFilter { $DriveLetter -ceq $script:stick.Letter }
            Mock -ModuleName PortableVM Invoke-PvmGetDisk { Get-TestDisk -Change @{ Number = 4 } } -ParameterFilter { $Number -eq 4 }
            $before = [IO.File]::ReadAllText($script:stick.VMwareDisk)
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly "The stick changed while the launcher checked it, so no disk file was pointed at it. The drive $($script:stick.Letter): is on disk 4 now, not on disk 3.`n`nNothing was started."
            [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeExactly $before
        }

        It 'says that the disk file names the stick''s disk when the start fails and the file cannot be pointed away' {
            Mock -ModuleName PortableVM Invoke-PvmStartProcess {
                Set-ItemProperty -LiteralPath $script:stick.VMwareDisk -Name IsReadOnly -Value $true
                throw [ComponentModel.Win32Exception]::new(2)
            }
            try {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
                $result.ExitCode | Should -Be 1
                $result.Message | Should -BeLike "Unexpected error while starting the VM: *`n`nstick.vmdk names the stick's disk now. Start the VM only through the launcher, whose next start sets that right."
                [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeLike '*FLAT "\\.\PhysicalDrive3" 0*'
                $log = @(Get-TestLog -Path $script:stick.Log)
                @($log | Where-Object { $_ -like 'Note: stick.vmdk could not be pointed away from the stick: *' }).Count | Should -Be 1
                $log | Should -Not -Contain 'stick.vmdk: pointed away from the stick'
                @($log | Where-Object { $_ -like 'Error detail: *' }) | Should -Not -BeNullOrEmpty
            } finally { Set-ItemProperty -LiteralPath $script:stick.VMwareDisk -Name IsReadOnly -Value $false }
        }

        It 'says that the disk file names the stick''s disk when the VM does not start and the file cannot be pointed away' {
            Mock -ModuleName PortableVM Test-PvmVmRunning { Set-ItemProperty -LiteralPath $script:stick.VMwareDisk -Name IsReadOnly -Value $true; $false }
            try {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
                $result.ExitCode | Should -Be 1
                $result.Message | Should -BeExactly "The VM did not start in VMware within 60 s. VMware's window may say why; then start the VM again.`n`nstick.vmdk names the stick's disk now. Start the VM only through the launcher, whose next start sets that right."
            } finally { Set-ItemProperty -LiteralPath $script:stick.VMwareDisk -Name IsReadOnly -Value $false }
        }

        It 'says why it could not tell whether the VM started when every check fails' {
            Mock -ModuleName PortableVM Test-PvmVmRunning { throw 'Call cancelled' }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly "The VM did not start in VMware within 60 s, so the launcher pointed its disk file away from the stick again. VMware's window may say why; then start the VM again.`n`nThe launcher could not check whether it runs: Call cancelled"
        }

        It 'says nothing about the stick''s disk when the disk file cannot be read before any write' {
            # A NUL byte makes the descriptor unreadable as text; nothing is written to it.
            [IO.File]::WriteAllText($script:stick.VMwareDisk, "createType=`"fullDevice`"`r`n`0")
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike '*Unexpected content in *stick.vmdk - it holds a NUL byte*'
            $result.Message | Should -Not -BeLike "*names the stick's disk now*"
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'says that the disk file names the stick''s disk when pointing it at the stick did not finish' {
            Mock -ModuleName PortableVM Save-PvmFileChange {
                [IO.File]::WriteAllText($script:stick.VMwareDisk, (Get-TestStickDescriptorText))
                throw (& (Get-Module PortableVM) { Get-PvmStopException -Message 'A write of stick.vmdk did not finish. Nothing was started.' })
            } -ParameterFilter { $Change.Path -eq $script:stick.VMwareDisk -and $Change.Action -ne 'Point the raw-disk descriptor away from the stick' }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly "A write of stick.vmdk did not finish. Nothing was started.`n`nstick.vmdk names the stick's disk now. Start the VM only through the launcher, whose next start sets that right."
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'says that the VM has ended and its disk file still names the stick when the disarm fails' {
            Mock -ModuleName PortableVM Test-PvmVmRunning {
                # The VM ends at the watch's first check; the disk file is then read-only.
                $script:checks++
                if ($script:checks -ge 2) { Set-ItemProperty -LiteralPath $script:stick.VMwareDisk -Name IsReadOnly -Value $true; return $false }
                $true
            }
            $script:checks = 0
            try {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
                $result.ExitCode | Should -Be 1
                $result.Message | Should -BeLike 'The VM has ended, but the launcher could not point stick.vmdk away from the stick, so it still names the stick''s disk. The next start sets it right.*'
                $result.Message | Should -Not -BeLike '*Nothing was started*'
                [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeLike '*FLAT "\\.\PhysicalDrive3" 0*'
                Get-TestLog -Path $script:stick.Log | Should -Not -Contain 'stick.vmdk: pointed away from the stick'
            } finally { Set-ItemProperty -LiteralPath $script:stick.VMwareDisk -Name IsReadOnly -Value $false }
        }

        It 'claims nothing about a disk file that is gone when the VM has ended, as with a pulled stick' {
            $script:checks = 0
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -ge 2) { [IO.File]::Delete($script:stick.VMwareDisk); return $false }; $true }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly ('The VM has ended, but stick.vmdk is missing, so the launcher could not point it away from the stick. ' +
                'If the stick was pulled out, the file on it may still name the stick''s disk. Start the VM only through the launcher, whose next start sets that right.')
            $log = @(Get-TestLog -Path $script:stick.Log)
            $log | Should -Contain "STOPPED: $($result.Message)"
            @($log | Where-Object { $_ -like '*: pointed away from the stick' -or $_ -like '*is pointed away*' }) | Should -BeNullOrEmpty
            [IO.File]::Exists($script:stick.VMwareDisk) | Should -BeFalse
        }

        It 'says the same when the disk file goes while it is written, with the cause in the log' {
            $script:checks = 0
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; $script:checks -lt 2 }
            # The swap of the disarm, which comes after the watch; the arm's goes as always.
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Delete($Temp); [IO.File]::Delete($Path); throw [IO.FileNotFoundException]::new('Could not find file.') } -ParameterFilter { $Path -eq $script:stick.VMwareDisk -and $script:checks -ge 2 }
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Replace($Temp, $Path, $Old) }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly ('The VM has ended, but stick.vmdk is missing, so the launcher could not point it away from the stick. ' +
                'If the stick was pulled out, the file on it may still name the stick''s disk. Start the VM only through the launcher, whose next start sets that right.')
            $log = @(Get-TestLog -Path $script:stick.Log)
            @($log | Where-Object { $_ -like 'Note: stick.vmdk could not be pointed away from the stick: *because it is missing*' }).Count | Should -Be 1
            @($log | Where-Object { $_ -like 'Note: *Nothing was started*' }) | Should -BeNullOrEmpty
            $log | Should -Not -Contain 'stick.vmdk: pointed away from the stick'
        }

        It 'names the step of a swap that was cut off when <Case>, and that its file may name the stick''s disk' -ForEach @(
            @{ Case = 'the VM has ended'; First = 'The VM has ended, but stick.vmdk is missing, so the launcher could not point it away from the stick. ' }
            @{ Case = 'the start fails'; First = "Unexpected error while starting the VM: *`n`nstick.vmdk is missing now. " }
        ) {
            $script:late = $false
            if ($Case -eq 'the start fails') { Mock -ModuleName PortableVM Invoke-PvmStartProcess { $script:late = $true; throw [ComponentModel.Win32Exception]::new(2) } }
            else { $script:checks = 0; Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; $script:late = $script:checks -ge 2; -not $script:late } }
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Move($Path, $Old); throw [IO.IOException]::new('Unable to move the replacement file.', [int]0x80070499) } -ParameterFilter { $Path -eq $script:stick.VMwareDisk -and $script:late }
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Replace($Temp, $Path, $Old) }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.Message | Should -BeLike ($First + '*stick.vmdk.pvm-old* The file that this step puts back may name the stick''s disk, so start the VM only through the launcher.')
            $result.Message | Should -Not -BeLike '*pulled out*'
            $result.Message | Should -Not -BeLike '*Nothing was started*'
        }

        It 'claims nothing about a disk file that is gone when <Case>' -ForEach @(
            @{ Case = 'the start fails'; First = 'Unexpected error while starting the VM: *' }
            @{ Case = 'the VM does not start'; First = "The VM did not start in VMware within 60 s. VMware's window may say why; then start the VM again." }
        ) {
            if ($Case -eq 'the start fails') {
                Mock -ModuleName PortableVM Invoke-PvmStartProcess { [IO.File]::Delete($script:stick.VMwareDisk); throw [ComponentModel.Win32Exception]::new(2) }
            } else {
                Mock -ModuleName PortableVM Test-PvmVmRunning { [IO.File]::Delete($script:stick.VMwareDisk); $false }
            }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike ("$First`n`nstick.vmdk is missing now. " +
                'If the stick was pulled out, the file on it may still name the stick''s disk. Start the VM only through the launcher, whose next start sets that right.')
            $result.Message | Should -Not -BeLike '*pointed its disk file away*'
            $log = @(Get-TestLog -Path $script:stick.Log)
            @($log | Where-Object { $_ -eq 'Note: stick.vmdk could not be pointed away from the stick: it is missing' }).Count | Should -Be 1
            $log | Should -Not -Contain 'stick.vmdk: pointed away from the stick'
        }

        It 'watches nothing and points nothing away in a dry run' {
            $null = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun
            Should -Invoke -CommandName Test-PvmVmRunning -ModuleName PortableVM -Times 0 -Exactly
            Get-TestLog -Path $script:stick.Log | Where-Object { $_ -like '*pointed away from the stick*' -or $_ -like 'Running in*' } | Should -BeNullOrEmpty
        }
    }

    Context 'in VirtualBox' {
        BeforeEach {
            $script:stick = Initialize-TestStick -Name 'arm-vbox-stick'
            Set-TestPc -Stick $script:stick -Installed 'VirtualBox'
        }

        It 'waits up to 60 s for VirtualBox''s background service after the VM ended, then points the file away from the stick' {
            Mock -ModuleName PortableVM Wait-PvmProcessExit { $script:waitedAfter = $script:ended }
            $script:ended = $false
            $script:runs = 0
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:runs++; if ($script:runs -ge 2) { $script:ended = $true; return $false }; $true }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            Should -Invoke -CommandName Wait-PvmProcessExit -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $Name -eq 'VBoxSVC' -and $TimeoutSeconds -eq 60 }
            $script:waitedAfter | Should -BeTrue
            Should -Invoke -CommandName Test-PvmVmRunning -ModuleName PortableVM -ParameterFilter { $Program -eq 'VirtualBox' }
            [IO.File]::ReadAllText($script:stick.VirtualBoxDisk) | Should -BeLike '*FLAT "\\.\PortableVM-disarmed" 0*'
        }

        # VirtualBox's background service may rewrite the disk file on its way out; the watcher
        # reads it once more after the service has ended and sets it right.
        It 'points the file away once more, and says so, when it is armed again after the background service ended' {
            Mock -ModuleName PortableVM Wait-PvmProcessExit { [IO.File]::WriteAllText($script:stick.VirtualBoxDisk, (Get-TestStickDescriptorText -Newline "`n")) }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            [IO.File]::ReadAllText($script:stick.VirtualBoxDisk) | Should -BeExactly (Get-TestStickDescriptorText -Newline "`n").Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed')
            $log = @(Get-TestLog -Path $script:stick.Log)
            $log | Should -Contain 'stick.vmdk: pointed at the stick again after the VM ended'
            @($log | Where-Object { $_ -eq 'stick.vmdk: pointed away from the stick' }).Count | Should -Be 2
        }

        It 'reads the file once more after the background service ended, and logs nothing more when it stayed disarmed' {
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            $log = @(Get-TestLog -Path $script:stick.Log)
            @($log | Where-Object { $_ -like '*pointed at the stick again*' }) | Should -BeNullOrEmpty
            @($log | Where-Object { $_ -eq 'stick.vmdk: pointed away from the stick' }).Count | Should -Be 1
        }

        It 'tries once more after the background service ended when the first try to point the file away fails' {
            Mock -ModuleName PortableVM Test-PvmVmRunning {
                # The VM ends at the watch's first check; the background service still holds the
                # disk file, here as a read-only file, until it has ended.
                $script:checks++
                if ($script:checks -ge 2) { Set-ItemProperty -LiteralPath $script:stick.VirtualBoxDisk -Name IsReadOnly -Value $true; return $false }
                $true
            }
            $script:checks = 0
            Mock -ModuleName PortableVM Wait-PvmProcessExit { Set-ItemProperty -LiteralPath $script:stick.VirtualBoxDisk -Name IsReadOnly -Value $false }
            try {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
                $result.ExitCode | Should -Be 0 -Because $result.Message
                [IO.File]::ReadAllText($script:stick.VirtualBoxDisk) | Should -BeLike '*FLAT "\\.\PortableVM-disarmed" 0*'
                $log = @(Get-TestLog -Path $script:stick.Log)
                @($log | Where-Object { $_ -like 'Note: stick.vmdk could not be pointed away from the stick: *' }).Count | Should -Be 1
                @($log | Where-Object { $_ -like '*pointed at the stick again*' }) | Should -BeNullOrEmpty
            } finally { Set-ItemProperty -LiteralPath $script:stick.VirtualBoxDisk -Name IsReadOnly -Value $false }
        }

        It 'says that the VM has ended and its disk file still names the stick when the second try fails too' {
            Mock -ModuleName PortableVM Test-PvmVmRunning {
                $script:checks++
                if ($script:checks -ge 2) { Set-ItemProperty -LiteralPath $script:stick.VirtualBoxDisk -Name IsReadOnly -Value $true; return $false }
                $true
            }
            $script:checks = 0
            Mock -ModuleName PortableVM Wait-PvmProcessExit {}
            try {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
                $result.ExitCode | Should -Be 1
                $result.Message | Should -BeLike 'The VM has ended, but the launcher could not point stick.vmdk away from the stick, so it still names the stick''s disk. The next start sets it right.*'
                Should -Invoke -CommandName Wait-PvmProcessExit -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $Name -eq 'VBoxSVC' -and $TimeoutSeconds -eq 60 }
            } finally { Set-ItemProperty -LiteralPath $script:stick.VirtualBoxDisk -Name IsReadOnly -Value $false }
        }

        It 'claims nothing about a disk file that is gone when the VM has ended, and looks once more after the background service' {
            $script:checks = 0
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -ge 2) { [IO.File]::Delete($script:stick.VirtualBoxDisk); return $false }; $true }
            Mock -ModuleName PortableVM Wait-PvmProcessExit {}
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly ('The VM has ended, but stick.vmdk is missing, so the launcher could not point it away from the stick. ' +
                'If the stick was pulled out, the file on it may still name the stick''s disk. Start the VM only through the launcher, whose next start sets that right.')
            Should -Invoke -CommandName Wait-PvmProcessExit -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $Name -eq 'VBoxSVC' -and $TimeoutSeconds -eq 60 }
            $log = @(Get-TestLog -Path $script:stick.Log)
            @($log | Where-Object { $_ -eq 'Note: stick.vmdk could not be pointed away from the stick: it is missing' }).Count | Should -Be 1
            $log | Should -Contain "STOPPED: $($result.Message)"
            $log | Should -Not -Contain 'stick.vmdk: pointed away from the stick'
        }

        It 'points the disk file away when it is there again by the second try' {
            $script:checks = 0
            Mock -ModuleName PortableVM Test-PvmVmRunning {
                $script:checks++
                if ($script:checks -ge 2) { [IO.File]::Move($script:stick.VirtualBoxDisk, "$($script:stick.VirtualBoxDisk).away"); return $false }
                $true
            }
            Mock -ModuleName PortableVM Wait-PvmProcessExit { [IO.File]::Move("$($script:stick.VirtualBoxDisk).away", $script:stick.VirtualBoxDisk) }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            [IO.File]::ReadAllText($script:stick.VirtualBoxDisk) | Should -BeLike '*FLAT "\\.\PortableVM-disarmed" 0*'
            $log = @(Get-TestLog -Path $script:stick.Log)
            $log | Should -Contain 'Note: stick.vmdk could not be pointed away from the stick: it is missing'
            $log | Should -Contain 'stick.vmdk: pointed away from the stick'
            @($log | Where-Object { $_ -like '*pointed at the stick again*' }) | Should -BeNullOrEmpty
        }

        It 'claims nothing about a disk file that is gone when the VM does not start in VirtualBox' {
            Mock -ModuleName PortableVM Test-PvmVmRunning { [IO.File]::Delete($script:stick.VirtualBoxDisk); $false }
            Mock -ModuleName PortableVM Wait-PvmProcessExit {}
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.Message | Should -BeExactly ("The VM did not start in VirtualBox within 60 s. VirtualBox's window may say why; then start the VM again.`n`nstick.vmdk is missing now. " +
                'If the stick was pulled out, the file on it may still name the stick''s disk. Start the VM only through the launcher, whose next start sets that right.')
        }

        It 'names the step of a swap that was cut off, with the file missing from its place' {
            $script:checks = 0
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; $script:checks -lt 2 }
            # Windows' error 1177: the file is under its old name and the new version under its own.
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Move($Path, $Old); throw [IO.IOException]::new('Unable to move the replacement file.', [int]0x80070499) } -ParameterFilter { $Path -eq $script:stick.VirtualBoxDisk -and $script:checks -ge 2 }
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Replace($Temp, $Path, $Old) }
            Mock -ModuleName PortableVM Wait-PvmProcessExit {}
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike ('The VM has ended, but stick.vmdk is missing, so the launcher could not point it away from the stick. *stick.vmdk.pvm-old* ' +
                'The file that this step puts back may name the stick''s disk, so start the VM only through the launcher.')
            $result.Message | Should -Not -BeLike '*pulled out*'
            $result.Message | Should -Not -BeLike '*sets that right*'
        }

        It 'claims nothing about a disk file that is gone when VirtualBox cannot start the VM' {
            Mock -ModuleName PortableVM Invoke-PvmNative {
                [IO.File]::Delete($script:stick.VirtualBoxDisk)
                [pscustomobject]@{ ExitCode = 1; Output = 'VBoxManage: error: no luck' }
            } -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
            Mock -ModuleName PortableVM Wait-PvmProcessExit {}
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.Message | Should -BeExactly ("VirtualBox could not start the VM:`n`nVBoxManage: error: no luck`n`nstick.vmdk is missing now. " +
                'If the stick was pulled out, the file on it may still name the stick''s disk. Start the VM only through the launcher, whose next start sets that right.')
            @(Get-TestLog -Path $script:stick.Log | Where-Object { $_ -eq 'Note: stick.vmdk could not be pointed away from the stick: it is missing' }).Count | Should -Be 2
        }

        It 'says so, with exit code 1, when the file cannot be read once more after the background service ended' {
            Mock -ModuleName PortableVM Wait-PvmProcessExit { Remove-Item -LiteralPath $script:stick.VirtualBoxDisk }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly ("The VM has ended, but the launcher could not read stick.vmdk once more after VirtualBox's background service ended, so it cannot tell whether the file still points at the stick.`n`n" +
                'stick.vmdk is missing now. If the stick was pulled out, the file on it may still name the stick''s disk. Start the VM only through the launcher, whose next start sets that right.')
            @(Get-TestLog -Path $script:stick.Log | Where-Object { $_ -like "Note: stick.vmdk could not be read once more after VirtualBox's background service ended: *" }).Count | Should -Be 1
        }

        It 'watches a VM that VirtualBox says runs already once the file is armed, and points the file away when it ends' {
            Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = 0; Output = 'VMState="running"' } } -ParameterFilter { $ArgumentList[0] -eq 'showvminfo' }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            $result.Message | Should -BeNullOrEmpty
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
            Should -Invoke -CommandName Test-PvmVmRunning -ModuleName PortableVM -ParameterFilter { $Program -eq 'VirtualBox' }
            [IO.File]::ReadAllText($script:stick.VirtualBoxDisk) | Should -BeLike '*FLAT "\\.\PortableVM-disarmed" 0*'
        }

        It 'tries once more after the background service ended when VirtualBox cannot start the VM and the file is held' {
            Mock -ModuleName PortableVM Invoke-PvmNative {
                Set-ItemProperty -LiteralPath $script:stick.VirtualBoxDisk -Name IsReadOnly -Value $true
                [pscustomobject]@{ ExitCode = 1; Output = 'VBoxManage: error: no luck' }
            } -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
            Mock -ModuleName PortableVM Wait-PvmProcessExit { Set-ItemProperty -LiteralPath $script:stick.VirtualBoxDisk -Name IsReadOnly -Value $false }
            try {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
                $result.ExitCode | Should -Be 1
                $result.Message | Should -BeExactly "VirtualBox could not start the VM:`n`nVBoxManage: error: no luck"
                [IO.File]::ReadAllText($script:stick.VirtualBoxDisk) | Should -BeLike '*FLAT "\\.\PortableVM-disarmed" 0*'
                Should -Invoke -CommandName Wait-PvmProcessExit -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $Name -eq 'VBoxSVC' -and $TimeoutSeconds -eq 60 }
            } finally { Set-ItemProperty -LiteralPath $script:stick.VirtualBoxDisk -Name IsReadOnly -Value $false }
        }

        It 'says that the disk file names the stick''s disk when pointing it at the stick did not finish' {
            Mock -ModuleName PortableVM Save-PvmFileChange {} -ParameterFilter { $Change.Path -ne $script:stick.VirtualBoxDisk }
            Mock -ModuleName PortableVM Save-PvmFileChange {
                [IO.File]::WriteAllText($script:stick.VirtualBoxDisk, (Get-TestStickDescriptorText -Newline "`n"))
                throw (& (Get-Module PortableVM) { Get-PvmStopException -Message 'A write of stick.vmdk did not finish. Nothing was started.' })
            } -ParameterFilter { $Change.Path -eq $script:stick.VirtualBoxDisk -and $Change.Action -ne 'Point the raw-disk descriptor away from the stick' }
            Write-TestFile -Path $script:stick.VirtualBoxDisk -Text (Get-TestStickDescriptorText -Newline "`n").Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed')
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly "A write of stick.vmdk did not finish. Nothing was started.`n`nstick.vmdk names the stick's disk now. Start the VM only through the launcher, whose next start sets that right."
            $log = @(Get-TestLog -Path $script:stick.Log)
            $log | Should -Contain "STOPPED: A write of stick.vmdk did not finish. Nothing was started."
            $log | Should -Contain "stick.vmdk names the stick's disk now. Start the VM only through the launcher, whose next start sets that right."
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
        }

        It 'logs a note when the background service still runs after the wait, and reads the file once more anyway' {
            $script:ended = $false
            $script:runs = 0
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:runs++; if ($script:runs -ge 2) { $script:ended = $true; return $false }; $true }
            Mock -ModuleName PortableVM Invoke-PvmTestProcess { $script:ended } -ParameterFilter { $Name -eq 'VBoxSVC' }
            Mock -ModuleName PortableVM Wait-PvmProcessExit {}
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            Get-TestLog -Path $script:stick.Log | Should -Contain "Note: VirtualBox's background service still ran 60 s after the VM ended, so the launcher read stick.vmdk once more without waiting longer"
        }

        It 'points the file away from the stick when VirtualBox cannot start the VM' {
            Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = 1; Output = 'VBoxManage: error: no luck' } } -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike 'VirtualBox could not start the VM:*'
            [IO.File]::ReadAllText($script:stick.VirtualBoxDisk) | Should -BeLike '*FLAT "\\.\PortableVM-disarmed" 0*'
            Should -Invoke -CommandName Test-PvmVmRunning -ModuleName PortableVM -Times 0 -Exactly
        }
    }
}

Describe 'Disarming a disk file' {
    It 'tells a second start that the launcher may be watching the VM, which needs nothing done' {
        Get-PvmBusyMessage | Should -BeExactly 'Another run of the launcher is in progress on this PC: a start of the VM or a dry run, or the launcher watching the VM while it runs. If the VM runs, nothing needs doing; otherwise wait until that run has finished, then start the VM again. Nothing was started.'
    }

    It 'names the disarmed device for every raw-disk extent and keeps every other byte' {
        $path = Join-Path $TestDrive 'armed.vmdk'
        Write-TestFile -Path $path -Text (Get-TestStickDescriptorText -ExtentEnd ' ')
        $change = Get-PvmDisarmChange -Path $path -BackupPath (Join-Path $TestDrive 'a.orig') -PreviousPath (Join-Path $TestDrive 'a.previous.orig')
        [Text.Encoding]::GetEncoding(28591).GetString($change.New) | Should -BeExactly (Get-TestStickDescriptorText -ExtentEnd ' ').Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed')
        $change.Disarm | Should -BeTrue
    }

    It 'has nothing to change for a file that is disarmed already, or missing' {
        $path = Join-Path $TestDrive 'disarmed.vmdk'
        Write-TestFile -Path $path -Text (Get-TestStickDescriptorText).Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed')
        $copies = @{ BackupPath = (Join-Path $TestDrive 'b.orig'); PreviousPath = (Join-Path $TestDrive 'b.previous.orig') }
        Get-PvmDisarmChange -Path $path @copies | Should -BeNullOrEmpty
        Get-PvmDisarmChange -Path (Join-Path $TestDrive 'missing.vmdk') @copies | Should -BeNullOrEmpty
    }

    It 'says that the file is missing when its whole drive is gone, with no other cause' -Tag 'WindowsOnly' {
        $letter = @('Z', 'Y', 'W', 'V', 'U', 'T', 'S', 'R', 'Q') | Where-Object { -not [IO.Directory]::Exists("${_}:\") -and -not (Get-PSDrive -Name $_ -ErrorAction SilentlyContinue) } | Select-Object -First 1
        $letter | Should -Not -BeNullOrEmpty
        $log = Join-Path $TestDrive 'gone.log'
        $context = [pscustomobject]@{ LogPath = $log; Names = @{ VM = 'the VM'; Guest = 'the guest' } }
        $copies = @{ Root = "${letter}:\"; Backups = "${letter}:\LauncherData\backups"; Path = "${letter}:\VM\stick.vmdk" }
        Invoke-PvmDisarm -Context $context -Disk $copies.Path -Copies $copies -Quiet | Should -BeFalse
        [IO.File]::ReadAllText($log) | Should -Match 'Note: stick.vmdk could not be pointed away from the stick: it is missing\r?\n'
        $thrown = try { $null = Invoke-PvmDisarm -Context $context -Disk $copies.Path -Copies $copies } catch { $_ }
        Get-PvmStopMessage -ErrorRecord $thrown | Should -BeExactly ('The VM has ended, but stick.vmdk is missing, so the launcher could not point it away from the stick. ' +
            'If the stick was pulled out, the file on it may still name the stick''s disk. Start the VM only through the launcher, whose next start sets that right.')
    }

    It 'takes a file that goes between the look and its one read for missing: quiet <Quiet>' -ForEach @(@{ Quiet = $true }, @{ Quiet = $false }) {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $path = Join-Path $folder 'stick.vmdk'
        Write-TestFile -Path $path -Text (Get-TestStickDescriptorText)
        # The paths of the copies are made after the look and before the read.
        Mock -ModuleName PortableVM Get-PvmBackupPath { [IO.File]::Delete($Path); Join-Path $Backups 'x' }
        $context = [pscustomobject]@{ LogPath = (Join-Path $folder 'l.log'); Names = @{ VM = 'the VM'; Guest = 'the guest' } }
        $copies = @{ Root = $folder; Backups = (Join-Path $folder 'backups'); Path = $path }
        $run = { Invoke-PvmDisarm -Context $context -Disk $path -Copies $copies -Quiet:$Quiet }
        if ($Quiet) {
            & $run | Should -BeFalse
            [IO.File]::ReadAllText($context.LogPath) | Should -Match 'Note: stick.vmdk could not be pointed away from the stick: it is missing\r?\n'
        } else { $run | Should -Throw 'The VM has ended, but stick.vmdk is missing, so the launcher could not point it away from the stick. If the stick was pulled out,*' }
    }

    It 'reads a disarmed file once, so that a second look cannot change the answer' {
        $path = Join-Path $TestDrive 'once.vmdk'
        Write-TestFile -Path $path -Text (Get-TestStickDescriptorText).Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed')
        Mock -ModuleName PortableVM Test-PvmDescriptorArmed { $true }
        $context = [pscustomobject]@{ LogPath = (Join-Path $TestDrive 'once.log'); Names = @{ VM = 'the VM'; Guest = 'the guest' } }
        Invoke-PvmDisarm -Context $context -Disk $path -Copies @{ Root = "$TestDrive"; Backups = (Join-Path $TestDrive 'once'); Path = $path } | Should -BeTrue
    }

    It 'speaks of a pulled stick when only the new version''s copy is left beside the missing file' {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($folder)
        $path = Join-Path $folder 'stick.vmdk'
        [IO.File]::WriteAllText("$path.pvm-tmp", 'x')
        $context = [pscustomobject]@{ LogPath = (Join-Path $folder 'l.log'); Names = @{ VM = 'the VM'; Guest = 'the guest' } }
        { Invoke-PvmDisarm -Context $context -Disk $path -Copies @{ Root = $folder; Backups = (Join-Path $folder 'b'); Path = $path } } |
            Should -Throw 'The VM has ended, but stick.vmdk is missing, so the launcher could not point it away from the stick. If the stick was pulled out,*'
    }

    It 'keeps to one answer when the file is back by the time the message is made' {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $path = Join-Path $folder 'stick.vmdk'
        $null = [IO.Directory]::CreateDirectory($folder)
        $context = [pscustomobject]@{ LogPath = (Join-Path $folder 'l.log'); Names = @{ VM = 'the VM'; Guest = 'the guest' } }
        $copies = @{ Root = $folder; Backups = (Join-Path $folder 'backups'); Path = $path }
        # It comes back between the look and the message.
        Mock -ModuleName PortableVM Get-PvmStopMessage { Write-TestFile -Path $path -Text (Get-TestStickDescriptorText); 'it is missing' }
        $thrown = try { $null = Invoke-PvmDisarm -Context $context -Disk $path -Copies $copies } catch { $_ }
        $thrown.Exception.Message | Should -BeLike 'The VM has ended, but stick.vmdk is missing, so*'
        $thrown.Exception.Message | Should -Not -BeLike '*still names*'
    }

    It 'counts as pointed away only while the file is there: <Case>' -ForEach @(
        @{ Case = 'disarmed already'; There = $true }, @{ Case = 'missing'; There = $false }, @{ Case = 'a missing folder, as with a drive that is gone'; There = $false }
    ) {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $path = Join-Path $folder 'VM\stick.vmdk'
        $context = [pscustomobject]@{ LogPath = (Join-Path $TestDrive 'count.log'); Names = @{ VM = 'the VM'; Guest = 'the guest' } }
        if ($Case -ne 'a missing folder, as with a drive that is gone') { $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path)) }
        if ($There) { Write-TestFile -Path $path -Text (Get-TestStickDescriptorText).Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed') }
        $copies = @{ Root = $folder; Backups = (Join-Path $folder 'backups'); Path = $path }
        Invoke-PvmDisarm -Context $context -Disk $path -Copies $copies -Quiet | Should -Be $There
        [IO.Directory]::Exists((Join-Path $folder 'backups')) | Should -BeFalse
        Get-PvmDisarmChange -Path $path -BackupPath 'x' -PreviousPath 'y' | Should -BeNullOrEmpty
        if ($There) { Invoke-PvmDisarm -Context $context -Disk $path -Copies $copies | Should -BeTrue }
        else { { Invoke-PvmDisarm -Context $context -Disk $path -Copies $copies } | Should -Throw 'The VM has ended, but stick.vmdk is missing, so the launcher could not point it away from the stick. *' }
    }

    It 'asks the program''s own check whether the VM runs: <Program>' -ForEach @(
        @{ Program = 'VMware' }
        @{ Program = 'VirtualBox' }
    ) {
        Mock -ModuleName PortableVM Test-PvmRunningInVMware { $true }
        Mock -ModuleName PortableVM Test-PvmRunningInVirtualBox { $true }
        $context = [pscustomobject]@{ VmFiles = [pscustomobject]@{ VirtualBoxVmUuid = '5ca1ab1e-0000-4000-8000-000000000001' } }
        Test-PvmVmRunning -Context $context -Program $Program -Vmx 'X:\VMware\Test VM.vmx' | Should -BeTrue
        if ($Program -eq 'VMware') { Should -Invoke -CommandName Test-PvmRunningInVMware -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $Vmx -eq 'X:\VMware\Test VM.vmx' } }
        else { Should -Invoke -CommandName Test-PvmRunningInVirtualBox -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $VmUuid -eq '5ca1ab1e-0000-4000-8000-000000000001' } }
    }
}

Describe 'Dry-run parity' {
    It 'takes the decisions of a real start: <Case>' -ForEach @(
        @{ Case = 'VMware, nothing in the way'; Installed = @('VMware'); Change = @{}; Setup = {}; Expect = 'stick.vmdk: rewritten because the disk device, a size and the number of extents differ' }
        @{ Case = "VMware with VMware's blank at the end of the extent line"; Installed = @('VMware'); Change = @{}; Expect = 'stick.vmdk already points at the stick'; Setup = {
                Write-TestFile -Path $script:stick.VMwareDisk -Text (Get-TestStickDescriptorText -ExtentEnd ' ')
            }
        }
        @{ Case = 'VMware with a tab at the end of the createType line'; Installed = @('VMware'); Change = @{}; Expect = 'stick.vmdk already points at the stick'; Setup = {
                Write-TestFile -Path $script:stick.VMwareDisk -Text (Get-TestStickDescriptorText -CreateTypeEnd "`t")
            }
        }
        @{ Case = 'VirtualBox, nothing in the way'; Installed = @('VirtualBox'); Change = @{}; Setup = {} }
        @{ Case = 'saved states in both programs'; Installed = @('VMware', 'VirtualBox'); Change = @{}; Setup = {
                Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Add 'checkpoint.vmState = "Test VM.vmss"')
                [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('OSType="Debian_64"', 'OSType="Debian_64" stateFile="Snapshots\x.sav"'))
            }
        }
        @{ Case = 'a vmware.exe not signed by its maker'; Installed = @('VMware'); Change = @{}; Setup = {
                Mock -ModuleName PortableVM Invoke-PvmGetSignature { [pscustomobject]@{ Status = 'NotSigned'; Signer = '' } }
            }
        }
        @{ Case = 'VirtualBox open and busy with the VM'; Installed = @('VirtualBox'); Change = @{}; Setup = {
                $script:testProcesses = @([pscustomobject]@{ Name = 'VirtualBox.exe'; CommandLine = $null })
                Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = 0; Output = 'VMState="saving"' } } -ParameterFilter { $ArgumentList[0] -eq 'showvminfo' }
            }
        }
        @{ Case = 'VirtualBox with HideDataPartition'; Installed = @('VirtualBox'); Change = @{ HideDataPartition = $true }; Setup = {} }
        @{ Case = 'VMware with ProtectBootArea named'; Installed = @('VMware'); Change = @{ ProtectBootArea = $true }; Setup = {} }
        @{ Case = 'VirtualBox with ProtectBootArea named'; Installed = @('VirtualBox'); Change = @{ ProtectBootArea = $false }; Setup = {} }
        # Where partition 1 starts no longer matters.
        @{ Case = 'VMware with a partition at sector 0'; Installed = @('VMware'); Change = @{}; Setup = {
                Mock -ModuleName PortableVM Invoke-PvmGetDiskPartition { Get-TestPartition -Change @{ Offset = [uint64]0; Size = [uint64]1000 * 512 }; Get-TestPartition } -ParameterFilter { $Number -eq 3 }
            }
        }
        @{ Case = 'VirtualBox with a partition at sector 0'; Installed = @('VirtualBox'); Change = @{}; Setup = {
                Mock -ModuleName PortableVM Invoke-PvmGetDiskPartition { Get-TestPartition -Change @{ Offset = [uint64]0; Size = [uint64]1000 * 512 }; Get-TestPartition } -ParameterFilter { $Number -eq 3 }
            }
        }
        @{ Case = 'VMware without its descriptor'; Installed = @('VMware'); Change = @{}; Setup = { Remove-Item -LiteralPath $script:stick.VMwareDisk } }
        @{ Case = 'VMware with the VM running in VMware'; Installed = @('VMware'); Change = @{}; Setup = { $script:testProcesses = @([pscustomobject]@{ Name = 'vmware-vmx.exe'; CommandLine = "vmware-vmx.exe `"$($script:stick.Vmx)`"" }) } }
        @{ Case = 'VMware while a VirtualBox VM may be this one'; Installed = @('VMware'); Change = @{}; Setup = { $script:testProcesses = @([pscustomobject]@{ Name = 'VirtualBoxVM.exe'; CommandLine = $null }) } }
        @{ Case = 'VMware chosen with a VirtualBox save'; Installed = @('VMware', 'VirtualBox'); Change = @{ Hypervisor = 'VMware' }; Setup = {
                [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('OSType="Debian_64"', 'OSType="Debian_64" stateFile="Snapshots\x.sav"'))
            }
        }
        @{ Case = 'VMware .vmx without suspend.disabled'; Installed = @('VMware'); Change = @{}; Setup = { Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'suspend.disabled') } }
        # A dry run carries on past its first stop, here to a later one; it returns the first.
        @{ Case = 'VMware .vmx without suspend.disabled, and a descriptor without an extent'; Installed = @('VMware'); Change = @{}; Setup = {
                Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'suspend.disabled')
                Write-TestFile -Path $script:stick.VMwareDisk -Text 'createType="fullDevice"'
            }
        }
        @{ Case = 'VMware suspend answered Yes'; Installed = @('VMware'); Change = @{}; Setup = { Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Add 'checkpoint.vmState = "Test VM.vmss"') } }
        @{ Case = 'VMware suspend with SavedStatePolicy Refuse'; Installed = @('VMware'); Change = @{ SavedStatePolicy = 'Refuse' }; Setup = { Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Add 'checkpoint.vmState = "Test VM.vmss"') } }
        @{ Case = 'VirtualBox save answered Yes'; Installed = @('VirtualBox'); Change = @{}; Setup = {
                [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('OSType="Debian_64"', 'OSType="Debian_64" stateFile="Snapshots\x.sav"'))
            }
        }
        @{ Case = 'VirtualBox while the VM runs in VMware'; Installed = @('VirtualBox'); Change = @{}; Setup = { $script:testProcesses = @([pscustomobject]@{ Name = 'vmware-vmx.exe'; CommandLine = $null }) } }
        @{ Case = 'VirtualBox while the VM is suspended in VMware'; Installed = @('VirtualBox'); Change = @{}; Setup = { Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Add 'checkpoint.vmState = "Test VM.vmss"') } }
        @{ Case = 'VirtualBox open with another VM'; Installed = @('VirtualBox'); Change = @{}; Setup = { $script:testProcesses = @([pscustomobject]@{ Name = 'VirtualBox.exe'; CommandLine = $null }) } }
        @{ Case = 'VirtualBox open and the VM running'; Installed = @('VirtualBox'); Change = @{}; Setup = {
                $script:testProcesses = @([pscustomobject]@{ Name = 'VirtualBox.exe'; CommandLine = $null })
                Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = 0; Output = 'VMState="running"' } } -ParameterFilter { $ArgumentList[0] -eq 'showvminfo' }
            }
        }
        # A dry run carries on past its first stop, here to a VM that runs already; it returns the stop.
        @{ Case = 'VirtualBox while the VM is suspended in VMware, and VirtualBox open with the VM running'; Installed = @('VirtualBox'); Change = @{}; Setup = {
                Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Add 'checkpoint.vmState = "Test VM.vmss"')
                $script:testProcesses = @([pscustomobject]@{ Name = 'VirtualBox.exe'; CommandLine = $null })
                Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = 0; Output = 'VMState="running"' } } -ParameterFilter { $ArgumentList[0] -eq 'showvminfo' }
            }
        }
        @{ Case = 'VBoxSVC ending during the wait'; Installed = @('VirtualBox'); Change = @{}; Setup = {
                $script:svc = 0
                Mock -ModuleName PortableVM Invoke-PvmTestProcess { $script:svc++ -lt 2 } -ParameterFilter { $Name -eq 'VBoxSVC' }
            }
        }
        @{ Case = 'VBoxSVC still running after the wait'; Installed = @('VirtualBox'); Change = @{}; Setup = {
                Mock -ModuleName PortableVM Wait-PvmProcessExit { $script:waits++ }
                Mock -ModuleName PortableVM Invoke-PvmTestProcess { $true } -ParameterFilter { $Name -eq 'VBoxSVC' }
            }
        }
        @{ Case = 'VirtualBox open and VBoxSVC still running'; Installed = @('VirtualBox'); Change = @{}; Setup = {
                $script:testProcesses = @([pscustomobject]@{ Name = 'VirtualBox.exe'; CommandLine = $null })
                Mock -ModuleName PortableVM Wait-PvmProcessExit { $script:waits++ }
                Mock -ModuleName PortableVM Invoke-PvmTestProcess { $true } -ParameterFilter { $Name -eq 'VBoxSVC' }
            }
        }
        @{ Case = 'another run holding the lock'; Installed = @('VMware'); Change = @{}; Setup = { Mock -ModuleName PortableVM Invoke-PvmEnterLock { [pscustomobject]@{ State = 'Busy'; Mutex = $null } } } }
        @{ Case = 'a lock that an earlier run left'; Installed = @('VMware'); Change = @{}; Setup = { Mock -ModuleName PortableVM Invoke-PvmEnterLock { [pscustomobject]@{ State = 'Abandoned'; Mutex = $null } } } }
        @{ Case = 'another disk'; Installed = @('VMware'); Change = @{}; Setup = { Mock -ModuleName PortableVM Invoke-PvmGetDisk { Get-TestDisk -Change @{ Signature = [uint32]0x5CA1AB1F } } -ParameterFilter { $Number -eq 3 } } }
        @{ Case = 'settings with problems'; Installed = @('VMware'); Change = @{ Hypervisor = 'VBox' }; Setup = {} }
        @{ Case = 'neither hypervisor installed'; Installed = @(); Change = @{}; Setup = {} }
        @{ Case = 'a .vbox that is no XML'; Installed = @('VMware', 'VirtualBox'); Change = @{}; Setup = { Write-TestFile -Path $script:stick.Vbox -Text 'no XML' } }
        @{ Case = 'no partition with the drive letter'; Installed = @('VMware'); Change = @{}; Setup = {
                Mock -ModuleName PortableVM Invoke-PvmGetPartition { throw (Get-TestNoPartitionError) } -ParameterFilter { $DriveLetter -ceq $script:stick.Letter }
            }
        }
        @{ Case = 'VMwareDisk naming a file that the .vmx does not attach'; Installed = @('VMware'); Change = @{ VMwareDisk = 'VMware\other.vmdk' }; Setup = {} }
        @{ Case = 'VMware disk file taken from the .vmx'; Installed = @('VMware'); Change = @{ VMwareDisk = $null }; Setup = {} }
        @{ Case = 'VirtualBox disk file and UUID taken from the .vbox'; Installed = @('VirtualBox'); Change = @{ VirtualBoxDisk = $null; VirtualBoxVmUuid = $null }; Setup = {} }
        @{ Case = 'VirtualBoxVmUuid other than the .vbox''s'; Installed = @('VirtualBox'); Change = @{ VirtualBoxVmUuid = '5ca1ab1e-0000-4000-8000-0000000000ff' }; Setup = {} }
        @{ Case = 'VirtualBox host I/O cache off'; Installed = @('VirtualBox'); Change = @{}; Setup = {
                [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('useHostIOCache="true"', 'useHostIOCache="false"'))
            }
        }
        @{ Case = 'a stick partition mounted in the VM''s part, in VMware'; Installed = @('VMware'); Change = @{}; Setup = {
                Mock -ModuleName PortableVM Invoke-PvmGetDiskPartition { Get-TestPartition -Change @{ Offset = [uint64]2048 * 512; DriveLetter = [char]'K'; AccessPaths = @('K:\') } } -ParameterFilter { $Number -eq 3 }
            }
        }
        @{ Case = 'a stick partition mounted in the VM''s part'; Installed = @('VirtualBox'); Change = @{}; Setup = {
                Mock -ModuleName PortableVM Invoke-PvmGetDiskPartition { Get-TestPartition -Change @{ Offset = [uint64]2048 * 512; DriveLetter = [char]'K'; AccessPaths = @('K:\') } } -ParameterFilter { $Number -eq 3 }
            }
        }
        @{ Case = 'a VMware VM of another size'; Installed = @('VMware'); Change = @{}; Setup = { Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'memsize' -Add 'memsize = "12288"') } }
        @{ Case = 'a VirtualBox VM of another size'; Installed = @('VirtualBox'); Change = @{}; Setup = {
                [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('<CPU count="7"/>', '<CPU count="6"/>'))
            }
        }
        @{ Case = 'VmSizing Off'; Installed = @('VMware'); Change = @{ VmSizing = 'Off' }; Setup = { Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'memsize' -Add 'memsize = "12288"') } }
        # A cut-off write of each kind, which a real start asks to set right, here answered No.
        @{ Case = 'a new version beside a whole VirtualBox.xml, answered No'; Installed = @('VMware'); Change = @{}; Setup = { Write-TestFile -Path "$($script:stick.VirtualBoxXml).pvm-tmp" -Text 'x' } }
        @{ Case = 'both copies beside a whole VirtualBox.xml, answered No'; Installed = @('VMware'); Change = @{}; Setup = {
                Write-TestFile -Path "$($script:stick.VirtualBoxXml).pvm-tmp" -Text 'x'
                Write-TestFile -Path "$($script:stick.VirtualBoxXml).pvm-old" -Text 'y'
            }
        }
        @{ Case = 'the version before beside VirtualBox.xml, answered No'; Installed = @('VMware'); Change = @{}; Setup = { Write-TestFile -Path "$($script:stick.VirtualBoxXml).pvm-old" -Text '<VirtualBox/>' } }
        @{ Case = 'the version before and a new one without VirtualBox.xml, answered No'; Installed = @('VMware'); Change = @{}; Setup = {
                Rename-Item -LiteralPath $script:stick.VirtualBoxXml -NewName 'VirtualBox.xml.pvm-old'
                Write-TestFile -Path "$($script:stick.VirtualBoxXml).pvm-tmp" -Text 'x'
            }
        }
        @{ Case = 'the version before of VirtualBox.xml alone, answered No'; Installed = @('VMware'); Change = @{}; Setup = { Rename-Item -LiteralPath $script:stick.VirtualBoxXml -NewName 'VirtualBox.xml.pvm-old' } }
        @{ Case = 'a new version of VirtualBox.xml alone, answered No'; Installed = @('VMware'); Change = @{}; Setup = { Rename-Item -LiteralPath $script:stick.VirtualBoxXml -NewName 'VirtualBox.xml.pvm-tmp' } }
        @{ Case = 'a version before that equals a copy made now beside a copy, answered No'; Installed = @('VMware'); Change = @{}; Setup = {
                $copy = Join-Path $script:stick.Backups 'VirtualBox\VirtualBox.xml.previous.launcher-backup'
                Write-TestFile -Path $copy -Text '<VirtualBox/>'
                Copy-Item -LiteralPath $script:stick.VirtualBoxXml -Destination "$copy.pvm-old"
            }
        }
        @{ Case = 'a copy put back whose swap stopped between its two renames, answered No'; Installed = @('VMware'); Change = @{}; Setup = {
                $copy = Join-Path $script:stick.Backups 'VirtualBox\VirtualBox.xml.previous.launcher-backup'
                Write-TestFile -Path "$copy.pvm-tmp" -Text '<VirtualBox/>'
                Copy-Item -LiteralPath $script:stick.VirtualBoxXml -Destination "$copy.pvm-old"
            }
        }
    ) {
        $runs = foreach ($dry in $false, $true) {
            # The same path both times, so that messages that name a path agree.
            $script:stick = Initialize-TestStick -Name 'parity-stick' -Change $Change
            Set-TestPc -Stick $script:stick -Installed $Installed
            $script:starts = 0
            $script:startvms = 0
            $script:waits = 0
            Mock -ModuleName PortableVM Invoke-PvmStartProcess { $script:starts++ }
            Mock -ModuleName PortableVM Invoke-PvmNative { $script:startvms++; [pscustomobject]@{ ExitCode = 0; Output = 'VM has been successfully started.' } } -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
            & $Setup
            $before = Get-TestTreeHash -Root $script:stick.Root
            $ask = if ($dry) { { throw 'A dry run must not ask.' } } else { { $true } }
            $fix = if ($dry) { $ask } else { { $false } }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$dry -AskResume $ask -AskFix $fix
            $after = Get-TestTreeHash -Root $script:stick.Root
            $changed = ((@($after.Keys | Sort-Object) -join '|') -cne (@($before.Keys | Sort-Object) -join '|')) -or
                (@($before.Keys | Where-Object { $after[$_] -ne $before[$_] }).Count -gt 0)
            [pscustomobject]@{
                Result    = $result
                Decisions = @(ConvertTo-TestDecision -Lines (Get-TestLog -Path $script:stick.Log))
                Starts    = $script:starts
                StartVms  = $script:startvms
                Waits     = $script:waits
                Changed   = $changed
            }
            Remove-Item -LiteralPath $script:stick.Root -Recurse -Force
        }
        $real, $dryRun = $runs
        if ($Expect) { $real.Decisions | Should -Contain $Expect }
        if ($Case -like '*, answered No') { $real.Result.Message | Should -BeLike 'A write of * did not finish. To set it right, *. Nothing was started.' }
        $dryRun.Result.ExitCode | Should -Be $real.Result.ExitCode
        $dryRun.Result.Message | Should -BeExactly $real.Result.Message
        $dryRun.Result.Icon | Should -BeExactly $real.Result.Icon
        $dryRun.Result.Caption | Should -BeExactly $real.Result.Caption
        $dryRun.Decisions | Should -BeExactly $real.Decisions
        $dryRun.Starts | Should -Be 0
        $dryRun.StartVms | Should -Be 0
        $dryRun.Changed | Should -BeFalse
        $dryRun.Waits | Should -Be $real.Waits
    }
}

Describe 'What is known of a disk file' {
    BeforeAll {
        $script:removeStep = "remove stick.vmdk.pvm-old, which names the stick's disk; stick.vmdk itself is whole and pointed away from the stick"

        # Let the old version of the stick's disk file $Path stay once $script:late is set, as with
        # a program that holds it; every other copy goes as always.
        function Set-TestHeldOld {
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that sets mocks only.')]
            param([string]$Path)
            $script:late = $false
            $script:heldPath = "$Path.pvm-old"
            Mock -ModuleName PortableVM Remove-PvmWriteCopy {
                if ($script:late -and $Path -eq $script:heldPath) { throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020) }
                [IO.File]::Delete($Path)
            }
        }
        # Return the text of the disarmed descriptor of the stick.
        function Get-TestDisarmed { (Get-TestStickDescriptorText).Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed') }
    }

    Context 'in the step of a leftover' {
        BeforeEach {
            $script:folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $script:file = Join-Path $script:folder 'stick.vmdk'
            Write-TestFile -Path $script:file -Text (Get-TestDisarmed)
            Write-TestFile -Path "$script:file.pvm-old" -Text (Get-TestStickDescriptorText)
            $script:putBack = 'remove stick.vmdk, then rename stick.vmdk.pvm-old back to stick.vmdk, which holds the version before the write'
        }

        It 'removes only the old version when the file is exactly that version, pointed away' {
            $step = Get-PvmLeftoverStep -Path $script:file
            $step.Problem | Should -BeExactly "A write of $script:file did not finish. To set it right, $script:removeStep."
            $step.PutAside | Should -BeExactly 'stick.vmdk stays as it is.'
            @($step.Actions).Count | Should -Be 1
            $step.Actions[0].Do | Should -BeExactly 'Remove'
            $step.Actions[0].Path | Should -BeExactly "$script:file.pvm-old"
            $step.KeepsDisarmed | Should -BeTrue
        }

        It 'keeps the step that puts the old version back when <Case>' -ForEach @(
            @{ Case = 'the file differs by one byte'; New = { (Get-TestDisarmed) + ' ' }; Old = { Get-TestStickDescriptorText } }
            @{ Case = 'the file was cut off'; New = { (Get-TestDisarmed).Substring(0, 60) }; Old = { Get-TestStickDescriptorText } }
            @{ Case = 'the file is empty'; New = { '' }; Old = { Get-TestStickDescriptorText } }
            @{ Case = 'the file is the armed one'; New = { Get-TestStickDescriptorText }; Old = { Get-TestDisarmed } }
            @{ Case = 'both are armed'; New = { Get-TestStickDescriptorText }; Old = { Get-TestStickDescriptorText } }
            @{ Case = 'the old version names no disk either'; New = { Get-TestDisarmed }; Old = { Get-TestDisarmed } }
            @{ Case = 'it is no descriptor'; New = { '<VirtualBox a="1"/>' }; Old = { '<VirtualBox a="0"/>' } }
            @{ Case = 'the file holds a NUL byte'; New = { (Get-TestDisarmed) + "`0" }; Old = { (Get-TestStickDescriptorText) + "`0" } }
        ) {
            [IO.File]::WriteAllText($script:file, (& $New))
            [IO.File]::WriteAllText("$script:file.pvm-old", (& $Old))
            $step = Get-PvmLeftoverStep -Path $script:file
            $step.Problem | Should -BeExactly "A write of $script:file did not finish. To set it right, $script:putBack."
            $step.KeepsDisarmed | Should -BeFalse
        }

        It 'never removes the old version when the file is missing, which would be the only copy' {
            [IO.File]::Delete($script:file)
            $step = Get-PvmLeftoverStep -Path $script:file
            @($step.Actions | Where-Object { $_.Do -eq 'Remove' }) | Should -BeNullOrEmpty
            $step.Problem | Should -BeLike '*rename stick.vmdk.pvm-old back to stick.vmdk.'
        }

        It 'takes no step while the old version of a disarmed file cannot be read' -Tag 'WindowsOnly' {
            $held = [IO.File]::Open("$script:file.pvm-old", 'Open', 'Read', 'None')
            try { $step = Get-PvmLeftoverStep -Path $script:file } finally { $held.Dispose() }
            $step.Problem | Should -BeExactly "A write of $script:file did not finish, and stick.vmdk.pvm-old beside it cannot be read. Close the program that holds it, then start again."
            @($step.Actions).Count | Should -Be 0
        }

        It 'takes no step while the file itself cannot be read, since it may be whole' -Tag 'WindowsOnly' {
            $held = [IO.File]::Open($script:file, 'Open', 'Read', 'None')
            try { $step = Get-PvmLeftoverStep -Path $script:file } finally { $held.Dispose() }
            $step.Problem | Should -BeExactly "A write of $script:file did not finish, and stick.vmdk cannot be read. Close the program that holds it, then start again."
            @($step.Actions).Count | Should -Be 0
        }

        It 'takes no step while neither of the two can be read' -Tag 'WindowsOnly' {
            # Reads fail, but a move would work.
            $held = [IO.File]::Open($script:file, 'Open', 'Read', 'Delete')
            $heldOld = [IO.File]::Open("$script:file.pvm-old", 'Open', 'Read', 'Delete')
            try { $step = Get-PvmLeftoverStep -Path $script:file } finally { $held.Dispose(); $heldOld.Dispose() }
            $step.Problem | Should -BeExactly "A write of $script:file did not finish, and stick.vmdk and stick.vmdk.pvm-old beside it cannot be read. Close the program that holds them, then start again."
            @($step.Actions).Count | Should -Be 0
        }

        It 'lets the copy of the version before stay only for a disarm: <Case>' -Tag 'WindowsOnly' -ForEach @(
            @{ Case = 'a disarm'; Old = { Get-TestStickDescriptorText }; New = { Get-TestDisarmed }; Restores = 0 }
            @{ Case = 'a disarm of a file with a line the launcher does not know'; Old = { (Get-TestStickDescriptorText) + 'ddb.x-y = "1"' }; New = { (Get-TestDisarmed) + 'ddb.x-y = "1"' }; Restores = 1 }
            @{ Case = 'an arm'; Old = { Get-TestDisarmed }; New = { Get-TestStickDescriptorText }; Restores = 1 }
            @{ Case = 'another arm'; Old = { Get-TestStickDescriptorText }; New = { (Get-TestStickDescriptorText).Replace('PhysicalDrive3', 'PhysicalDrive4') }; Restores = 1 }
            @{ Case = 'no descriptor'; Old = { '<VirtualBox a="0"/>' }; New = { '<VirtualBox a="1"/>' }; Restores = 1 }
        ) {
            [IO.File]::Delete("$script:file.pvm-old")
            [IO.File]::WriteAllText($script:file, (& $Old))
            $latin1 = [Text.Encoding]::GetEncoding(28591)
            $change = [pscustomobject]@{ Path = $script:file; Old = $latin1.GetBytes((& $Old)); New = $latin1.GetBytes((& $New)); FirstBackup = "$script:file.orig"; PreviousBackup = "$script:file.previous.orig"; Disarm = $false; Action = 'x' }
            $script:held = @()
            # A program holds both versions right after the swap.
            Mock -ModuleName PortableVM Switch-PvmFile {
                [IO.File]::Replace($Temp, $Path, $Old)
                if ($Path -eq $script:file) { $script:held = @([IO.File]::Open($Path, 'Open', 'Read', 'None'), [IO.File]::Open($Old, 'Open', 'Read', 'None')) }
            }
            Mock -ModuleName PortableVM Save-PvmPreviousCopy { [pscustomobject]@{ Bytes = [byte[]]@(1) } }
            Mock -ModuleName PortableVM Restore-PvmPreviousCopy {}
            try { { Save-PvmFileChange -Change $change -LogPath (Join-Path $script:folder 'l.log') } | Should -Throw } finally { foreach ($stream in $script:held) { $stream.Dispose() } }
            @($script:held).Count | Should -Be 2
            Should -Invoke -CommandName Restore-PvmPreviousCopy -ModuleName PortableVM -Times $Restores -Exactly
        }

        It 'is named for a descriptor with <Case>' -ForEach @(
            @{ Case = 'an extent that was disarmed before'; Text = "createType=`"partitionedDevice`"`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`nRW 9 FLAT `"\\.\PortableVM-disarmed`" 9`n" }
            @{ Case = 'the Linux spelling'; Text = "createType=`"fullDevice`"`nRW 9 FLAT `"/dev/sdq`" 0`n" }
        ) {
            [IO.File]::WriteAllText("$script:file.pvm-old", $Text)
            [IO.File]::WriteAllText($script:file, (ConvertTo-PvmDisarmedDescriptorText -Text $Text))
            (Get-PvmLeftoverStep -Path $script:file).KeepsDisarmed | Should -BeTrue
        }

        It 'needs every extent disarmed, not one of them' {
            # As if a raw device stayed in the rewrite.
            Mock -ModuleName PortableVM ConvertTo-PvmDisarmedDescriptorText { $Text.Replace('PhysicalDrive3', 'PortableVM-disarmed') }
            $text = "createType=`"fullDevice`"`nRW 9 FLAT `"\\.\PhysicalDrive3`" 0`nRW 9 FLAT `"\\.\PhysicalDrive4`" 9`n"
            [IO.File]::WriteAllText("$script:file.pvm-old", $text)
            [IO.File]::WriteAllText($script:file, $text.Replace('PhysicalDrive3', 'PortableVM-disarmed'))
            (Get-PvmLeftoverStep -Path $script:file).KeepsDisarmed | Should -BeFalse
        }

        It 'is named for no link, nor beside a new version that is not in place yet: <Case>' -ForEach @(
            @{ Case = 'the file is a link'; Link = 0; Temp = $false }, @{ Case = 'the old version is a link'; Link = 1; Temp = $false }, @{ Case = 'a .pvm-tmp is there'; Link = -1; Temp = $true }
        ) {
            if ($Temp) { Write-TestFile -Path "$script:file.pvm-tmp" -Text 'x' }
            if ($Link -ge 0) {
                $script:link = @($script:file, "$script:file.pvm-old")[$Link]
                # A link without the right to make one: the attribute of one is enough here.
                Mock -ModuleName PortableVM Test-PvmLinkFile { $Path -eq $script:link }
            }
            (Get-PvmLeftoverStep -Path $script:file).KeepsDisarmed | Should -BeFalse
        }

        It 'is refused by the fix, with nothing moved, while <Case> cannot be read' -Tag 'WindowsOnly' -ForEach @(
            @{ Case = 'the file'; Suffix = '' }, @{ Case = 'the old version'; Suffix = '.pvm-old' }
        ) {
            $context = [pscustomobject]@{ Root = $script:folder; Backups = (Join-Path $script:folder 'LauncherData'); RemovedFolder = ''; LogPath = (Join-Path $script:folder 'l.log'); Names = @{ VM = 'the VM'; Guest = 'the guest' } }
            $step = Get-PvmLeftoverStep -Path $script:file
            $held = [IO.File]::Open("$script:file$Suffix", 'Open', 'Read', 'Delete')
            try { $thrown = try { Repair-PvmLeftover -Context $context -Step $step } catch { $_ } } finally { $held.Dispose() }
            Get-PvmStopMessage -ErrorRecord $thrown | Should -BeLike 'The launcher did not remove stick.vmdk.pvm-old, *Nothing was started.'
            @(Get-ChildItem -LiteralPath $script:folder -Recurse -File | ForEach-Object { $_.Name } | Sort-Object) | Should -BeExactly @('stick.vmdk', 'stick.vmdk.pvm-old')
        }

        It 'is taken by the fix, which moves the old version aside and deletes nothing' {
            $context = [pscustomobject]@{ Root = $script:folder; Backups = (Join-Path $script:folder 'LauncherData'); RemovedFolder = ''; LogPath = (Join-Path $script:folder 'l.log'); Names = @{ VM = 'the VM'; Guest = 'the guest' } }
            Repair-PvmLeftover -Context $context -Step (Get-PvmLeftoverStep -Path $script:file)
            [IO.File]::ReadAllText($script:file) | Should -BeExactly (Get-TestDisarmed)
            [IO.File]::Exists("$script:file.pvm-old") | Should -BeFalse
            [IO.File]::ReadAllText((Join-Path $context.RemovedFolder 'stick.vmdk.pvm-old')) | Should -BeExactly (Get-TestStickDescriptorText)
            Get-PvmLeftoverStep -Path $script:file | Should -BeNullOrEmpty
        }

        It 'is refused by the fix, with nothing moved, when <Case> since it was named' -ForEach @(
            @{ Case = 'the file went'; Change = { [IO.File]::Delete($script:file) } }
            @{ Case = 'the file changed'; Change = { [IO.File]::AppendAllText($script:file, 'x') } }
            @{ Case = 'the file was armed again'; Change = { [IO.File]::WriteAllText($script:file, (Get-TestStickDescriptorText)) } }
            @{ Case = 'the old version changed'; Change = { [IO.File]::AppendAllText("$script:file.pvm-old", 'x') } }
            @{ Case = 'the old version went'; Change = { [IO.File]::Delete("$script:file.pvm-old") } }
        ) {
            $context = [pscustomobject]@{ Root = $script:folder; Backups = (Join-Path $script:folder 'LauncherData'); RemovedFolder = ''; LogPath = (Join-Path $script:folder 'l.log'); Names = @{ VM = 'the VM'; Guest = 'the guest' } }
            $step = Get-PvmLeftoverStep -Path $script:file
            & $Change
            $before = @(Get-ChildItem -LiteralPath $script:folder -Recurse -File | ForEach-Object { "$($_.Name) $($_.Length)" })
            $thrown = try { Repair-PvmLeftover -Context $context -Step $step } catch { $_ }
            Get-PvmStopMessage -ErrorRecord $thrown | Should -BeExactly 'The launcher did not remove stick.vmdk.pvm-old, because it cannot show any more that stick.vmdk is whole and pointed away from the stick. Nothing was started.'
            @(Get-ChildItem -LiteralPath $script:folder -Recurse -File | ForEach-Object { "$($_.Name) $($_.Length)" }) | Should -BeExactly $before
        }
    }

    Context 'in VMware' -Tag 'WindowsOnly' {
        BeforeEach {
            $script:stick = Initialize-TestStick -Name 'known-stick'
            Set-TestPc -Stick $script:stick -Installed 'VMware'
            $script:checks = 0
        }
        AfterEach { if ($script:stick) { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force -ErrorAction SilentlyContinue } }

        It 'says after the VM''s end that a disarmed file is pointed away, and that its old version goes' {
            Set-TestHeldOld -Path $script:stick.VMwareDisk
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; $script:late = $script:checks -ge 2; -not $script:late }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly "The VM has ended, and stick.vmdk is pointed away from the stick, but its old version is still beside it.`n`nA write of $($script:stick.VMwareDisk) did not finish. To set it right, $script:removeStep."
            # The copy of the version before the disarm stays, since the new version does.
            [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeExactly (Get-TestDisarmed)
            [IO.File]::ReadAllText((Join-Path $script:stick.Backups 'VMware\stick.vmdk.previous.orig')) | Should -BeExactly (Get-TestDisarmed)
        }

        It 'warns of the step that puts an armed version back beside a disarmed file that is not exactly it: <Case>' -ForEach @(
            @{ Case = 'after the VM''s end' }, @{ Case = 'after a failed start' }
        ) {
            Set-TestHeldOld -Path $script:stick.VMwareDisk
            # The disarm's new version gets one more byte after its swap.
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Replace($Temp, $Path, $Old); if ($script:late -and $Path -eq $script:stick.VMwareDisk) { [IO.File]::AppendAllText($Path, "`n") } }
            if ($Case -eq 'after a failed start') { Mock -ModuleName PortableVM Invoke-PvmStartProcess { $script:late = $true; throw [ComponentModel.Win32Exception]::new(2) } }
            else { Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; $script:late = $script:checks -ge 2; -not $script:late } }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.Message | Should -BeLike '*stick.vmdk is pointed away from the stick, but its old version is still beside it.*'
            $result.Message | Should -BeLike '*remove stick.vmdk, then rename stick.vmdk.pvm-old back to stick.vmdk*The file that this step puts back may name the stick''s disk, so start the VM only through the launcher.'
            $result.Message | Should -Not -BeLike '*names the stick''s disk now*'
        }

        It 'keeps the copy of the version before when a disarm fails after its swap and the new version stays' {
            $script:late = $false
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; $script:late = $script:checks -ge 2; -not $script:late }
            # As when a program holds the new version right after the swap, before it is read back.
            Mock -ModuleName PortableVM Switch-PvmFile {
                [IO.File]::Replace($Temp, $Path, $Old)
                if ($script:late -and $Path -eq $script:stick.VMwareDisk) { throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020) }
            }
            $copy = Join-Path $script:stick.Backups 'VMware\stick.vmdk.previous.orig'
            Mock -ModuleName PortableVM Restore-PvmPreviousCopy {}
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.Message | Should -BeLike "The VM has ended, and stick.vmdk is pointed away from the stick, but its old version is still beside it.*$script:removeStep*"
            Should -Invoke -CommandName Restore-PvmPreviousCopy -ModuleName PortableVM -Times 0 -Exactly
            [IO.File]::ReadAllText($copy) | Should -BeExactly (Get-TestDisarmed)
        }

        It 'lets the next start ask to remove that old version, and go on after a Yes' {
            Set-TestHeldOld -Path $script:stick.VMwareDisk
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; $script:late = $script:checks -eq 2; $script:checks % 2 -eq 1 }
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).ExitCode | Should -Be 1
            $script:late = $false
            $script:asked = @()
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskFix { param($Question, $Caption) $script:asked += "$Question|$Caption"; $true }
            $result.ExitCode | Should -Be 0 -Because $result.Message
            @($script:asked).Count | Should -Be 1
            $script:asked[0] | Should -BeLike "*$script:removeStep.*stick.vmdk stays as it is. A Yes moves each file it removes to *"
            [IO.File]::Exists("$($script:stick.VMwareDisk).pvm-old") | Should -BeFalse
            [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -BeExactly (Get-TestDisarmed)
        }

        It 'says after <Case> that a disarmed file is pointed away, with its step' -ForEach @(
            @{ Case = 'a failed start'; First = 'Unexpected error while starting the VM: *' }
            @{ Case = 'a VM that did not start'; First = "The VM did not start in VMware within 60 s. VMware's window may say why; then start the VM again." }
        ) {
            Set-TestHeldOld -Path $script:stick.VMwareDisk
            if ($Case -eq 'a failed start') { Mock -ModuleName PortableVM Invoke-PvmStartProcess { $script:late = $true; throw [ComponentModel.Win32Exception]::new(2) } }
            else { Mock -ModuleName PortableVM Test-PvmVmRunning { $script:late = $true; $false } }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.Message | Should -BeLike "$First`n`nstick.vmdk is pointed away from the stick, but its old version is still beside it. A write of *stick.vmdk did not finish. To set it right, $script:removeStep."
            $result.Message | Should -Not -BeLike '*names the stick''s disk now*'
        }

        It 'says may of a file that is no disarmed descriptor although a disarm changes nothing in it, after <Case>' -ForEach @(
            foreach ($case in 'the VM''s end', 'a VM that did not start') {
                @{ Case = "$case`: other text"; Ends = $case -like '*end'; Text = 'other' }
                @{ Case = "$case`: an empty file"; Ends = $case -like '*end'; Text = '' }
                @{ Case = "$case`: an extent without quotes"; Ends = $case -like '*end'; Text = 'RW 9 FLAT \\.\PhysicalDrive3 0' }
            }
        ) {
            $script:text = $Text
            $script:ends = $Ends
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:ends -and $script:checks -eq 1) { return $true }; [IO.File]::WriteAllText($script:stick.VMwareDisk, $script:text); $false }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            if ($Ends) {
                $result.Message | Should -BeExactly ('The VM has ended, but the launcher could not point stick.vmdk away from the stick, so it may still name the stick''s disk. ' +
                    "Start the VM only through the launcher.`n`nit is not a descriptor that is pointed away from the stick")
            } else {
                $result.Message | Should -BeExactly ("The VM did not start in VMware within 60 s. VMware's window may say why; then start the VM again.`n`nstick.vmdk may name the stick's disk now. Start the VM only through the launcher.")
            }
        }

        It 'judges a file in which there is nothing to change by the read that showed it' {
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -eq 1) { return $true }; [IO.File]::WriteAllText($script:stick.VMwareDisk, (Get-TestDisarmed)); $false }
            # As when a program holds the file at every read after the first one.
            Mock -ModuleName PortableVM Get-PvmLeftoverProblem { if ($script:checks -ge 2 -and -not $script:held) { $script:held = [IO.File]::Open($script:stick.VMwareDisk, 'Open', 'Read', 'None') }; '' }
            $script:held = $null
            try { $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher } finally { if ($script:held) { $script:held.Dispose() } }
            $script:held | Should -Not -BeNullOrEmpty
            $result.ExitCode | Should -Be 0 -Because $result.Message
        }

        It 'names one step, and keeps the copy of the version before, when a program holds the new version only for a while' {
            $script:late = $false
            $script:held = $null
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; $script:late = $script:checks -ge 2; -not $script:late }
            Mock -ModuleName PortableVM Switch-PvmFile {
                [IO.File]::Replace($Temp, $Path, $Old)
                if ($script:late -and $Path -eq $script:stick.VMwareDisk) { $script:held = [IO.File]::Open($Path, 'Open', 'Read', 'None') }
            }
            # The program lets go once the stop forms.
            Mock -ModuleName PortableVM Get-PvmWriteStop { $script:held.Dispose(); & (Get-Module PortableVM) { param($text) Get-PvmStopException -Message $text } "$($Values.Leftover) Nothing was started." }
            Mock -ModuleName PortableVM Restore-PvmPreviousCopy {}
            try { $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher } finally { if ($script:held) { $script:held.Dispose() } }
            $result.Message | Should -BeExactly "The VM has ended, and stick.vmdk is pointed away from the stick, but its old version is still beside it.`n`nA write of $($script:stick.VMwareDisk) did not finish. To set it right, $script:removeStep."
            Should -Invoke -CommandName Restore-PvmPreviousCopy -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'says of a stick that is pulled out while its file is created that the file may name its disk, and nothing when it stayed: pulled <Pulled>' -ForEach @(@{ Pulled = $true }, @{ Pulled = $false }) {
            [IO.File]::Delete($script:stick.VMwareDisk)
            $script:pulled = $Pulled
            Mock -ModuleName PortableVM New-PvmVMwareDescriptor { if ($script:pulled) { [IO.Directory]::Delete([IO.Path]::GetDirectoryName($Path), $true) }; throw [IO.IOException]::new('gone', [int]0x80070020) }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            if ($Pulled) { $result.Message | Should -BeLike '*stick.vmdk is missing now. If the stick was pulled out, the file on it may still name*' }
            else { $result.Message | Should -Not -BeLike '*stick.vmdk is missing now*' }
        }

        It 'says may, not still, of a file it cannot read after the VM''s end' {
            $script:held = $null
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -ge 2) { $script:held = [IO.File]::Open($script:stick.VMwareDisk, 'Open', 'Read', 'None'); return $false }; $true }
            try {
                $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
                $result.ExitCode | Should -Be 1
                $result.Message | Should -BeLike ('The VM has ended, but the launcher could not point stick.vmdk away from the stick, so it may still name the stick''s disk. ' +
                    "Start the VM only through the launcher.`n`n?*")
            } finally { if ($script:held) { $script:held.Dispose() } }
        }

        It 'says may, not still, of a file another program changed while it was written after the VM''s end' {
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; $script:checks -lt 2 }
            Mock -ModuleName PortableVM Save-PvmPreviousCopy { if ($script:checks -ge 2) { [IO.File]::WriteAllText($script:stick.VMwareDisk, 'other') } }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike ('The VM has ended, but the launcher could not point stick.vmdk away from the stick, so it may still name the stick''s disk. ' +
                "Start the VM only through the launcher.`n`n*another program changed it after the launcher read it*")
        }

        It 'says of a file at the end of a watch that failed only what one read shows: <Case>' -ForEach @(
            @{ Case = 'missing'; Set = { [IO.File]::Delete($script:stick.VMwareDisk) }; Text = "stick.vmdk is missing now. If the stick was pulled out, the file on it may still name the stick's disk. Start the VM only through the launcher, whose next start sets that right." }
            @{ Case = 'unknown'; Set = { [IO.File]::WriteAllText($script:stick.VMwareDisk, 'other') }; Text = 'stick.vmdk may name the stick''s disk now. Start the VM only through the launcher.' }
            @{ Case = 'disarmed'; Set = { [IO.File]::WriteAllText($script:stick.VMwareDisk, (Get-TestDisarmed)) }; Text = 'stick.vmdk is pointed away from the stick.' }
        ) {
            $script:set = $Set
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -eq 1) { return $true }; & $script:set; throw 'Call cancelled' }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.Message | Should -BeExactly "For 60 s the launcher could not check whether the VM still runs, so it stopped watching it. $Text`n`nCall cancelled"
        }

        It 'says of a stick that is pulled out while its file is pointed at it that the file may name its disk' {
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Delete($Temp); [IO.File]::Delete($Path); throw [IO.FileNotFoundException]::new('Could not find file.') } -ParameterFilter { $Path -eq $script:stick.VMwareDisk }
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Replace($Temp, $Path, $Old) }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike ('The launcher could not rewrite *Nothing was started.' + "`n`nstick.vmdk is missing now. If the stick was pulled out, the file on it may still name the stick's disk. " +
                'Start the VM only through the launcher, whose next start sets that right.')
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'adds nothing to a cut-off swap while its file is pointed at the stick, whose own step says it' {
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Move($Path, $Old); throw [IO.IOException]::new('Unable to move the replacement file.', [int]0x80070499) } -ParameterFilter { $Path -eq $script:stick.VMwareDisk }
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Replace($Temp, $Path, $Old) }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.Message | Should -BeExactly "A write of $($script:stick.VMwareDisk) did not finish. To set it right, rename stick.vmdk.pvm-old back to stick.vmdk and remove stick.vmdk.pvm-tmp. Nothing was started."
        }
    }

    Context 'in VirtualBox' -Tag 'WindowsOnly' {
        BeforeEach {
            $script:stick = Initialize-TestStick -Name 'known-vbox-stick'
            Set-TestPc -Stick $script:stick -Installed 'VirtualBox'
            Mock -ModuleName PortableVM Wait-PvmProcessExit {}
            $script:checks = 0
        }
        AfterEach { if ($script:stick) { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force -ErrorAction SilentlyContinue } }

        It 'ends with the old version''s step, not as if all were well, after both tries' {
            Set-TestHeldOld -Path $script:stick.VirtualBoxDisk
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; $script:late = $script:checks -ge 2; -not $script:late }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly "The VM has ended, and stick.vmdk is pointed away from the stick, but its old version is still beside it.`n`nA write of $($script:stick.VirtualBoxDisk) did not finish. To set it right, $script:removeStep."
            $log = @(Get-TestLog -Path $script:stick.Log)
            @($log | Where-Object { $_ -like 'Note: stick.vmdk is pointed away from the stick, but a write of it did not finish: *' }).Count | Should -Be 1
            @($log | Where-Object { $_ -like '*could not be pointed away*' }) | Should -BeNullOrEmpty
        }

        It 'says after a failed start that a disarmed file is pointed away, with its step' {
            Set-TestHeldOld -Path $script:stick.VirtualBoxDisk
            Mock -ModuleName PortableVM Invoke-PvmNative { $script:late = $true; [pscustomobject]@{ ExitCode = 1; Output = 'VBoxManage: error: no luck' } } -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.Message | Should -BeExactly ("VirtualBox could not start the VM:`n`nVBoxManage: error: no luck`n`nstick.vmdk is pointed away from the stick, but its old version is still beside it. " +
                "A write of $($script:stick.VirtualBoxDisk) did not finish. To set it right, $script:removeStep.")
        }

        It 'says may, not still, of a file it cannot read after the VM''s end, in both tries' {
            $script:held = $null
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -ge 2) { $script:held = [IO.File]::Open($script:stick.VirtualBoxDisk, 'Open', 'Read', 'None'); return $false }; $true }
            try { $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher } finally { if ($script:held) { $script:held.Dispose() } }
            $result.Message | Should -BeLike '*so it may still name the stick''s disk. Start the VM only through the launcher.*'
        }

        It 'ends well, as VMware does, when a disarm worked in a file with a line the launcher does not know' {
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -eq 1) { return $true }; [IO.File]::AppendAllText($script:stick.VirtualBoxDisk, "ddb.x-y = `"1`"`n"); $false }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            Get-TestLog -Path $script:stick.Log | Should -Contain 'stick.vmdk: pointed away from the stick'
        }

        It 'says may of a file that became no descriptor right after its disarm: <Case>' -ForEach @(
            @{ Case = 'other text'; Text = 'other' }, @{ Case = 'an empty file'; Text = '' }, @{ Case = 'a NUL byte'; Text = "a`0b" }
        ) {
            $script:text = $Text
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; $script:checks -lt 2 }
            # The log's line is the first thing after the write.
            Mock -ModuleName PortableVM Write-PvmLog { if ($Message -ceq 'stick.vmdk: pointed away from the stick') { $script:changed = $true; [IO.File]::WriteAllText($script:stick.VirtualBoxDisk, $script:text) } }
            $script:changed = $false
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $script:changed | Should -BeTrue
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike 'The VM has ended, but the launcher could not point stick.vmdk away from the stick, so it may still name the stick''s disk. Start the VM only through the launcher.*'
        }

        It 'ends well when a file with such a line cannot be read for a moment after its disarm' {
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -eq 1) { return $true }; [IO.File]::AppendAllText($script:stick.VirtualBoxDisk, "ddb.x-y = `"1`"`n"); $false }
            $script:held = $null
            Mock -ModuleName PortableVM Write-PvmLog { if ($Message -ceq 'stick.vmdk: pointed away from the stick') { $script:held = [IO.File]::Open($script:stick.VirtualBoxDisk, 'Open', 'Read', 'None') } }
            Mock -ModuleName PortableVM Wait-PvmProcessExit { if ($script:held) { $script:held.Dispose() } }
            try { $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher } finally { if ($script:held) { $script:held.Dispose() } }
            $script:held | Should -Not -BeNullOrEmpty
            $result.ExitCode | Should -Be 0 -Because $result.Message
        }

        It 'says may of a file that became no descriptor <Case>' -ForEach @(
            @{ Case = 'when the VM ended'; Early = $true; Text = 'other' }
            @{ Case = 'after it was pointed away'; Early = $false; Text = 'other' }
            @{ Case = 'after it was pointed away, with a NUL byte'; Early = $false; Text = "a`0b" }
        ) {
            $script:early = $Early
            $script:text = $Text
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -eq 1) { return $true }; if ($script:early) { [IO.File]::WriteAllText($script:stick.VirtualBoxDisk, $script:text) }; $false }
            Mock -ModuleName PortableVM Wait-PvmProcessExit { if (-not $script:early) { [IO.File]::WriteAllText($script:stick.VirtualBoxDisk, $script:text) } }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike 'The VM has ended, but the launcher could not point stick.vmdk away from the stick, so it may still name the stick''s disk. Start the VM only through the launcher.*'
        }

        It 'says of a file at the end of a watch that failed that it is missing' {
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -eq 1) { return $true }; [IO.File]::Delete($script:stick.VirtualBoxDisk); throw 'Call cancelled' }
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -BeLike 'For 60 s *so it stopped watching it. stick.vmdk is missing now. If the stick was pulled out,*Call cancelled'
        }

        It 'says of a stick that is pulled out while its file is pointed at it that the file may name its disk' {
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Delete($Temp); [IO.File]::Delete($Path); throw [IO.FileNotFoundException]::new('Could not find file.') } -ParameterFilter { $Path -eq $script:stick.VirtualBoxDisk }
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Replace($Temp, $Path, $Old) }
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -BeLike '*Nothing was started.*stick.vmdk is missing now. If the stick was pulled out, the file on it may still name*'
        }

        It 'says nothing of the disk file when another file''s write fails before it' {
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Delete($script:stick.VirtualBoxDisk); throw [IO.IOException]::new('gone', [int]0x80070020) } -ParameterFilter { $Path -eq $script:stick.Vbox }
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Replace($Temp, $Path, $Old) }
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -Not -BeLike '*stick.vmdk is missing now*'
        }

        It 'logs that it pointed the file away once more only when it did' {
            Mock -ModuleName PortableVM Wait-PvmProcessExit {
                Set-ItemProperty -LiteralPath $script:stick.VirtualBoxDisk -Name IsReadOnly -Value $false
                [IO.File]::WriteAllText($script:stick.VirtualBoxDisk, (Get-TestStickDescriptorText -Newline "`n"))
                Set-ItemProperty -LiteralPath $script:stick.VirtualBoxDisk -Name IsReadOnly -Value $true
            }
            try { $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher }
            finally { Set-ItemProperty -LiteralPath $script:stick.VirtualBoxDisk -Name IsReadOnly -Value $false }
            $result.Message | Should -BeLike 'The VM has ended, but the launcher could not point stick.vmdk away from the stick, so it still names the stick''s disk.*'
            $log = @(Get-TestLog -Path $script:stick.Log)
            $log | Should -Contain 'stick.vmdk: pointed at the stick again after the VM ended'
            @($log | Where-Object { $_ -like '*pointed it away once more*' }) | Should -BeNullOrEmpty
            @($log | Where-Object { $_ -eq 'stick.vmdk: pointed away from the stick' }).Count | Should -Be 1
        }
    }
}

Describe 'A disk line that the launcher cannot read' -Tag 'WindowsOnly' {
    BeforeAll {
        $script:mayText = "The VM has ended, but the launcher could not point stick.vmdk away from the stick, so it may still name the stick's disk. Start the VM only through the launcher.`n`nstick.vmdk holds a disk line that the launcher cannot read."

        # Put the line $script:line into the descriptor $Path, $script:end after it: after its last
        # line, or with $script:first before its first extent.
        function Add-TestDiskLine {
            param([string]$Path)
            $text = [IO.File]::ReadAllText($Path)
            $text = if ($script:first) { $text.Insert($text.IndexOf('RW '), $script:line + $script:end) } else { $text + $script:line + $script:end }
            [IO.File]::WriteAllText($Path, $text, [Text.Encoding]::GetEncoding(28591))
        }
        function Initialize-TestDiskLine {
            param([string]$Program, [string]$Line = 'RW 9 FLAT \\.\PhysicalDrive3 0', [string]$End = "`r`n", [bool]$First = $false)
            $script:stick = Initialize-TestStick -Name "line-$Program"
            Set-TestPc -Stick $script:stick -Installed $Program
            Mock -ModuleName PortableVM Wait-PvmProcessExit {}
            $script:line = $Line; $script:end = $End; $script:first = $First; $script:checks = 0
            $script:disk = if ($Program -eq 'VMware') { $script:stick.VMwareDisk } else { $script:stick.VirtualBoxDisk }
        }
    }
    AfterEach { if ($script:stick) { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force -ErrorAction SilentlyContinue } }

    Context 'beside a normal one' {
        It 'stops after the VM''s end, and the log never says that the file is pointed away: <Program>, <Line>, <EndName><Where>' -ForEach @(
            foreach ($program in 'VMware', 'VirtualBox') {
                foreach ($line in 'RW 9 FLAT \\.\PhysicalDrive3 0', 'RW 9 VMFSRAW "\\.\PhysicalDrive3" 0', 'RW 9 FLAT "\\.\PhysicalDrive3" 0 x', 'rw 9 flat \\.\PhysicalDrive3 0', "`t RdOnly 9 VMFS `"a`"",
                    'NOACCESS 9 SPARSE "a"', 'RW 9 ZERO "\\.\PhysicalDrive3"', 'RW 9 FLAT "//./PhysicalDrive3" 0', 'RW 9 FLAT "" 0', 'RW', "`fRW 9 FLAT \\.\PhysicalDrive3 0") {
                    @{ Program = $program; Line = $line; End = "`r`n"; EndName = 'CRLF'; First = $false; Where = '' }
                }
                @{ Program = $program; Line = 'RW 9 FLAT \\.\PhysicalDrive3 0'; End = "`r`n"; EndName = 'CRLF'; First = $true; Where = ', first' }
                @{ Program = $program; Line = 'RW 9 FLAT \\.\PhysicalDrive3 0'; End = "`n"; EndName = 'LF'; First = $false; Where = '' }
                @{ Program = $program; Line = 'RW 9 FLAT \\.\PhysicalDrive3 0'; End = "`r"; EndName = 'CR'; First = $false; Where = '' }
                @{ Program = $program; Line = 'RW 9 FLAT \\.\PhysicalDrive3 0'; End = ''; EndName = 'no end'; First = $false; Where = '' }
                @{ Program = $program; Line = "$([char]0xA0)RW 9 FLAT \\.\PhysicalDrive3 0"; End = "`r`n"; EndName = 'after a hard blank'; First = $false; Where = '' }
                @{ Program = $program; Line = 'RW 1400000 ZE'; End = ''; EndName = 'cut off'; First = $false; Where = '' }
            }
        ) {
            Initialize-TestDiskLine -Program $Program -Line $Line -End $End -First $First
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -eq 1) { return $true }; if ($script:checks -eq 2) { Add-TestDiskLine -Path $script:disk }; $false }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly $script:mayText
            # The lines that the launcher reads are pointed away.
            [IO.File]::ReadAllText($script:disk) | Should -Not -Match 'RW 2500000 FLAT "\\\\\.\\PhysicalDrive3"'
            [IO.File]::ReadAllText($script:disk) | Should -Match 'PortableVM-disarmed'
            $log = @(Get-TestLog -Path $script:stick.Log)
            @($log | Where-Object { $_ -like '*pointed away from the stick' }) | Should -BeNullOrEmpty
            @($log | Where-Object { $_ -ceq 'Note: stick.vmdk could not be pointed away from the stick: it holds a disk line that the launcher cannot read' }).Count |
                Should -Be ([int]($Program -eq 'VirtualBox'))
        }

        It 'stops too when it is the only one and the launcher replaced a device in it: <Program>, <Line>' -ForEach @(
            foreach ($program in 'VMware', 'VirtualBox') {
                @{ Program = $program; Line = 'RW 9 FLAT "\\.\PhysicalDrive3" 0 x' }
                @{ Program = $program; Line = 'RW 9 FLAT "\\.\PhysicalDrive3" 0 "\\.\PhysicalDrive4"' }
            }
        ) {
            Initialize-TestDiskLine -Program $Program -Line $Line
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -eq 1) { return $true }; if ($script:checks -eq 2) { [IO.File]::WriteAllText($script:disk, "createType=`"fullDevice`"`r`n$script:line`r`n") }; $false }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly $script:mayText
            @(Get-TestLog -Path $script:stick.Log | Where-Object { $_ -like '*pointed away from the stick' }) | Should -BeNullOrEmpty
        }

        It 'stops when the line comes after the first disarm, in VirtualBox''s second read' {
            Initialize-TestDiskLine -Program 'VirtualBox'
            Mock -ModuleName PortableVM Wait-PvmProcessExit { Add-TestDiskLine -Path $script:disk }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly $script:mayText
        }

        It 'is said in one message when another program takes the line out before the launcher says it' {
            Initialize-TestDiskLine -Program 'VMware'
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -eq 1) { return $true }; if ($script:checks -eq 2) { Add-TestDiskLine -Path $script:disk }; $false }
            $script:taken = $false
            Mock -ModuleName PortableVM Get-PvmStopMessage { if ($ErrorRecord.Exception.Data['PvmStop']) { $ErrorRecord.Exception.Message } }
            Mock -ModuleName PortableVM Get-PvmStopMessage {
                $script:taken = $true
                [IO.File]::WriteAllText($script:disk, (Get-TestStickDescriptorText).Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed'))
                'it holds a disk line that the launcher cannot read'
            } -ParameterFilter { -not $script:taken -and $ErrorRecord.Exception.Message -like '*disk line that the launcher cannot read*' }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $script:taken | Should -BeTrue
            $result.Message | Should -BeExactly $script:mayText
        }

        It 'is not called pointed away after <Case>: <Program>' -ForEach @(
            foreach ($program in 'VMware', 'VirtualBox') { @{ Program = $program; Case = 'a failed start' }; @{ Program = $program; Case = 'a VM that did not start' } }
        ) {
            Initialize-TestDiskLine -Program $Program
            if ($Case -eq 'a VM that did not start') { Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -eq 1) { Add-TestDiskLine -Path $script:disk }; $false } }
            elseif ($Program -eq 'VMware') { Mock -ModuleName PortableVM Invoke-PvmStartProcess { Add-TestDiskLine -Path $script:disk; throw [ComponentModel.Win32Exception]::new(2) } }
            else { Mock -ModuleName PortableVM Invoke-PvmNative { Add-TestDiskLine -Path $script:disk; [pscustomobject]@{ ExitCode = 1; Output = 'VBoxManage: error: no luck' } } -ParameterFilter { $ArgumentList[0] -eq 'startvm' } }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $first = if ($Case -eq 'a VM that did not start') { "The VM did not start in $Program within 60 s. $Program's window may say why; then start the VM again." }
            elseif ($Program -eq 'VMware') { 'Unexpected error while starting the VM: *' } else { "VirtualBox could not start the VM:`n`nVBoxManage: error: no luck" }
            $result.Message | Should -BeLike "$first`n`nstick.vmdk may name the stick's disk now. Start the VM only through the launcher."
            @(Get-TestLog -Path $script:stick.Log | Where-Object { $_ -like '*pointed away from the stick' }) | Should -BeNullOrEmpty
        }
    }

    Context 'is no alarm' {
        It 'for a normal run whose descriptor holds <Case>, with the messages and the log of a plain one: <Program>' -ForEach @(
            foreach ($program in 'VMware', 'VirtualBox') {
                foreach ($newline in "`r`n", "`n") {
                    $end = if ($newline -eq "`n") { 'LF' } else { 'CRLF' }
                    @{ Program = $program; Newline = $newline; Case = "the launcher's two extents, $end"; Text = { param($t) $t } }
                    @{ Program = $program; Newline = $newline; Case = "a setting the launcher does not know, $end"; Text = { param($t) $t + 'ddb.x-y = "1"' } }
                    @{ Program = $program; Newline = $newline; Case = "a setting that begins like an access, $end"; Text = { param($t) $t + 'RWmode = "1"' } }
                    @{ Program = $program; Newline = $newline; Case = "a comment that looks like an extent, $end"; Text = { param($t) $t + '# RW 9 FLAT \\.\PhysicalDrive3 0' } }
                    @{ Program = $program; Newline = $newline; Case = "a comment with an access, $end"; Text = { param($t) "# Extent description RW`n" + $t } }
                    @{ Program = $program; Newline = $newline; Case = "blank lines and blanks at the end of an extent, $end"; Text = { param($t) $t.Replace(' ZERO', " ZERO `t") + "`n `t`n" } }
                    @{ Program = $program; Newline = $newline; Case = "lower case and more blanks, $end"; Text = { param($t) $t.Replace('RW 2500000 FLAT ', " rw  2500000`tflat  ").Replace('RW 1400000 ZERO', 'rw 1400000 zero') } }
                    @{ Program = $program; Newline = $newline; Case = "a byte order mark, $end"; Text = { param($t) [string]::new([char[]](0xEF, 0xBB, 0xBF)) + $t } }
                    @{ Program = $program; Newline = $newline; Case = "a byte order mark before the extents, $end"; Text = { param($t) $at = $t.IndexOf('RW '); [string]::new([char[]](0xEF, 0xBB, 0xBF)) + $t.Substring($at) } }
                    # As the start reads it: a line ends at LF only, so this is one comment, or one setting.
                    @{ Program = $program; Newline = $newline; Case = "a comment with a CR and an access in it, $end"; Text = { param($t) $t + "# x`rRW 9 FLAT \\.\PhysicalDrive3 0`n" } }
                    @{ Program = $program; Newline = $newline; Case = "a setting with a CR and an access in it, $end"; Text = { param($t) $t + "ddb.x = `"a`rRW b`"`n" } }
                    @{ Program = $program; Newline = $newline; Case = "no line end at the end, $end"; Text = { param($t) $t.TrimEnd() } }
                    @{ Program = $program; Newline = $newline; Case = "two raw extents, $end"; Text = { param($t) $t.Replace('RW 1400000 ZERO', 'RW 1400000 FLAT "\\.\PhysicalDrive3" 2500000') } }
                    @{ Program = $program; Newline = $newline; Case = "an extent disarmed before, in other letters, $end"; Text = { param($t) $t.Replace('RW 1400000 ZERO', 'RW 1400000 FLAT "\\.\portablevm-DISARMED" 0') } }
                    @{ Program = $program; Newline = $newline; Case = "a Linux device, $end"; Text = { param($t) $t.Replace('\\.\PhysicalDrive3', '/dev/sdq') } }
                    @{ Program = $program; Newline = $newline; Case = "read-only and no-access extents, $end"; Text = { param($t) $t.Replace('RW 1400000 ZERO', 'RDONLY 1000000 ZERO' + "`n" + 'NOACCESS 400000 FLAT "\\?\PhysicalDrive3" 9') } }
                }
            }
        ) {
            Initialize-TestDiskLine -Program $Program
            $script:text = & $Text (Get-TestStickDescriptorText -Newline $Newline)
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -eq 1) { return $true }; if ($script:checks -eq 2 -and $null -ne $script:text) { [IO.File]::WriteAllText($script:disk, $script:text, [Text.Encoding]::GetEncoding(28591)) }; $false }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            $result.Message | Should -BeExactly ''
            $log = @(Get-TestLog -Path $script:stick.Log)
            $log | Should -Contain 'stick.vmdk: pointed away from the stick'
            @($log | Where-Object { $_ -like 'Note: *' -or $_ -like 'STOPPED: *' }) | Should -BeNullOrEmpty
            # A run of the same stick whose descriptor stays as the launcher wrote it.
            Remove-Item -LiteralPath $script:stick.Root -Recurse -Force
            Initialize-TestDiskLine -Program $Program
            $script:text = $null
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).ExitCode | Should -Be 0
            $log | Should -BeExactly @(Get-TestLog -Path $script:stick.Log)
        }

        It 'for a file in which nothing is to be changed: <Program>' -ForEach @(@{ Program = 'VMware' }, @{ Program = 'VirtualBox' }) {
            Initialize-TestDiskLine -Program $Program
            Mock -ModuleName PortableVM Test-PvmVmRunning {
                $script:checks++
                if ($script:checks -eq 1) { return $true }
                if ($script:checks -eq 2) { [IO.File]::WriteAllText($script:disk, (Get-TestStickDescriptorText).Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed')) }
                $false
            }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
        }

        It 'and the words of a file with no readable disk line stay as they were' {
            Initialize-TestDiskLine -Program 'VMware'
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -eq 1) { return $true }; [IO.File]::WriteAllText($script:disk, 'RW 9 FLAT \\.\PhysicalDrive3 0'); $false }
            (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -BeLike '*it is not a descriptor that is pointed away from the stick'
        }
    }
}

Describe 'An old version that goes by itself' {
    BeforeAll {
        # Let the removal of the old version of $script:target fail three times, then run
        # $script:after, as when the program that held it did something.
        function Set-TestLateOld {
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that sets mocks only.')]
            param()
            $script:tries = 0
            $script:armed = $true
            Mock -ModuleName PortableVM Invoke-PvmSleep {}
            Mock -ModuleName PortableVM Remove-PvmWriteCopy {
                if ($script:armed -and $Path -eq "$script:target.pvm-old") {
                    $script:tries++
                    if ($script:tries -eq 3) { & $script:after }
                    throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020)
                }
                [IO.File]::Delete($Path)
            }
        }
        function New-TestLateChange {
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object for a test.')]
            param([string]$Old, [string]$New, [bool]$Disarm)
            $latin1 = [Text.Encoding]::GetEncoding(28591)
            Write-TestFile -Path $script:target -Text $Old
            Write-TestFile -Path "$script:target.previous" -Text 'before'
            [pscustomobject]@{ Path = $script:target; Old = $latin1.GetBytes($Old); New = $latin1.GetBytes($New); FirstBackup = "$script:target.first"; PreviousBackup = "$script:target.previous"; Disarm = $Disarm; Action = 'x' }
        }
        function Get-TestLateStop {
            param($Change)
            try { Save-PvmFileChange -Change $Change -LogPath $script:log; '' } catch { $stop = Get-PvmStopMessage -ErrorRecord $_; if ($stop) { $stop } else { "$_" } }
        }
        $script:armedText = { Get-TestStickDescriptorText }
        $script:disarmedText = { (Get-TestStickDescriptorText).Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed') }
    }
    BeforeEach {
        $script:folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:target = Join-Path $script:folder 'stick.vmdk'
        $script:log = Join-Path $script:folder 'l.log'
        $script:after = { [IO.File]::Delete("$script:target.pvm-old") }
        Mock -ModuleName PortableVM Write-Host {}
    }

    Context 'is done' {
        It 'when the file holds exactly what was written, and the copy fits the version before: <Case>' -ForEach @(
            @{ Case = 'a disarm'; Old = { & $script:armedText }; New = { & $script:disarmedText }; Disarm = $true; Copy = { & $script:disarmedText } }
            @{ Case = 'an arm'; Old = { & $script:disarmedText }; New = { & $script:armedText }; Disarm = $true; Copy = { & $script:disarmedText } }
            @{ Case = 'a .vmx'; Old = { Get-TestVmxText }; New = { Get-TestVmxText -Add 'a = "b"' }; Disarm = $false; Copy = { Get-TestVmxText } }
            @{ Case = 'a .vbox'; Old = { '<VirtualBox a="0"/>' }; New = { '<VirtualBox a="1"/>' }; Disarm = $false; Copy = { '<VirtualBox a="0"/>' } }
        ) {
            $change = New-TestLateChange -Old (& $Old) -New (& $New) -Disarm $Disarm
            Set-TestLateOld
            Get-TestLateStop -Change $change | Should -BeExactly ''
            $script:tries | Should -Be 3
            [IO.File]::ReadAllText($script:target) | Should -BeExactly (& $New)
            [IO.File]::ReadAllText("$script:target.previous") | Should -BeExactly (& $Copy)
            @(Get-TestLog -Path $script:log) | Should -BeExactly @('Note: the old version of stick.vmdk could not be removed at first, but is gone now')
        }
    }

    Context 'is not done, and everything stays as it was' {
        It 'when <Case>' -ForEach @(
            @{ Case = 'it is still there'; Expect = '*remove stick.vmdk.pvm-old, which names the stick''s disk*'; Set = {} }
            @{ Case = 'the file differs by one byte'; Expect = '*could not remove *stick.vmdk.pvm-old after it rewrote *'; Set = { [IO.File]::Delete("$script:target.pvm-old"); [IO.File]::AppendAllText($script:target, ' ') } }
            @{ Case = 'the file is gone too'; Expect = '*could not remove *stick.vmdk.pvm-old after it rewrote *'; Set = { [IO.File]::Delete("$script:target.pvm-old"); [IO.File]::Delete($script:target) } }
            @{ Case = 'the file is the old version again'; Expect = '*could not remove *stick.vmdk.pvm-old after it rewrote *'; Set = { [IO.File]::Delete($script:target); [IO.File]::Move("$script:target.pvm-old", $script:target) } }
            @{ Case = 'a .pvm-tmp is there'; Expect = '*remove stick.vmdk.pvm-tmp*'; Set = { [IO.File]::Delete("$script:target.pvm-old"); [IO.File]::WriteAllText("$script:target.pvm-tmp", 'x') } }
        ) {
            $script:after = $Set
            $change = New-TestLateChange -Old (& $script:armedText) -New (& $script:disarmedText) -Disarm $true
            Set-TestLateOld
            Get-TestLateStop -Change $change | Should -BeLike $Expect
            $keeps = $Case -eq 'it is still there'
            [IO.File]::ReadAllText("$script:target.previous") | Should -BeExactly $(if ($keeps) { & $script:disarmedText } else { 'before' })
            if (Test-Path -LiteralPath $script:log) { [IO.File]::ReadAllText($script:log) | Should -Not -Match 'is gone now' }
        }

        It 'when the file cannot be read' -Tag 'WindowsOnly' {
            $script:held = $null
            $script:after = { [IO.File]::Delete("$script:target.pvm-old"); $script:held = [IO.File]::Open($script:target, 'Open', 'Read', 'None') }
            $change = New-TestLateChange -Old (& $script:armedText) -New (& $script:disarmedText) -Disarm $true
            Set-TestLateOld
            try { $stop = Get-TestLateStop -Change $change } finally { if ($script:held) { $script:held.Dispose() } }
            $stop | Should -BeLike '*could not remove *stick.vmdk.pvm-old after it rewrote *'
            [IO.File]::ReadAllText("$script:target.previous") | Should -BeExactly 'before'
        }

        It 'when it goes only while the launcher looks, with its step' {
            $script:after = {}
            $change = New-TestLateChange -Old (& $script:armedText) -New (& $script:disarmedText) -Disarm $true
            Set-TestLateOld
            # It goes right after a look that found it there.
            Mock -ModuleName PortableVM Test-PvmWriteDone { [IO.File]::Delete("$script:target.pvm-old"); $false }
            Get-TestLateStop -Change $change | Should -BeLike '*remove stick.vmdk.pvm-old, which names the stick''s disk*'
            [IO.File]::ReadAllText("$script:target.previous") | Should -BeExactly (& $script:disarmedText)
        }

        It 'when the folder still lists <Case>, though it cannot be opened' -ForEach @(
            @{ Case = 'the old version'; Names = @('stick.vmdk', 'stick.vmdk.pvm-old') }
            @{ Case = 'the old version in other letters'; Names = @('stick.vmdk', 'STICK.VMDK.PVM-OLD') }
            @{ Case = 'a .pvm-tmp'; Names = @('stick.vmdk', 'stick.vmdk.pvm-tmp') }
            @{ Case = 'nothing that can be read'; Names = $null }
        ) {
            # As when its delete is noted, but a program still holds it.
            $script:names = $Names
            Mock -ModuleName PortableVM Get-PvmFolderName { if ($null -eq $script:names) { throw [IO.IOException]::new('The device is not ready.', [int]0x80070015) }; $script:names }
            $change = New-TestLateChange -Old (& $script:armedText) -New (& $script:disarmedText) -Disarm $true
            Set-TestLateOld
            Get-TestLateStop -Change $change | Should -BeLike '*could not remove *stick.vmdk.pvm-old after it rewrote *'
            [IO.File]::ReadAllText("$script:target.previous") | Should -BeExactly 'before'
        }
    }

    Context 'in a run' -Tag 'WindowsOnly' {
        AfterEach { if ($script:stick) { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force -ErrorAction SilentlyContinue } }

        It 'goes on with a note, exit code 0 and the right copy: <Program>, <When>' -ForEach @(
            foreach ($program in 'VMware', 'VirtualBox') { @{ Program = $program; When = 'at the arm' }; @{ Program = $program; When = 'at the disarm' } }
        ) {
            $script:stick = Initialize-TestStick -Name "late-$Program"
            Set-TestPc -Stick $script:stick -Installed $Program
            Mock -ModuleName PortableVM Wait-PvmProcessExit {}
            $script:target = if ($Program -eq 'VMware') { $script:stick.VMwareDisk } else { $script:stick.VirtualBoxDisk }
            $script:checks = 0
            Set-TestLateOld
            $script:armed = $When -eq 'at the arm'
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -ge 2) { $script:armed = -not $script:atArm }; $script:checks -lt 2 }
            $script:atArm = $When -eq 'at the arm'
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 0 -Because $result.Message
            $result.Message | Should -BeExactly ''
            $log = @(Get-TestLog -Path $script:stick.Log)
            @($log | Where-Object { $_ -ceq 'Note: the old version of stick.vmdk could not be removed at first, but is gone now' }).Count | Should -Be 1
            @($log | Where-Object { $_ -ceq 'stick.vmdk: pointed away from the stick' }).Count | Should -Be 1
            @($log | Where-Object { $_ -like 'STOPPED: *' }) | Should -BeNullOrEmpty
            [IO.File]::ReadAllText($script:target) | Should -Match 'PortableVM-disarmed'
            $copy = Get-ChildItem -LiteralPath $script:stick.Backups -Recurse -Filter 'stick.vmdk.previous.orig'
            [IO.File]::ReadAllText($copy.FullName) | Should -Match 'PortableVM-disarmed'
        }
    }
}

Describe 'An old version of a backup copy that goes by itself' {
    BeforeAll {
        # Let the removal of the old version of $script:copy fail three times while $script:on is set,
        # then run $script:after, as when the program that held it did something.
        function Set-TestLateCopy {
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that sets mocks only.')]
            param()
            $script:tries = 0
            $script:on = $true
            $script:after = { [IO.File]::Delete("$script:copy.pvm-old") }
            Mock -ModuleName PortableVM Invoke-PvmSleep {}
            Mock -ModuleName PortableVM Remove-PvmWriteCopy {
                if ($script:on -and $Path -eq "$script:copy.pvm-old") {
                    $script:tries++
                    if ($script:tries -eq 3) { & $script:after }
                    throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020)
                }
                [IO.File]::Delete($Path)
            }
        }
        # Return the stop's message, or the error's own, of the script block $Run, '' when it throws none.
        function Get-TestThrown {
            param([scriptblock]$Run)
            try { $null = & $Run; '' } catch { $stop = Get-PvmStopMessage -ErrorRecord $_; if ($stop) { $stop } else { "ERROR $_" } }
        }
        function Get-TestByteArray { param([string]$Text) , [Text.Encoding]::GetEncoding(28591).GetBytes($Text) }
        $script:armedText = { Get-TestStickDescriptorText }
        $script:disarmedText = { (Get-TestStickDescriptorText).Replace('\\.\PhysicalDrive3', '\\.\PortableVM-disarmed') }
        $script:noteFor = { param($name) "Note: the old version of $name could not be removed at first, but is gone now" }
        $script:mainText = "The launcher could not write the copy *, because its version before could not be removed from beside it, so it did not rewrite *. Nothing was started."
    }

    Context 'in a write' {
        BeforeEach {
            $script:folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $script:file = Join-Path $script:folder 'stick.vmdk'
            $script:copy = Join-Path $script:folder 'backups\stick.vmdk.previous.orig'
            $script:log = Join-Path $script:folder 'l.log'
            Mock -ModuleName PortableVM Write-Host {}
            function New-TestCopyChange {
                [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object for a test.')]
                param([string]$Old = (& $script:armedText), [string]$New = (& $script:disarmedText), [bool]$Disarm = $true)
                Write-TestFile -Path $script:file -Text $Old
                Write-TestFile -Path $script:copy -Text 'before'
                [pscustomobject]@{ Path = $script:file; Old = (Get-TestByteArray $Old); New = (Get-TestByteArray $New); FirstBackup = (Join-Path $script:folder 'backups\stick.vmdk.orig'); PreviousBackup = $script:copy; Disarm = $Disarm; Action = 'x' }
            }
        }

        It 'goes on with a note, and the copy holds the version before: <Case>' -ForEach @(
            @{ Case = 'a disarm'; Old = { & $script:armedText }; New = { & $script:disarmedText }; Disarm = $true; Copy = { & $script:disarmedText } }
            @{ Case = 'an arm'; Old = { & $script:disarmedText }; New = { & $script:armedText }; Disarm = $true; Copy = { & $script:disarmedText } }
            @{ Case = 'a .vmx'; Old = { Get-TestVmxText }; New = { Get-TestVmxText -Add 'a = "b"' }; Disarm = $false; Copy = { Get-TestVmxText } }
            @{ Case = 'a .vbox'; Old = { '<VirtualBox a="0"/>' }; New = { '<VirtualBox a="1"/>' }; Disarm = $false; Copy = { '<VirtualBox a="0"/>' } }
        ) {
            $change = New-TestCopyChange -Old (& $Old) -New (& $New) -Disarm $Disarm
            Set-TestLateCopy
            Get-TestThrown { Save-PvmFileChange -Change $change -LogPath $script:log } | Should -BeExactly ''
            $script:tries | Should -Be 3
            [IO.File]::ReadAllText($script:file) | Should -BeExactly (& $New)
            [IO.File]::ReadAllText($script:copy) | Should -BeExactly (& $Copy)
            @(Get-TestLog -Path $script:log) | Should -BeExactly @(& $script:noteFor 'stick.vmdk.previous.orig')
            @(Get-ChildItem -LiteralPath $script:folder -Recurse -File | Where-Object { $_.Name -like '*.pvm-*' }) | Should -BeNullOrEmpty
        }

        It 'returns what it replaced and wrote, so that a rewrite that fails then puts the copy before back' {
            $change = New-TestCopyChange
            Set-TestLateCopy
            # The file itself cannot be rewritten after that.
            Mock -ModuleName PortableVM Switch-PvmFile { [IO.File]::Replace($Temp, $Path, $Old) }
            Mock -ModuleName PortableVM Switch-PvmFile { $script:on = $false; throw [IO.IOException]::new('The process cannot access the file.', [int]0x80070020) } -ParameterFilter { $Path -eq $script:file }
            Get-TestThrown { Save-PvmFileChange -Change $change -LogPath $script:log } | Should -BeLike 'The launcher could not rewrite *; the file is unchanged. Nothing was started.'
            [IO.File]::ReadAllText($script:copy) | Should -BeExactly 'before'
            [IO.File]::ReadAllText($script:file) | Should -BeExactly (& $script:armedText)
        }

        It 'does not go on when <Case>' -ForEach @(
            @{ Case = 'it is still there'; Set = {}; Expect = 'A write of *stick.vmdk.previous.orig did not finish.*Nothing was started.' }
            @{ Case = 'a .pvm-tmp is there'; Set = { [IO.File]::Delete("$script:copy.pvm-old"); [IO.File]::WriteAllText("$script:copy.pvm-tmp", 'x') }; Expect = 'A write of *stick.vmdk.previous.orig did not finish.*Nothing was started.' }
            @{ Case = 'the copy differs by one byte'; Set = { [IO.File]::Delete("$script:copy.pvm-old"); [IO.File]::AppendAllText($script:copy, ' ') }; Expect = $null }
            @{ Case = 'the copy is gone too'; Set = { [IO.File]::Delete("$script:copy.pvm-old"); [IO.File]::Delete($script:copy) }; Expect = $null }
            @{ Case = 'the copy is the old version again'; Set = { [IO.File]::Delete($script:copy); [IO.File]::Move("$script:copy.pvm-old", $script:copy) }; Expect = $null }
        ) {
            $change = New-TestCopyChange
            Set-TestLateCopy
            $script:after = $Set
            $thrown = Get-TestThrown { Save-PvmFileChange -Change $change -LogPath $script:log }
            $thrown | Should -BeLike $(if ($Expect) { $Expect } else { $script:mainText })
            $thrown | Should -Not -BeLike '*Cannot bind*'
            # The file itself is not rewritten.
            [IO.File]::ReadAllText($script:file) | Should -BeExactly (& $script:armedText)
            if (Test-Path -LiteralPath $script:log) { [IO.File]::ReadAllText($script:log) | Should -Not -Match 'is gone now|Cannot bind' }
        }

        It 'does not go on when the folder <Case>' -ForEach @(
            @{ Case = 'still lists it'; Names = @('stick.vmdk.previous.orig', 'stick.vmdk.previous.orig.pvm-old') }
            @{ Case = 'still lists it in other letters'; Names = @('STICK.VMDK.PREVIOUS.ORIG.PVM-OLD') }
            @{ Case = 'cannot be listed'; Names = $null }
        ) {
            $change = New-TestCopyChange
            Set-TestLateCopy
            $script:names = $Names
            Mock -ModuleName PortableVM Get-PvmFolderName { if ($null -eq $script:names) { throw [IO.IOException]::new('The device is not ready.', [int]0x80070015) }; $script:names }
            Get-TestThrown { Save-PvmFileChange -Change $change -LogPath $script:log } | Should -BeLike $script:mainText
            [IO.File]::ReadAllText($script:file) | Should -BeExactly (& $script:armedText)
        }

        It 'does not go on when the copy cannot be read' -Tag 'WindowsOnly' {
            $change = New-TestCopyChange
            Set-TestLateCopy
            $script:held = $null
            $script:after = { [IO.File]::Delete("$script:copy.pvm-old"); $script:held = [IO.File]::Open($script:copy, 'Open', 'Read', 'None') }
            try { $thrown = Get-TestThrown { Save-PvmFileChange -Change $change -LogPath $script:log } } finally { if ($script:held) { $script:held.Dispose() } }
            $thrown | Should -BeLike $script:mainText
        }

        It 'names the step when it goes only while the launcher looks' {
            $change = New-TestCopyChange
            Set-TestLateCopy
            $script:after = {}
            # It goes right after a look that found it there; the stop then has the step of that look.
            Mock -ModuleName PortableVM Test-PvmWriteDone { throw 'Not asked while a step is there.' }
            Get-TestThrown { Save-PvmFileChange -Change $change -LogPath $script:log } | Should -BeLike 'A write of *stick.vmdk.previous.orig did not finish.*Nothing was started.'
        }

        It 'logs a true note after a copy is put back: gone <Gone>' -ForEach @(@{ Gone = $true }, @{ Gone = $false }) {
            Write-TestFile -Path $script:copy -Text 'written'
            Set-TestLateCopy
            if (-not $Gone) { $script:after = {} }
            Restore-PvmPreviousCopy -Previous ([pscustomobject]@{ Replaced = (Get-TestByteArray 'before'); Written = (Get-TestByteArray 'written') }) -BackupPath $script:copy -LogPath $script:log
            [IO.File]::ReadAllText($script:copy) | Should -BeExactly 'before'
            $lines = @(Get-TestLog -Path $script:log)
            if ($Gone) { $lines | Should -BeExactly @(& $script:noteFor 'stick.vmdk.previous.orig') }
            else { $lines.Count | Should -Be 1; $lines[0] | Should -BeLike 'Note: *.pvm-old could not be removed after the copy was put back; the next start stops at it and names the step to take.' }
        }

        It 'promises no step after a copy is put back when none is there: <Case>' -ForEach @(
            @{ Case = 'the copy differs'; Set = { [IO.File]::Delete("$script:copy.pvm-old"); [IO.File]::AppendAllText($script:copy, ' ') } }
            @{ Case = 'the copy is gone'; Set = { [IO.File]::Delete("$script:copy.pvm-old"); [IO.File]::Delete($script:copy) } }
            @{ Case = 'the folder cannot be listed'; Set = { [IO.File]::Delete("$script:copy.pvm-old") } }
        ) {
            Write-TestFile -Path $script:copy -Text 'written'
            Set-TestLateCopy
            $script:after = $Set
            if ($Case -eq 'the folder cannot be listed') { Mock -ModuleName PortableVM Get-PvmFolderName { throw [IO.IOException]::new('The device is not ready.', [int]0x80070015) } }
            Restore-PvmPreviousCopy -Previous ([pscustomobject]@{ Replaced = (Get-TestByteArray 'before'); Written = (Get-TestByteArray 'written') }) -BackupPath $script:copy -LogPath $script:log
            @(Get-TestLog -Path $script:log) | Should -BeExactly @("Note: the launcher could not tell whether $script:copy was put back as it was before the failed rewrite, because its version before could not be removed from beside it at first.")
        }

        It 'works at the next start after a stop in plain words, and the copy is right then: <Case>' -ForEach @(
            @{ Case = 'the copy differed'; Set = { [IO.File]::Delete("$script:copy.pvm-old"); [IO.File]::AppendAllText($script:copy, ' ') } }
            @{ Case = 'the copy was gone'; Set = { [IO.File]::Delete("$script:copy.pvm-old"); [IO.File]::Delete($script:copy) } }
            @{ Case = 'the copy was the old version again'; Set = { [IO.File]::Delete($script:copy); [IO.File]::Move("$script:copy.pvm-old", $script:copy) } }
        ) {
            $change = New-TestCopyChange
            Set-TestLateCopy
            $script:after = $Set
            Get-TestThrown { Save-PvmFileChange -Change $change -LogPath $script:log } | Should -BeLike $script:mainText
            $script:on = $false
            Get-TestThrown { Save-PvmFileChange -Change $change -LogPath $script:log } | Should -BeExactly ''
            [IO.File]::ReadAllText($script:file) | Should -BeExactly (& $script:disarmedText)
            [IO.File]::ReadAllText($script:copy) | Should -BeExactly (& $script:disarmedText)
        }

        It 'writes no note when the old version goes as always' {
            $change = New-TestCopyChange
            Get-TestThrown { Save-PvmFileChange -Change $change -LogPath $script:log } | Should -BeExactly ''
            Test-Path -LiteralPath $script:log | Should -BeFalse
            [IO.File]::ReadAllText($script:copy) | Should -BeExactly (& $script:disarmedText)
        }
    }

    Context 'in a run' -Tag 'WindowsOnly' {
        AfterEach { if ($script:stick) { Remove-Item -LiteralPath $script:stick.Root -Recurse -Force -ErrorAction SilentlyContinue } }

        It 'goes on in <Program>, <When>, with the right copy and no internal text' -ForEach @(
            foreach ($program in 'VMware', 'VirtualBox') {
                foreach ($when in 'at the arm', 'at the disarm', 'after a failed start', 'after a VM that did not start') { @{ Program = $program; When = $when } }
            }
        ) {
            $script:stick = Initialize-TestStick -Name "copy-$Program"
            Set-TestPc -Stick $script:stick -Installed $Program
            Mock -ModuleName PortableVM Wait-PvmProcessExit {}
            $script:disk = if ($Program -eq 'VMware') { $script:stick.VMwareDisk } else { $script:stick.VirtualBoxDisk }
            $script:copy = Join-Path $script:stick.Backups ($script:disk.Substring($script:stick.Root.Length + 1) + '.previous.orig')
            Write-TestFile -Path $script:copy -Text 'an older version'
            Set-TestLateCopy
            $script:on = $When -eq 'at the arm'
            $script:checks = 0
            $script:when = $When
            Mock -ModuleName PortableVM Test-PvmVmRunning {
                $script:checks++
                if ($script:when -eq 'after a VM that did not start') { $script:on = $true; return $false }
                if ($script:when -eq 'at the arm') { $script:on = $false }
                if ($script:checks -ge 2 -and $script:when -eq 'at the disarm') { $script:on = $true }
                $script:checks -lt 2
            }
            if ($When -eq 'after a failed start') {
                if ($Program -eq 'VMware') { Mock -ModuleName PortableVM Invoke-PvmStartProcess { $script:on = $true; throw [ComponentModel.Win32Exception]::new(2) } }
                else { Mock -ModuleName PortableVM Invoke-PvmNative { $script:on = $true; [pscustomobject]@{ ExitCode = 1; Output = 'VBoxManage: error: no luck' } } -ParameterFilter { $ArgumentList[0] -eq 'startvm' } }
            }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $script:tries | Should -Be 3
            $log = @(Get-TestLog -Path $script:stick.Log)
            if ($When -like 'at the *') {
                $result.ExitCode | Should -Be 0 -Because $result.Message
                $result.Message | Should -BeExactly ''
                @($log | Where-Object { $_ -like 'STOPPED: *' }) | Should -BeNullOrEmpty
            } else {
                $result.ExitCode | Should -Be 1
                $result.Message | Should -Not -BeLike '*names the stick''s disk now*'
                if ($When -eq 'after a VM that did not start') { $result.Message | Should -BeLike "The VM did not start in $Program within 60 s, so the launcher pointed its disk file away from the stick again.*" }
            }
            "$($result.Message) $($log -join ' ')" | Should -Not -Match 'Cannot bind|could not be pointed away'
            @($log | Where-Object { $_ -ceq (& $script:noteFor 'stick.vmdk.previous.orig') }).Count | Should -Be 1
            @($log | Where-Object { $_ -ceq 'stick.vmdk: pointed away from the stick' }).Count | Should -Be 1
            [IO.File]::ReadAllText($script:disk) | Should -Match 'PortableVM-disarmed'
            [IO.File]::ReadAllText($script:disk) | Should -Not -Match 'PhysicalDrive'
            $kept = [IO.File]::ReadAllText($script:copy)
            $kept | Should -Match 'PortableVM-disarmed'
            $kept | Should -Not -Match 'an older version'
        }

        It 'says of a disk file that stays armed that it is, in plain words, when the copy''s old version is not gone' {
            $script:stick = Initialize-TestStick -Name 'copy-stays'
            Set-TestPc -Stick $script:stick -Installed 'VMware'
            $script:copy = Join-Path $script:stick.Backups 'VMware\stick.vmdk.previous.orig'
            Set-TestLateCopy
            $script:on = $false
            $script:checks = 0
            Mock -ModuleName PortableVM Test-PvmVmRunning { $script:checks++; if ($script:checks -ge 2) { $script:on = $true }; $script:checks -lt 2 }
            Mock -ModuleName PortableVM Get-PvmFolderName { throw [IO.IOException]::new('The device is not ready.', [int]0x80070015) }
            $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeLike ('The VM has ended, but the launcher could not point stick.vmdk away from the stick, so it still names the stick''s disk. The next start sets it right.' +
                "`n`nThe launcher could not write the copy *, because its version before could not be removed from beside it, so it did not rewrite *stick.vmdk.")
            [IO.File]::ReadAllText($script:stick.VMwareDisk) | Should -Match 'PhysicalDrive3'
            "$($result.Message) $(@(Get-TestLog -Path $script:stick.Log) -join ' ')" | Should -Not -Match 'Cannot bind|stick\.vmdk: pointed away'
        }
    }
}

Describe 'A PC that is too small for the VM' {
    BeforeAll {
        # Set up a stick and a PC of $PC MB with $Program, whose VM file says $File MB, with the settings $Change.
        function Initialize-TestSmallPc {
            param([string]$Program, [int64]$PC, [int64]$File = 16384, [hashtable]$Change = @{})
            $script:stick = Initialize-TestStick -Name "small-$Program" -Change $Change
            Set-TestPc -Stick $script:stick -Installed $Program
            Mock -ModuleName PortableVM Wait-PvmProcessExit {}
            $script:pc = $PC
            Mock -ModuleName PortableVM Invoke-PvmGetHostSize { [pscustomobject]@{ Cores = 8; Threads = 16; MemoryMB = $script:pc; FreeMB = $script:pc } }
            Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'memsize' -Add "memsize = `"$File`"")
            [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('RAMSize="16384"', "RAMSize=`"$File`""))
        }
        # Return the name and the bytes of every file below the VM folders and the backups.
        function Get-TestAllFile {
            foreach ($folder in 'VMware', 'VirtualBox', 'LauncherData\backups') {
                $path = Join-Path $script:stick.Root $folder
                if (Test-Path -LiteralPath $path) { Get-ChildItem -LiteralPath $path -Recurse -File | Sort-Object FullName | ForEach-Object { "$($_.FullName) $([Convert]::ToBase64String([IO.File]::ReadAllBytes($_.FullName)))" } }
            }
        }
        # Fail unless nothing was started.
        function Assert-TestNothingStarted {
            Should -Invoke -CommandName Invoke-PvmStartProcess -ModuleName PortableVM -Times 0 -Exactly
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
        }
        $script:smallText = { param($VM, $PC, $Extra = '') "This PC has too little memory for the VM: it would get $VM MB of $PC MB, and the PC must keep at least 2048 MB.$Extra Nothing was started." }
        $script:savedText = ' The VM has a saved state, which needs the memory it was saved with; resume it on a PC with more memory.'
        $script:asked = $false
    }
    BeforeEach { $script:asked = $false }
    AfterEach {
        if ($script:stick) {
            Get-ChildItem -LiteralPath $script:stick.Root -Recurse -File | Where-Object { $_.IsReadOnly } | ForEach-Object { $_.IsReadOnly = $false }
            Remove-Item -LiteralPath $script:stick.Root -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'stops before any write, or starts as before, in <Program>: <PC> MB, VmSizing <Sizing> <Fixed>, file <File> MB, VM <VM> MB: stops <Stops>' -ForEach @(
        foreach ($program in 'VMware', 'VirtualBox') {
            @{ Program = $program; PC = 32768; Sizing = 'Auto'; Fixed = 0; File = 16384; VM = 16384; Stops = $false }
            @{ Program = $program; PC = 16384; Sizing = 'Auto'; Fixed = 0; File = 16384; VM = 8192; Stops = $false }
            @{ Program = $program; PC = 8192; Sizing = 'Auto'; Fixed = 0; File = 16384; VM = 4096; Stops = $false }
            @{ Program = $program; PC = 6144; Sizing = 'Auto'; Fixed = 0; File = 16384; VM = 4096; Stops = $false }
            @{ Program = $program; PC = 6143; Sizing = 'Auto'; Fixed = 0; File = 16384; VM = 4096; Stops = $true }
            @{ Program = $program; PC = 5120; Sizing = 'Auto'; Fixed = 0; File = 16384; VM = 4096; Stops = $true }
            @{ Program = $program; PC = 5120; Sizing = 'Auto'; Fixed = 0; File = 4096; VM = 4096; Stops = $true }
            @{ Program = $program; PC = 4096; Sizing = 'Auto'; Fixed = 0; File = 16384; VM = 4096; Stops = $true }
            @{ Program = $program; PC = 16384; Sizing = 'Fixed'; Fixed = 14; File = 4096; VM = 14336; Stops = $false }
            @{ Program = $program; PC = 16384; Sizing = 'Fixed'; Fixed = 15; File = 4096; VM = 15360; Stops = $true }
            @{ Program = $program; PC = 16384; Sizing = 'Fixed'; Fixed = 4; File = 16384; VM = 4096; Stops = $false }
            @{ Program = $program; PC = 16384; Sizing = 'Off'; Fixed = 0; File = 14336; VM = 14336; Stops = $false }
            @{ Program = $program; PC = 16383; Sizing = 'Off'; Fixed = 0; File = 14336; VM = 14336; Stops = $true }
            @{ Program = $program; PC = 16384; Sizing = 'Off'; Fixed = 0; File = 16384; VM = 16384; Stops = $true }
            @{ Program = $program; PC = 32768; Sizing = 'Off'; Fixed = 0; File = 16384; VM = 16384; Stops = $false }
        }
    ) {
        $change = @{ VmSizing = $Sizing }
        if ($Sizing -eq 'Fixed') { $change.VmCpus = 4; $change.VmMemoryGB = $Fixed }
        Initialize-TestSmallPc -Program $Program -PC $PC -File $File -Change $change
        $before = @(Get-TestAllFile)
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
        $log = @(Get-TestLog -Path $script:stick.Log)
        if ($Stops) {
            $extra = if ($Sizing -eq 'Auto') { '' } else { " VmSizing in settings.psd1 is $Sizing; Auto fits the VM to the PC." }
            $result.ExitCode | Should -Be 1
            $result.Message | Should -BeExactly (& $script:smallText $VM $PC $extra)
            @(Get-TestAllFile) | Should -BeExactly $before
            Assert-TestNothingStarted
            # The line of the size stays before the stop.
            $size = @($log | Where-Object { $_ -like 'VM size*' })
            $size.Count | Should -Be 1
            [array]::IndexOf($log, $size[0]) | Should -BeLessThan ([array]::IndexOf($log, "STOPPED: $($result.Message)"))
        } else {
            $result.ExitCode | Should -Be 0 -Because $result.Message
            $result.Message | Should -BeExactly ''
            @($log | Where-Object { $_ -like '*too little memory*' }) | Should -BeNullOrEmpty
        }
    }

    It 'names why the size stays, in <Program>, when <Case>' -ForEach @(
        @{ Program = 'VMware'; Case = 'VMware Workstation is open'; Setup = { $script:testProcesses = @([pscustomobject]@{ Name = 'vmware.exe'; CommandLine = $null }) }; Why = 'VMware Workstation is open and could write its own copy of the .vmx back' }
        @{ Program = 'VMware'; Case = 'the .vmx is read-only'; Setup = { Set-ItemProperty -LiteralPath $script:stick.Vmx -Name IsReadOnly -Value $true }; Why = 'the .vmx, or its copy below LauncherData\backups, is read-only or a link, which the launcher does not rewrite' }
        @{ Program = 'VMware'; Case = 'the .vmx sets the CPUs twice'; Setup = { Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'numvcpus' -Add 'numvcpus = "6"', 'numvcpus = "5"') }; Why = 'the .vmx sets numvcpus more than once' }
        @{ Program = 'VMware'; Case = 'the CPUs are in a form it does not change'; Setup = { Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'numvcpus' -Add 'numvcpus = 6') }; Why = 'the .vmx sets numvcpus in a form the launcher does not change' }
        @{ Program = 'VMware'; Case = 'the memory is in a form it does not change'; Setup = { Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'memsize' -Add 'memsize = 16384') }; Why = 'the .vmx sets memsize in a form the launcher does not change' }
        @{ Program = 'VirtualBox'; Case = 'it has no CPU element'; Setup = { [IO.File]::WriteAllText($script:stick.Vbox, ([IO.File]::ReadAllText($script:stick.Vbox) -replace '<CPU\b[^>]*/>', '')) }; Why = 'the .vbox has no CPU or Memory element of its own' }
        @{ Program = 'VirtualBox'; Case = 'it has two Memory elements'; Setup = { [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('<Memory RAMSize="16384"/>', '<Memory RAMSize="5000"/><Memory RAMSize="16384"/>')) }; Why = 'the .vbox has no CPU or Memory element of its own' }
        @{ Program = 'VirtualBox'; Case = 'the .vbox holds snapshots'; Setup = { [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('  </Machine>', '  <Snapshot name="x"/></Machine>')) }; Why = 'the .vbox holds snapshots, whose hardware the launcher leaves as it is' }
        @{ Program = 'VirtualBox'; Case = 'IOAPIC is off'; Setup = { [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('<IOAPIC enabled="true"/>', '<IOAPIC enabled="false"/>')) }; Why = 'IOAPIC is off in the .vbox, which more than one CPU needs' }
    ) {
        Initialize-TestSmallPc -Program $Program -PC 8192 -File 16384
        & $Setup
        $before = @(Get-TestAllFile)
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly (& $script:smallText 16384 8192 " The launcher left the VM's size as it is, because $Why.")
        @(Get-TestAllFile) | Should -BeExactly $before
        Assert-TestNothingStarted
        Get-TestLog -Path $script:stick.Log | Should -Contain "VM size left as it is, because $Why."
    }

    It 'names the free space of the stick, when the size stays for it: <Case>' -ForEach @(
        @{ Case = 'too little'; Set = { Mock -ModuleName PortableVM Invoke-PvmGetFreeSpace { [int64]1GB } }; Why = 'the stick has too little free space for VMware''s memory file of the larger size' }
        @{ Case = 'unreadable'; Set = { Mock -ModuleName PortableVM Invoke-PvmGetFreeSpace { throw 'no' } }; Why = 'the free space on the stick cannot be read' }
    ) {
        Initialize-TestSmallPc -Program 'VMware' -PC 8192 -File 6400 -Change @{ VmSizing = 'Fixed'; VmCpus = 4; VmMemoryGB = 7 }
        & $Set
        (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -BeExactly (& $script:smallText 6400 8192 " The launcher left the VM's size as it is, because $Why.")
    }

    It 'does not name Auto where Auto would stop too: VmSizing <Sizing>, <PC> MB' -ForEach @(
        @{ Sizing = 'Off'; PC = 6143; Names = $false }, @{ Sizing = 'Fixed'; PC = 6143; Names = $false }, @{ Sizing = 'Off'; PC = 6144; Names = $true }, @{ Sizing = 'Fixed'; PC = 6144; Names = $true }
    ) {
        $change = @{ VmSizing = $Sizing }
        if ($Sizing -eq 'Fixed') { $change.VmCpus = 4; $change.VmMemoryGB = 5 }
        Initialize-TestSmallPc -Program 'VMware' -PC $PC -File 5120 -Change $change
        $extra = if ($Names) { " VmSizing in settings.psd1 is $Sizing; Auto fits the VM to the PC." } else { '' }
        (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -BeExactly (& $script:smallText 5120 $PC $extra)
    }

    It 'reads the PC''s size once, in <Program>' -ForEach @(@{ Program = 'VMware' }, @{ Program = 'VirtualBox' }) {
        Initialize-TestSmallPc -Program $Program -PC 16384
        (Invoke-PortableVM -LauncherPath $script:stick.Launcher).ExitCode | Should -Be 0
        Should -Invoke -CommandName Invoke-PvmGetHostSize -ModuleName PortableVM -Times 1 -Exactly
    }

    It 'stops whatever VirtualBox.xml says, also when its drive letters change' {
        Initialize-TestSmallPc -Program 'VirtualBox' -PC 5120
        [IO.File]::WriteAllText($script:stick.VirtualBoxXml, [IO.File]::ReadAllText($script:stick.VirtualBoxXml).Replace('</MachineRegistry>', '</MachineRegistry><ExtraData><ExtraDataItem name="VBoxInternal/RamSize" value="1"/></ExtraData>'))
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
        $result.Message | Should -BeExactly (& $script:smallText 4096 5120)
        Get-TestLog -Path $script:stick.Log | Should -Not -Contain 'VirtualBox.xml: drive letter OK'
    }

    It 'looks again after the question, in <Program>' -ForEach @(@{ Program = 'VMware' }, @{ Program = 'VirtualBox' }) {
        Initialize-TestSmallPc -Program $Program -PC 8192 -File 6144
        if ($Program -eq 'VMware') { Write-TestFile -Path $script:stick.Vmx -Text ([IO.File]::ReadAllText($script:stick.Vmx) + 'checkpoint.vmState = "Test VM.vmss"' + "`r`n") }
        else { [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('OSType="Debian_64"', 'OSType="Debian_64" stateFile="Snapshots\x.sav"')) }
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskResume {
            $script:asked = $true
            foreach ($file in $script:stick.Vmx, $script:stick.Vbox) { [IO.File]::WriteAllText($file, [IO.File]::ReadAllText($file).Replace('6144', '7000')) }
            $true
        }
        $script:asked | Should -BeTrue
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly (& $script:smallText 7000 8192 $script:savedText)
        Assert-TestNothingStarted
    }

    It 'starts when a size that stays fits, although the one it would set does not' {
        Initialize-TestSmallPc -Program 'VMware' -PC 8192 -File 4096 -Change @{ VmSizing = 'Fixed'; VmCpus = 4; VmMemoryGB = 7 }
        Mock -ModuleName PortableVM Invoke-PvmGetFreeSpace { [int64]1GB }
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
        $result.ExitCode | Should -Be 0 -Because $result.Message
        Get-TestLog -Path $script:stick.Log | Should -Contain 'VM size left as it is, because the stick has too little free space for VMware''s memory file of the larger size.'
    }

    It 'stops a saved state that is too large before it asks, in <Program>, VmSizing <Sizing>, dry run <Dry>' -ForEach @(
        foreach ($program in 'VMware', 'VirtualBox') { foreach ($sizing in 'Auto', 'Fixed', 'Off') { foreach ($dry in $false, $true) { @{ Program = $program; Sizing = $sizing; Dry = $dry } } } }
    ) {
        $change = @{ VmSizing = $Sizing }
        if ($Sizing -eq 'Fixed') { $change.VmCpus = 4; $change.VmMemoryGB = 4 }
        Initialize-TestSmallPc -Program $Program -PC 8192 -File 8192 -Change $change
        if ($Program -eq 'VMware') { Write-TestFile -Path $script:stick.Vmx -Text ([IO.File]::ReadAllText($script:stick.Vmx) + 'checkpoint.vmState = "Test VM.vmss"' + "`r`n") }
        else { [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('OSType="Debian_64"', 'OSType="Debian_64" stateFile="Snapshots\x.sav"')) }
        $before = @(Get-TestAllFile)
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun:$Dry -AskResume { $script:asked = $true; $true }
        $script:asked | Should -BeFalse
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly (& $script:smallText 8192 8192 $script:savedText)
        @(Get-TestAllFile) | Should -BeExactly $before
        Assert-TestNothingStarted
        # It is said once.
        @(Get-TestLog -Path $script:stick.Log | Where-Object { $_ -like '*too little memory*' }).Count | Should -Be 1
    }

    It 'asks for a saved state that fits, as before, in <Program>' -ForEach @(@{ Program = 'VMware' }, @{ Program = 'VirtualBox' }) {
        Initialize-TestSmallPc -Program $Program -PC 8192 -File 6144
        if ($Program -eq 'VMware') { Write-TestFile -Path $script:stick.Vmx -Text ([IO.File]::ReadAllText($script:stick.Vmx) + 'checkpoint.vmState = "Test VM.vmss"' + "`r`n") }
        else { [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('OSType="Debian_64"', 'OSType="Debian_64" stateFile="Snapshots\x.sav"')) }
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -AskResume { $script:asked = $true; $true }
        $script:asked | Should -BeTrue
        $result.ExitCode | Should -Be 0 -Because $result.Message
    }

    It 'leaves the words of SavedStatePolicy Refuse as they are, in <Program>' -ForEach @(@{ Program = 'VMware' }, @{ Program = 'VirtualBox' }) {
        Initialize-TestSmallPc -Program $Program -PC 8192 -File 8192 -Change @{ SavedStatePolicy = 'Refuse' }
        if ($Program -eq 'VMware') { Write-TestFile -Path $script:stick.Vmx -Text ([IO.File]::ReadAllText($script:stick.Vmx) + 'checkpoint.vmState = "Test VM.vmss"' + "`r`n") }
        else { [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('OSType="Debian_64"', 'OSType="Debian_64" stateFile="Snapshots\x.sav"')) }
        (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -BeLike "The VM has a saved state in $Program, and SavedStatePolicy in settings.psd1 is 'Refuse'*"
    }

    It 'says first that the VM runs already, in <Program>' -ForEach @(@{ Program = 'VMware' }, @{ Program = 'VirtualBox' }) {
        Initialize-TestSmallPc -Program $Program -PC 4096 -File 16384
        if ($Program -eq 'VMware') { $script:testProcesses = @([pscustomobject]@{ Name = 'vmware-vmx.exe'; CommandLine = "vmware-vmx.exe `"$($script:stick.Vmx)`"" }) }
        else {
            $script:testProcesses = @([pscustomobject]@{ Name = 'VirtualBoxVM.exe'; CommandLine = $null })
            Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = 0; Output = "VMState=`"running`"" } } -ParameterFilter { $ArgumentList[0] -eq 'showvminfo' }
        }
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
        $result.ExitCode | Should -Be 0 -Because $result.Message
        $result.Message | Should -BeExactly 'The VM is already running.'
    }

    It 'logs the stop of a dry run, carries on and writes nothing, in <Program>' -ForEach @(@{ Program = 'VMware' }, @{ Program = 'VirtualBox' }) {
        Initialize-TestSmallPc -Program $Program -PC 5120 -File 16384
        $before = @(Get-TestAllFile)
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher -DryRun
        $result.ExitCode | Should -Be 1
        $result.Message | Should -BeExactly (& $script:smallText 4096 5120)
        @(Get-TestAllFile) | Should -BeExactly $before
        $log = @(Get-TestLog -Path $script:stick.Log)
        @($log | Where-Object { $_ -like '*too little memory*' }).Count | Should -Be 1
        @($log | Where-Object { $_ -like 'DRY RUN - would start *' }).Count | Should -Be 1
        Assert-TestNothingStarted
    }

    It 'goes on as today when the PC''s memory cannot be read, in <Program>: <Case>, VmSizing <Sizing>' -ForEach @(
        foreach ($program in 'VMware', 'VirtualBox') {
            foreach ($sizing in 'Auto', 'Off') {
                @{ Program = $program; Sizing = $sizing; Case = 'an error'; Set = { Mock -ModuleName PortableVM Invoke-PvmGetHostSize { throw 'No CIM.' } } }
                @{ Program = $program; Sizing = $sizing; Case = 'nothing'; Set = { Mock -ModuleName PortableVM Invoke-PvmGetHostSize { $null } } }
                @{ Program = $program; Sizing = $sizing; Case = 'no memory'; Set = { Mock -ModuleName PortableVM Invoke-PvmGetHostSize { [pscustomobject]@{ Cores = 8; Threads = 16; MemoryMB = 0; FreeMB = 0 } } } }
                @{ Program = $program; Sizing = $sizing; Case = 'no cores, which the log''s line counts as its numbers too'; Set = { Mock -ModuleName PortableVM Invoke-PvmGetHostSize { [pscustomobject]@{ Cores = 0; Threads = 16; MemoryMB = 4096; FreeMB = 4096 } } } }
            }
        }
    ) {
        Initialize-TestSmallPc -Program $Program -PC 4096 -File 16384 -Change @{ VmSizing = $Sizing }
        & $Set
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
        $result.ExitCode | Should -Be 0 -Because $result.Message
        if ($Sizing -eq 'Auto') { Get-TestLog -Path $script:stick.Log | Should -Contain 'VM size left as it is, because this PC''s cores and memory cannot be read.' }
    }

    It 'goes on as today when the VM''s memory cannot be read, in VMware: <Case>' -ForEach @(
        @{ Case = 'missing'; Lines = @() }, @{ Case = 'twice'; Lines = @('memsize = "16384"', 'memsize = "15360"') }, @{ Case = 'no number'; Lines = @('memsize = "much"') }, @{ Case = 'empty'; Lines = @('memsize = ""') }
        @{ Case = 'negative'; Lines = @('memsize = "-16384"') }, @{ Case = 'zero'; Lines = @('memsize = "0"') }, @{ Case = 'too long'; Lines = @('memsize = "99999999999999999999"') }, @{ Case = 'in a comment'; Lines = @('# memsize = "16384"') }
    ) {
        Initialize-TestSmallPc -Program 'VMware' -PC 4096 -Change @{ VmSizing = 'Off' }
        Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'memsize' -Add $Lines)
        (Invoke-PortableVM -LauncherPath $script:stick.Launcher).ExitCode | Should -Be 0
    }

    It 'reads the .vmx''s memory as VMware does: <Line>' -ForEach @(
        @{ Line = 'memsize = "16384"' }, @{ Line = 'MEMSIZE="16384"' }, @{ Line = '  memSize   =   "16384" # note' }, @{ Line = 'memsize = 16384' }
    ) {
        Initialize-TestSmallPc -Program 'VMware' -PC 16384 -Change @{ VmSizing = 'Off' }
        Write-TestFile -Path $script:stick.Vmx -Text (Get-TestVmxText -Without 'memsize' -Add $Line)
        (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -BeLike '*it would get 16384 MB of 16384 MB*'
    }

    It 'goes on as today when the VM''s memory cannot be read, in VirtualBox: <Tag>' -ForEach @(
        @{ Tag = '' }, @{ Tag = '<Memory/>' }, @{ Tag = '<Memory RAMSize="much"/>' }, @{ Tag = '<Memory RAMSize="0"/>' }
        @{ Tag = '<Memory RAMSize="16384"/><ExtraData><ExtraDataItem name="VBoxInternal/RamSize" value="1"/></ExtraData>' }
    ) {
        Initialize-TestSmallPc -Program 'VirtualBox' -PC 4096 -Change @{ VmSizing = 'Off' }
        [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('<Memory RAMSize="16384"/>', $Tag))
        $result = Invoke-PortableVM -LauncherPath $script:stick.Launcher
        $result.ExitCode | Should -Be 0 -Because $result.Message
    }

    It 'counts the largest memory of a .vbox with snapshots, and asks nothing of VirtualBox.xml' {
        Initialize-TestSmallPc -Program 'VirtualBox' -PC 16384 -File 4096 -Change @{ VmSizing = 'Off' }
        [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('  </Machine>', '  <Snapshot name="x"><Hardware><Memory RAMSize="15000"/></Hardware></Snapshot></Machine>'))
        (Invoke-PortableVM -LauncherPath $script:stick.Launcher).Message | Should -BeLike '*it would get 15000 MB of 16384 MB*'
        # A setting in VirtualBox.xml that Linux stops at changes nothing here.
        [IO.File]::WriteAllText($script:stick.Vbox, [IO.File]::ReadAllText($script:stick.Vbox).Replace('RAMSize="15000"', 'RAMSize="4096"'))
        [IO.File]::WriteAllText($script:stick.VirtualBoxXml, [IO.File]::ReadAllText($script:stick.VirtualBoxXml).Replace('</MachineRegistry>', '</MachineRegistry><ExtraData><ExtraDataItem name="VBoxInternal/RamSize" value="1"/></ExtraData>'))
        (Invoke-PortableVM -LauncherPath $script:stick.Launcher).ExitCode | Should -Be 0
    }
}

