# Tests of how the launcher finds and trusts VirtualBox on Linux, sees its processes, sizes the VM to
# the PC, and stops there. What it reads is made up and the host is mocked as Linux, so they run on
# every system and in both engines; nothing starts VirtualBox. Those tagged LinuxOnly read the
# running Linux itself and run only there.

BeforeDiscovery {
    # A home folder, made from fragments as CONTRIBUTING.md says.
    $script:homes = '/' + 'home'
}

BeforeAll {
    $script:homes = '/' + 'home'
    $script:previousTestFlag = $env:PVM_TEST
    $env:PVM_TEST = '1'
    $script:repoRoot = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force
    $script:names = @{ VM = 'the VM'; Guest = 'the guest' }
    $script:dir = '/usr/lib/virtualbox'
    $script:programs = 'VBoxManage', 'VBoxSVC', 'VirtualBoxVM', 'VBoxHeadless'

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

    # Take the Linux side of every rule.
    function Set-TestLinux {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that sets mocks only.')]
        param()
        Mock -ModuleName PortableVM Test-PvmWindowsHost { $false }
        Mock -ModuleName PortableVM Test-PvmLinuxHost { $true }
        Mock -ModuleName PortableVM Invoke-PvmGetRegistryValue { throw 'Linux has no registry.' }
        Mock -ModuleName PortableVM Invoke-PvmGetSignature { throw 'Linux has no signatures.' }
        Mock -ModuleName PortableVM Invoke-PvmFindProgram { "/usr/bin/$Name" }
    }

    # Return what /proc/cpuinfo says of $Sockets processors with $Cores cores and $Threads threads
    # each, without the fields $Without.
    function Get-TestCpuInfo {
        param([int]$Sockets = 1, [int]$Cores = 4, [int]$Threads = 8, [string[]]$Without = @())
        $number = 0
        $blocks = foreach ($socket in 0..($Sockets - 1)) {
            foreach ($thread in 0..($Threads - 1)) {
                $lines = @("processor`t: $number", "vendor_id`t: GenuineTest", "model name`t: Test CPU", "physical id`t: $socket", "siblings`t: $Threads", "core id`t`t: $($thread % $Cores)", "cpu cores`t: $Cores")
                $number++
                ($lines | Where-Object { $Without -notcontains ($_ -split "`t")[0] }) -join "`n"
            }
        }
        ($blocks -join "`n`n") + "`n`n"
    }

    # Return what /proc/meminfo says of a PC with $Total and $Available kB.
    function Get-TestMemInfo {
        param([string]$Total = '12058624', [string]$Available = '9000000', [string]$Unit = ' kB')
        "MemTotal:       $Total$Unit`nMemFree:         1000000 kB`nMemAvailable:    $Available$Unit`nBuffers:          200000 kB`nSwapTotal:       2000000 kB`n"
    }
}

AfterAll { $env:PVM_TEST = $script:previousTestFlag }

Describe 'The Linux adapters' {
    It '<Name> throws when a test reaches it unmocked' -ForEach @(
        @{ Name = 'Invoke-PvmTestFile'; Call = { Invoke-PvmTestFile -Path '/dev/none' } }
        @{ Name = 'Invoke-PvmReadSystemFile'; Call = { Invoke-PvmReadSystemFile -Path '/proc/meminfo' } }
        @{ Name = 'Invoke-PvmGetProgramFile'; Call = { Invoke-PvmGetProgramFile -Path '/usr/lib/none' } }
        @{ Name = 'Invoke-PvmGetLink'; Call = { Invoke-PvmGetLink -Path '/usr/lib/none' } }
    ) {
        $Call | Should -Throw -ExpectedMessage "$Name reached this PC during a test; mock it."
    }

    It 'read no other file than those of the system: <Path>' -ForEach @(
        @{ Path = '/etc/passwd' }, @{ Path = '/proc/../etc/passwd' }, @{ Path = '/proc/1/environ' }, @{ Path = '/proc/meminfo2' }, @{ Path = '/proc/a/status' }, @{ Path = "/proc/meminfo`n" }
    ) {
        { Invoke-PvmReadSystemFile -Path $Path } | Should -Throw -ExpectedMessage '*does not match*'
    }
}

