# Tests of how the launcher finds the stick on Linux and of its stops there. Every answer of findmnt
# and lsblk is made up, the host is mocked as Linux, and nothing of this PC is read, so they run on
# every system and in both engines.

BeforeAll {
    $script:previousTestFlag = $env:PVM_TEST
    $env:PVM_TEST = '1'
    $script:repoRoot = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force
    $script:names = @{ VM = 'the VM'; Guest = 'the guest' }
    $script:root = '/media/user/DATA'

    # Return what findmnt -J says of the stick's mount, with the fields in $Change replaced and
    # those in $Without left out, $Count times.
    function Get-TestMountJson {
        param([hashtable]$Change = @{}, [string[]]$Without = @(), [int]$Count = 1)
        $mount = [ordered]@{ source = '/dev/sdq3'; target = '/media/user/DATA'; fstype = 'fuseblk'; options = 'rw,nosuid,nodev,relatime'; fsroot = '/'; 'maj:min' = '65:3' }
        foreach ($key in $Change.Keys) { $mount[$key] = $Change[$key] }
        foreach ($key in $Without) { $mount.Remove($key) }
        ConvertTo-Json -InputObject @{ filesystems = @(1..$Count | ForEach-Object { [pscustomobject]$mount }) } -Depth 8
    }

    # Return what lsblk -J says of a PC with a system disk and the stick sdq: the VM's partitions 1
    # and 2, and Data, partition 3, from sector 2500000 to 3900000 of 4000000. $Disk, $Vm (partition
    # 1) and $Data replace fields; $Without leaves fields of the stick's disk out.
    function Get-TestBlockJson {
        param([hashtable]$Disk = @{}, [hashtable]$Vm = @{}, [hashtable]$Data = @{}, [string[]]$Without = @(), [string[]]$WithoutData = @())
        $part = {
            param($Name, $Start, $Sectors, $Change)
            $node = [ordered]@{ name = $Name; kname = $Name; path = "/dev/$Name"; 'maj:min' = "65:$($Name.Substring($Name.Length - 1))"; type = 'part'; pttype = 'dos'; ptuuid = '5ca1ab1e'; 'log-sec' = 512
                size = [int64]$Sectors * 512; start = [int64]$Start; 'disk-seq' = 31; mountpoints = @($null) }
            foreach ($key in $Change.Keys) { $node[$key] = $Change[$key] }
            $node
        }
        $dataNode = & $part 'sdq3' 2500000 1400000 (@{ mountpoints = @('/media/user/DATA') } + $Data)
        foreach ($key in $WithoutData) { $dataNode.Remove($key) }
        $stick = [ordered]@{ name = 'sdq'; kname = 'sdq'; path = '/dev/sdq'; 'maj:min' = '65:0'; type = 'disk'; pttype = 'dos'; ptuuid = '5ca1ab1e'; 'log-sec' = 512
            size = [int64]4000000 * 512; start = $null; 'disk-seq' = 31; mountpoints = @($null) }
        foreach ($key in $Disk.Keys) { $stick[$key] = $Disk[$key] }
        foreach ($key in $Without) { $stick.Remove($key) }
        $stick['children'] = @(
            [pscustomobject](& $part 'sdq1' 2048 200000 $Vm)
            [pscustomobject](& $part 'sdq2' 202048 2297952 @{})
            [pscustomobject]$dataNode
        )
        $system = [ordered]@{ name = 'nvme0n1'; kname = 'nvme0n1'; path = '/dev/nvme0n1'; type = 'disk'; pttype = 'gpt'; ptuuid = 'x'; 'log-sec' = 512
            size = [int64]900000000; start = $null; 'disk-seq' = 1; mountpoints = @($null)
            children = @([pscustomobject](& $part 'nvme0n1p1' 2048 100000 @{ mountpoints = @('/') })) }
        ConvertTo-Json -InputObject @{ blockdevices = @([pscustomobject]$system, [pscustomobject]$stick) } -Depth 8
    }

    # Return the launcher's settings for the made-up stick.
    function Get-TestLinuxSetting { @{ StickMbrSignature = '5CA1AB1E'; StickSectors = 4000000; DataPartitionStart = 2500000; VmSectors = 3900000 } }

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

    # Return the location of the made-up stick.
    function Get-TestLocation { Get-PvmStickLocation -LauncherPath "$script:root/Launcher" -Root $script:root -Names $script:names }
}

AfterAll { $env:PVM_TEST = $script:previousTestFlag }

