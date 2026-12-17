# Tests of the launcher's Linux rules with real findmnt, lsblk, sync and file systems, on test disks
# that ci/system makes from image files and mounts. The tag LoopDisk keeps them out of every other
# run, and they refuse to run outside GitHub Actions. They write only below those mounts, as the
# normal user, and run nothing with sudo.

BeforeDiscovery {
    # Each line of the list is "<kind><tab><mount>"; without the list the cases only have a name.
    $script:sticks = @(
        if ($env:PVM_LOOP_DISK -and (Test-Path -LiteralPath $env:PVM_LOOP_DISK)) {
            Get-Content -LiteralPath $env:PVM_LOOP_DISK | Where-Object { $_ } | ForEach-Object { $parts = $_ -split "`t"; @{ Kind = $parts[0]; Mount = $parts[1] } }
        } else { @{ Kind = 'none'; Mount = '' } }
    )
}

Describe 'A test disk on Linux' -Tag 'LoopDisk' {
    BeforeAll {
        if ($env:GITHUB_ACTIONS -ne 'true' -or -not $env:RUNNER_TEMP -or -not $env:PVM_LOOP_DISK -or -not $env:PVM_LOOP_DISK.StartsWith($env:RUNNER_TEMP + '/')) {
            throw 'These tests run only in GitHub Actions, through ci/system.'
        }
        $script:previousTestFlag = $env:PVM_TEST
        # The launcher's adapters may reach this runner here: findmnt, lsblk and sync.
        $env:PVM_TEST = '0'
        $script:repoRoot = Split-Path $PSScriptRoot -Parent
        Import-Module (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force
        $script:names = @{ VM = 'the VM'; Guest = 'the guest' }
        # The layout ci/system gives the disks.
        $script:settings = @{ StickMbrSignature = '5CA1AB1E'; StickSectors = 131072; DataPartitionStart = 34816; VmSectors = 126976 }
        # lsblk reports the test disk as a loop, and the launcher takes only a disk; the mock changes
        # that type and nothing else.
        # All of the launcher's own code runs: its adapters and how it reads the answers.
        Mock -ModuleName PortableVM ConvertFrom-Json {
            Microsoft.PowerShell.Utility\ConvertFrom-Json -InputObject ("$InputObject" -replace '"type":\s*"loop"', '"type":"disk"')
        }

        # Return the location and the device of the stick mounted at $Mount.
        function Get-LoopStick {
            param([string]$Mount)
            $location = Get-PvmStickLocation -LauncherPath "$Mount/Launcher" -Root $Mount -Names $script:names
            [pscustomobject]@{ Location = $location; Stick = (Get-PvmStickDevice -Location $location -Names $script:names) }
        }
    }

    AfterAll { if (Get-Variable -Name previousTestFlag -Scope Script -ErrorAction SilentlyContinue) { $env:PVM_TEST = $script:previousTestFlag } }

    It 'runs as a normal user, with the kinds it needs' {
        (& id -u) | Should -Not -Be '0'
        $kinds = @(Get-Content -LiteralPath $env:PVM_LOOP_DISK | ForEach-Object { ($_ -split "`t")[0] } | Sort-Object)
        $kinds | Should -Be @('ext4', 'ext4-readonly', 'ext4-vm-mounted', 'ntfs-3g', 'ntfs3')
    }

    It 'is found and is the configured stick: <Kind>' -ForEach $script:sticks {
        $found = Get-LoopStick -Mount $Mount
        $found.Location.Kind | Should -BeExactly 'MountPoint'
        $found.Location.Mount | Should -BeExactly $Mount
        $found.Location.FileSystem | Should -BeExactly $(if ($Kind -eq 'ntfs-3g') { 'fuseblk' } elseif ($Kind -eq 'ntfs3') { 'ntfs3' } else { 'ext4' })
        $found.Location.ReadOnly | Should -Be ($Kind -eq 'ext4-readonly')
        Get-PvmStickProblem -Disk $found.Stick.Disk -Partition $found.Stick.Partition -Settings $script:settings | Should -BeNullOrEmpty
        $found.Stick.Disk.Sequence | Should -Match '\A[1-9][0-9]*\z'
        "$(Get-PvmReadOnlyStop -Location $found.Location -Names $script:names)" | Should -Be $(if ($Kind -eq 'ext4-readonly') { Get-PvmReadOnlyStop -Location ([pscustomobject]@{ Kind = 'MountPoint'; ReadOnly = $true }) -Names $script:names } else { '' })
    }

    It 'stops a start only while one of the VM''s partitions is mounted: <Kind>' -ForEach $script:sticks {
        $found = Get-LoopStick -Mount $Mount
        $context = [pscustomobject]@{ Location = $found.Location; Names = $script:names; Settings = $script:settings }
        $stop = "$(Get-PvmMountedStop -Context $context -Disk $found.Stick.Disk -Program 'VirtualBox')"
        if ($Kind -eq 'ext4-vm-mounted') { $stop | Should -BeLike '*is open on this PC (mounted)*' } else { $stop | Should -BeExactly '' }
    }

    It 'is answered by the programs as the launcher asks them' {
        InModuleScope PortableVM -Parameters @{ Names = $script:names } {
            param($Names)
            @(Get-PvmLinuxBlockDevice -Names $Names).Count | Should -BeGreaterThan 4
        }
    }

    It 'passes as unchanged while it stays plugged in: <Kind>' -ForEach $script:sticks {
        $found = Get-LoopStick -Mount $Mount
        $context = [pscustomobject]@{ Location = $found.Location; Names = $script:names; Settings = $script:settings; StickDisk = $found.Stick.Disk }
        { Assert-PvmStickUnchanged -Context $context } | Should -Not -Throw
    }

    It 'takes a safe write, a rewrite and a second one, and leaves nothing beside the file: <Kind>' -ForEach @($script:sticks | Where-Object { $_.Kind -ne 'ext4-readonly' }) {
        $folder = Join-Path $Mount ([guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($folder)
        $file = Join-Path $folder 'a b.vmdk'
        Write-PvmFile -Path $file -Bytes ([byte[]](1, 2)) | Should -BeExactly ''
        Write-PvmFile -Path $file -Bytes ([byte[]](3, 4, 5)) -Expected ([byte[]](1, 2)) | Should -BeExactly ''
        Write-PvmFile -Path $file -Bytes ([byte[]]@()) -Expected ([byte[]](3, 4, 5)) | Should -BeExactly ''
        [IO.File]::ReadAllBytes($file).Length | Should -Be 0
        @(Get-ChildItem -LiteralPath $folder -Force).Count | Should -Be 1
    }

    It 'gives the read-only check''s Linux lines for a stick folder on it: <Kind>' -ForEach @($script:sticks | Where-Object { $_.Kind -ne 'ext4-readonly' }) {
        . (Join-Path $script:repoRoot 'tools/Test-StickState.ps1')
        $folder = Join-Path $Mount ([guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory((Join-Path $folder 'Launcher'))
        $null = [IO.Directory]::CreateDirectory((Join-Path $folder 'LauncherData'))
        [IO.File]::WriteAllText((Join-Path $folder 'LauncherData/settings.psd1'), ((@('@{', '    SchemaVersion = 2', "    Hypervisor = 'VirtualBox'", "    StickMbrSignature = '5CA1AB1E'",
                        '    StickSectors = 131072', '    VmSectors = 126976', '    DataPartitionStart = 34816', "    VirtualBoxVmUuid = '5ca1ab1e-0000-4000-8000-000000000001'",
                        "    VirtualBoxHome = 'VirtualBox'", "    VirtualBoxVbox = 'VirtualBox\Test VM\Test VM.vbox'", "    VirtualBoxDisk = 'VirtualBox\Test VM\stick.vmdk'",
                        "    VMwareVmx = 'VMware\Test VM.vmx'", "    VMwareDisk = 'VMware\stick.vmdk'", '}', '') -join "`n")))
        $result = Invoke-StickState -RepositoryPath $script:repoRoot -Target $folder
        $result.Lines | Should -Contain '  settings pass the launcher''s checks: yes'
        $result.Lines | Should -Contain '  the stick is the configured one: yes'
        # The answer comes from the system's test program and depends on the runner, so either
        # answer passes.
        @($result.Lines | Where-Object { $_ -match '\A  this user may read and write the stick''s disk: (yes, so the next start asks for no password|no, so the next start asks for the administrator password)\z' }).Count | Should -Be 1
        $result.Lines | Should -Contain "  partitions open in the VM's part of the stick: $(if ($Kind -eq 'ext4-vm-mounted') { 'mounted' } else { 'none' })"
        $result.Lines | Should -Contain '  VirtualBox''s VM list for Linux: missing; the first start on Linux makes it'
        $result.Lines | Should -Contain '  record of the last start with VirtualBox names: none'
        $result.Lines[-1] | Should -BeLike 'RESULT: *'
        ($result.Lines -join "`n") | Should -Not -Match ([regex]::Escape($Mount))
    }

    It 'takes a deploy from the clone as the normal user, which -WhatIf leaves as it was: <Kind>' -ForEach @($script:sticks | Where-Object { $_.Kind -ne 'ext4-readonly' }) {
        # A folder of its own, so that the other tests' files stay as they are. The deploy reads no
        # disk, so where on the mount it runs makes no difference.
        $target = Join-Path $Mount 'deploy'
        $null = New-Item -ItemType Directory -Path (Join-Path $target 'LauncherData') -Force
        $settings = @('@{', '    SchemaVersion = 2', "    Hypervisor = 'Auto'", "    VMwareView = 'Window'", '    HideDataPartition = $false',
            "    StickMbrSignature = '5CA1AB1E'", '    StickSectors = 131072', '    VmSectors = 126976', '    DataPartitionStart = 34816',
            "    VirtualBoxVmUuid = '5ca1ab1e-0000-4000-8000-000000000001'", "    VirtualBoxHome = 'VirtualBox'",
            "    VirtualBoxVbox = 'VirtualBox\Test VM\Test VM.vbox'", "    VirtualBoxDisk = 'VirtualBox\Test VM\stick.vmdk'",
            "    VMwareVmx = 'VMware\Test VM.vmx'", "    VMwareDisk = 'VMware\stick.vmdk'", '}', '') -join "`r`n"
        [IO.File]::WriteAllText((Join-Path $target 'LauncherData/settings.psd1'), $settings, (New-Object System.Text.UTF8Encoding $false))
        $tool = Join-Path $script:repoRoot 'tools/Deploy-PortableVM.ps1'
        $tree = { @(Get-ChildItem -LiteralPath $target -Recurse -Force | Sort-Object FullName | ForEach-Object { "$($_.FullName) $(if (-not $_.PSIsContainer) { (Get-FileHash -LiteralPath $_.FullName).Hash })" }) }
        $before = & $tree
        $planned = @(& pwsh -NoProfile -File $tool -Target $target -WhatIf 2>&1)
        $LASTEXITCODE | Should -Be 0 -Because ($planned -join "`n")
        & $tree | Should -BeExactly $before
        $done = @(& pwsh -NoProfile -File $tool -Target $target 2>&1)
        $LASTEXITCODE | Should -Be 0 -Because ($done -join "`n")
        @(Get-ChildItem -LiteralPath (Join-Path $target 'Launcher') -Name | Sort-Object) | Should -BeExactly @('PortableVM.psm1', 'SHA256SUMS', 'Start-PortableVM.ps1', 'VERSION')
        foreach ($name in 'Start VM.cmd', 'Start VM.desktop') {
            (Get-FileHash -LiteralPath (Join-Path $target $name)).Hash | Should -BeExactly (Get-FileHash -LiteralPath (Join-Path $script:repoRoot $name)).Hash
        }
        (Get-FileHash -LiteralPath (Join-Path $target 'Launcher/PortableVM.psm1')).Hash | Should -BeExactly (Get-FileHash -LiteralPath (Join-Path $script:repoRoot 'src/PortableVM.psm1')).Hash
        [IO.File]::ReadAllText((Join-Path $target 'LauncherData/settings.psd1')) | Should -BeExactly $settings
        # The files are the user's, so the launcher, which runs as the user, can replace them.
        (& stat -c '%u' -- (Join-Path $target 'Launcher/VERSION')) | Should -Be (& id -u)
        # The same commit again changes nothing.
        $again = @(& pwsh -NoProfile -File $tool -Target $target 2>&1)
        $LASTEXITCODE | Should -Be 1
        ($again -join "`n") | Should -Match 'file for file the commit this deploy would write, so nothing was changed'
    }

    It 'takes the settings tool, which writes the stick''s settings once and then finds them the same: <Kind>' -ForEach @($script:sticks | Where-Object { $_.Kind -ne 'ext4-readonly' }) {
        . (Join-Path $script:repoRoot 'tools/New-StickSettings.ps1')
        # A new stick in a folder of its own: both VMs and their disk files, no settings.
        $folder = Join-Path $Mount ([guid]::NewGuid().ToString('N'))
        $descriptor = (@('# Disk DescriptorFile', 'version=1', 'createType="fullDevice"', '', 'RW 126976 FLAT "\\.\PhysicalDrive99" 0', '', 'ddb.adapterType = "ide"', '') -join "`r`n")
        $files = @{
            'VMware/Test VM.vmx'                = (@('config.version = "8"', 'uuid.action = "keep"', 'suspend.disabled = "TRUE"', 'scsi0:0.fileName = "stick.vmdk"', 'scsi0:0.present = "TRUE"', '') -join "`r`n")
            'VMware/stick.vmdk'                 = $descriptor
            'VirtualBox/Test VM/stick.vmdk'     = $descriptor
            'VirtualBox/Test VM/Test VM.vbox'   = (@('<?xml version="1.0"?>', '<VirtualBox xmlns="http://www.virtualbox.org/" version="1.19-linux">',
                    '  <Machine uuid="{5ca1ab1e-0000-4000-8000-000000000001}" name="Test VM" OSType="Debian_64">',
                    '    <MediaRegistry><HardDisks><HardDisk uuid="{5ca1ab1e-0000-4000-8000-000000000002}" location="stick.vmdk" format="VMDK"/></HardDisks></MediaRegistry>',
                    '    <Hardware><StorageControllers><StorageController name="SATA" type="AHCI" useHostIOCache="true">',
                    '      <AttachedDevice type="HardDisk" port="0" device="0"><Image uuid="{5ca1ab1e-0000-4000-8000-000000000002}"/></AttachedDevice>',
                    '    </StorageController></StorageControllers></Hardware>', '  </Machine>', '</VirtualBox>', '') -join "`n")
            'VirtualBox/VirtualBox.xml'         = (@('<?xml version="1.0"?>', '<VirtualBox xmlns="http://www.virtualbox.org/" version="1.12-linux"/>', '') -join "`n")
        }
        foreach ($name in $files.Keys) {
            $path = Join-Path $folder $name
            $null = [IO.Directory]::CreateDirectory((Split-Path $path))
            [IO.File]::WriteAllText($path, $files[$name])
        }
        $run = @{ RepositoryPath = $script:repoRoot; Target = $folder; OutputRoot = (Join-Path $env:RUNNER_TEMP 'setup-runs'); Now = [datetimeoffset]::new(2026, 12, 17, 9, 30, 0, [TimeSpan]::Zero) }
        $result = Invoke-StickSetup @run
        $result.ExitCode | Should -Be 0 -Because ($result.Lines -join "`n")
        $result.Lines[-1] | Should -BeExactly 'RESULT: WRITTEN - LauncherData\settings.psd1'
        $settings = Join-Path $folder 'LauncherData/settings.psd1'
        $written = Import-PvmSetting -Path $settings
        foreach ($key in $script:settings.Keys) { "$($written[$key])" | Should -BeExactly "$($script:settings[$key])" }
        $written['VirtualBoxHome'] | Should -BeExactly 'VirtualBox'
        $written['VirtualBoxVbox'] | Should -BeExactly 'VirtualBox\Test VM\Test VM.vbox'
        $written['VMwareVmx'] | Should -BeExactly 'VMware\Test VM.vmx'
        # The file is the user's, so the launcher, which runs as the user, can read and keep it.
        (& stat -c '%u' -- $settings) | Should -Be (& id -u)
        ($result.Lines -join "`n") | Should -Not -Match ([regex]::Escape($Mount))
        $compared = Invoke-StickSetup @run -Compare
        $compared.ExitCode | Should -Be 0 -Because ($compared.Lines -join "`n")
        $compared.Lines[-1] | Should -BeExactly 'RESULT: SAME - every key the tool would write equals the stick''s settings'
    }

    It 'refuses a write on a read-only mount and says why' {
        $mount = (@(Get-Content -LiteralPath $env:PVM_LOOP_DISK | Where-Object { $_ -like "ext4-readonly`t*" })[0] -split "`t")[1]
        $thrown = try { $null = Write-PvmFile -Path (Join-Path $mount 'a.vmdk') -Bytes ([byte[]](1)) } catch { $_ }
        Get-PvmErrorCause -ErrorRecord $thrown | Should -BeExactly 'the drive is write-protected'
    }
}

Describe 'The tests of a test disk' {
    It 'stay out of every run but ci/system''s, and refuse to run outside GitHub Actions' {
        $root = Split-Path $PSScriptRoot -Parent
        $checks = [IO.File]::ReadAllText([IO.Path]::Combine($root, 'tests', 'run-checks.ps1'))
        $checks | Should -Match ([regex]::Escape("if (-not `$env:PVM_LOOP_DISK) { 'LoopDisk' }"))
        $own = [IO.File]::ReadAllText([IO.Path]::Combine($root, 'tests', 'LinuxDisk.Tests.ps1'))
        $own | Should -Match ([regex]::Escape("if (`$env:GITHUB_ACTIONS -ne 'true' -or"))
    }

    It 'use sudo only in ci/system, and there only for losetup, mount and umount' {
        $root = Split-Path $PSScriptRoot -Parent
        $system = [IO.File]::ReadAllLines([IO.Path]::Combine($root, 'ci', 'system'))
        $lines = @($system | Where-Object { $_ -notmatch '^\s*#' -and $_ -match '\bsudo\b' })
        $lines.Count | Should -BeGreaterThan 0
        $lines | Where-Object { $_ -notmatch '\bsudo -n (losetup|mount|umount) ' } | Should -BeNullOrEmpty
        $lines | ForEach-Object { ([regex]::Matches($_, '\bsudo\b')).Count } | Where-Object { $_ -ne 1 } | Should -BeNullOrEmpty
        # Outside GitHub Actions the script makes no disk, and a failure inside $( ) stops it.
        $text = $system -join "`n"
        $text | Should -Match ([regex]::Escape('if [[ ${GITHUB_ACTIONS:-} == true ]]; then'))
        $text | Should -Match 'shopt -s inherit_errexit'
        $text | Should -Match 'rm -rf --one-file-system'
        # The script looks a mount up in the kernel's list, which also holds a mount that does not
        # answer.
        $text | Should -Match ([regex]::Escape('/proc/self/mounts'))
        foreach ($folder in 'src', 'tools') {
            Get-ChildItem -LiteralPath ([IO.Path]::Combine($root, $folder)) -Recurse -File | Where-Object { [IO.File]::ReadAllText($_.FullName) -match '\bsudo\b' } | Should -BeNullOrEmpty
        }
    }
}