Describe 'VirtualBox on Linux' {
    BeforeEach { Set-TestLinux }

    Context 'is found' {
        It 'in <Found> when VBoxManage is in <There>' -ForEach @(
            @{ There = @('/usr/lib/virtualbox'); Found = '/usr/lib/virtualbox' }
            @{ There = @('/opt/VirtualBox'); Found = '/opt/VirtualBox' }
            @{ There = @('/usr/lib/virtualbox', '/opt/VirtualBox'); Found = '/usr/lib/virtualbox' }
            @{ There = @(); Found = $null }
            @{ There = @('/usr/bin', "$script:homes/example-user/bin"); Found = $null }
        ) {
            $script:there = @($There | ForEach-Object { "$_/VBoxManage" })
            Mock -ModuleName PortableVM Invoke-PvmTestFile { $script:there -ccontains $Path }
            Get-PvmVirtualBoxDir | Should -BeExactly $Found
            Should -Invoke -CommandName Invoke-PvmGetRegistryValue -ModuleName PortableVM -Times 0 -Exactly
            Should -Invoke -CommandName Invoke-PvmTestFile -ModuleName PortableVM -Times 0 -Exactly -ParameterFilter { $Path -notin '/usr/lib/virtualbox/VBoxManage', '/opt/VirtualBox/VBoxManage' }
        }

        It 'under its own name, with the separator of the system' {
            Get-PvmVBoxManagePath -VirtualBoxDir '/usr/lib/virtualbox' | Should -BeExactly '/usr/lib/virtualbox/VBoxManage'
        }

        It 'and VMware is not looked for' {
            Get-PvmVMwareDir | Should -BeNullOrEmpty
            Should -Invoke -CommandName Invoke-PvmGetRegistryValue -ModuleName PortableVM -Times 0 -Exactly
        }
    }

    Context 'is trusted' {
        BeforeEach {
            # The folder's entries, and what is a link to where. Every other path is there and is no link.
            $script:entries = @($script:programs | ForEach-Object { [pscustomobject]@{ Path = "$script:dir/$_"; IsLink = $false } }) +
            @('VBoxRT.so', 'components', 'components/VBoxC.so' | ForEach-Object { [pscustomobject]@{ Path = "$script:dir/$_"; IsLink = $false } })
            $script:links = @{}
            $script:missing = @()
            # Other folders that a link leads to, and what they hold.
            $script:folders = @{}
            Mock -ModuleName PortableVM Invoke-PvmGetProgramFile {
                if ($Path -ceq $script:listed) { return $script:entries }
                if (-not $script:folders.ContainsKey($Path)) { throw "Not asked for: $Path" }
                $script:folders[$Path]
            }
            $script:listed = $script:dir
            Mock -ModuleName PortableVM Invoke-PvmGetLink {
                [pscustomobject]@{ There = $script:missing -cnotcontains $Path; Target = "$($script:links[$Path])"; Folder = $Path -ceq $script:listed -or $script:folders.ContainsKey($Path) }
            }
            # What stat says, with $script:odd for some of the paths.
            $script:odd = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
            foreach ($each in 'VirtualBoxVM', 'VBoxHeadless') { $script:odd["$script:dir/$each"] = '0 6755' }
            $script:statExit = 0
            $script:statText = $null
            $script:statThrows = $false
            Mock -ModuleName PortableVM Invoke-PvmNative {
                if ($script:statThrows) { throw 'Permission denied' }
                $paths = @($ArgumentList | Select-Object -Skip 3)
                $text = if ($null -ne $script:statText) { $script:statText } else { @($paths | ForEach-Object { if ($script:odd.ContainsKey($_)) { "$($script:odd[$_]) $_" } else { "0 755 $_" } }) -join "`n" }
                [pscustomobject]@{ ExitCode = $script:statExit; Output = $text }
            } -ParameterFilter { $FilePath -eq '/usr/bin/stat' }
        }

        It 'when root owns every file and folder and nobody else may write, with setuid and setgid programs' {
            $result = Test-PvmTrustedProgram -VirtualBoxDir $script:dir
            $result.Why | Should -BeExactly ''
            $result.Trusted | Should -BeTrue
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter {
                $FilePath -eq '/usr/bin/stat' -and $OutputOnly -and @($ArgumentList)[0] -ceq '-c' -and @($ArgumentList)[1] -ceq '%u %a %n' -and @($ArgumentList)[2] -ceq '--'
            }
        }

        It 'never when <Path> has <Stat>' -ForEach @(
            foreach ($path in '/usr/lib/virtualbox/VBoxManage', '/usr/lib/virtualbox/VBoxSVC', '/usr/lib/virtualbox/VirtualBoxVM', '/usr/lib/virtualbox/VBoxHeadless', '/usr/lib/virtualbox/VBoxRT.so',
                '/usr/lib/virtualbox/components', '/usr/lib/virtualbox/components/VBoxC.so', '/usr/lib/virtualbox', '/usr/lib', '/usr', '/') {
                @{ Path = $path; Stat = '1000 755'; Why = 'does not belong to root' }
                @{ Path = $path; Stat = '0 775'; Why = 'can be written by others than root' }
                @{ Path = $path; Stat = '0 757'; Why = 'can be written by others than root' }
            }
            @{ Path = '/usr/lib/virtualbox/VirtualBoxVM'; Stat = '0 6775'; Why = 'can be written by others than root' }
            @{ Path = '/usr/lib/virtualbox/VirtualBoxVM'; Stat = '1000 6755'; Why = 'does not belong to root' }
            @{ Path = '/usr'; Stat = '0 1777'; Why = 'can be written by others than root' }
        ) {
            $script:odd[$Path] = $Stat
            $result = Test-PvmTrustedProgram -VirtualBoxDir $script:dir
            $result.Trusted | Should -BeFalse
            $result.Why | Should -BeExactly "$Path $Why"
        }

        It 'whatever else its rights are: <Stat>' -ForEach @(@{ Stat = '0 555' }, @{ Stat = '0 700' }, @{ Stat = '0 4711' }, @{ Stat = '0 2755' }, @{ Stat = '0 1755' }, @{ Stat = '0 0' }) {
            $script:odd["$script:dir/VBoxSVC"] = $Stat
            (Test-PvmTrustedProgram -VirtualBoxDir $script:dir).Trusted | Should -BeTrue
        }

        It 'never without <Program>' -ForEach @(@{ Program = 'VBoxManage' }, @{ Program = 'VBoxSVC' }, @{ Program = 'VirtualBoxVM' }, @{ Program = 'VBoxHeadless' }) {
            $script:entries = @($script:entries | Where-Object { $_.Path -cne "$script:dir/$Program" })
            $result = Test-PvmTrustedProgram -VirtualBoxDir $script:dir
            $result.Trusted | Should -BeFalse
            $result.Why | Should -BeExactly "$Program is missing"
        }

        It 'by every step of a link: <Links>, <Odd>' -ForEach @(
            @{ Links = @{ link = '/usr/share/virtualbox/nls' }; Odd = ''; Stat = ''; Why = '' }
            @{ Links = @{ link = '../../share/nls' }; Odd = '/usr/share/nls'; Stat = '1000 755'; Why = '/usr/share/nls does not belong to root' }
            @{ Links = @{ link = './VBoxRT.so' }; Odd = ''; Stat = ''; Why = '' }
            @{ Links = @{ link = '/srv/a/b' }; Odd = '/srv'; Stat = '0 777'; Why = '/srv can be written by others than root' }
            @{ Links = @{ link = "$script:homes/example-user/a.so" }; Odd = "$script:homes/example-user"; Stat = '1000 755'; Why = "$script:homes/example-user does not belong to root" }
            # A link to a link: whoever may change the second one decides where the first one leads.
            @{ Links = @{ link = '/srv/second'; '/srv/second' = '/usr/share/nls' }; Odd = '/srv'; Stat = '1000 755'; Why = '/srv does not belong to root' }
            # A folder on the way that is a link itself, as /lib is on a Debian-based Linux.
            @{ Links = @{ link = '/lib/x/y'; '/lib' = 'usr/lib' }; Odd = ''; Stat = ''; Why = '' }
            @{ Links = @{ link = '/lib/x/y'; '/lib' = 'usr/lib' }; Odd = '/usr/lib/x'; Stat = '0 775'; Why = '/usr/lib/x can be written by others than root' }
            @{ Links = @{ link = '/srv/x/y'; '/srv' = '/data/srv' }; Odd = '/data'; Stat = '1000 755'; Why = '/data does not belong to root' }
        ) {
            $script:entries += [pscustomobject]@{ Path = "$script:dir/link"; IsLink = $true }
            foreach ($key in $Links.Keys) { $script:links[$(if ($key -ceq 'link') { "$script:dir/link" } else { $key })] = $Links[$key] }
            if ($Odd) { $script:odd[$Odd] = $Stat }
            # The rights of a link itself say nothing.
            foreach ($key in $script:links.Keys) { $script:odd[$key] = '1000 777' }
            $result = Test-PvmTrustedProgram -VirtualBoxDir $script:dir
            $result.Why | Should -BeExactly $Why
            $result.Trusted | Should -Be (-not $Why)
        }

        It 'by everything in a folder that a link leads to: <Odd>' -ForEach @(
            @{ Odd = ''; Why = '' }
            @{ Odd = '/srv/comp/VBoxC.so'; Why = '/srv/comp/VBoxC.so does not belong to root' }
            @{ Odd = '/srv/comp/sub'; Why = '/srv/comp/sub does not belong to root' }
            @{ Odd = '/data/deep/a.so'; Why = '/data/deep/a.so does not belong to root' }
        ) {
            $script:entries += [pscustomobject]@{ Path = "$script:dir/linked"; IsLink = $true }
            $script:links["$script:dir/linked"] = '/srv/comp'
            $script:folders['/srv/comp'] = @([pscustomobject]@{ Path = '/srv/comp/VBoxC.so'; IsLink = $false }, [pscustomobject]@{ Path = '/srv/comp/sub'; IsLink = $false }, [pscustomobject]@{ Path = '/srv/comp/deep'; IsLink = $true })
            $script:links['/srv/comp/deep'] = '/data/deep'
            # A folder that leads back is entered once.
            $script:folders['/data/deep'] = @([pscustomobject]@{ Path = '/data/deep/a.so'; IsLink = $false }, [pscustomobject]@{ Path = '/data/deep/back'; IsLink = $true })
            $script:links['/data/deep/back'] = '/srv/comp'
            if ($Odd) { $script:odd[$Odd] = '1000 777' }
            (Test-PvmTrustedProgram -VirtualBoxDir $script:dir).Why | Should -BeExactly $Why
        }

        It 'by the folder that a linked program is in, from which it loads its libraries' {
            foreach ($name in $script:programs) { $script:links["$script:dir/$name"] = "/srv/vbox/$name" }
            $script:entries = @($script:programs | ForEach-Object { [pscustomobject]@{ Path = "$script:dir/$_"; IsLink = $true } })
            $script:folders['/srv/vbox'] = @(@($script:programs) + 'VBoxRT.so' | ForEach-Object { [pscustomobject]@{ Path = "/srv/vbox/$_"; IsLink = $false } })
            (Test-PvmTrustedProgram -VirtualBoxDir $script:dir).Why | Should -BeExactly ''
            $script:odd['/srv/vbox/VBoxRT.so'] = '1000 777'
            (Test-PvmTrustedProgram -VirtualBoxDir $script:dir).Why | Should -BeExactly '/srv/vbox/VBoxRT.so does not belong to root'
        }

        It 'never when a link leads to more files than any program has' {
            $script:entries += [pscustomobject]@{ Path = "$script:dir/linked"; IsLink = $true }
            $script:links["$script:dir/linked"] = '/srv/all'
            $script:folders['/srv/all'] = @(1..20001 | ForEach-Object { [pscustomobject]@{ Path = "/srv/all/$_"; IsLink = $false } })
            (Test-PvmTrustedProgram -VirtualBoxDir $script:dir).Why | Should -BeExactly 'the launcher could not read who may change it'
        }

        It 'by each name as it is, not by what looks or sorts the same: <Case>' -ForEach @(
            @{ Case = 'a soft hyphen'; Name = "VBox$([char]0xAD)RT.so" }, @{ Case = 'a zero-width blank'; Name = "VBoxRT$([char]0x200B).so" }, @{ Case = 'other letters'; Name = 'vboxrt.so' }
        ) {
            # The twin of root's comes first; the user's own comes second.
            $script:entries = @([pscustomobject]@{ Path = "$script:dir/$Name"; IsLink = $false }) + @($script:entries)
            $script:odd["$script:dir/VBoxRT.so"] = '1000 777'
            (Test-PvmTrustedProgram -VirtualBoxDir $script:dir).Why | Should -BeExactly "$script:dir/VBoxRT.so does not belong to root"
        }

        It 'never with stat naming another path that looks the same' {
            $script:statText = $null
            $script:odd["$script:dir/VBoxRT.so"] = '0 755'
            Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = 0; Output = (@($ArgumentList | Select-Object -Skip 3 | ForEach-Object { "0 755 $_".Replace('VBoxRT', "VBox$([char]0xAD)RT") }) -join "`n") } } -ParameterFilter { $FilePath -eq '/usr/bin/stat' }
            (Test-PvmTrustedProgram -VirtualBoxDir $script:dir).Why | Should -BeExactly 'the launcher could not read who may change it'
        }

        It 'never with a program whose name only looks like the right one' {
            $script:entries = @($script:entries | Where-Object { $_.Path -cne "$script:dir/VBoxSVC" }) + [pscustomobject]@{ Path = "$script:dir/VBox$([char]0xAD)SVC"; IsLink = $false }
            (Test-PvmTrustedProgram -VirtualBoxDir $script:dir).Why | Should -BeExactly 'VBoxSVC is missing'
        }

        It 'by the steps of a path with names that begin with a combining letter or hold a soft hyphen' {
            $odd = "$([char]0x301)x"
            @(Get-PvmLinuxPathStep -Path "/srv/$odd/../b") | Should -BeExactly @('/', '/srv', "/srv/$odd", '/srv/b')
            $dots = ".$([char]0xAD)."
            @(Get-PvmLinuxPathStep -Path "/srv/a/$dots/b") | Should -BeExactly @('/', '/srv', '/srv/a', "/srv/a/$dots", "/srv/a/$dots/b")
            $script:links['/srv/l'] = "/$odd/y"
            @(Get-PvmLinuxPathStep -Path '/srv/l') | Should -BeExactly @('/', '/srv', "/$odd", "/$odd/y")
        }

        It 'never by links in a ring' {
            $script:entries += [pscustomobject]@{ Path = "$script:dir/link"; IsLink = $true }
            $script:links["$script:dir/link"] = '/srv/a'
            $script:links['/srv/a'] = "$script:dir/link"
            (Test-PvmTrustedProgram -VirtualBoxDir $script:dir).Why | Should -BeExactly 'the launcher could not read who may change it'
        }

        It 'by the folders above a link to nothing too, where a file could be put: <Odd>' -ForEach @(@{ Odd = ''; Why = '' }, @{ Odd = '/srv'; Why = '/srv does not belong to root' }) {
            $script:entries += [pscustomobject]@{ Path = "$script:dir/link"; IsLink = $true }
            $script:links["$script:dir/link"] = '/srv/none/at/all'
            $script:missing = @('/srv/none', '/srv/none/at', '/srv/none/at/all')
            if ($Odd) { $script:odd[$Odd] = '1000 755' }
            (Test-PvmTrustedProgram -VirtualBoxDir $script:dir).Why | Should -BeExactly $Why
        }

        It 'by the real folder when the folder itself is a link' {
            $script:links[$script:dir] = '/srv/vbox'
            $script:listed = '/srv/vbox'
            $script:entries = @($script:programs | ForEach-Object { [pscustomobject]@{ Path = "/srv/vbox/$_"; IsLink = $false } })
            (Test-PvmTrustedProgram -VirtualBoxDir $script:dir).Trusted | Should -BeTrue
            $script:odd['/srv'] = '1000 755'
            (Test-PvmTrustedProgram -VirtualBoxDir $script:dir).Why | Should -BeExactly '/srv does not belong to root'
            # The folder that holds the link counts too, since it could be put elsewhere.
            $script:odd = @{ '/usr/lib' = '0 777' }
            (Test-PvmTrustedProgram -VirtualBoxDir $script:dir).Trusted | Should -BeFalse
        }

        It 'never with a program that is a link to nothing' {
            $script:entries = @($script:entries | Where-Object { $_.Path -cne "$script:dir/VBoxSVC" }) + [pscustomobject]@{ Path = "$script:dir/VBoxSVC"; IsLink = $true }
            $script:links["$script:dir/VBoxSVC"] = '/usr/none'
            $script:missing = @('/usr/none')
            $result = Test-PvmTrustedProgram -VirtualBoxDir $script:dir
            $result.Trusted | Should -BeFalse
            $result.Why | Should -BeExactly 'VBoxSVC is missing'
        }

        It 'never when its folder is gone' {
            $script:missing = @($script:dir)
            (Test-PvmTrustedProgram -VirtualBoxDir $script:dir).Why | Should -BeExactly 'the launcher could not read who may change it'
        }

        It 'never when <Case>' -ForEach @(
            @{ Case = 'stat is missing'; Set = { Mock -ModuleName PortableVM Invoke-PvmFindProgram { '' } } }
            @{ Case = 'stat fails'; Set = { $script:statExit = 1 } }
            @{ Case = 'stat cannot run'; Set = { $script:statThrows = $true } }
            @{ Case = 'stat says nothing'; Set = { $script:statText = '' } }
            @{ Case = 'stat says something else'; Set = { $script:statText = 'hello' } }
            @{ Case = 'stat leaves a path out'; Set = { $script:statText = "0 755 $script:dir/VBoxManage" } }
            @{ Case = 'stat names other paths'; Set = { $script:statText = (1..40 | ForEach-Object { "0 755 /x$_" }) -join "`n" } }
            @{ Case = 'the folder cannot be read'; Set = { Mock -ModuleName PortableVM Invoke-PvmGetProgramFile { throw [UnauthorizedAccessException]::new('denied') } } }
        ) {
            & $Set
            $result = Test-PvmTrustedProgram -VirtualBoxDir $script:dir
            $result.Trusted | Should -BeFalse
            $result.Why | Should -BeExactly 'the launcher could not read who may change it'
        }

        It 'and a program that is missing has a message of its own: <Missing>' -ForEach @(
            @{ Missing = 'VirtualBoxVM'; Text = 'VirtualBox on this PC has no VirtualBoxVM, which a start needs. On a Debian-based Linux VirtualBox''s window can be a package of its own, virtualbox-qt. Install it, then start the VM again. Nothing was started.' }
            @{ Missing = 'VBoxSVC'; Text = 'VirtualBox on this PC has no VBoxSVC, which a start needs. Reinstall VirtualBox with this PC''s package manager, then start the VM again. Nothing was started.' }
        ) {
            $context = [pscustomobject]@{ Names = $script:names; Settings = @{}; Root = '/media/user/DATA' }
            Get-PvmDecisionMessage -Kind 'Unsigned' -Context $context -Snapshot ([pscustomobject]@{ VirtualBoxWhy = "$Missing is missing"; VMwareWhy = '' }) -Use 'VirtualBox' | Should -BeExactly $Text
        }

        It 'and the stop names it in words of Linux' {
            $context = [pscustomobject]@{ Names = $script:names; Settings = @{}; Root = '/media/user/DATA' }
            $snapshot = [pscustomobject]@{ VirtualBoxWhy = '/usr/lib/virtualbox/VBoxSVC does not belong to root'; VMwareWhy = '' }
            $text = Get-PvmDecisionMessage -Kind 'Unsigned' -Context $context -Snapshot $snapshot -Use 'VirtualBox'
            $text | Should -BeExactly ('VirtualBox''s programs could have been changed by someone other than this PC''s administrator: /usr/lib/virtualbox/VBoxSVC does not belong to root. ' +
                'The launcher starts nothing with them. Reinstall VirtualBox with this PC''s package manager, then start the VM again.')
            $text | Should -Not -Match 'Windows|signed|\.exe'
        }
    }

    Context 'is the only program' {
        BeforeEach {
            Mock -ModuleName PortableVM Get-PvmVirtualBoxDir { $script:installed }
            Mock -ModuleName PortableVM Test-PvmTrustedProgram { [pscustomobject]@{ Trusted = $script:trusted; Why = $(if ($script:trusted) { '' } else { 'x' }) } }
            Mock -ModuleName PortableVM Invoke-PvmGetProcess {}
            $script:installed = $script:dir
            $script:trusted = $true
            $script:context = [pscustomobject]@{ Names = $script:names; Settings = @{ VMwareVmx = 'VMware\a.vmx'; Hypervisor = 'Auto' }; Root = $TestDrive; VmFiles = [pscustomobject]@{ VirtualBoxVmUuid = '' }
                VMwareState = [pscustomobject]@{ State = 'NotSaved' }; VirtualBoxState = [pscustomobject]@{ State = 'NotSaved' } }
            $script:decide = { Get-PvmStartDecision -Setting $script:context.Settings['Hypervisor'] -Snapshot (Get-PvmStartSnapshot -Context $script:context) }
        }

        It 'for the setting <Setting> with VirtualBox <Installed> and trusted <Trusted>: <Use>, stop <Stop>, stops <Stops>' -ForEach @(
            @{ Setting = 'Auto'; Installed = $true; Trusted = $true; Use = 'VirtualBox'; Stop = ''; Stops = '' }
            @{ Setting = 'VirtualBox'; Installed = $true; Trusted = $true; Use = 'VirtualBox'; Stop = ''; Stops = '' }
            @{ Setting = 'VMware'; Installed = $true; Trusted = $true; Use = 'VMware'; Stop = 'VMwareNotInstalled'; Stops = '' }
            @{ Setting = 'Auto'; Installed = $false; Trusted = $false; Use = 'VirtualBox'; Stop = 'NoneInstalled'; Stops = '' }
            @{ Setting = 'VirtualBox'; Installed = $false; Trusted = $false; Use = 'VirtualBox'; Stop = 'NoneInstalled'; Stops = '' }
            @{ Setting = 'Auto'; Installed = $true; Trusted = $false; Use = 'VirtualBox'; Stop = ''; Stops = 'Unsigned' }
        ) {
            $script:context.Settings['Hypervisor'] = $Setting
            if (-not $Installed) { $script:installed = $null }
            $script:trusted = $Trusted
            $decision = & $script:decide
            $decision.Use | Should -BeExactly $Use
            $decision.Stop | Should -BeExactly $Stop
            ($decision.Stops -join ',') | Should -BeExactly $Stops
        }

        It 'and a suspend in VMware still stops it, and a saved state in both' {
            $script:context.VMwareState.State = 'Saved'
            ((& $script:decide).Stops -join ',') | Should -BeExactly 'VMwareSaved'
            $script:context.VirtualBoxState.State = 'Saved'
            (& $script:decide).Stop | Should -BeExactly 'BothSaved'
        }

        It 'and its stops name no VMware to install: <Kind>' -ForEach @(
            @{ Kind = 'NoneInstalled'; Text = 'VirtualBox is not installed on this PC, in /usr/lib/virtualbox or /opt/VirtualBox. Nothing was started.' }
            @{ Kind = 'VMwareNotInstalled'; Text = 'On Linux the launcher starts the VM in VirtualBox only, and Hypervisor in settings.psd1 is ''VMware''. Set Hypervisor to ''Auto''. Nothing was started.' }
        ) {
            Get-PvmDecisionMessage -Kind $Kind -Context $script:context -Snapshot ([pscustomobject]@{}) -Use 'VirtualBox' | Should -BeExactly $Text
        }

        It 'and Linux is asked neither for a registry nor for signatures nor for Memory Integrity' {
            $null = & $script:decide
            $env:PVM_TEST = '0'
            # Linux has no such command, so it must not be called there.
            if (Get-Command -Name Get-CimInstance -ErrorAction SilentlyContinue) { Mock -ModuleName PortableVM Get-CimInstance { throw 'Linux has no CIM.' } }
            try { Invoke-PvmGetDeviceGuard | Should -BeNullOrEmpty } finally { $env:PVM_TEST = '1' }
        }
    }
}