Describe 'The stick on Linux' {
    BeforeEach {
        Mock -ModuleName PortableVM Test-PvmWindowsHost { $false }
        Mock -ModuleName PortableVM Test-PvmLinuxHost { $true }
        Mock -ModuleName PortableVM Invoke-PvmFindProgram { "/usr/bin/$Name" }
        $script:mountJson = Get-TestMountJson
        $script:blockJson = Get-TestBlockJson
        $script:mountExit = 0
        $script:blockExit = 0
        Mock -ModuleName PortableVM Invoke-PvmNative { throw "$FilePath was not expected." }
        Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = $script:mountExit; Output = $script:mountJson } } -ParameterFilter { $FilePath -eq '/usr/bin/findmnt' }
        Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = $script:blockExit; Output = $script:blockJson } } -ParameterFilter { $FilePath -eq '/usr/bin/lsblk' }
    }

    Context 'its location' {
        It 'is the mount of the stick folder: <FileSystem>' -ForEach @(@{ FileSystem = 'fuseblk' }, @{ FileSystem = 'ntfs3' }, @{ FileSystem = 'ext4' }) {
            $script:mountJson = Get-TestMountJson -Change @{ fstype = $FileSystem }
            $location = Get-TestLocation
            $location.Kind | Should -BeExactly 'MountPoint'
            $location.Letter | Should -BeExactly ''
            $location.Path | Should -BeExactly $script:root
            $location.Mount | Should -BeExactly '/media/user/DATA'
            $location.Source | Should -BeExactly '/dev/sdq3'
            $location.FileSystem | Should -BeExactly $FileSystem
            $location.ReadOnly | Should -BeFalse
        }

        It 'asks findmnt for the stick folder, without the warnings it may print, and lsblk for nothing' {
            $null = Get-TestLocation
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter {
                $FilePath -eq '/usr/bin/findmnt' -and $OutputOnly -and ($ArgumentList -join ' ') -ceq '-J -v -o SOURCE,TARGET,FSTYPE,OPTIONS,FSROOT,MAJ:MIN -T /media/user/DATA'
            }
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly -ParameterFilter { $FilePath -eq '/usr/bin/lsblk' }
        }

        It 'keeps a space in the mount path, and a stick folder below the mount' {
            $script:mountJson = Get-TestMountJson -Change @{ target = '/media/user/My Data' }
            $location = Get-PvmStickLocation -LauncherPath '/media/user/My Data/sub/Launcher' -Root '/media/user/My Data/sub' -Names $script:names
            $location.Mount | Should -BeExactly '/media/user/My Data'
            $location.Path | Should -BeExactly '/media/user/My Data/sub'
        }

        It 'knows a read-only mount by its whole option: <Options>' -ForEach @(
            @{ Options = 'ro,nosuid'; ReadOnly = $true }, @{ Options = 'nosuid,ro'; ReadOnly = $true }, @{ Options = 'ro'; ReadOnly = $true }
            @{ Options = 'rw,errors=remount-ro'; ReadOnly = $false }, @{ Options = 'rw,uid=0'; ReadOnly = $false }
        ) {
            $script:mountJson = Get-TestMountJson -Change @{ options = $Options }
            (Get-TestLocation).ReadOnly | Should -Be $ReadOnly
        }

        It 'is none for <Case>' -ForEach @(
            @{ Case = 'a bind mount or a part of a file system'; Change = @{ fsroot = '/sub' } }
            @{ Case = 'the PC''s own root'; Change = @{ target = '/'; source = '/dev/sda2' } }
            @{ Case = 'a network mount'; Change = @{ source = 'server:/share'; fstype = 'nfs4' } }
            @{ Case = 'an overlay'; Change = @{ source = 'overlay'; fstype = 'overlay' } }
            @{ Case = 'a FUSE program'; Change = @{ source = 'program'; fstype = 'fuse.program' } }
            @{ Case = 'a FUSE program that claims the stick''s partition'; Change = @{ fstype = 'fuse.ntfs-3g' } }
            @{ Case = 'a FUSE program without a name that claims it'; Change = @{ fstype = 'fuse' } }
            @{ Case = 'a source that leads out of /dev'; Change = @{ source = '/dev/../srv/image' } }
            @{ Case = 'an empty source'; Change = @{ source = '' } }
        ) {
            $script:mountJson = Get-TestMountJson -Change $Change
            Get-TestLocation | Should -BeNullOrEmpty
        }

        It 'is none when findmnt names two mounts or none' {
            $script:mountJson = Get-TestMountJson -Count 2
            Get-TestLocation | Should -BeNullOrEmpty
            $script:mountJson = '{"filesystems": []}'
            Get-TestLocation | Should -BeNullOrEmpty
        }

        It 'is none on a system that is neither Windows nor Linux, without running a program' {
            Mock -ModuleName PortableVM Test-PvmLinuxHost { $false }
            Get-TestLocation | Should -BeNullOrEmpty
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'stops when findmnt answers without the field <Field>' -ForEach @(@{ Field = 'source' }, @{ Field = 'target' }, @{ Field = 'options' }, @{ Field = 'fsroot' }, @{ Field = 'fstype' }, @{ Field = 'maj:min' }) {
            $script:mountJson = Get-TestMountJson -Without $Field
            Get-TestStop { Get-TestLocation } | Should -BeLike 'The launcher cannot read the answer of the program findmnt*util-linux 2.38 or newer*Nothing was started.'
        }
    }

    Context 'the programs it needs' {
        It 'stops naming <Program> when it is missing' -ForEach @(@{ Program = 'findmnt' }, @{ Program = 'lsblk' }) {
            Mock -ModuleName PortableVM Invoke-PvmFindProgram { if ($Name -eq $script:missing) { '' } else { "/usr/bin/$Name" } }
            $script:missing = $Program
            $stop = Get-TestStop { Get-PvmStickDevice -Location (Get-TestLocation) -Names $script:names }
            $stop | Should -BeExactly "The launcher needs the program $Program, which this PC does not have. It is part of util-linux. Install it, then start the VM again. Nothing was started."
        }

        It 'stops naming <Program> and the version it needs when it fails, as one too old for -J does' -ForEach @(@{ Program = 'findmnt' }, @{ Program = 'lsblk' }) {
            if ($Program -eq 'findmnt') { $script:mountExit = 1 } else { $script:blockExit = 1 }
            Get-TestStop { Get-PvmStickDevice -Location (Get-TestLocation) -Names $script:names } |
                Should -BeExactly "The program $Program failed, so the launcher cannot tell which disk is the USB stick. The launcher needs it from util-linux 2.38 or newer. Nothing was started."
        }

        It 'stops naming <Program> when it cannot run' -ForEach @(@{ Program = 'findmnt' }, @{ Program = 'lsblk' }) {
            $script:broken = "/usr/bin/$Program"
            Mock -ModuleName PortableVM Invoke-PvmNative { throw 'Permission denied' } -ParameterFilter { $FilePath -eq $script:broken }
            Get-TestStop { Get-PvmStickDevice -Location (Get-TestLocation) -Names $script:names } | Should -BeLike "The program $Program failed, so the launcher cannot tell which disk is the USB stick.*"
        }

        It 'stops at an answer that is <Case>' -ForEach @(
            @{ Case = 'empty'; Answer = '' }, @{ Case = 'no JSON'; Answer = 'NAME SIZE' }, @{ Case = 'another shape'; Answer = '{"other": 1}' }, @{ Case = 'no object'; Answer = '[1]' }
        ) {
            $script:blockJson = $Answer
            Get-TestStop { Get-PvmStickDevice -Location (Get-TestLocation) -Names $script:names } | Should -BeLike 'The launcher cannot read the answer of the program lsblk*'
        }

        It 'looks for a program only in the system''s own folders' {
            $text = (Get-Command Invoke-PvmFindProgram).Definition
            $text | Should -Match '/usr/bin/'
            $text | Should -Not -Match 'PATH'
        }

        It 'is asked for no other program than findmnt, lsblk and sync' {
            { Invoke-PvmFindProgram -Name 'mount' } | Should -Throw
        }
    }

    Context 'its disk' {
        It 'is read from lsblk, in the shape Windows gives it' {
            $stick = Get-PvmStickDevice -Location (Get-TestLocation) -Names $script:names
            $stick.Device | Should -BeExactly '/dev/sdq'
            $stick.Disk.Number | Should -BeExactly 'sdq'
            $stick.Disk.PartitionStyle | Should -BeExactly 'MBR'
            Get-PvmDiskSignature -Disk $stick.Disk | Should -BeExactly '5CA1AB1E'
            $stick.Disk.LogicalSectorSize | Should -Be 512
            $stick.Disk.Size | Should -Be ([int64]4000000 * 512)
            $stick.Disk.IsBoot | Should -BeFalse
            $stick.Disk.IsSystem | Should -BeFalse
            $stick.Disk.Sequence | Should -BeExactly '31'
            $stick.Partition.Offset | Should -Be ([int64]2500000 * 512)
            $stick.Partition.Size | Should -Be ([int64]1400000 * 512)
            Get-PvmStickProblem -Disk $stick.Disk -Partition $stick.Partition -Settings (Get-TestLinuxSetting) | Should -BeNullOrEmpty
        }

        It 'reads the numbers also as text, as older versions of lsblk write them' {
            $script:blockJson = Get-TestBlockJson -Disk @{ size = '2048000000'; 'log-sec' = '512'; 'disk-seq' = '31' } -Data @{ size = '716800000'; start = '2500000' }
            $stick = Get-PvmStickDevice -Location (Get-TestLocation) -Names $script:names
            Get-PvmStickProblem -Disk $stick.Disk -Partition $stick.Partition -Settings (Get-TestLinuxSetting) | Should -BeNullOrEmpty
        }

        It 'keeps a leading zero of the disk ID' {
            $script:blockJson = Get-TestBlockJson -Disk @{ ptuuid = '0ca1ab1e' }
            Get-PvmDiskSignature -Disk (Get-PvmStickDevice -Location (Get-TestLocation) -Names $script:names).Disk | Should -BeExactly '0CA1AB1E'
        }

        It 'is refused as the configured stick: <Case>' -ForEach @(
            @{ Case = 'GPT'; Disk = @{ pttype = 'gpt'; ptuuid = '5ca1ab1e-0000-4000-8000-000000000001' }; Data = @{}; Message = 'This is not the expected USB stick*' }
            @{ Case = 'no partition table'; Disk = @{ pttype = $null; ptuuid = $null }; Data = @{}; Message = 'This is not the expected USB stick*' }
            @{ Case = 'another disk ID'; Disk = @{ ptuuid = '5ca1ab1f' }; Data = @{}; Message = 'This is not the expected USB stick (disk ID 5CA1AB1F, expected 5CA1AB1E)*' }
            @{ Case = 'a disk ID that is no number'; Disk = @{ ptuuid = 'zzzzzzzz' }; Data = @{}; Message = 'This is not the expected USB stick (disk ID none,*' }
            @{ Case = '4096-byte sectors'; Disk = @{ 'log-sec' = 4096 }; Data = @{}; Message = 'The USB stick has an unexpected size*' }
            @{ Case = 'another size'; Disk = @{ size = [int64]4000001 * 512 }; Data = @{}; Message = 'The USB stick has an unexpected size*' }
            @{ Case = 'a moved Data partition'; Disk = @{}; Data = @{ start = 2500001 }; Message = 'The partition layout of the USB stick has changed*' }
            @{ Case = 'a resized Data partition'; Disk = @{}; Data = @{ size = [int64]1400001 * 512 }; Message = 'The partition layout of the USB stick has changed*' }
        ) {
            $script:blockJson = Get-TestBlockJson -Disk $Disk -Data $Data
            $stick = Get-PvmStickDevice -Location (Get-TestLocation) -Names $script:names
            Get-PvmStickProblem -Disk $stick.Disk -Partition $stick.Partition -Settings (Get-TestLinuxSetting) | Should -BeLike $Message
        }

        It 'is refused when it holds this PC''s system: <Mount>' -ForEach @(@{ Mount = '/' }, @{ Mount = '/boot' }, @{ Mount = '/boot/efi' }, @{ Mount = '/usr' }, @{ Mount = '/var' }, @{ Mount = '/home' }) {
            $script:blockJson = Get-TestBlockJson -Vm @{ mountpoints = @($null, $Mount) }
            $stick = Get-PvmStickDevice -Location (Get-TestLocation) -Names $script:names
            Get-PvmStickProblem -Disk $stick.Disk -Partition $stick.Partition -Settings (Get-TestLinuxSetting) |
                Should -BeExactly "The disk the launcher runs from holds this PC's system. Nothing was started."
        }

        It 'is refused when the system is opened from it, as with encryption or LVM' {
            $child = [pscustomobject]@{ name = 'x'; kname = 'dm-0'; path = '/dev/mapper/x'; type = 'crypt'; mountpoints = @('/') }
            $script:blockJson = Get-TestBlockJson -Vm @{ children = @($child) }
            (Get-PvmStickDevice -Location (Get-TestLocation) -Names $script:names).Disk.IsSystem | Should -BeTrue
        }

        It 'stops when the mount''s source is <Case>' -ForEach @(
            @{ Case = 'no device lsblk lists'; Source = '/dev/sdx3' }, @{ Case = 'a whole disk'; Source = '/dev/sdq' }, @{ Case = 'another spelling'; Source = '/dev/SDQ3' }
        ) {
            $script:mountJson = Get-TestMountJson -Change @{ source = $Source }
            Get-TestStop { Get-PvmStickDevice -Location (Get-TestLocation) -Names $script:names } |
                Should -BeExactly 'The launcher runs from a folder that is not on a partition of a disk, so it cannot tell which disk is the USB stick. Nothing was started.'
        }

        It 'stops when the kernel''s device of the mount is not the partition of its source: <Case>' -ForEach @(
            @{ Case = 'a device of its own'; Number = '0:71' }, @{ Case = 'another partition'; Number = '65:2' }, @{ Case = 'none'; Number = '' }
        ) {
            $script:mountJson = Get-TestMountJson -Change @{ 'maj:min' = $Number }
            Get-TestStop { Get-PvmStickDevice -Location (Get-TestLocation) -Names $script:names } | Should -BeLike 'The launcher runs from a folder that is not on a partition of a disk*'
        }

        It 'stops when lsblk gives the partition no device number: <Case>' -ForEach @(@{ Case = 'null on both sides' }, @{ Case = 'missing' }) {
            $json = $script:blockJson | ConvertFrom-Json
            $partition = $json.blockdevices[1].children[2]
            if ($Case -eq 'missing') { $partition.PSObject.Properties.Remove('maj:min') } else {
                $partition.'maj:min' = $null
                $script:mountJson = Get-TestMountJson -Change @{ 'maj:min' = $null }
            }
            $script:blockJson = ConvertTo-Json -InputObject $json -Depth 8
            Get-TestStop { Get-PvmStickDevice -Location (Get-TestLocation) -Names $script:names } | Should -Match '^The (launcher cannot read the answer of the program lsblk|launcher runs from a folder that is not on a partition)'
        }

        It 'stops when the kernel''s device of the mount changed since the launcher started' {
            $location = Get-TestLocation
            $script:mountJson = Get-TestMountJson -Change @{ 'maj:min' = '0:71' }
            Get-TestStop { Get-PvmStickDevice -Location $location -Names $script:names } | Should -BeExactly 'The stick is not mounted as it was when the launcher started. Nothing was started.'
        }

        It 'stops when the partition''s disk is of the type <Type>' -ForEach @(@{ Type = 'loop' }, @{ Type = 'rom' }, @{ Type = 'raid1' }) {
            $script:blockJson = Get-TestBlockJson -Disk @{ type = $Type }
            Get-TestStop { Get-PvmStickDevice -Location (Get-TestLocation) -Names $script:names } | Should -BeLike 'The launcher runs from a folder that is not on a partition of a disk*'
        }

        It 'stops when lsblk lists two partitions of that name' {
            $twice = $script:blockJson | ConvertFrom-Json
            $script:blockJson = ConvertTo-Json -Depth 8 -InputObject @{ blockdevices = @($twice.blockdevices[1], $twice.blockdevices[1]) }
            Get-TestStop { Get-PvmStickDevice -Location (Get-TestLocation) -Names $script:names } | Should -BeLike 'The launcher runs from a folder that is not on a partition of a disk*'
        }

        It 'stops when the stick''s Data partition is not the mount''s source any more' {
            $location = Get-TestLocation
            $script:mountJson = Get-TestMountJson -Change @{ source = '/dev/sdr3' }
            Get-TestStop { Get-PvmStickDevice -Location $location -Names $script:names } | Should -BeExactly 'The stick is not mounted as it was when the launcher started. Nothing was started.'
        }

        It 'stops when lsblk answers without the disk''s <Field>' -ForEach @(@{ Field = 'size' }, @{ Field = 'log-sec' }, @{ Field = 'kname' }, @{ Field = 'type' }, @{ Field = 'mountpoints' }, @{ Field = 'pttype' }, @{ Field = 'ptuuid' }, @{ Field = 'path' }) {
            $script:blockJson = Get-TestBlockJson -Without $Field
            $stop = Get-TestStop { Get-PvmStickDevice -Location (Get-TestLocation) -Names $script:names }
            $stop | Should -Match '^The (launcher cannot read the answer of the program lsblk|launcher runs from a folder that is not on a partition)'
        }

        It 'stops when the <Field> of Data is <Case>' -ForEach @(
            @{ Field = 'start'; Case = 'null'; Value = $null }, @{ Field = 'start'; Case = 'no number'; Value = 'x' }, @{ Field = 'start'; Case = 'negative'; Value = -1 }
            @{ Field = 'size'; Case = 'null'; Value = $null }, @{ Field = 'size'; Case = 'a size with a unit'; Value = '4G' }
        ) {
            $script:blockJson = Get-TestBlockJson -Data @{ $Field = $Value }
            Get-TestStop { Get-PvmStickDevice -Location (Get-TestLocation) -Names $script:names } | Should -BeLike 'The launcher cannot read the answer of the program lsblk*'
        }
    }

    Context 'a stick that was pulled out and plugged in again' {
        BeforeEach {
            $script:location = Get-TestLocation
            $script:context = [pscustomobject]@{ Location = $script:location; Names = $script:names; Settings = (Get-TestLinuxSetting)
                StickDisk = (Get-PvmStickDevice -Location $script:location -Names $script:names).Disk }
        }

        It 'passes while nothing changed' { { Assert-PvmStickUnchanged -Context $script:context } | Should -Not -Throw }

        It 'stops when the kernel gave the same name to another plug-in' {
            $script:blockJson = Get-TestBlockJson -Disk @{ 'disk-seq' = 32 }
            Get-TestStop { Assert-PvmStickUnchanged -Context $script:context } |
                Should -BeExactly "The stick changed while the launcher checked it, so no disk file was pointed at it. It was pulled out or plugged in again meanwhile.`n`nNothing was started."
        }

        It 'stops when the stick has another name, naming no device' {
            $script:blockJson = (Get-TestBlockJson).Replace('sdq', 'sdr')
            $script:mountJson = Get-TestMountJson -Change @{ source = '/dev/sdr3' }
            $stop = Get-TestStop { Assert-PvmStickUnchanged -Context $script:context }
            $stop | Should -Not -Match 'sd[qr]'
            $stop | Should -BeLike '*Nothing was started.'
        }

        It 'stops when the disk is another one by its ID' {
            $script:blockJson = Get-TestBlockJson -Disk @{ ptuuid = '5ca1ab1f' }
            Get-TestStop { Assert-PvmStickUnchanged -Context $script:context } | Should -BeLike 'The stick changed while the launcher checked it*This is not the expected USB stick*'
        }

        It 'stops plainly, never passing, when the kernel''s number is <Case>' -ForEach @(
            @{ Case = 'null, as from an older kernel'; Change = @{ 'disk-seq' = $null }; Without = @() }
            @{ Case = 'missing, as from an older lsblk'; Change = @{}; Without = @('disk-seq') }
            @{ Case = 'empty'; Change = @{ 'disk-seq' = '' }; Without = @() }
            @{ Case = 'zero'; Change = @{ 'disk-seq' = 0 }; Without = @() }
            @{ Case = 'no number'; Change = @{ 'disk-seq' = 'x' }; Without = @() }
        ) {
            $script:blockJson = Get-TestBlockJson -Disk $Change -Without $Without
            Get-TestStop { Get-PvmStickDevice -Location $script:location -Names $script:names } |
                Should -BeExactly 'This PC does not number the disks it connects, so the launcher could not tell whether the stick was changed during a start. It needs Linux 5.15 or newer and util-linux 2.38 or newer. Nothing was started.'
        }
    }

    Context 'the VM''s own partitions' {
        BeforeEach {
            $location = Get-TestLocation
            $script:context = [pscustomobject]@{ Location = $location; Names = $script:names; Settings = (Get-TestLinuxSetting) }
            $script:disk = (Get-PvmStickDevice -Location $location -Names $script:names).Disk
        }

        It 'stop nothing while only Data is mounted' { Get-PvmMountedStop -Context $script:context -Disk $script:disk -Program 'VirtualBox' | Should -BeNullOrEmpty }

        It 'stop a start while one is <Case>, naming no path' -ForEach @(
            @{ Case = 'mounted'; Vm = @{ mountpoints = @('/media/user/vm part') } }
            @{ Case = 'used as swap'; Vm = @{ mountpoints = @('[SWAP]') } }
            @{ Case = 'opened by LVM, RAID or encryption'; Vm = @{ children = @([pscustomobject]@{ name = 'x'; type = 'lvm'; mountpoints = @($null) }) } }
        ) {
            $script:blockJson = Get-TestBlockJson -Vm $Vm
            # A mounted one gets the steps in the file manager (LinuxStart.Tests.ps1).
            $close = if ($Case -eq 'mounted') { 'Close it: in the file manager''s side pane, right-click it and choose Unmount; the eject sign would close the whole stick. Of the stick, open only its Data part, where Start VM is. Then start the VM again.' }
            else { 'Close it, then start the VM again.' }
            Get-PvmMountedStop -Context $script:context -Disk $script:disk -Program 'VirtualBox' |
                Should -BeExactly "A partition in the part of the stick that the VM uses is open on this PC ($Case), and the guest would write into it meanwhile. $close Nothing was started."
        }

        It 'stop a start while the whole disk is opened by LVM, RAID or encryption' {
            $json = $script:blockJson | ConvertFrom-Json
            $json.blockdevices[1].children = @($json.blockdevices[1].children) + [pscustomobject]@{ name = 'x'; kname = 'dm-0'; path = '/dev/mapper/x'; type = 'lvm'; start = $null; mountpoints = @($null) }
            $script:blockJson = ConvertTo-Json -InputObject $json -Depth 8
            Get-PvmMountedStop -Context $script:context -Disk $script:disk -Program 'VirtualBox' | Should -BeLike '*is open on this PC (opened by LVM, RAID or encryption)*'
        }

        It 'stop a start by name while a partition is mapped a second time, which has no start' {
            $json = $script:blockJson | ConvertFrom-Json
            $json.blockdevices[1].children = @($json.blockdevices[1].children) + [pscustomobject]@{ name = 'sdq1'; kname = 'dm-0'; path = '/dev/mapper/sdq1'; type = 'part'; start = $null; mountpoints = @($null) }
            $script:blockJson = ConvertTo-Json -InputObject $json -Depth 8
            Get-PvmMountedStop -Context $script:context -Disk $script:disk -Program 'VirtualBox' | Should -BeLike '*is open on this PC (opened by LVM, RAID or encryption)*'
        }

        It 'stop a start while the whole disk is mounted' {
            $script:blockJson = Get-TestBlockJson -Disk @{ mountpoints = @('/mnt') }
            Get-PvmMountedStop -Context $script:context -Disk $script:disk -Program 'VirtualBox' | Should -BeLike '*is open on this PC (mounted)*'
        }

        It 'stop a start with the steps for each one while two are mounted' {
            $json = (Get-TestBlockJson -Vm @{ mountpoints = @('/media/user/vm part') }) | ConvertFrom-Json
            $json.blockdevices[1].children[1].mountpoints = @('/media/user/second')
            $script:blockJson = ConvertTo-Json -InputObject $json -Depth 8
            Get-PvmMountedStop -Context $script:context -Disk $script:disk -Program 'VirtualBox' |
                Should -BeExactly ('Partitions in the part of the stick that the VM uses are open on this PC (mounted), and the guest would write into them meanwhile. ' +
                    'Close them: in the file manager''s side pane, right-click each one and choose Unmount; the eject sign would close the whole stick. Of the stick, open only its Data part, where Start VM is. Then start the VM again. Nothing was started.')
        }

        It 'count a partition with two uses as one open part' {
            $script:blockJson = Get-TestBlockJson -Vm @{ mountpoints = @('/media/user/vm part', '[SWAP]') }
            $open = Get-PvmLinuxVmPartitionUse -Disk $script:disk -DataPartitionStart 2500000 -Names $script:names
            $open.Open | Should -Be 1
            $open.Uses | Should -BeExactly @('mounted', 'used as swap')
            Get-PvmMountedStop -Context $script:context -Disk $script:disk -Program 'VirtualBox' |
                Should -BeExactly 'A partition in the part of the stick that the VM uses is open on this PC (mounted, used as swap), and the guest would write into it meanwhile. Close it, then start the VM again. Nothing was started.'
        }

        It 'stop a start when the stick is gone or another one by then: <Case>' -ForEach @(
            @{ Case = 'gone'; Json = '{"blockdevices": []}' }, @{ Case = 'plugged in again'; Json = '' }
        ) {
            $script:blockJson = if ($Json) { $Json } else { Get-TestBlockJson -Disk @{ 'disk-seq' = 32 } }
            Get-PvmMountedStop -Context $script:context -Disk $script:disk -Program 'VirtualBox' |
                Should -BeExactly 'The launcher cannot tell which partitions of the stick are open on this PC, because the stick was pulled out or plugged in again meanwhile. Nothing was started.'
        }

        It 'stop a start when a partition''s <Field> is missing' -ForEach @(@{ Field = 'start' }, @{ Field = 'mountpoints' }) {
            $script:blockJson = Get-TestBlockJson -Vm @{ $Field = 'x' }
            $json = $script:blockJson | ConvertFrom-Json
            $json.blockdevices[1].children[0].PSObject.Properties.Remove($Field)
            $script:blockJson = ConvertTo-Json -InputObject $json -Depth 8
            Get-TestStop { Get-PvmMountedStop -Context $script:context -Disk $script:disk -Program 'VirtualBox' } | Should -BeLike 'The launcher cannot read the answer of the program lsblk*'
        }
    }

    Context 'a read-only Data part' {
        It 'stops with what to do, with and without Windows, and only when it is read-only' {
            $script:mountJson = Get-TestMountJson -Change @{ options = 'ro' }
            Get-PvmReadOnlyStop -Location (Get-TestLocation) -Names $script:names | Should -BeExactly (
                'The stick''s Data partition is open read-only on this PC, so the launcher cannot write the VM''s files. ' +
                'Linux does so when Windows did not shut down fully, and with some drivers when the stick was pulled out without being ejected. ' +
                'With a Windows PC: plug the stick in, wait until Windows has opened it, then eject it there. ' +
                'Without Windows: follow "A read-only Data partition" in docs/reference.md of the launcher''s release. Then start the VM again. Nothing was started.')
            $script:mountJson = Get-TestMountJson
            Get-PvmReadOnlyStop -Location (Get-TestLocation) -Names $script:names | Should -BeNullOrEmpty
        }

        It 'points to a part of the reference that is there' {
            $reference = [IO.File]::ReadAllText((Join-Path (Split-Path $PSScriptRoot -Parent) 'docs/reference.md'))
            $reference | Should -Match '(?m)^## A read-only Data partition\r?$'
            Get-PvmReadOnlyAdvice -Again 'go on' | Should -BeLike '*Without Windows: follow "A read-only Data partition" in docs/reference.md*'
        }

        It 'says nothing for a drive letter' {
            Get-PvmReadOnlyStop -Location ([pscustomobject]@{ Kind = 'DriveLetter'; Letter = 'X'; Path = 'X:\' }) -Names $script:names | Should -BeNullOrEmpty
        }
    }
}

Describe 'The launch on Linux' {
    BeforeEach {
        Mock -ModuleName PortableVM Test-PvmWindowsHost { $false }
        Mock -ModuleName PortableVM Test-PvmLinuxHost { $true }
        Mock -ModuleName PortableVM Invoke-PvmFindProgram { "/usr/bin/$Name" }
        $script:mountJson = Get-TestMountJson
        $script:blockJson = Get-TestBlockJson
        Mock -ModuleName PortableVM Invoke-PvmNative { throw "$FilePath was not expected." }
        Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = 0; Output = $script:mountJson } } -ParameterFilter { $FilePath -eq '/usr/bin/findmnt' }
        Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = 0; Output = $script:blockJson } } -ParameterFilter { $FilePath -eq '/usr/bin/lsblk' }
        # The first step after the stick's checks throws, so a run ends right after them.
        Mock -ModuleName PortableVM Invoke-PvmGetDeviceGuard { throw 'after the checks of /media/user/DATA on /dev/sdq' }
        InModuleScope PortableVM { $script:PvmLogPlace = @() }
        $script:log = Join-Path $TestDrive 'launch.log'
        if (Test-Path -LiteralPath $script:log) { Remove-Item -LiteralPath $script:log }
        $script:context = [pscustomobject]@{ Location = (Get-TestLocation); Names = $script:names; Settings = (Get-TestLinuxSetting); LogPath = $script:log; Root = $script:root
            Step = ''; Clock = [Diagnostics.Stopwatch]::StartNew(); Times = [ordered]@{}; StickDisk = $null }
    }
    AfterEach { InModuleScope PortableVM { $script:PvmLogPlace = @() } }

    It 'logs the stick without its device or mount path, and hides both in every later line' {
        { Invoke-PvmLaunch -Context $script:context } | Should -Throw '*after the checks*'
        Write-PvmLog -Path $script:log -Message 'An error about /media/user/DATA/a on /dev/sdq'
        $text = [IO.File]::ReadAllText($script:log)
        $text | Should -Match 'Stick found: on Linux, ID 5CA1AB1E'
        $text | Should -Match ([regex]::Escape('An error about <stick>/a on <stick disk>'))
        $text | Should -Not -Match 'user|sdq'
    }

    It 'stops a read-only Data part right after the stick is found' {
        $script:mountJson = Get-TestMountJson -Change @{ options = 'ro' }
        $script:context.Location = Get-TestLocation
        Get-TestStop { Invoke-PvmLaunch -Context $script:context } | Should -BeLike 'The stick''s Data partition is open read-only on this PC*'
        Should -Invoke -CommandName Invoke-PvmGetDeviceGuard -ModuleName PortableVM -Times 0 -Exactly
    }

    It 'stops when other users'' processes are hidden, before any file of the VM is looked at or set right' {
        Mock -ModuleName PortableVM Invoke-PvmGetDeviceGuard {}
        Mock -ModuleName PortableVM Test-PvmProcessVisible { $script:visible }
        Mock -ModuleName PortableVM New-PvmVmFileRecord { throw 'the files are next' }
        foreach ($name in 'DryRun', 'WouldStop') { $script:context | Add-Member -NotePropertyName $name -NotePropertyValue '' }
        $script:context.DryRun = $false
        $script:context.Settings['VMwareVmx'] = 'a.vmx'
        $script:context.Settings['VirtualBoxVbox'] = 'a.vbox'
        $script:visible = $false
        Get-TestStop { Invoke-PvmLaunch -Context $script:context } |
            Should -BeExactly 'The launcher cannot see every process of this PC, since it hides those of other users, so it cannot tell whether the VM runs already. Nothing was started.'
        Should -Invoke -CommandName New-PvmVmFileRecord -ModuleName PortableVM -Times 0 -Exactly
        $script:visible = $true
        { Invoke-PvmLaunch -Context $script:context } | Should -Throw 'the files are next'
    }

    It 'stops another stick before its line is logged' {
        $script:blockJson = Get-TestBlockJson -Disk @{ ptuuid = '5ca1ab1f' }
        Get-TestStop { Invoke-PvmLaunch -Context $script:context } | Should -BeLike 'This is not the expected USB stick*'
        Test-Path -LiteralPath $script:log | Should -BeFalse
    }

    It 'hides the stick folder and the home folder from the start of a run' {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:repoRoot 'src\PortableVM.psm1'), [ref]$null, [ref]$null)
        $run = $ast.Find({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Invoke-PortableVM' }, $true).Extent.Text
        $first = $run.IndexOf('Write-PvmLog')
        $run.IndexOf("Add-PvmLogPlace -Text `$paths.Root -Name '<stick>'") | Should -BeGreaterThan 0
        $run.IndexOf("Add-PvmLogPlace -Text `$paths.Root -Name '<stick>'") | Should -BeLessThan $first
        $run.IndexOf("Add-PvmLogPlace -Text ([Environment]::GetFolderPath('UserProfile')) -Name '<home>'") | Should -BeGreaterThan 0
        $run.IndexOf("Add-PvmLogPlace -Text ([Environment]::GetFolderPath('UserProfile')) -Name '<home>'") | Should -BeLessThan $first
    }
}