Describe 'Processes on Linux' {
    BeforeEach {
        Set-TestLinux
        # The processes' names by their numbers, and what /proc says of each.
        $script:self = "Name:`tpwsh`nState:`tR (running)`nUid:`t1000`t1000`t1000`t1000`n"
        $script:status = @{}
        Mock -ModuleName PortableVM Invoke-PvmReadSystemFile {
            if ($Path -ceq '/proc/self/status') { if ($null -eq $script:self) { throw [IO.IOException]::new('no') }; return $script:self }
            $text = $script:status[[int]($Path -replace '\D', '')]
            if ($text -is [Exception]) { throw $text }
            $text
        }
        Mock -ModuleName PortableVM Get-Process { @($script:status.Keys | ForEach-Object { [pscustomobject]@{ Id = $_; ProcessName = 'VBoxSVC'; CommandLine = '/usr/lib/virtualbox/VBoxSVC --auto-shutdown'; SessionId = 4000 + $_ } }) }
        $env:PVM_TEST = '0'
    }
    AfterEach { $env:PVM_TEST = '1' }

    It 'count the user''s own, in any session: <Case>' -ForEach @(
        @{ Case = 'none'; Status = @{}; Runs = $false }
        @{ Case = 'own'; Status = @{ 7 = "State:`tS (sleeping)`nUid:`t1000`t1000`t1000`t1000`n" }; Runs = $true }
        @{ Case = 'own, setuid'; Status = @{ 7 = "State:`tS (sleeping)`nUid:`t1000`t0`t0`t0`n" }; Runs = $true }
        @{ Case = 'another user''s'; Status = @{ 7 = "State:`tS (sleeping)`nUid:`t1001`t1001`t1001`t1001`n" }; Runs = $false }
        @{ Case = 'root''s'; Status = @{ 7 = "State:`tS (sleeping)`nUid:`t0`t0`t0`t0`n" }; Runs = $false }
        @{ Case = 'another user''s and own'; Status = @{ 7 = "State:`tS (sleeping)`nUid:`t1001`t1001`t1001`t1001`n"; 8 = "State:`tS (sleeping)`nUid:`t1000`t1000`t1000`t1000`n" }; Runs = $true }
        @{ Case = 'own, dead'; Status = @{ 7 = "State:`tZ (zombie)`nUid:`t1000`t1000`t1000`t1000`n" }; Runs = $false }
        @{ Case = 'own, whose first thread ended while others run'; Status = @{ 7 = "State:`tZ (zombie)`nUid:`t1000`t1000`t1000`t1000`nThreads:`t21`n" }; Runs = $true }
        @{ Case = 'own, dead with its one thread'; Status = @{ 7 = "State:`tZ (zombie)`nUid:`t1000`t1000`t1000`t1000`nThreads:`t1`n" }; Runs = $false }
        @{ Case = 'own, being removed, without a thread'; Status = @{ 7 = "State:`tX (dead)`nUid:`t1000`t1000`t1000`t1000`nThreads:`t0`n" }; Runs = $false }
        @{ Case = 'own, with ten threads, dead leader'; Status = @{ 7 = "State:`tZ (zombie)`nUid:`t1000`t1000`t1000`t1000`nThreads:`t10`n" }; Runs = $true }
        @{ Case = 'own, being removed'; Status = @{ 7 = "State:`tX (dead)`nUid:`t1000`t1000`t1000`t1000`n" }; Runs = $false }
        @{ Case = 'own, stopped'; Status = @{ 7 = "State:`tT (stopped)`nUid:`t1000`t1000`t1000`t1000`n" }; Runs = $true }
        @{ Case = 'gone meanwhile'; Status = @{ 7 = [IO.DirectoryNotFoundException]::new('gone') }; Runs = $false }
        @{ Case = 'its file gone meanwhile'; Status = @{ 7 = [IO.FileNotFoundException]::new('gone') }; Runs = $false }
        @{ Case = 'unreadable'; Status = @{ 7 = [UnauthorizedAccessException]::new('denied') }; Runs = $true }
        @{ Case = 'without a user'; Status = @{ 7 = "State:`tS (sleeping)`n" }; Runs = $true }
        @{ Case = 'empty'; Status = @{ 7 = '' }; Runs = $true }
    ) {
        $script:status = $Status
        Invoke-PvmTestProcess -Name 'VBoxSVC' | Should -Be $Runs
        Should -Invoke -CommandName Get-Process -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { ($Name -join ',') -ceq 'VBoxSVC' }
    }

    It 'hold a VM started by its name, which the launcher cannot tell from another one: <CommandLine>' -ForEach @(
        @{ CommandLine = '/usr/lib/virtualbox/VBoxHeadless --startvm Test'; May = $true }
        @{ CommandLine = '/usr/lib/virtualbox/VirtualBoxVM --comment Test --startvm 5ca1ab1e-0000-4000-8000-000000000001'; May = $true }
        @{ CommandLine = '/usr/lib/virtualbox/VirtualBoxVM --comment Test --startvm 5ca1ab1e-0000-4000-8000-000000000002'; May = $false }
        @{ CommandLine = ''; May = $true }
    ) {
        Test-PvmVirtualBoxVmProcess -Process ([pscustomobject]@{ CommandLine = $CommandLine }) -VmUuid '5ca1ab1e-0000-4000-8000-000000000001' | Should -Be $May
    }

    It 'of VirtualBox are asked for with the one that only Linux has' {
        Mock -ModuleName PortableVM Invoke-PvmGetProcess {}
        Mock -ModuleName PortableVM Invoke-PvmTestProcess { $false }
        $null = Test-PvmRunningInVirtualBox -VmUuid '5ca1ab1e-0000-4000-8000-000000000001'
        Should -Invoke -CommandName Invoke-PvmGetProcess -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { ($Name -join ',') -ceq 'VirtualBoxVM,VBoxHeadless,VBoxSDL' }
        $null = Test-PvmVirtualBoxOpen
        Should -Invoke -CommandName Invoke-PvmGetProcess -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { ($Name -join ',') -ceq 'VirtualBox,VirtualBoxVM,VBoxHeadless,VBoxSDL' }
    }

    It 'count every one when the launcher''s own user cannot be read: <Self>' -ForEach @(@{ Self = $null }, @{ Self = '' }, @{ Self = "Uid:`tx`n" }) {
        $script:self = $Self
        $script:status = @{ 7 = "State:`tS (sleeping)`nUid:`t1001`t1001`t1001`t1001`n" }
        Invoke-PvmTestProcess -Name 'VBoxSVC' | Should -BeTrue
    }

    It 'leave dead ones out of the running VMs, and keep every other user''s' {
        $script:status = @{
            7 = "State:`tZ (zombie)`nUid:`t1000`t1000`t1000`t1000`n"; 8 = "State:`tS (sleeping)`nUid:`t1001`t1001`t1001`t1001`n"; 9 = [UnauthorizedAccessException]::new('denied'); 10 = [IO.DirectoryNotFoundException]::new('gone')
        }
        @(Invoke-PvmGetProcess -Name 'VirtualBoxVM').Count | Should -Be 2
    }

    It 'are waited for while the user''s own service runs in a session of its own' {
        $script:status = @{ 7 = "State:`tS (sleeping)`nUid:`t1000`t1000`t1000`t1000`n" }
        $script:sleeps = 0
        Mock -ModuleName PortableVM Invoke-PvmSleep { $script:sleeps++; if ($script:sleeps -eq 3) { $script:status = @{} } }
        Wait-PvmProcessExit -Name 'VBoxSVC' -TimeoutSeconds 30
        $script:sleeps | Should -Be 3
    }
}

Describe 'Processes on Windows' {
    BeforeEach {
        Mock -ModuleName PortableVM Test-PvmWindowsHost { $true }
        Mock -ModuleName PortableVM Test-PvmLinuxHost { $false }
        Mock -ModuleName PortableVM Get-Process { [pscustomobject]@{ Id = $PID; SessionId = 3 } } -ParameterFilter { $null -ne $Id }
        Mock -ModuleName PortableVM Get-Process { @($script:sessions | ForEach-Object { [pscustomobject]@{ Id = 7; SessionId = $_ } }) }
        $env:PVM_TEST = '0'
    }
    AfterEach { $env:PVM_TEST = '1' }

    It 'of VirtualBox are asked for by the same names as before, and a VM without its UUID is another one' {
        Mock -ModuleName PortableVM Invoke-PvmGetProcess {}
        $null = Test-PvmRunningInVirtualBox -VmUuid '5ca1ab1e-0000-4000-8000-000000000001'
        Should -Invoke -CommandName Invoke-PvmGetProcess -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { ($Name -join ',') -ceq 'VirtualBoxVM,VBoxHeadless' }
        Test-PvmVirtualBoxVmProcess -Process ([pscustomobject]@{ CommandLine = 'VBoxHeadless --startvm Test' }) -VmUuid '5ca1ab1e-0000-4000-8000-000000000001' | Should -BeFalse
    }

    It 'still count those of the launcher''s own session: <Sessions>' -ForEach @(
        @{ Sessions = @(); Runs = $false }, @{ Sessions = @(3); Runs = $true }, @{ Sessions = @(4); Runs = $false }, @{ Sessions = @(4, 3); Runs = $true }
    ) {
        $script:sessions = $Sessions
        Invoke-PvmTestProcess -Name 'VBoxSVC' | Should -Be $Runs
    }
}

Describe 'A Linux PC''s size' {
    It 'is read from the processors and the memory: <Case>' -ForEach @(
        @{ Case = 'one processor'; Cpu = { Get-TestCpuInfo }; Cores = 4; Threads = 8 }
        @{ Case = 'two processors'; Cpu = { Get-TestCpuInfo -Sockets 2 }; Cores = 8; Threads = 16 }
        @{ Case = 'no second thread'; Cpu = { Get-TestCpuInfo -Cores 6 -Threads 6 }; Cores = 6; Threads = 6 }
        @{ Case = 'one thread'; Cpu = { Get-TestCpuInfo -Cores 1 -Threads 1 }; Cores = 1; Threads = 1 }
        @{ Case = 'CRLF'; Cpu = { (Get-TestCpuInfo).Replace("`n", "`r`n") }; Cores = 4; Threads = 8 }
        @{ Case = 'no blank line at the end'; Cpu = { (Get-TestCpuInfo).TrimEnd() }; Cores = 4; Threads = 8 }
    ) {
        $size = ConvertFrom-PvmProcSize -MemInfo (Get-TestMemInfo) -CpuInfo (& $Cpu)
        $size.Cores | Should -Be $Cores
        $size.Threads | Should -Be $Threads
        $size.MemoryMB | Should -Be 11776
        $size.FreeMB | Should -Be 8789
    }

    It 'cannot be read from <Case>' -ForEach @(
        @{ Case = 'no processors'; Cpu = { '' }; Mem = { Get-TestMemInfo } }
        @{ Case = 'no core ids'; Cpu = { Get-TestCpuInfo -Without 'core id' }; Mem = { Get-TestMemInfo } }
        @{ Case = 'no physical ids'; Cpu = { Get-TestCpuInfo -Without 'physical id' }; Mem = { Get-TestMemInfo } }
        @{ Case = 'a processor without its ids'; Cpu = { (Get-TestCpuInfo) + "processor`t: 8`nmodel name`t: x`n" }; Mem = { Get-TestMemInfo } }
        @{ Case = 'an ARM PC'; Cpu = { "processor`t: 0`nBogoMIPS`t: 50.00`nCPU implementer`t: 0x41`n`nprocessor`t: 1`nBogoMIPS`t: 50.00`n" }; Mem = { Get-TestMemInfo } }
        @{ Case = 'no memory'; Cpu = { Get-TestCpuInfo }; Mem = { '' } }
        @{ Case = 'no MemTotal'; Cpu = { Get-TestCpuInfo }; Mem = { (Get-TestMemInfo) -replace '(?m)^MemTotal.*\n', '' } }
        @{ Case = 'another unit'; Cpu = { Get-TestCpuInfo }; Mem = { Get-TestMemInfo -Unit ' MB' } }
        @{ Case = 'no unit'; Cpu = { Get-TestCpuInfo }; Mem = { Get-TestMemInfo -Unit '' } }
        @{ Case = 'no number'; Cpu = { Get-TestCpuInfo }; Mem = { Get-TestMemInfo -Total 'x' } }
        @{ Case = 'a number beyond all'; Cpu = { Get-TestCpuInfo }; Mem = { Get-TestMemInfo -Total '99999999999999999999' } }
        @{ Case = 'zero'; Cpu = { Get-TestCpuInfo }; Mem = { Get-TestMemInfo -Total '0' } }
        @{ Case = 'two MemTotal lines'; Cpu = { Get-TestCpuInfo }; Mem = { (Get-TestMemInfo) + "MemTotal: 5 kB`n" } }
    ) {
        ConvertFrom-PvmProcSize -MemInfo (& $Mem) -CpuInfo (& $Cpu) | Should -BeNullOrEmpty
    }

    It 'is there without the free memory, which only adds a note' {
        $size = ConvertFrom-PvmProcSize -MemInfo ((Get-TestMemInfo) -replace '(?m)^MemAvailable.*\n', '') -CpuInfo (Get-TestCpuInfo)
        $size.MemoryMB | Should -Be 11776
        $size.FreeMB | Should -BeNullOrEmpty
    }

    It 'gives the VM what the rule gives: <Kb> kB' -ForEach @(
        @{ Kb = '12058624'; MB = 5632 }, @{ Kb = '12582912'; MB = 6144 }, @{ Kb = '8126464'; MB = 4096 }, @{ Kb = '33554432'; MB = 16384 }
    ) {
        $pc = ConvertFrom-PvmProcSize -MemInfo (Get-TestMemInfo -Total $Kb) -CpuInfo (Get-TestCpuInfo)
        (Get-PvmVmSize -Cores $pc.Cores -Threads $pc.Threads -MemoryMB $pc.MemoryMB).MemoryMB | Should -Be $MB
    }

    It 'is what the adapter reads on Linux, and nothing when a file cannot be read' {
        Set-TestLinux
        $env:PVM_TEST = '0'
        try {
            Mock -ModuleName PortableVM Invoke-PvmReadSystemFile { if ($Path -ceq '/proc/meminfo') { Get-TestMemInfo } elseif ($Path -ceq '/proc/cpuinfo') { Get-TestCpuInfo } else { throw $Path } }
            (Invoke-PvmGetHostSize).MemoryMB | Should -Be 11776
            Mock -ModuleName PortableVM Invoke-PvmReadSystemFile { throw [IO.IOException]::new('no') } -ParameterFilter { $Path -ceq '/proc/cpuinfo' }
            { Invoke-PvmGetHostSize } | Should -Throw
        } finally { $env:PVM_TEST = '1' }
    }
}