Describe 'The log on Linux' {
    BeforeEach {
        $script:log = Join-Path $TestDrive 'linux.log'
        if (Test-Path -LiteralPath $script:log) { Remove-Item -LiteralPath $script:log }
        InModuleScope PortableVM { $script:PvmLogPlace = @() }
    }
    AfterEach { InModuleScope PortableVM { $script:PvmLogPlace = @() } }

    It 'holds neither the stick''s mount path, which names the user, nor its device' {
        InModuleScope PortableVM {
            Add-PvmLogPlace -Text '/media/user/DATA' -Name '<stick>'
            Add-PvmLogPlace -Text '/media/user/DATA/sub' -Name '<stick>'
            Add-PvmLogPlace -Text '/dev/sdq' -Name '<stick disk>'
        }
        Write-PvmLog -Path $script:log -Message "The launcher could not rewrite /media/user/DATA/sub/VM/a.vbox.`nstick.vmdk -> RW 9 FLAT `"/dev/sdq`" 0, /dev/sdq3, /media/user/DATA/b"
        $text = [IO.File]::ReadAllText($script:log)
        $text | Should -Match ([regex]::Escape('The launcher could not rewrite <stick>/VM/a.vbox.'))
        $text | Should -Match ([regex]::Escape('stick.vmdk -> RW 9 FLAT "<stick disk>" 0, <stick disk>3, <stick>/b'))
        $text | Should -Not -Match 'user|sdq'
    }

    It 'hides a place given with a slash at its end, and the folder of a user''s mounts: <Root>' -ForEach @(
            @{ Root = '/media/user/DATA/'; Other = '/media/user/OTHER' }, @{ Root = '/run/media/user/DATA'; Other = '/run/media/user/OTHER' }
        ) {
        InModuleScope PortableVM -Parameters @{ Root = $Root } { param($Root) Add-PvmLogPlace -Text $Root -Name '<stick>' }
        Write-PvmLog -Path $script:log -Message "$($Root.TrimEnd('/')) and $Other/x"
        [IO.File]::ReadAllText($script:log) | Should -Match ([regex]::Escape('<stick> and <mounts>/OTHER/x'))
        [IO.File]::ReadAllText($script:log) | Should -Not -Match 'user'
    }

    It 'holds no path of the stick''s folder in a run that stops' {
        Mock -ModuleName PortableVM Test-PvmWindowsHost { $false }
        Mock -ModuleName PortableVM Test-PvmLinuxHost { $true }
        $stick = Join-Path $TestDrive 'Ann stick'
        $null = [IO.Directory]::CreateDirectory((Join-Path $stick 'LauncherData'))
        $null = [IO.Directory]::CreateDirectory((Join-Path $stick 'Launcher'))
        $script:message = "A stop about $stick and more. Nothing was started."
        Mock -ModuleName PortableVM Get-PvmEffectiveUserId { '0' }
        Mock -ModuleName PortableVM Get-PvmRootMessage { $script:message }
        $result = Invoke-PortableVM -LauncherPath (Join-Path $stick 'Launcher')
        # The message on this PC's screen may name the folder; the log on the stick may not.
        $result.Message | Should -BeLike '*Ann stick*'
        $text = [IO.File]::ReadAllText([IO.Path]::Combine($stick, 'LauncherData', 'logs', 'launcher.log'))
        $text | Should -Match 'STOPPED: A stop about <stick> and more'
        $text | Should -Not -Match 'Ann stick'
    }

    It 'hides no place that is only a separator or empty' {
        InModuleScope PortableVM { Add-PvmLogPlace -Text '/' -Name '<stick>'; Add-PvmLogPlace -Text '' -Name '<stick>' }
        Write-PvmLog -Path $script:log -Message 'a/b'
        [IO.File]::ReadAllText($script:log) | Should -Match 'a/b'
    }

    It 'is written as before while no place is hidden, as on Windows' {
        Mock -ModuleName PortableVM Test-PvmLinuxHost { $false }
        Write-PvmLog -Path $script:log -Message 'X:\stick\a \\.\PhysicalDrive3 /dev/sdq'
        [IO.File]::ReadAllText($script:log) | Should -Match ([regex]::Escape('X:\stick\a \\.\PhysicalDrive3 /dev/sdq'))
    }
}

Describe 'Writes on Linux' {
    BeforeEach {
        Mock -ModuleName PortableVM Invoke-PvmFindProgram { "/usr/bin/$Name" }
        Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = $script:syncExit; Output = '' } } -ParameterFilter { $FilePath -eq '/usr/bin/sync' }
        Mock -ModuleName PortableVM Invoke-PvmNative { throw "$FilePath was not expected." }
        $script:syncExit = 0
        $script:folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($script:folder)
        $script:file = Join-Path $script:folder 'a.vmdk'
        $script:old = [byte[]](1, 2)
        $script:new = [byte[]](3, 4, 5)
    }

    It 'force the folder onto the disk after <Case>' -ForEach @(@{ Case = 'a new file'; Replace = $false }, @{ Case = 'a rewrite'; Replace = $true }) {
        Mock -ModuleName PortableVM Test-PvmLinuxHost { $true }
        if ($Replace) {
            [IO.File]::WriteAllBytes($script:file, $script:old)
            Write-PvmFile -Path $script:file -Bytes $script:new -Expected $script:old | Should -BeExactly ''
        } else { Write-PvmFile -Path $script:file -Bytes $script:new | Should -BeExactly '' }
        # Once before anything changes and once after; a rewrite once more, without the old version.
        Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times $(if ($Replace) { 3 } else { 2 }) -Exactly -ParameterFilter { $FilePath -eq '/usr/bin/sync' -and ($ArgumentList -join '|') -ceq "-f|$script:folder" }
        [IO.File]::ReadAllBytes($script:file) | Should -Be $script:new
        @(Get-ChildItem -LiteralPath $script:folder -Force).Count | Should -Be 1
    }

    It 'change nothing when the folder cannot be forced from the start: <Case>' -ForEach @(@{ Case = 'sync fails' }, @{ Case = 'sync is missing' }, @{ Case = 'sync cannot run' }) {
        Mock -ModuleName PortableVM Test-PvmLinuxHost { $true }
        if ($Case -eq 'sync is missing') { Mock -ModuleName PortableVM Invoke-PvmFindProgram { '' } }
        elseif ($Case -eq 'sync fails') { $script:syncExit = 1 }
        else { Mock -ModuleName PortableVM Invoke-PvmNative { throw 'Permission denied' } -ParameterFilter { $FilePath -eq '/usr/bin/sync' } }
        [IO.File]::WriteAllBytes($script:file, $script:old)
        $thrown = try { $null = Write-PvmFile -Path $script:file -Bytes $script:new -Expected $script:old } catch { $_ }
        $thrown.Exception.Data['PvmWrite'] | Should -BeExactly 'Sync'
        Test-PvmWriteError -ErrorRecord $thrown | Should -BeTrue
        Get-PvmWriteCause -ErrorRecord $thrown -Path $script:file | Should -BeExactly 'the system cannot say that a write is on the disk'
        [IO.File]::ReadAllBytes($script:file) | Should -Be $script:old
        @(Get-ChildItem -LiteralPath $script:folder -Force).Count | Should -Be 1
        $create = try { $null = Write-PvmFile -Path (Join-Path $script:folder 'n.vmdk') -Bytes $script:new } catch { $_ }
        $create.Exception.Data['PvmWrite'] | Should -BeExactly 'Sync'
        @(Get-ChildItem -LiteralPath $script:folder -Force).Count | Should -Be 1
    }

    Context 'whose folder is not confirmed on the disk after the change' {
        BeforeEach {
            Mock -ModuleName PortableVM Test-PvmLinuxHost { $true }
            Mock -ModuleName PortableVM Test-PvmWindowsHost { $false }
            $script:syncs = 0
            # The check before the change passes; the one after it fails.
            $script:failing = 2
            Mock -ModuleName PortableVM Invoke-PvmNative { $script:syncs++; [pscustomobject]@{ ExitCode = [int]($script:syncs -eq $script:failing); Output = '' } } -ParameterFilter { $FilePath -eq '/usr/bin/sync' }
        }

        It 'keep the old version beside the new one, for the step by hand' {
            [IO.File]::WriteAllBytes($script:file, $script:old)
            $thrown = try { $null = Write-PvmFile -Path $script:file -Bytes $script:new -Expected $script:old } catch { $_ }
            $thrown.Exception.Data['PvmWrite'] | Should -BeExactly 'SyncAfter'
            Test-PvmWriteError -ErrorRecord $thrown | Should -BeTrue
            Get-PvmWriteCause -ErrorRecord $thrown -Path $script:file | Should -BeExactly 'the system did not say that it is on the disk'
            [IO.File]::ReadAllBytes("$script:file.pvm-old") | Should -Be $script:old
            Get-PvmLeftoverProblem -Path $script:file | Should -Not -BeNullOrEmpty
        }

        It 'take a new file away again, so that it was not created' {
            $thrown = try { $null = Write-PvmFile -Path $script:file -Bytes $script:new } catch { $_ }
            $thrown.Exception.Data['PvmWrite'] | Should -BeExactly 'SyncAfter'
            @(Get-ChildItem -LiteralPath $script:folder -Force).Count | Should -Be 0
        }

        It 'keep the refusal when the new file cannot be taken away again' {
            Mock -ModuleName PortableVM Remove-PvmWriteCopy { throw [IO.IOException]::new('read-only') }
            $thrown = try { $null = Write-PvmFile -Path $script:file -Bytes $script:new } catch { $_ }
            $thrown.Exception.Data['PvmWrite'] | Should -BeExactly 'SyncAfter'
        }

        It 'leave a new file that another program wrote meanwhile' {
            Mock -ModuleName PortableVM Invoke-PvmNative {
                $script:syncs++
                if ($script:syncs -eq 2) { [IO.File]::WriteAllBytes($script:file, [byte[]](9, 9)) }
                [pscustomobject]@{ ExitCode = [int]($script:syncs -eq 2); Output = '' }
            } -ParameterFilter { $FilePath -eq '/usr/bin/sync' }
            $thrown = try { $null = Write-PvmFile -Path $script:file -Bytes $script:new } catch { $_ }
            $thrown.Exception.Data['PvmWrite'] | Should -BeExactly 'SyncAfter'
            [IO.File]::ReadAllBytes($script:file) | Should -Be @(9, 9)
        }

        It 'never say that a disk file is pointed away when <Case>: quiet <Quiet>' -ForEach @(
            foreach ($quiet in $false, $true) {
                @{ Case = 'it is gone with the stick'; Quiet = $quiet }
                @{ Case = 'it went with the stick after the change'; Quiet = $quiet }
                @{ Case = 'another program changed it'; Quiet = $quiet }
            }
        ) {
            [IO.File]::WriteAllText($script:file, "createType=`"fullDevice`"`nRW 9 FLAT `"/dev/sdq`" 0`n")
            $log = Join-Path $script:folder 'l.log'
            $context = [pscustomobject]@{ LogPath = $log; Names = $script:names }
            # The write of the disk file itself, after its two copies.
            $script:gone = $Case -eq 'it is gone with the stick'
            $script:late = $Case -eq 'it went with the stick after the change'
            Mock -ModuleName PortableVM Invoke-PvmNative {
                $script:syncs++
                if ($script:late) {
                    if ($script:syncs -eq 6) { [IO.File]::Delete($script:file) }
                    return [pscustomobject]@{ ExitCode = [int]($script:syncs -eq 6); Output = '' }
                }
                if ($script:syncs -eq 5) { if ($script:gone) { [IO.File]::Delete($script:file) } else { [IO.File]::WriteAllText($script:file, 'other') } }
                [pscustomobject]@{ ExitCode = 0; Output = '' }
            } -ParameterFilter { $FilePath -eq '/usr/bin/sync' }
            $copies = @{ Root = $script:folder; Backups = (Join-Path $script:folder 'backups'); Path = $script:file }
            $run = { Invoke-PvmDisarm -Context $context -Disk $script:file -Copies $copies -Quiet:$Quiet }
            if ($Quiet) { & $run | Should -BeFalse }
            elseif ($Case -eq 'another program changed it') { Get-TestStop $run | Should -BeLike 'The VM has ended, but the launcher could not point a.vmdk away from the stick, so it may still name the stick''s disk.*' }
            else { Get-TestStop $run | Should -BeLike 'The VM has ended, but a.vmdk is missing, so the launcher could not point it away from the stick.*' }
            if (Test-Path -LiteralPath $log) { [IO.File]::ReadAllText($log) | Should -Not -Match 'is pointed away' }
        }

        It 'are done when only the folder without the old version could not be forced' {
            $script:failing = 3
            [IO.File]::WriteAllBytes($script:file, $script:old)
            Write-PvmFile -Path $script:file -Bytes $script:new -Expected $script:old | Should -BeExactly ''
            $script:syncs | Should -Be 3
        }

        It 'never say that the file was left as it is, when both versions are gone with the stick' {
            [IO.File]::WriteAllBytes($script:file, $script:old)
            Mock -ModuleName PortableVM Write-PvmFile { [IO.File]::Delete($Path); throw (& (Get-Module PortableVM) { Get-PvmWriteException -Code 'SyncAfter' -Message 'x' -Detail 'y' }) } -ParameterFilter { $Path -eq $script:file }
            Mock -ModuleName PortableVM Write-PvmFile { '' }
            $change = [pscustomobject]@{ Path = $script:file; Old = $script:old; New = $script:new; FirstBackup = "$script:file.orig"; PreviousBackup = "$script:file.previous.orig"; Disarm = $false; Action = 'x' }
            Get-TestStop { Save-PvmFileChange -Change $change -LogPath (Join-Path $script:folder 'l.log') } |
                Should -BeLike '*; check the file against its copies below LauncherData\backups. Nothing was started.'
        }

        It 'keep the copy of the version before only while the file holds the new version: new <New>' -ForEach @(@{ New = $true }, @{ New = $false }) {
            [IO.File]::WriteAllBytes($script:file, $script:old)
            [IO.File]::WriteAllText("$script:file.previous.orig", 'before')
            $script:keepsNew = $New
            Mock -ModuleName PortableVM Write-PvmFile { [IO.File]::WriteAllBytes($Path, $Bytes); '' }
            Mock -ModuleName PortableVM Write-PvmFile {
                if ($script:keepsNew) { [IO.File]::WriteAllBytes($Path, $Bytes) }
                throw (& (Get-Module PortableVM) { Get-PvmWriteException -Code 'SyncAfter' -Message 'x' -Detail 'y' })
            } -ParameterFilter { $Path -eq $script:file }
            $change = [pscustomobject]@{ Path = $script:file; Old = $script:old; New = $script:new; FirstBackup = "$script:file.orig"; PreviousBackup = "$script:file.previous.orig"; Disarm = $false; Action = 'x' }
            Get-TestStop { Save-PvmFileChange -Change $change -LogPath (Join-Path $script:folder 'l.log') } | Should -BeLike 'The launcher could not rewrite *Nothing was started.'
            $copy = [IO.File]::ReadAllBytes("$script:file.previous.orig")
            if ($New) { [Convert]::ToBase64String($copy) | Should -BeExactly ([Convert]::ToBase64String($script:old)) }
            else { [Text.Encoding]::ASCII.GetString($copy) | Should -BeExactly 'before' }
        }

        It 'say after a disarm that the file is pointed away, with its cause, when it is: quiet <Quiet>' -ForEach @(@{ Quiet = $false }, @{ Quiet = $true }) {
            $text = "createType=`"fullDevice`"`nRW 9 FLAT `"/dev/sdq`" 0`n"
            [IO.File]::WriteAllText($script:file, $text)
            $log = Join-Path $script:folder 'l.log'
            $context = [pscustomobject]@{ LogPath = $log; Names = $script:names }
            # The two copies are written first: each asks before and after, the second change is the file.
            $script:failing = 6
            $copies = @{ Root = $script:folder; Backups = (Join-Path $script:folder 'backups'); Path = $script:file }
            $run = { Invoke-PvmDisarm -Context $context -Disk $script:file -Copies $copies -Quiet:$Quiet }
            # The old version is still beside it, so a quiet try is not done and is made again.
            if ($Quiet) {
                & $run | Should -BeFalse
                $script:failing = 0
                Get-TestStop { Invoke-PvmDisarm -Context $context -Disk $script:file -Copies $copies } | Should -BeLike 'The VM has ended, and a.vmdk is pointed away from the stick, but its old version is still beside it.*remove a.vmdk.pvm-old, *'
            } else {
                Get-TestStop $run | Should -BeExactly 'The VM has ended, and the launcher pointed a.vmdk away from the stick, but the system did not say that this is on the disk. The next start names the step to take, if there is one.'
            }
            [IO.File]::ReadAllText($script:file) | Should -Match 'PortableVM-disarmed'
            [IO.File]::ReadAllText($log) | Should -Match 'Note: a.vmdk is pointed away from the stick, but'
            [IO.File]::ReadAllText($log) | Should -Not -Match 'still names'
        }
    }

    It 'take a path without a folder, on every system: Linux <Linux>' -ForEach @(@{ Linux = $true }, @{ Linux = $false }) {
        Mock -ModuleName PortableVM Test-PvmLinuxHost { $Linux }
        $before = [Environment]::CurrentDirectory
        try {
            [Environment]::CurrentDirectory = $script:folder
            Write-PvmFile -Path 'b.vmdk' -Bytes $script:new | Should -BeExactly ''
        } finally { [Environment]::CurrentDirectory = $before }
        [IO.File]::ReadAllBytes((Join-Path $script:folder 'b.vmdk')) | Should -Be $script:new
        Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times $(if ($Linux) { 2 } else { 0 }) -Exactly -ParameterFilter { ($ArgumentList -join '|') -ceq '-f|.' }
    }

    It 'run no program on Windows, nor on another system' {
        Mock -ModuleName PortableVM Test-PvmLinuxHost { $false }
        [IO.File]::WriteAllBytes($script:file, $script:old)
        $null = Write-PvmFile -Path $script:file -Bytes $script:new -Expected $script:old
        Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly
        Should -Invoke -CommandName Invoke-PvmFindProgram -ModuleName PortableVM -Times 0 -Exactly
    }
}

Describe 'Windows beside the Linux code' {
    It 'asks Windows as before and runs no program for the stick''s location and disk' {
        Mock -ModuleName PortableVM Test-PvmWindowsHost { $true }
        Mock -ModuleName PortableVM Invoke-PvmNative { throw 'not expected' }
        Mock -ModuleName PortableVM Invoke-PvmFindProgram { throw 'not expected' }
        Mock -ModuleName PortableVM Invoke-PvmGetPartition { [pscustomobject]@{ DiskNumber = 3; Offset = [uint64]512; Size = [uint64]512 } }
        Mock -ModuleName PortableVM Invoke-PvmGetDisk { [pscustomobject]@{ Number = 3 } }
        $stick = Get-PvmStickDevice -Location ([pscustomobject]@{ Kind = 'DriveLetter'; Letter = 'X'; Path = 'X:\' }) -Names $script:names
        $stick.Device | Should -BeExactly '\\.\PhysicalDrive3'
        Should -Invoke -CommandName Invoke-PvmGetPartition -ModuleName PortableVM -Times 1 -Exactly
        Should -Invoke -CommandName Invoke-PvmGetDisk -ModuleName PortableVM -Times 1 -Exactly
    }

    It 'reaches no program of this PC in a test' {
        { Invoke-PvmFindProgram -Name 'lsblk' } | Should -Throw '*reached this PC during a test*'
    }

    It 'is never taken for Linux' {
        Mock -ModuleName PortableVM Test-PvmWindowsHost { $true }
        InModuleScope PortableVM { Test-PvmLinuxHost } | Should -BeFalse
    }

    It 'reads error numbers as Linux''s on Linux only' {
        Mock -ModuleName PortableVM Test-PvmWindowsHost { $false }
        Mock -ModuleName PortableVM Test-PvmLinuxHost { $false }
        $record = [Management.Automation.ErrorRecord]::new([IO.IOException]::new('failed', 28), 'Test', 'NotSpecified', $null)
        Get-PvmErrorCause -ErrorRecord $record | Should -BeExactly 'an error of type IOException'
    }

    It 'keeps the stops of another system and of root before the stick is looked for' {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:repoRoot 'src\PortableVM.psm1'), [ref]$null, [ref]$null)
        $run = $ast.Find({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Invoke-PortableVM' }, $true).Extent.Text
        $other = $run.IndexOf('if (-not $windows -and -not $linux) { throw (Get-PvmStopException -Message (Get-PvmOtherSystemMessage)) }')
        $root = $run.IndexOf('if ($root) { throw (Get-PvmStopException -Message (Get-PvmRootMessage)) }')
        $other | Should -BeGreaterThan 0
        $root | Should -BeGreaterThan $other
        $run.IndexOf('$location = Get-PvmStickLocation') | Should -BeGreaterThan $root
    }
}