Describe 'A PC that is too small, on Linux' {
    BeforeEach {
        Set-TestLinux
        $script:pc = [pscustomobject]@{ Cores = 4; Threads = 8; MemoryMB = 11776; FreeMB = 9000 }
        Mock -ModuleName PortableVM Invoke-PvmGetHostSize { $script:pc }
        $script:context = [pscustomobject]@{ Names = $script:names; Settings = @{ VmSizing = 'Auto' } }
        # Return the .vbox with the memory $Tag.
        function Get-TestVbox { param([string]$Tag) [Text.Encoding]::UTF8.GetBytes("<VirtualBox><Machine><Hardware><CPU count=`"2`"/>$Tag</Hardware></Machine></VirtualBox>") }
    }

    It 'stops a VM of <VM> MB on a PC of <PC> MB: <Stops>' -ForEach @(
        @{ PC = 11776; VM = 5632; Stops = $false }
        @{ PC = 7680; VM = 4096; Stops = $false }
        @{ PC = 6144; VM = 4096; Stops = $false }
        @{ PC = 6143; VM = 4096; Stops = $true }
        @{ PC = 5900; VM = 4096; Stops = $true }
        @{ PC = 4096; VM = 4096; Stops = $true }
        @{ PC = 2048; VM = 4096; Stops = $true }
        @{ PC = 11776; VM = 9728; Stops = $false }
        @{ PC = 11776; VM = 9729; Stops = $true }
        @{ PC = 11776; VM = 12288; Stops = $true }
        @{ PC = 11776; VM = 16384; Stops = $true }
    ) {
        $script:pc.MemoryMB = $PC
        $text = Get-PvmSmallPcStop -Context $script:context -Vbox (Get-TestVbox "<Memory RAMSize=`"$VM`"/>")
        if ($Stops) { $text | Should -BeExactly "This PC has too little memory for the VM: it would get $VM MB of $PC MB, and the PC must keep at least 2048 MB. Nothing was started." }
        else { $text | Should -BeNullOrEmpty }
    }

    It 'names the setting that keeps the size as it is: <Sizing>' -ForEach @(@{ Sizing = 'Off' }, @{ Sizing = 'Fixed' }) {
        $script:context.Settings['VmSizing'] = $Sizing
        Get-PvmSmallPcStop -Context $script:context -Vbox (Get-TestVbox '<Memory RAMSize="16384"/>') |
            Should -BeExactly "This PC has too little memory for the VM: it would get 16384 MB of 11776 MB, and the PC must keep at least 2048 MB. VmSizing in settings.psd1 is $Sizing; Auto fits the VM to the PC. Nothing was started."
    }

    It 'stops when the PC''s size cannot be read: <Case>' -ForEach @(
        @{ Case = 'nothing'; Set = { $script:pc = $null } }, @{ Case = 'an error'; Set = { Mock -ModuleName PortableVM Invoke-PvmGetHostSize { throw 'no' } } }
        @{ Case = 'no memory'; Set = { $script:pc.MemoryMB = 0 } }, @{ Case = 'no cores'; Set = { $script:pc.Cores = 0 } }
    ) {
        & $Set
        Get-PvmSmallPcStop -Context $script:context -Vbox (Get-TestVbox '<Memory RAMSize="4096"/>') |
            Should -BeExactly 'The launcher cannot read this PC''s processors and memory, so it cannot tell whether the VM fits this PC. Nothing was started.'
    }

    It 'stops when the VM''s memory cannot be read: <Tag>' -ForEach @(
        @{ Tag = '' }, @{ Tag = '<Memory/>' }, @{ Tag = '<Memory RAMSize=""/>' }, @{ Tag = '<Memory RAMSize="x"/>' }, @{ Tag = '<Memory RAMSize="-5"/>' }, @{ Tag = '<Memory RAMSize="0"/>' }
        @{ Tag = '<Memory RAMSize="99999999999999999999"/>' }, @{ Tag = '<Memory RAMSize="4096"/><Memory/>' }, @{ Tag = '<Memory RAMSize="4096" RAMSize="9000"/>' }, @{ Tag = '<!-- <Memory RAMSize="4096"/> -->' }
        @{ Tag = '<Memory RAMSize="4096"' }
    ) {
        Get-PvmSmallPcStop -Context $script:context -Vbox (Get-TestVbox $Tag) |
            Should -BeExactly 'The launcher cannot read from the .vbox how much memory the VM gets, so it cannot tell whether it fits this PC. Nothing was started.'
    }

    It 'stops when a setting gives the VM another size than its memory: <Case>' -ForEach @(
        @{ Case = 'in the .vbox'; Vbox = $true; Name = 'VBoxInternal/RamSize'; Stops = $true }
        @{ Case = 'in VirtualBox.xml'; Vbox = $false; Name = 'VBoxInternal/RamSize'; Stops = $true }
        @{ Case = 'with more slashes'; Vbox = $false; Name = 'VBoxInternal//RamSize'; Stops = $true }
        @{ Case = 'of a device'; Vbox = $true; Name = 'VBoxInternal/Devices/pcbios/0/Config/RamSize'; Stops = $false }
        @{ Case = 'another one'; Vbox = $false; Name = 'VBoxInternal/CPUM/x'; Stops = $false }
    ) {
        $item = "<ExtraData><ExtraDataItem name=`"$Name`" value=`"17179869184`"/></ExtraData>"
        $registry = [Text.Encoding]::UTF8.GetBytes("<VirtualBox><Global>$(if (-not $Vbox) { $item })</Global></VirtualBox>")
        $text = Get-PvmSmallPcStop -Context $script:context -Vbox (Get-TestVbox "<Memory RAMSize=`"4096`"/>$(if ($Vbox) { $item })") -Registry $registry
        if ($Stops) { $text | Should -BeExactly 'The setting VBoxInternal/RamSize in VirtualBox''s files gives the VM another size than the .vbox says, so the launcher cannot tell whether it fits this PC. Remove that setting, then start the VM again. Nothing was started.' }
        else { $text | Should -BeNullOrEmpty }
    }

    It 'stops when VirtualBox.xml cannot be read, names it, and needs none' {
        Get-PvmSmallPcStop -Context $script:context -Vbox (Get-TestVbox '<Memory RAMSize="4096"/>') -Registry ([Text.Encoding]::UTF8.GetBytes('<VirtualBox>')) |
            Should -BeExactly 'The launcher cannot read VirtualBox''s VM list for Linux (VirtualBox.xml), so it cannot tell whether a setting in it gives the VM another size than the .vbox says. Nothing was started.'
        Get-PvmSmallPcStop -Context $script:context -Vbox (Get-TestVbox '<Memory RAMSize="4096"/>') | Should -BeNullOrEmpty
    }

    It 'names the .vbox when that is what cannot be read, also beside a VirtualBox.xml that can' {
        Get-PvmSmallPcStop -Context $script:context -Vbox ([Text.Encoding]::UTF8.GetBytes('<VirtualBox>')) -Registry ([Text.Encoding]::UTF8.GetBytes('<VirtualBox/>')) |
            Should -BeLike 'The launcher cannot read from the .vbox how much memory the VM gets*'
    }

    It 'reads the VM''s memory as VirtualBox does: <Tag>' -ForEach @(
        @{ Tag = '<Memory RAMSize=''16384''/>' }, @{ Tag = '<Memory  RAMSize = "16384" />' }, @{ Tag = '<Memory PageFusion="false" RAMSize="16384"></Memory>' }, @{ Tag = '<Memory RAMSize="&#49;6384"/>' }
        # The largest one counts, also that of a snapshot.
        @{ Tag = '<Memory RAMSize="4096"/><Memory RAMSize="16384"/>' }, @{ Tag = '<!-- <Memory RAMSize="1"/> --><Memory RAMSize="16384"/>' }
    ) {
        Get-PvmSmallPcStop -Context $script:context -Vbox (Get-TestVbox $Tag) | Should -BeLike 'This PC has too little memory for the VM: it would get 16384 MB of 11776 MB*'
    }

    It 'stops on Windows only at numbers that it reads: <Case>' -ForEach @(
        @{ Case = 'too large'; Tag = '<Memory RAMSize="16384"/>'; Error = $false; Stops = $true }
        @{ Case = 'fits'; Tag = '<Memory RAMSize="4096"/>'; Error = $false; Stops = $false }
        @{ Case = 'no memory'; Tag = ''; Error = $false; Stops = $false }
        @{ Case = 'a setting that changes it'; Tag = '<Memory RAMSize="16384"/><ExtraData><ExtraDataItem name="VBoxInternal/RamSize" value="1"/></ExtraData>'; Error = $false; Stops = $false }
        @{ Case = 'no size of the PC'; Tag = '<Memory RAMSize="16384"/>'; Error = $true; Stops = $false }
    ) {
        Mock -ModuleName PortableVM Test-PvmLinuxHost { $false }
        if ($Error) { Mock -ModuleName PortableVM Invoke-PvmGetHostSize { throw 'no' } }
        $text = Get-PvmSmallPcStop -Context $script:context -Vbox (Get-TestVbox $Tag)
        if ($Stops) { $text | Should -BeLike 'This PC has too little memory for the VM: it would get 16384 MB of 11776 MB*' } else { $text | Should -BeNullOrEmpty }
    }

    It 'takes no memory from VirtualBox.xml for a .vbox that is gone or empty' {
        $registry = [Text.Encoding]::UTF8.GetBytes('<VirtualBox><Memory RAMSize="5"/></VirtualBox>')
        foreach ($vbox in $null, [byte[]]@()) {
            Get-PvmSmallPcStop -Context $script:context -Vbox $vbox -Registry $registry | Should -BeLike 'The launcher cannot read from the .vbox how much memory the VM gets*'
        }
    }
}

Describe 'A VirtualBox start on Linux' {
    BeforeEach {
        Set-TestLinux
        $script:folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path (Join-Path $script:folder 'VirtualBox') -Force
        $script:vbox = Join-Path $script:folder 'VirtualBox/a.vbox'
        [IO.File]::WriteAllText($script:vbox, '<VirtualBox><Machine><Hardware><CPU count="2"/><Memory RAMSize="4096"/></Hardware></Machine></VirtualBox>')
        $script:log = Join-Path $script:folder 'l.log'
        $script:uuid = '5ca1ab1e-0000-4000-8000-000000000001'
        $script:pc = [pscustomobject]@{ Cores = 4; Threads = 8; MemoryMB = 11776; FreeMB = 9000 }
        $script:driver = $true
        $script:order = @()
        Mock -ModuleName PortableVM Write-Host {}
        Mock -ModuleName PortableVM Invoke-PvmGetHostSize { $script:pc }
        Mock -ModuleName PortableVM Invoke-PvmSetEnvironment {}
        Mock -ModuleName PortableVM Invoke-PvmTestFile { $script:driver }
        Mock -ModuleName PortableVM Get-PvmVirtualBoxStorageProblem {}
        Mock -ModuleName PortableVM Get-PvmStartLayout { @{} }
        Mock -ModuleName PortableVM Invoke-PvmGetProcess {}
        Mock -ModuleName PortableVM Invoke-PvmTestProcess { $false }
        Mock -ModuleName PortableVM Assert-PvmStickUnchanged {}
        Mock -ModuleName PortableVM Get-PvmDriveLetterChange {}
        Mock -ModuleName PortableVM Get-PvmDescriptorChange { [pscustomobject]@{ Path = $Path } }
        Mock -ModuleName PortableVM Save-PvmFileChange { $script:order += 'write' }
        Mock -ModuleName PortableVM Watch-PvmVm { $script:order += 'watch' }
        # The record of VirtualBox's version is written before the writes (VirtualBoxFiles.Tests.ps1).
        Mock -ModuleName PortableVM Sync-PvmFolder {}
        Mock -ModuleName PortableVM Invoke-PvmDisarmAfterStop { $script:order += 'disarm'; $true }
        # This user may open the stick's disk (LinuxStart.Tests.ps1 tests the password step).
        Mock -ModuleName PortableVM Invoke-PvmTestDeviceAccess { $true }
        $script:started = @{ ExitCode = 0; Output = 'ok' }
        Mock -ModuleName PortableVM Invoke-PvmNative {
            $script:program = $FilePath
            switch ($ArgumentList[0]) {
                'list' { [pscustomobject]@{ ExitCode = 0; Output = "`"Test VM`" {$script:uuid}" } }
                'showvminfo' { [pscustomobject]@{ ExitCode = 0; Output = "VMState=`"poweroff`"" } }
                'startvm' { $script:order += 'start'; [pscustomobject]$script:started }
                '--version' { [pscustomobject]@{ ExitCode = 0; Output = '7.2.20_Debianr175154' } }
                'registervm' { [pscustomobject]@{ ExitCode = 0; Output = '' } }
            }
        }
        # Linux keeps its own VM list, in a VirtualBox home beside Windows' (VirtualBoxFiles.Tests.ps1).
        $script:linuxList = Join-Path $script:folder 'VirtualBox-linux/VirtualBox.xml'
        $script:context = [pscustomobject]@{
            Root = $script:folder; Backups = (Join-Path $script:folder 'b'); LogPath = $script:log; Names = $script:names; DryRun = $false; WouldStop = ''; StickDisk = [pscustomobject]@{ Number = 'sdq' }
            Settings = @{ VmSizing = 'Off'; VirtualBoxVbox = 'VirtualBox\a.vbox'; VirtualBoxHome = 'VirtualBox' }; Location = [pscustomobject]@{ Path = $script:folder; Letter = 'Z' }
            VmFiles = [pscustomobject]@{ VirtualBoxVmUuid = $script:uuid; VirtualBoxProblem = ''; VirtualBoxDisk = (Join-Path $script:folder 'VirtualBox/d.vmdk') }
            VirtualBoxState = [pscustomobject]@{ State = 'NotSaved' }; Step = ''; Clock = [Diagnostics.Stopwatch]::StartNew(); Times = [ordered]@{}
        }
        $script:run = { Invoke-PvmVirtualBox -Context $script:context -VirtualBoxDir $script:dir -Drive '/dev/sdq' -Decision ([pscustomobject]@{ Stops = @() }) -Snapshot ([pscustomobject]@{ VirtualBoxSigned = $true }) }
    }

    It 'runs the program of Linux, writes, starts and watches' {
        & $script:run | Should -BeExactly 'Started'
        $script:program | Should -BeExactly '/usr/lib/virtualbox/VBoxManage'
        $script:order | Should -BeExactly @('write', 'start', 'watch')
    }

    It 'asks for the password after every check and before the record and any write, and stops before them when it is not given or not accepted: exit <Exit>' -ForEach @(
        @{ Exit = 0; Output = ''; Expect = '' }
        @{ Exit = 126; Output = ''; Expect = 'The administrator password was not given, so the VM cannot use the stick. Nothing was started.' }
        @{ Exit = 127; Output = 'Error executing command as another user: Not authorized'; Expect = 'The administrator password was not accepted, so the VM cannot use the stick. Nothing was started.' }
    ) {
        $script:access = $false
        $script:pkexecExit = $Exit
        $script:pkexecOutput = $Output
        Mock -ModuleName PortableVM Invoke-PvmTestDeviceAccess { $script:access }
        Mock -ModuleName PortableVM Invoke-PvmFindProgram { "/usr/bin/$Name" }
        Mock -ModuleName PortableVM Get-PvmEffectiveUserId { '1000' }
        Mock -ModuleName PortableVM Invoke-PvmNative {
            $script:order += 'password'
            $script:access = $script:pkexecExit -eq 0
            [pscustomobject]@{ ExitCode = $script:pkexecExit; Output = $script:pkexecOutput }
        } -ParameterFilter { $FilePath -ceq '/usr/bin/pkexec' }
        $record = [IO.Path]::Combine($script:folder, 'LauncherData', 'state', 'virtualbox.txt')
        Mock -ModuleName PortableVM Write-PvmVirtualBoxRecord { $script:order += 'record' }
        Mock -ModuleName PortableVM Assert-PvmStickUnchanged { $script:order += 'check' }
        if ($Exit -eq 0) {
            & $script:run | Should -BeExactly 'Started'
            $script:order | Should -BeExactly @('check', 'password', 'check', 'record', 'write', 'start', 'watch')
        } else {
            Get-TestStop $script:run | Should -BeExactly $Expect
            $script:order | Should -BeExactly @('check', 'password')
            $record | Should -Not -Exist
        }
    }

    It 'reads the stick once more after the password, and stops before the record and any write when it changed: <Name>' -ForEach @(
        @{ Name = 'access given with the password'; Asked = $true }
        @{ Name = 'access there already'; Asked = $false }
    ) {
        $script:access = -not $Asked
        $script:checks = 0
        Mock -ModuleName PortableVM Invoke-PvmTestDeviceAccess { $script:access }
        Mock -ModuleName PortableVM Invoke-PvmFindProgram { "/usr/bin/$Name" }
        Mock -ModuleName PortableVM Get-PvmEffectiveUserId { '1000' }
        Mock -ModuleName PortableVM Invoke-PvmNative {
            $script:order += 'password'
            $script:access = $true
            [pscustomobject]@{ ExitCode = 0; Output = '' }
        } -ParameterFilter { $FilePath -ceq '/usr/bin/pkexec' }
        Mock -ModuleName PortableVM Write-PvmVirtualBoxRecord { $script:order += 'record' }
        # The check before the password passes; the one after it finds another plug-in.
        Mock -ModuleName PortableVM Assert-PvmStickUnchanged {
            $script:order += 'check'
            $script:checks++
            if ($script:checks -gt 1) { throw (Get-PvmStopException -Message "The stick changed while the launcher checked it, so no disk file was pointed at it. It was pulled out or plugged in again meanwhile.`n`nNothing was started.") }
        }
        $stop = Get-TestStop $script:run
        $plain = "The stick changed while the launcher checked it, so no disk file was pointed at it. It was pulled out or plugged in again meanwhile.`n`nNothing was started."
        if ($Asked) {
            $stop | Should -BeExactly ("The stick changed while the launcher checked it, so no disk file was pointed at it. It was pulled out or plugged in again meanwhile.`n`n" +
                'The administrator password gave your user access to /dev/sdq, which may be another disk now, until that disk is unplugged or the PC restarts. Nothing was started.')
            $script:order | Should -BeExactly @('check', 'password', 'check')
        } else {
            $stop | Should -BeExactly $plain
            $script:order | Should -BeExactly @('check', 'check')
        }
    }

    It 'asks no password in a dry run, and says that a start would' {
        Mock -ModuleName PortableVM Invoke-PvmTestDeviceAccess { $false }
        Mock -ModuleName PortableVM Invoke-PvmNative { throw 'not in a dry run' } -ParameterFilter { $FilePath -ceq '/usr/bin/pkexec' }
        $script:context.DryRun = $true
        & $script:run | Should -BeExactly 'DryRun'
        [IO.File]::ReadAllText($script:log) | Should -Match 'DRY RUN - would ask for the administrator password, for access to the stick''s disk'
    }

    It 'stops by a setting in Linux''s VirtualBox.xml as the start would leave it' {
        $null = New-Item -ItemType Directory -Path (Split-Path $script:linuxList) -Force
        [IO.File]::WriteAllText($script:linuxList, '<VirtualBox><Global><ExtraData><ExtraDataItem name="VBoxInternal/RamSize" value="17179869184"/></ExtraData></Global></VirtualBox>')
        Get-TestStop $script:run | Should -BeLike 'The setting VBoxInternal/RamSize in VirtualBox''s files*'
        $script:order | Should -BeNullOrEmpty
        # The change of that file counts, when there is one.
        Mock -ModuleName PortableVM Add-PvmStickPathChange { [pscustomobject]@{ Path = $Path; New = [Text.Encoding]::UTF8.GetBytes('<VirtualBox/>') } } -ParameterFilter { $Path -like '*VirtualBox.xml' }
        & $script:run | Should -BeExactly 'Started'
    }

    It 'stops before any write without VirtualBox''s driver' {
        $script:driver = $false
        Get-TestStop $script:run | Should -BeExactly ('VirtualBox''s kernel driver is not loaded on this PC, as can happen after a system update. Restart the PC; if that does not help, ' +
            'install VirtualBox''s kernel modules again with this PC''s package manager, then start the VM again. Nothing was started.')
        $script:order | Should -BeNullOrEmpty
        Should -Invoke -CommandName Invoke-PvmTestFile -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $Path -ceq '/dev/vboxdrv' }
    }

    It 'stops before any write on a PC that is too small' {
        $script:pc.MemoryMB = 5000
        Get-TestStop $script:run | Should -BeLike 'This PC has too little memory for the VM: it would get 4096 MB of 5000 MB*Nothing was started.'
        $script:order | Should -BeNullOrEmpty
    }

    It 'stops by the size that the start would write, not the one the file has: <Sizing>' -ForEach @(
        @{ Sizing = 'Auto'; File = 16384; Fixed = 0; Stops = $false }, @{ Sizing = 'Off'; File = 16384; Fixed = 0; Stops = $true }
        @{ Sizing = 'Fixed'; File = 4096; Fixed = 10; Stops = $true }, @{ Sizing = 'Fixed'; File = 16384; Fixed = 4; Stops = $false }
    ) {
        [IO.File]::WriteAllText($script:vbox, "<VirtualBox><Machine><Hardware><CPU count=`"2`"/><Memory RAMSize=`"$File`"/><BIOS><IOAPIC enabled=`"true`"/></BIOS></Hardware></Machine></VirtualBox>")
        $script:context.Settings['VmSizing'] = $Sizing
        $script:context.Settings['VmCpus'] = 2
        $script:context.Settings['VmMemoryGB'] = $Fixed
        $script:context.Settings['VmMaxCpus'] = 8
        $script:context.Settings['VmMaxMemoryGB'] = 16
        if ($Stops) { Get-TestStop $script:run | Should -BeLike 'This PC has too little memory*' } else { & $script:run | Should -BeExactly 'Started' }
    }

    It 'stops when the shared file keeps its Windows size because it holds snapshots' {
        [IO.File]::WriteAllText($script:vbox, '<VirtualBox><Machine><Snapshot/><Hardware><CPU count="2"/><Memory RAMSize="16384"/></Hardware></Machine></VirtualBox>')
        $script:context.Settings = @{ VmSizing = 'Auto'; VmMaxCpus = 8; VmMaxMemoryGB = 16; VirtualBoxVbox = 'VirtualBox\a.vbox'; VirtualBoxHome = 'VirtualBox' }
        Get-TestStop $script:run | Should -BeLike 'This PC has too little memory for the VM: it would get 16384 MB*'
    }

    It 'stops a saved state that is too large before it asks, and names it: <Case>' -ForEach @(
        @{ Case = 'too large'; File = 12288; Expect = 'This PC has too little memory for the VM: it would get 12288 MB of 11776 MB, and the PC must keep at least 2048 MB. The VM has a saved state, which needs the memory it was saved with; resume it on a PC with more memory. Nothing was started.' }
        @{ Case = 'cannot be read'; File = 0; Expect = 'The launcher cannot read from the .vbox how much memory the VM gets, so it cannot tell whether it fits this PC. Nothing was started.' }
    ) {
        $script:context.VirtualBoxState.State = 'Saved'
        $script:context.Settings['SavedStatePolicy'] = 'Ask'
        [IO.File]::WriteAllText($script:vbox, "<VirtualBox><Machine><Hardware><CPU count=`"2`"/><Memory RAMSize=`"$File`"/></Hardware></Machine></VirtualBox>")
        $script:asked = $false
        Mock -ModuleName PortableVM Confirm-PvmResume { $script:asked = $true }
        Get-TestStop $script:run | Should -BeExactly $Expect
        $script:asked | Should -BeFalse
        $script:order | Should -BeNullOrEmpty
    }

    It 'needs nothing in VirtualBox.xml, but stops when it cannot be read: <State>' -ForEach @(@{ State = 'Saved' }, @{ State = 'NotSaved' }) {
        $script:context.VirtualBoxState.State = $State
        $script:context.Settings['SavedStatePolicy'] = 'Ask'
        Mock -ModuleName PortableVM Confirm-PvmResume {}
        $xml = $script:linuxList
        $null = New-Item -ItemType Directory -Path (Split-Path $xml) -Force
        [IO.File]::WriteAllText($xml, '')
        & $script:run | Should -BeExactly 'Started'
        $script:order = @()
        [IO.File]::WriteAllText($xml, '<VirtualBox/>')
        # Another program holds it for the first look only.
        $script:hold = [IO.File]::Open($xml, 'Open', 'ReadWrite', 'None')
        Mock -ModuleName PortableVM Confirm-PvmResume { $script:hold.Dispose() }
        try { { & $script:run } | Should -Throw } finally { $script:hold.Dispose() }
        $script:order | Should -BeNullOrEmpty
    }

    It 'asks for a saved state that fits, and checks it once' {
        $script:context.VirtualBoxState.State = 'Saved'
        $script:context.Settings['SavedStatePolicy'] = 'Ask'
        $script:asked = $false
        Mock -ModuleName PortableVM Confirm-PvmResume { $script:asked = $true }
        & $script:run | Should -BeExactly 'Started'
        $script:asked | Should -BeTrue
        Should -Invoke -CommandName Invoke-PvmGetHostSize -ModuleName PortableVM -Times 1 -Exactly
    }

    It 'names why the size stays' {
        [IO.File]::WriteAllText($script:vbox, '<VirtualBox><Machine><Snapshot/><Hardware><CPU count="2"/><Memory RAMSize="16384"/></Hardware></Machine></VirtualBox>')
        $script:context.Settings = @{ VmSizing = 'Auto'; VmMaxCpus = 8; VmMaxMemoryGB = 16; VirtualBoxVbox = 'VirtualBox\a.vbox'; VirtualBoxHome = 'VirtualBox' }
        Get-TestStop $script:run | Should -BeExactly 'This PC has too little memory for the VM: it would get 16384 MB of 11776 MB, and the PC must keep at least 2048 MB. The launcher left the VM''s size as it is, because the .vbox holds snapshots, whose hardware the launcher leaves as it is. Nothing was started.'
    }

    It 'logs the stops of a dry run and carries on' {
        $script:context.DryRun = $true
        $script:driver = $false
        $script:pc.MemoryMB = 5000
        & $script:run | Should -BeExactly 'DryRun'
        $script:order | Should -Not -Contain 'start'
        Should -Invoke -CommandName Save-PvmFileChange -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $WhatIf }
        Should -Invoke -CommandName Save-PvmFileChange -ModuleName PortableVM -Times 0 -Exactly -ParameterFilter { -not $WhatIf }
        $text = [IO.File]::ReadAllText($script:log)
        $text | Should -Match 'kernel driver is not loaded'
        $text | Should -Match 'too little memory'
        $script:context.WouldStop | Should -BeLike '*kernel driver is not loaded*'
    }

    It 'logs the stop of a dry run with an empty .vbox, and ends as a dry run' {
        $script:context.DryRun = $true
        [IO.File]::WriteAllText($script:vbox, '')
        & $script:run | Should -BeExactly 'DryRun'
        $script:context.WouldStop | Should -Not -BeNullOrEmpty
        $script:order | Should -Not -Contain 'start'
    }

    It 'says of the background service that it is this user''s' {
        Mock -ModuleName PortableVM Invoke-PvmTestProcess { $true }
        Mock -ModuleName PortableVM Wait-PvmProcessExit {}
        Get-TestStop $script:run | Should -BeExactly ('VirtualBox''s background service (VBoxSVC) is still running for this user. Close every VirtualBox window, wait until it has ended, ' +
            'which can take a few minutes, then start the VM again.')
    }

    It 'adds what is in the way of the processor''s VM feature, and points the disk file away: <Output>' -ForEach @(
        @{ Output = 'VT-x is being used by another hypervisor (VERR_VMX_IN_VMX_ROOT_MODE).'; Hint = $true }
        @{ Output = 'AMD-V is being used by another hypervisor (VERR_SVM_IN_USE).'; Hint = $true }
        @{ Output = 'VBoxManage: error: something else'; Hint = $false }
    ) {
        $script:started = @{ ExitCode = 1; Output = $Output }
        $text = Get-TestStop $script:run
        $text | Should -BeLike "VirtualBox could not start the VM:*$Output*"
        if ($Hint) { $text | Should -BeLike '*Another program on this PC uses the processor''s VM feature. Close other VM programs, then start the VM again.' }
        else { $text | Should -Not -BeLike '*Another program on this PC*' }
        $script:order | Should -BeExactly @('write', 'start', 'disarm')
    }

    It 'keeps devices and other users'' names out of the log, and shows them on the screen' {
        InModuleScope PortableVM { $script:PvmLogPlace = @() }
        $secret = 'Failed: /dev/disk/by-id/usb-Synthetic_Stick-0:0, "/dev/sdq" and (/dev/mapper/a-b); /media/bob/Stick/x /run/media/eve/S ' + $script:homes + '/example-mallory/y, /dev/PortableVM-disarmed.'
        Write-PvmLog -Path $script:log -Message $secret
        $text = [IO.File]::ReadAllText($script:log)
        $text | Should -Match ([regex]::Escape('Failed: <device>, "<device>" and (<device>); <mounts> <mounts> <home>, /dev/PortableVM-disarmed.'))
        $text | Should -Not -Match 'Synthetic|sdq|bob|eve|mallory'
        # What the launcher shows is not changed.
        $script:started = @{ ExitCode = 1; Output = $secret }
        Get-TestStop $script:run | Should -BeLike '*/dev/disk/by-id/usb-Synthetic_Stick-0:0*'
    }

    It 'keeps <Text> out of the log' -ForEach @(
        @{ Text = '/tmp/.vbox-bob-ipc/lock'; Shown = '<ipc>/lock' }
        @{ Text = "$script:homes/EXAMPLE/bob/x"; Shown = '<home>' }
        @{ Text = '/mnt/bob/x'; Shown = '<mounts>' }
        @{ Text = '/dev/PortableVM-disarmed-SER123'; Shown = '<device>' }
        @{ Text = '/dev/PortableVM-disarmed.SER123'; Shown = '<device>' }
        @{ Text = '/dev/PortableVM-disarmed/SER123'; Shown = '<device>' }
        @{ Text = '"/dev/PortableVM-disarmed"'; Shown = '"/dev/PortableVM-disarmed"' }
        @{ Text = 'a b'; Shown = 'a b' }
    ) {
        InModuleScope PortableVM { $script:PvmLogPlace = @() }
        Write-PvmLog -Path $script:log -Message "x $Text y"
        [IO.File]::ReadAllText($script:log) | Should -Match ([regex]::Escape("x $Shown y"))
    }

    It 'keeps the user''s own name <Name> out of the log in a path or quotes, and leaves the launcher''s words: <Text>' -ForEach @(
        @{ Name = 'example-bob'; Text = "a /x/example-bob/y '~example-bob' user=example-bob `"example-bob`" by:example-bob."; Shown = "a /x/<user>/y '~<user>' user=<user> `"<user>`" by:<user>." }
        @{ Name = 'example-bob'; Text = 'a example-bob b /x/example-bob2/y /x/aexample-bob'; Shown = 'a example-bob b /x/example-bob2/y /x/aexample-bob' }
        @{ Name = 'a.b+c'; Text = '/x/a.b+c/y /x/aXb+c/y'; Shown = '/x/<user>/y /x/aXb+c/y' }
        @{ Name = 'stick'; Text = 'stick.vmdk: pointed away from the stick'; Shown = 'stick.vmdk: pointed away from the stick' }
        @{ Name = 'run'; Text = '----- End (dry run): exit code 0 -----'; Shown = '----- End (dry run): exit code 0 -----' }
        @{ Name = 'code'; Text = '----- End: exit code 0 -----'; Shown = '----- End: exit code 0 -----' }
        @{ Name = 'dev'; Text = '"/dev/PortableVM-disarmed"'; Shown = '"/dev/PortableVM-disarmed"' }
        @{ Name = 'ab'; Text = '/x/ab/y'; Shown = '/x/ab/y' }
        @{ Name = ''; Text = '/x//y'; Shown = '/x//y' }
    ) {
        InModuleScope PortableVM { $script:PvmLogPlace = @() }
        $script:user = $Name
        Mock -ModuleName PortableVM Get-PvmUserName { $script:user }
        Write-PvmLog -Path $script:log -Message $Text
        [IO.File]::ReadAllText($script:log) | Should -Match ([regex]::Escape("  $Shown"))
    }

    It 'keeps VirtualBox''s state <Word> in the log for a user of that name' -ForEach @(
        @{ Word = 'poweroff' }, @{ Word = 'running' }, @{ Word = 'aborted-saved' }, @{ Word = 'gurumeditation' }, @{ Word = 'saved' }
    ) {
        InModuleScope PortableVM { $script:PvmLogPlace = @() }
        $script:user = $Word
        Mock -ModuleName PortableVM Get-PvmUserName { $script:user }
        Write-PvmLog -Path $script:log -Message "VirtualBox VM state: `"$Word`""
        Write-PvmLog -Path $script:log -Message "VMState=`"$Word`" /x/$Word/y"
        $text = [IO.File]::ReadAllText($script:log)
        $text | Should -Match ([regex]::Escape("  VirtualBox VM state: `"$Word`""))
        $text | Should -Match ([regex]::Escape("  VMState=`"$Word`" /x/<user>/y"))
    }

    It 'keeps every kind of line that the stick-check tool knows, whatever the user''s name is' {
        . ([scriptblock]::Create(([Management.Automation.Language.Parser]::ParseFile((Join-Path $script:repoRoot 'tools\StickTools.ps1'), [ref]$null, [ref]$null).Find(
                        { $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Get-CompareKind' }, $true)).Extent.Text))
        InModuleScope PortableVM { $script:PvmLogPlace = @() }
        $lines = '----- Start VM (dry run) -----', '----- End (dry run): exit code 0 -----', '----- End: exit code 0 -----', 'stick.vmdk: pointed away from the stick', 'Using VirtualBox', 'The VM has ended, after 5 min',
        'VM size: 2 CPUs, 4096 MB -> 4 CPUs, 5632 MB (this PC: 4 cores, 8 threads, 11776 MB)', 'Running in VirtualBox; the launcher watches the VM and points its disk file away from the stick when it ends', 'Saved state found: saved in VirtualBox'
        foreach ($word in @($lines -split '[^A-Za-z]+' | Where-Object { $_ } | Select-Object -Unique)) {
            $script:user = $word
            Mock -ModuleName PortableVM Get-PvmUserName { $script:user }
            foreach ($line in $lines) { Get-CompareKind -Message (Hide-PvmLogPlace -Message $line) | Should -BeExactly (Get-CompareKind -Message $line) -Because "user $word" }
        }
    }

    It 'leaves the log on Windows as it is' {
        Mock -ModuleName PortableVM Test-PvmWindowsHost { $true }
        Mock -ModuleName PortableVM Test-PvmLinuxHost { $false }
        InModuleScope PortableVM { $script:PvmLogPlace = @() }
        Write-PvmLog -Path $script:log -Message "a /dev/sdq $script:homes/example-x \\.\PhysicalDrive3"
        [IO.File]::ReadAllText($script:log) | Should -Match ([regex]::Escape("a /dev/sdq $script:homes/example-x \\.\PhysicalDrive3"))
    }
}

Describe 'The running Linux' -Tag 'LinuxOnly' {
    BeforeAll {
        # The adapters may read this system here; they write nothing.
        $env:PVM_TEST = '0'
        $script:scratch = Join-Path ([IO.Path]::GetTempPath()) ('pvm-' + [guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($script:scratch)
    }
    AfterAll {
        $env:PVM_TEST = '1'
        Remove-Item -LiteralPath $script:scratch -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'gives its size' {
        $size = Invoke-PvmGetHostSize
        $size.Threads | Should -BeGreaterThan 0
        $size.Cores | Should -BeGreaterThan 0
        $size.Cores | Should -Not -BeGreaterThan $size.Threads
        $size.MemoryMB | Should -BeGreaterThan 1024
        $size.FreeMB | Should -BeGreaterThan 0
        $size.FreeMB | Should -Not -BeGreaterThan $size.MemoryMB
    }

    It 'shows the user''s own process in a session of its own, and not once it has ended' {
        # A copy with a name of its own, so that no other process on this system counts. Not a copy
        # of sleep, which can be a multi-call program that acts by the name it runs under.
        $program = Join-Path $script:scratch 'pvmsleeper'
        [IO.File]::Copy('/usr/bin/perl', $program)
        chmod 755 $program
        [IO.File]::WriteAllText("$script:scratch/sleep.pl", "sleep 60;`n")
        Invoke-PvmTestProcess -Name 'pvmsleeper' | Should -BeFalse
        $process = Start-Process -FilePath '/usr/bin/setsid' -ArgumentList $program, "$script:scratch/sleep.pl" -PassThru
        try {
            for ($try = 0; $try -lt 50 -and -not (Get-Process -Name 'pvmsleeper' -ErrorAction SilentlyContinue); $try++) { Start-Sleep -Milliseconds 100 }
            $sleeper = Get-Process -Name 'pvmsleeper'
            $sleeper.SessionId | Should -Not -Be (Get-Process -Id $PID).SessionId
            Invoke-PvmTestProcess -Name 'pvmsleeper' | Should -BeTrue
            @(Invoke-PvmGetProcess -Name 'pvmsleeper').Count | Should -Be 1
        } finally {
            Get-Process -Name 'pvmsleeper' -ErrorAction SilentlyContinue | Stop-Process -Force
            $null = $process
        }
        for ($try = 0; $try -lt 50 -and (Invoke-PvmTestProcess -Name 'pvmsleeper'); $try++) { Start-Sleep -Milliseconds 100 }
        Invoke-PvmTestProcess -Name 'pvmsleeper' | Should -BeFalse
        @(Invoke-PvmGetProcess -Name 'pvmsleeper').Count | Should -Be 0
    }

    It 'shows the processes of other users' {
        Test-PvmProcessVisible | Should -BeTrue
    }

    It 'does not count a process of root' {
        # The first process of the system is root's, whatever its name is.
        $name = (Get-Process -Id 1).ProcessName
        Get-PvmLinuxProcessState -Id 1 | Should -BeExactly 'Other'
        $name | Should -Not -BeNullOrEmpty
    }

    It 'has files and devices that can be asked for' {
        Invoke-PvmTestFile -Path '/dev/null' | Should -BeTrue
        Invoke-PvmTestFile -Path '/dev/none-of-that-name' | Should -BeFalse
    }

    It 'tells its own user, who is not root, and which devices that user may open' {
        $uid = Get-PvmEffectiveUserId
        $uid | Should -Match '\A[1-9][0-9]*\z'
        $uid | Should -BeExactly ((& id -u) | Out-String).Trim()
        Invoke-PvmTestDeviceAccess -Path '/dev/null' | Should -BeTrue
        # The kernel's memory is root's alone.
        Invoke-PvmTestDeviceAccess -Path '/dev/mem' | Should -BeFalse
    }

    It 'shows who may change a program: root''s folder and the user''s own' {
        $root = Get-PvmLinuxOwner -Path '/', '/usr', '/usr/bin', '/usr/bin/env'
        @($root | Where-Object { $_.Uid -ne 0 }) | Should -BeNullOrEmpty
        $own = @(Get-PvmLinuxOwner -Path $script:scratch)
        $own[0].Uid | Should -Not -Be 0
        $own[0].Path | Should -BeExactly $script:scratch
    }

    It 'lists a folder with its links, and what they lead to' {
        $folder = Join-Path $script:scratch 'vbox'
        $null = [IO.Directory]::CreateDirectory("$folder/components")
        foreach ($name in $script:programs) { [IO.File]::WriteAllText("$folder/$name", 'x') }
        ln -s /usr/bin/env "$folder/link"
        ln -s nowhere/at/all "$folder/broken"
        ln -s components "$folder/folder-link"
        # A second name of the same file is no link to it.
        ln "$folder/VBoxSVC" "$folder/second-name"
        [IO.File]::WriteAllText("$folder/components/a.so", 'x')
        $list = @(Invoke-PvmGetProgramFile -Path $folder)
        @($list | Where-Object { $_.IsLink } | ForEach-Object { $_.Path } | Sort-Object) | Should -BeExactly @("$folder/broken", "$folder/folder-link", "$folder/link")
        @($list | Where-Object { -not $_.IsLink } | ForEach-Object { $_.Path.Substring($folder.Length + 1) } | Sort-Object) |
            Should -BeExactly (@($script:programs) + 'components', 'components/a.so', 'second-name' | Sort-Object)
        (Invoke-PvmGetLink -Path "$folder/link").Target | Should -BeExactly '/usr/bin/env'
        (Invoke-PvmGetLink -Path "$folder/broken").Target | Should -BeExactly 'nowhere/at/all'
        (Invoke-PvmGetLink -Path "$folder/broken").There | Should -BeTrue
        $plain = Invoke-PvmGetLink -Path "$folder/VBoxSVC"
        $plain.There | Should -BeTrue
        $plain.Target | Should -BeExactly ''
        (Invoke-PvmGetLink -Path "$folder/none").There | Should -BeFalse
        (Invoke-PvmGetLink -Path $folder).There | Should -BeTrue
        (Invoke-PvmGetLink -Path $folder).Folder | Should -BeTrue
        (Invoke-PvmGetLink -Path "$folder/folder-link").Folder | Should -BeFalse
        (Invoke-PvmGetLink -Path "$folder/folder-link").Target | Should -BeExactly 'components'
        $plain.Folder | Should -BeFalse
        # Its files are the user's own, so it is not trusted.
        $result = Test-PvmTrustedProgram -VirtualBoxDir $folder
        $result.Trusted | Should -BeFalse
        $result.Why | Should -Match 'does not belong to root|can be written by others than root'
    }

    It 'is not trusted with a folder that cannot be read' {
        $folder = Join-Path $script:scratch 'closed'
        $null = [IO.Directory]::CreateDirectory("$folder/inner")
        chmod 000 "$folder/inner"
        try {
            { Invoke-PvmGetProgramFile -Path $folder } | Should -Throw
            { Invoke-PvmGetLink -Path "$folder/inner/a" } | Should -Throw
            (Test-PvmTrustedProgram -VirtualBoxDir $folder).Why | Should -BeExactly 'the launcher could not read who may change it'
        } finally { chmod 755 "$folder/inner" }
    }

    It 'has a folder of root with links, whose every step can be told' {
        # /usr/bin holds links through /etc/alternatives and to other folders, all of root.
        foreach ($name in @(Get-ChildItem -LiteralPath '/usr/bin' -Force | Where-Object { $_.LinkTarget } | Select-Object -First 40)) {
            $steps = @(Get-PvmLinuxPathStep -Path $name.FullName)
            $steps.Count | Should -BeGreaterThan 1
            $steps | Should -Contain '/usr/bin'
            # No step is a link itself.
            @($steps | Where-Object { (Invoke-PvmGetLink -Path $_).Target }) | Should -BeNullOrEmpty
        }
    }
}
