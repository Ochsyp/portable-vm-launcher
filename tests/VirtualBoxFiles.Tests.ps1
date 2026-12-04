# Tests of the VirtualBox files that Windows and Linux share on the stick: each system's own VM list
# (VirtualBox home), the stick folder's paths in VirtualBox's files, the VM list's entry for the VM,
# a state saved on the other system, the main version of VirtualBox on both, and network adapters
# that this PC lacks. What they read is made up and the host is mocked, so they run on every system
# and in both engines; nothing starts VirtualBox. Those tagged LinuxOnly or WindowsOnly read the
# running system itself.

BeforeDiscovery {
    # A home folder, made from fragments as CONTRIBUTING.md says.
    $script:media = '/' + 'media/example-user/DATA'
}

BeforeAll {
    $script:media = '/' + 'media/example-user/DATA'
    $script:previousTestFlag = $env:PVM_TEST
    $env:PVM_TEST = '1'
    $script:repoRoot = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $script:repoRoot 'src\PortableVM.psm1') -Force
    $script:names = @{ VM = 'the VM'; Guest = 'the guest' }
    $script:uuid = '5ca1ab1e-0000-4000-8000-000000000001'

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

    # Take the Linux or the Windows side of every rule.
    function Set-TestSystem {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that sets mocks only.')]
        param([ValidateSet('Linux', 'Windows')][string]$System)
        $linux = $System -eq 'Linux'
        Mock -ModuleName PortableVM Test-PvmWindowsHost { -not $linux }.GetNewClosure()
        Mock -ModuleName PortableVM Test-PvmLinuxHost { $linux }.GetNewClosure()
    }

    # Return the UTF-8 bytes of $Text, without a byte order mark.
    function Get-TestUtf8 { param([string]$Text) [Text.UTF8Encoding]::new($false).GetBytes($Text) }

    # Return a VM list with the entries $Entries, each @(uuid, src).
    function Get-TestList {
        param([object[]]$Entries, [string]$System = 'windows')
        $lines = foreach ($entry in $Entries) { "    <MachineEntry uuid=`"{$($entry[0])}`" src=`"$($entry[1])`"/>" }
        "<?xml version=`"1.0`"?>`n<VirtualBox xmlns=`"http://www.virtualbox.org/`" version=`"1.12-$System`">`n  <Global>`n    <MachineRegistry>`n$($lines -join "`n")`n    </MachineRegistry>`n  </Global>`n</VirtualBox>`n"
    }

    # Return a .vbox written by $System, with the network adapters $Adapters and $Inner in its Machine.
    function Get-TestVbox {
        param([string]$System = 'windows', [string]$Adapters = '<Adapter slot="0" enabled="true"><NAT/></Adapter>', [string]$Inner = '', [string]$Machine = '')
        "<?xml version=`"1.0`"?>`n<VirtualBox xmlns=`"http://www.virtualbox.org/`" version=`"1.19-$System`">`n  <Machine uuid=`"{$script:uuid}`" name=`"Test VM`"$Machine>`n$Inner`n" +
        "    <Hardware><CPU count=`"2`"/><Memory RAMSize=`"4096`"/><Network>$Adapters</Network></Hardware>`n  </Machine>`n</VirtualBox>`n"
    }
}

AfterAll { $env:PVM_TEST = $script:previousTestFlag }

Describe 'Each system''s VirtualBox home' {
    It 'is the settings'' folder on Windows, and one beside it on Linux: <Setting> on <System>' -ForEach @(
        @{ System = 'Windows'; Setting = 'VirtualBox'; Expect = 'VirtualBox' }
        @{ System = 'Linux'; Setting = 'VirtualBox'; Expect = 'VirtualBox-linux' }
        @{ System = 'Linux'; Setting = 'VM\VirtualBox\'; Expect = 'VM\VirtualBox-linux' }
        @{ System = 'Linux'; Setting = 'VM/Box Home'; Expect = 'VM/Box Home-linux' }
    ) {
        Set-TestSystem $System
        $context = [pscustomobject]@{ Root = $TestDrive; Settings = @{ VirtualBoxHome = $Setting } }
        Get-PvmVirtualBoxHome -Context $context | Should -BeExactly (Join-PvmStickPath -Root $TestDrive -Path $Expect)
    }

    It 'can be asked for the other system''s: <System>' -ForEach @(@{ System = 'Windows'; Other = 'Linux'; Expect = 'VirtualBox-linux' }, @{ System = 'Linux'; Other = 'Windows'; Expect = 'VirtualBox' }) {
        Set-TestSystem $System
        $context = [pscustomobject]@{ Root = $TestDrive; Settings = @{ VirtualBoxHome = 'VirtualBox' } }
        Get-PvmVirtualBoxHome -Context $context -System $Other | Should -BeExactly (Join-PvmStickPath -Root $TestDrive -Path $Expect)
    }
}

Describe 'The stick folder''s paths in VirtualBox''s files' {
    It 'moves <Case>' -ForEach @(
        @{ Case = 'a Windows path to Linux'; From = 'E:\PVM'; To = "$script:media/PVM"; Text = '<I location="E:\PVM\iso\x.iso"/>'; Expect = "<I location=`"$script:media/PVM/iso/x.iso`"/>" }
        @{ Case = 'the folder itself'; From = 'E:\PVM'; To = "$script:media/PVM"; Text = '<I a="E:\PVM"/>'; Expect = "<I a=`"$script:media/PVM`"/>" }
        @{ Case = 'the folder itself at a drive root, to Linux'; From = 'E:'; To = $script:media; Text = '<I a="E:\"/>'; Expect = "<I a=`"$script:media`"/>" }
        @{ Case = 'the folder itself at a drive root, to Windows'; From = $script:media; To = 'E:\'; Text = "<I a=`"$script:media`"/>"; Expect = '<I a="E:\"/>' }
        @{ Case = 'a Windows path in another case'; From = 'E:\PVM'; To = "$script:media/PVM"; Text = '<I a="e:\pvm\Iso\x.iso"/>'; Expect = "<I a=`"$script:media/PVM/Iso/x.iso`"/>" }
        @{ Case = 'a Windows path with slashes'; From = 'E:\PVM'; To = "$script:media/PVM"; Text = '<I a="E:/PVM/iso/x.iso"/>'; Expect = "<I a=`"$script:media/PVM/iso/x.iso`"/>" }
        @{ Case = 'a list''s spelling with slashes'; From = 'E:/PVM'; To = "$script:media/PVM"; Text = '<I a="E:\PVM\iso\x.iso"/>'; Expect = "<I a=`"$script:media/PVM/iso/x.iso`"/>" }
        @{ Case = 'a Linux path to Windows'; From = "$script:media/PVM"; To = 'E:\PVM'; Text = "<I a=`"$script:media/PVM/iso/x.iso`"/>"; Expect = '<I a="E:\PVM\iso\x.iso"/>' }
        @{ Case = 'from a drive root'; From = 'E:'; To = $script:media; Text = '<I a="E:\x\y.iso"/><I b="F:\x"/>'; Expect = "<I a=`"$script:media/x/y.iso`"/><I b=`"F:\x`"/>" }
        @{ Case = 'to a drive root'; From = $script:media; To = 'E:\'; Text = "<I a=`"$script:media/x/y.iso`"/>"; Expect = '<I a="E:\x\y.iso"/>' }
        @{ Case = 'an & as XML writes it'; From = 'E:\A&B'; To = "$script:media/A&B"; Text = '<I a="E:\A&amp;B\x"/>'; Expect = "<I a=`"$script:media/A&amp;B/x`"/>" }
        @{ Case = 'spaces and other letters'; From = 'E:\Mein Stick\VMs'; To = "$script:media/Mein Stick/VMs"; Text = "<I a=`"E:\Mein Stick\VMs\$([char]0xC4) $([char]0xF6)\x.iso`"/>"; Expect = "<I a=`"$script:media/Mein Stick/VMs/$([char]0xC4) $([char]0xF6)/x.iso`"/>" }
        @{ Case = 'a Linux mount point that moved'; From = "$script:media/PVM"; To = '/' + 'media/example-other/DATA/PVM'; Text = "<E src=`"$script:media/PVM/vm/a.vbox`"/>"; Expect = '<E src="/' + 'media/example-other/DATA/PVM/vm/a.vbox"/>' }
        @{ Case = 'several paths'; From = 'E:\PVM'; To = "$script:media/PVM"; Text = '<I a="E:\PVM\a" b="E:\PVM\b"/>'; Expect = "<I a=`"$script:media/PVM/a`" b=`"$script:media/PVM/b`"/>" }
    ) {
        ConvertTo-PvmStickPathText -Text $Text -From $From -To $To | Should -BeExactly $Expect
    }

    It 'leaves <Case> as it is' -ForEach @(
        @{ Case = 'another folder'; From = 'E:\PVM'; To = "$script:media/PVM"; Text = '<I a="E:\Other\x"/>' }
        @{ Case = 'another drive'; From = 'E:\PVM'; To = "$script:media/PVM"; Text = '<I a="C:\PVM\x"/>' }
        @{ Case = 'a longer folder name'; From = 'E:\PVM'; To = "$script:media/PVM"; Text = '<I a="E:\PVMX\x"/>' }
        @{ Case = 'a Linux path in another case'; From = "$script:media/PVM"; To = 'E:\PVM'; Text = "<I a=`"$($script:media.ToLowerInvariant())/pvm/x`"/>" }
        @{ Case = 'a path that is not quoted'; From = 'E:\PVM'; To = "$script:media/PVM"; Text = '<I>E:\PVM\x</I>' }
        @{ Case = 'a relative path'; From = 'E:\PVM'; To = "$script:media/PVM"; Text = '<I location="stick.vmdk" state="Snapshots/x.sav"/>' }
        @{ Case = 'a Linux path that only begins like it'; From = "$script:media/PVM"; To = 'E:\PVM'; Text = "<I a=`"$script:media/PVM2/x`"/>" }
    ) {
        ConvertTo-PvmStickPathText -Text $Text -From $From -To $To | Should -BeExactly $Text
    }

    Context 'as a change of a file' {
        BeforeEach {
            $script:folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $null = New-Item -ItemType Directory -Path (Join-Path $script:folder 'b') -Force
            $script:file = Join-Path $script:folder 'a.vbox'
            $script:log = Join-Path $script:folder 'l.log'
            $script:copies = @{ BackupPath = (Join-Path $script:folder 'b/a.vbox.launcher-backup'); PreviousPath = (Join-Path $script:folder 'b/a.vbox.previous.launcher-backup'); LogPath = $script:log }
            Mock -ModuleName PortableVM Write-Host {}
        }

        It 'is none when nothing moves, and logs nothing' {
            [IO.File]::WriteAllText($script:file, '<I a="stick.vmdk"/>')
            Add-PvmStickPathChange -Path $script:file -Change $null -From 'E:\PVM' -To "$script:media/PVM" @script:copies | Should -BeNullOrEmpty
            $script:log | Should -Not -Exist
        }

        It 'is none without the other system''s folder, which it does not read the file for' {
            Add-PvmStickPathChange -Path (Join-Path $script:folder 'none.vbox') -Change $null -From '' -To "$script:media/PVM" @script:copies | Should -BeNullOrEmpty
        }

        It 'gives the bytes of the moved paths with the file''s copies, and logs it' {
            $bytes = [byte[]](@(0xEF, 0xBB, 0xBF) + (Get-TestUtf8 "<I a=`"E:\PVM\iso\x.iso`"/>`r`n"))
            [IO.File]::WriteAllBytes($script:file, $bytes)
            $change = Add-PvmStickPathChange -Path $script:file -Change $null -From 'E:\PVM' -To "$script:media/PVM" @script:copies
            $change.Path | Should -BeExactly $script:file
            $change.Old | Should -Be $bytes
            $change.New | Should -Be ([byte[]](@(0xEF, 0xBB, 0xBF) + (Get-TestUtf8 "<I a=`"$script:media/PVM/iso/x.iso`"/>`r`n")))
            $change.FirstBackup | Should -BeExactly $script:copies.BackupPath
            $change.PreviousBackup | Should -BeExactly $script:copies.PreviousPath
            $change.Disarm | Should -BeFalse
            $change.Action | Should -BeExactly 'Move the stick folder''s paths to this system'
            [IO.File]::ReadAllText($script:log) | Should -Match 'a\.vbox: paths moved to this system''s stick folder'
        }

        It 'adds to a change that is there' {
            [IO.File]::WriteAllText($script:file, '<I/>')
            $before = [pscustomobject]@{ Path = $script:file; Old = (Get-TestUtf8 '<I/>'); New = (Get-TestUtf8 "<I a=`"$script:media/PVM/x`"/>"); FirstBackup = 'f'; PreviousBackup = 'p'; Disarm = $false; Action = 'Something' }
            $change = Add-PvmStickPathChange -Path $script:file -Change $before -From "$script:media/PVM" -To 'E:\PVM' @script:copies
            $change.New | Should -Be (Get-TestUtf8 '<I a="E:\PVM\x"/>')
            $change.Old | Should -Be (Get-TestUtf8 '<I/>')
            $change.Action | Should -BeExactly 'Something, and move the stick folder''s paths to this system'
        }

        It 'comes back byte for byte on the other system' {
            $original = Get-TestUtf8 "<V>`r`n  <I a=`"E:\PVM\iso\x.iso`" b=`"E:\PVM`" c=`"C:\other`" d=`"stick.vmdk`"/>`r`n</V>"
            [IO.File]::WriteAllBytes($script:file, $original)
            $there = Add-PvmStickPathChange -Path $script:file -Change $null -From 'E:\PVM' -To "$script:media/PVM" @script:copies
            [IO.File]::WriteAllBytes($script:file, $there.New)
            $back = Add-PvmStickPathChange -Path $script:file -Change $null -From "$script:media/PVM" -To 'E:\PVM' @script:copies
            $back.New | Should -Be $original
        }

        It 'moves a Windows path that <Case>, which Windows reads as the same path' -ForEach @(
            @{ Case = 'mixes its separators'; Text = '<I a="E:\PVM\iso/x.iso"/>'; Expect = "<I a=`"$script:media/PVM/iso/x.iso`"/>" }
            @{ Case = 'uses slashes only'; Text = '<I a="E:/PVM/iso/x.iso"/>'; Expect = "<I a=`"$script:media/PVM/iso/x.iso`"/>" }
            @{ Case = 'is in another case than the list writes it'; Text = '<I a="e:\pvm\Iso\x"/>'; Expect = "<I a=`"$script:media/PVM/Iso/x`"/>" }
        ) {
            [IO.File]::WriteAllText($script:file, $Text)
            $change = Add-PvmStickPathChange -Path $script:file -Change $null -From 'E:\PVM' -To "$script:media/PVM" @script:copies
            [Text.Encoding]::UTF8.GetString($change.New) | Should -BeExactly $Expect
        }

        It 'stops, before any write, when <Case>' -ForEach @(
            @{ Case = 'a Linux name holds a backslash'; Text = "<I a=`"$script:media/PVM/a\b`"/>"; From = "$script:media/PVM"; To = 'E:\PVM' }
            @{ Case = 'a Linux name holds a backslash, at a drive root'; Text = "<I a=`"$script:media/a\b`"/>"; From = $script:media; To = 'E:\' }
        ) {
            [IO.File]::WriteAllText($script:file, $Text)
            Get-TestStop { Add-PvmStickPathChange -Path $script:file -Change $null -From $From -To $To @script:copies } |
                Should -BeExactly "The paths into the stick folder in $script:file would not come back as they are written when the stick folder is used at its earlier place again, so the launcher leaves the file as it is. Nothing was started."
            [IO.File]::ReadAllText($script:file) | Should -BeExactly $Text
        }

        It 'moves the other paths when this system''s folder is in the file already, as after a move from an old mount point' {
            [IO.File]::WriteAllText($script:file, "<I a=`"E:\PVM\x`" b=`"$script:media/PVM/y`"/>")
            $change = Add-PvmStickPathChange -Path $script:file -Change $null -From 'E:\PVM' -To "$script:media/PVM" @script:copies
            [Text.Encoding]::UTF8.GetString($change.New) | Should -BeExactly "<I a=`"$script:media/PVM/x`" b=`"$script:media/PVM/y`"/>"
        }

        It 'stops at a file that is not UTF-8' {
            [IO.File]::WriteAllBytes($script:file, [byte[]](0x3C, 0x49, 0xFF, 0x3E))
            Get-TestStop { Add-PvmStickPathChange -Path $script:file -Change $null -From 'E:\PVM' -To "$script:media/PVM" @script:copies } |
                Should -BeExactly "$script:file is not UTF-8 text, as VirtualBox writes it, so the launcher does not change its paths. Nothing was started."
        }

        It 'stops at a write of the file that did not finish' {
            [IO.File]::WriteAllText($script:file, '<I a="E:\PVM\x"/>')
            [IO.File]::WriteAllText("$script:file.pvm-tmp", 'x')
            Get-TestStop { Add-PvmStickPathChange -Path $script:file -Change $null -From 'E:\PVM' -To "$script:media/PVM" @script:copies } | Should -BeLike "A write of $script:file did not finish*Nothing was started."
        }
    }
}

Describe 'The stick folder that a VM list names' {
    It 'is read from the entry for the VM: <Case>' -ForEach @(
        @{ Case = 'Windows'; Src = 'E:\PVM\VirtualBox\Test VM\Test VM.vbox'; Expect = 'E:\PVM' }
        @{ Case = 'Windows with slashes'; Src = 'E:/PVM/VirtualBox/Test VM/Test VM.vbox'; Expect = 'E:/PVM' }
        @{ Case = 'Windows in another case'; Src = 'e:\pvm\virtualbox\test vm\test vm.vbox'; Expect = 'e:\pvm' }
        @{ Case = 'a drive root'; Src = 'E:\VirtualBox\Test VM\Test VM.vbox'; Expect = 'E:' }
        @{ Case = 'Linux'; Src = "$script:media/PVM/VirtualBox/Test VM/Test VM.vbox"; Expect = "$script:media/PVM" }
        @{ Case = 'an & as XML writes it'; Src = 'E:\A&amp;B\VirtualBox\Test VM\Test VM.vbox'; Expect = 'E:\A&B' }
    ) {
        $list = Get-TestUtf8 (Get-TestList @(, @($script:uuid, $Src)))
        Get-PvmListStickFolder -Bytes $list -Uuid $script:uuid -Vbox 'VirtualBox\Test VM\Test VM.vbox' | Should -BeExactly $Expect
    }

    It 'is none when <Case>' -ForEach @(
        @{ Case = 'the list has no entry for the VM'; Entries = @(, @('5ca1ab1e-0000-4000-8000-0000000000ff', 'E:\PVM\VirtualBox\Test VM\Test VM.vbox')) }
        @{ Case = 'the list has two'; Entries = @(@($script:uuid, 'E:\PVM\VirtualBox\Test VM\Test VM.vbox'), @($script:uuid, 'F:\PVM\VirtualBox\Test VM\Test VM.vbox')) }
        @{ Case = 'the entry names another file'; Entries = @(, @($script:uuid, 'E:\PVM\VirtualBox\Other\Other.vbox')) }
        @{ Case = 'a Linux entry is in another case'; Entries = @(, @($script:uuid, "$script:media/PVM/virtualbox/test vm/test vm.vbox")) }
        @{ Case = 'the entry is relative'; Entries = @(, @($script:uuid, 'VirtualBox\Test VM\Test VM.vbox')) }
    ) {
        Get-PvmListStickFolder -Bytes (Get-TestUtf8 (Get-TestList $Entries)) -Uuid $script:uuid -Vbox 'VirtualBox\Test VM\Test VM.vbox' | Should -BeExactly ''
    }

    It 'is none for a list that is missing or no XML' {
        Get-PvmListStickFolder -Bytes $null -Uuid $script:uuid -Vbox 'a.vbox' | Should -BeExactly ''
        Get-PvmListStickFolder -Bytes (Get-TestUtf8 '<VirtualBox') -Uuid $script:uuid -Vbox 'a.vbox' | Should -BeExactly ''
    }

    It 'finds the VM by its UUID in any case, with or without braces' {
        $list = Get-TestUtf8 ((Get-TestList @(, @($script:uuid.ToUpperInvariant(), 'E:\PVM\a.vbox'))).Replace('{', '').Replace('}', ''))
        Get-PvmListStickFolder -Bytes $list -Uuid "{$script:uuid}" -Vbox 'a.vbox' | Should -BeExactly 'E:\PVM'
    }
}

Describe 'The VM list''s entry for the VM' {
    BeforeEach {
        $script:context = [pscustomobject]@{ Names = $script:names; Settings = @{ VirtualBoxVbox = 'VirtualBox\Test VM\Test VM.vbox' }; Location = [pscustomobject]@{ Path = 'E:\PVM' }; VmFiles = [pscustomobject]@{ VirtualBoxVmUuid = $script:uuid } }
        $script:another = 'VirtualBox''s VM list on the stick (VirtualBox.xml) names another .vbox file for the VM than VirtualBoxVbox in settings.psd1 does, so VirtualBox would start the VM with that file''s settings. ' +
        'Set VirtualBoxVbox to the file that VirtualBox uses, or remove the VM from VirtualBox''s list and add the file of the settings again; then start the VM again. Nothing was started.'
    }

    It 'lets a start go on Windows when it names the file of the settings: <Src>' -ForEach @(
        @{ Src = 'E:\PVM\VirtualBox\Test VM\Test VM.vbox' }, @{ Src = 'E:/PVM/VirtualBox/Test VM/Test VM.vbox' }, @{ Src = 'e:\pvm\virtualbox\test vm\test vm.vbox' }
    ) {
        Set-TestSystem Windows
        Get-PvmVmListStop -Context $script:context -Bytes (Get-TestUtf8 (Get-TestList @(, @($script:uuid, $Src)))) | Should -BeExactly ''
    }

    It 'leaves a list without the VM, or none, to the start, as before' {
        Set-TestSystem Windows
        Get-PvmVmListStop -Context $script:context -Bytes (Get-TestUtf8 (Get-TestList @())) | Should -BeExactly ''
        Get-PvmVmListStop -Context $script:context -Bytes $null | Should -BeExactly ''
    }

    It 'leaves an entry that is no full path to VirtualBox, as before, on <System>' -ForEach @(@{ System = 'Windows' }, @{ System = 'Linux' }) {
        Set-TestSystem $System
        Get-PvmVmListStop -Context $script:context -Bytes (Get-TestUtf8 (Get-TestList @(, @($script:uuid, 'Test VM\Test VM.vbox')))) | Should -BeExactly ''
    }

    It 'stops when it names another file: <Case>' -ForEach @(
        @{ Case = 'another .vbox'; Src = 'E:\PVM\VirtualBox\Other\Other.vbox' }
        @{ Case = 'another stick folder'; Src = 'E:\Old\VirtualBox\Test VM\Test VM.vbox' }
        @{ Case = 'another drive'; Src = 'F:\PVM\VirtualBox\Test VM\Test VM.vbox' }
    ) {
        Set-TestSystem Windows
        Get-PvmVmListStop -Context $script:context -Bytes (Get-TestUtf8 (Get-TestList @(, @($script:uuid, $Src)))) | Should -BeExactly $script:another
    }

    It 'stops when it names the VM twice' {
        Set-TestSystem Windows
        $list = Get-TestList @(@($script:uuid, 'E:\PVM\VirtualBox\Test VM\Test VM.vbox'), @($script:uuid, 'E:\PVM\VirtualBox\Test VM\Test VM.vbox'))
        Get-PvmVmListStop -Context $script:context -Bytes (Get-TestUtf8 $list) |
            Should -BeExactly 'VirtualBox''s VM list on the stick (VirtualBox.xml) names the VM 2 times, so the launcher cannot tell which .vbox file VirtualBox would use. Remove the extra entries in VirtualBox, then start the VM again. Nothing was started.'
    }

    It 'compares exactly on Linux: <Case>' -ForEach @(
        @{ Case = 'the same'; Src = "$script:media/PVM/VirtualBox/Test VM/Test VM.vbox"; Stops = $false }
        @{ Case = 'another case'; Src = "$script:media/PVM/VirtualBox/test vm/Test VM.vbox"; Stops = $true }
        @{ Case = 'another mount'; Src = '/' + 'media/example-other/DATA/PVM/VirtualBox/Test VM/Test VM.vbox'; Stops = $true }
    ) {
        Set-TestSystem Linux
        $script:context.Location.Path = "$script:media/PVM"
        $text = Get-PvmVmListStop -Context $script:context -Bytes (Get-TestUtf8 (Get-TestList @(, @($script:uuid, $Src)) -System 'linux'))
        if ($Stops) { $text | Should -BeExactly $script:another } else { $text | Should -BeExactly '' }
    }

    It 'stops on Linux at a list of its own that is not UTF-8, and leaves it to the start on Windows: <System>' -ForEach @(@{ System = 'Linux'; Stops = $true }, @{ System = 'Windows'; Stops = $false }) {
        Set-TestSystem $System
        $script:context.Settings['VirtualBoxHome'] = 'VirtualBox\'
        $bytes = [byte[]](Get-TestUtf8 (Get-TestList @(, @($script:uuid, "$script:media/PVM/VirtualBox/Test VM/Test VM.vbox")) -System 'linux')) + [byte[]](0xC3, 0x28)
        $text = Get-PvmVmListStop -Context $script:context -Bytes $bytes
        if ($Stops) { $text | Should -BeExactly 'VirtualBox''s VM list for Linux (VirtualBox.xml in VirtualBox-linux) is not UTF-8 text, as VirtualBox writes it, so the launcher cannot tell whether it names the VM. Nothing was started.' }
        else { $text | Should -BeExactly '' }
    }

    It 'compares a stick folder at a drive root' {
        Set-TestSystem Windows
        $script:context.Location.Path = 'E:\'
        Get-PvmVmListStop -Context $script:context -Bytes (Get-TestUtf8 (Get-TestList @(, @($script:uuid, 'E:\VirtualBox\Test VM\Test VM.vbox')))) | Should -BeExactly ''
    }
}

Describe 'A state saved on the other system' {
    It 'reads which system wrote the .vbox last: <Expect>' -ForEach @(
        @{ Text = "<?xml version=`"1.0`"?>`n<VirtualBox xmlns=`"http://www.virtualbox.org/`" version=`"1.19-windows`">`n  <Machine/>`n</VirtualBox>`n"; Expect = 'windows' }
        @{ Text = "<?xml version=`"1.0`"?>`n<VirtualBox xmlns=`"http://www.virtualbox.org/`" version=`"1.19-linux`">`n  <Machine/>`n</VirtualBox>`n"; Expect = 'linux' }
        @{ Text = "<?xml version=`"1.0`"?>`n<VirtualBox xmlns=`"http://www.virtualbox.org/`" version=`"1.19-macosx`">`n  <Machine/>`n</VirtualBox>`n"; Expect = 'macosx' }
        @{ Text = '<VirtualBox version="1.19"><Machine/></VirtualBox>'; Expect = '' }
        @{ Text = '<VirtualBox><Machine version="1.19-linux"/></VirtualBox>'; Expect = '' }
        @{ Text = '<VirtualBox xmlns="http://www.virtualbox.org/"  version = "1.19-linux" >'; Expect = 'linux' }
        @{ Text = ''; Expect = '' }
    ) {
        Get-PvmVboxSystem -Bytes (Get-TestUtf8 $Text) | Should -BeExactly $Expect
    }

    It 'reads nothing from a .vbox that is gone' {
        Get-PvmVboxSystem -Bytes $null | Should -BeExactly ''
    }

    It 'stops a resume on <This> of a state that <File> saved' -ForEach @(
        @{ This = 'Windows'; File = 'linux'; Other = 'Linux' }
        @{ This = 'Linux'; File = 'windows'; Other = 'Windows' }
        @{ This = 'Linux'; File = 'macosx'; Other = 'another system' }
    ) {
        Set-TestSystem $This
        $context = [pscustomobject]@{ Names = $script:names }
        $on = if ($Other -eq 'another system') { 'on another system' } else { "on $Other" }
        Get-PvmSavedElsewhereStop -Context $context -Bytes (Get-TestUtf8 (Get-TestVbox -System $File)) |
            Should -BeExactly ("The VM has a state saved by VirtualBox $on, which VirtualBox on $This cannot resume: it would refuse the state and keep it until it is discarded. " +
                "Resume the VM $on, or discard the saved state, which loses what the guest had not saved; then start the VM again. Nothing was started.")
    }

    It 'lets <This> resume a state of its own, or of a .vbox that does not say' -ForEach @(@{ This = 'Windows'; File = 'windows' }, @{ This = 'Linux'; File = 'linux' }, @{ This = 'Windows'; File = '' }) {
        Set-TestSystem $This
        $text = if ($File) { Get-TestVbox -System $File } else { '<VirtualBox/>' }
        Get-PvmSavedElsewhereStop -Context ([pscustomobject]@{ Names = $script:names }) -Bytes (Get-TestUtf8 $text) | Should -BeExactly ''
    }

    It 'takes the system that started the VM last from the record, over the .vbox''s last writer, on <This>' -ForEach @(
        @{ This = 'Windows'; File = 'windows'; Started = 'linux'; Stops = $true }
        @{ This = 'Linux'; File = 'windows'; Started = 'linux'; Stops = $false }
        @{ This = 'Linux'; File = 'linux'; Started = 'windows'; Stops = $true }
        @{ This = 'Windows'; File = 'linux'; Started = 'windows'; Stops = $false }
    ) {
        # VirtualBox on the other system rewrites the .vbox when it fails to resume the state.
        Set-TestSystem $This
        $record = [pscustomobject]@{ State = 'Read'; System = $Started; Version = '7.2' }
        $said = Get-PvmSavedElsewhereStop -Context ([pscustomobject]@{ Names = $script:names }) -Bytes (Get-TestUtf8 (Get-TestVbox -System $File)) -Record $record
        if ($Stops) { $said | Should -BeLike "The VM has a state saved by VirtualBox on $((Get-Culture).TextInfo.ToTitleCase($Started))*" } else { $said | Should -BeExactly '' }
    }

    It 'takes the system from a record without a version too, on <This>' -ForEach @(@{ This = 'Windows'; Started = 'linux'; Other = 'Linux' }, @{ This = 'Linux'; Started = 'windows'; Other = 'Windows' }) {
        Set-TestSystem $This
        $record = [pscustomobject]@{ State = 'Read'; System = $Started; Version = '' }
        $file = if ($Started -eq 'linux') { 'windows' } else { 'linux' }
        Get-PvmSavedElsewhereStop -Context ([pscustomobject]@{ Names = $script:names }) -Bytes (Get-TestUtf8 (Get-TestVbox -System $file)) -Record $record | Should -BeLike "The VM has a state saved by VirtualBox on $Other*"
    }

    It 'takes the .vbox''s last writer when the record is <State>' -ForEach @(@{ State = 'Missing' }, @{ State = 'Damaged' }) {
        Set-TestSystem Windows
        $record = [pscustomobject]@{ State = $State; System = ''; Version = '' }
        Get-PvmSavedElsewhereStop -Context ([pscustomobject]@{ Names = $script:names }) -Bytes (Get-TestUtf8 (Get-TestVbox -System 'linux')) -Record $record | Should -BeLike 'The VM has a state saved by VirtualBox on Linux*'
    }
}

Describe 'The main version of VirtualBox' {
    It 'is read from <Text>' -ForEach @(
        @{ Text = '7.2.22r175245'; Expect = '7.2' }
        @{ Text = '7.2.20_Debianr175154'; Expect = '7.2' }
        @{ Text = '7.2.22_BETA1r1'; Expect = '7.2' }
        @{ Text = "WARNING: The vboxdrv kernel module is not loaded.`n7.1.4r165100"; Expect = '7.1' }
        @{ Text = '10.0.0r1'; Expect = '10.0' }
        @{ Text = '7.2'; Expect = '7.2' }
        @{ Text = ' 7.2.4r1 '; Expect = '7.2' }
        @{ Text = ''; Expect = '' }
        @{ Text = 'VBoxManage: error: something'; Expect = '' }
        @{ Text = '7'; Expect = '' }
        @{ Text = 'v7.2.4'; Expect = '' }
    ) {
        Get-PvmVirtualBoxMainVersion -Text $Text | Should -BeExactly $Expect
    }

    Context 'recorded in LauncherData' {
        BeforeEach {
            $script:folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $null = New-Item -ItemType Directory -Path (Join-Path $script:folder 'LauncherData') -Force
            $script:log = Join-Path $script:folder 'l.log'
            $script:context = [pscustomobject]@{ Root = $script:folder; Names = $script:names; LogPath = $script:log }
            # The safe write's sync of the folder on Linux; Write-PvmFile's own tests cover it.
            Mock -ModuleName PortableVM Sync-PvmFolder {}
            $script:record = Join-PvmStickPath -Root $script:folder -Path 'LauncherData\state\virtualbox.txt'
            Mock -ModuleName PortableVM Write-Host {}
        }

        It 'is in the state folder' {
            Get-PvmVirtualBoxRecordPath -Context $script:context | Should -BeExactly $script:record
        }

        It 'reads <Case>' -ForEach @(
            @{ Case = 'Windows'; Text = "windows 7.2`n"; State = 'Read'; System = 'windows'; Version = '7.2' }
            @{ Case = 'Linux'; Text = "linux 7.10`n"; State = 'Read'; System = 'linux'; Version = '7.10' }
            @{ Case = 'Windows line ends'; Text = "linux 7.2`r`n"; State = 'Read'; System = 'linux'; Version = '7.2' }
            @{ Case = 'no line end'; Text = 'linux 7.2'; State = 'Read'; System = 'linux'; Version = '7.2' }
            @{ Case = 'another word'; Text = "macosx 7.2`n"; State = 'Damaged'; System = ''; Version = '' }
            @{ Case = 'no version'; Text = "windows`n"; State = 'Read'; System = 'windows'; Version = '' }
            @{ Case = 'no version and no line end'; Text = 'linux'; State = 'Read'; System = 'linux'; Version = '' }
            @{ Case = 'a space without a version'; Text = "windows `n"; State = 'Damaged'; System = ''; Version = '' }
            @{ Case = 'one number'; Text = "windows 7`n"; State = 'Damaged'; System = ''; Version = '' }
            @{ Case = 'two lines'; Text = "windows 7.2`nlinux 7.2`n"; State = 'Damaged'; System = ''; Version = '' }
            @{ Case = 'nothing'; Text = ''; State = 'Damaged'; System = ''; Version = '' }
        ) {
            $null = New-Item -ItemType Directory -Path (Split-Path $script:record) -Force
            [IO.File]::WriteAllText($script:record, $Text)
            $read = Read-PvmVirtualBoxRecord -Path $script:record
            $read.State | Should -BeExactly $State
            $read.System | Should -BeExactly $System
            $read.Version | Should -BeExactly $Version
        }

        It 'reads none that is missing' {
            (Read-PvmVirtualBoxRecord -Path $script:record).State | Should -BeExactly 'Missing'
        }

        It 'reads a folder in its place as damaged' {
            $null = New-Item -ItemType Directory -Path $script:record -Force
            (Read-PvmVirtualBoxRecord -Path $script:record).State | Should -BeExactly 'Damaged'
        }

        It 'reads one beside a copy of a write that did not finish as damaged, so that it stops nothing' {
            $null = New-Item -ItemType Directory -Path (Split-Path $script:record) -Force
            [IO.File]::WriteAllText($script:record, "linux 7.1`n")
            [IO.File]::WriteAllText("$script:record.pvm-tmp", "linux 7.2`n")
            (Read-PvmVirtualBoxRecord -Path $script:record).State | Should -BeExactly 'Damaged'
        }

        It 'is written by a start on <System>, with the folder' -ForEach @(@{ System = 'Windows'; Word = 'windows' }, @{ System = 'Linux'; Word = 'linux' }) {
            Set-TestSystem $System
            Write-PvmVirtualBoxRecord -Context $script:context -Version '7.2'
            [IO.File]::ReadAllText($script:record) | Should -BeExactly "$Word 7.2`n"
            $script:log | Should -Not -Exist
        }

        It 'replaces another one, and leaves one that says the same as it is' {
            Set-TestSystem Windows
            $null = New-Item -ItemType Directory -Path (Split-Path $script:record) -Force
            [IO.File]::WriteAllText($script:record, "linux 7.1`n")
            Write-PvmVirtualBoxRecord -Context $script:context -Version '7.2'
            [IO.File]::ReadAllText($script:record) | Should -BeExactly "windows 7.2`n"
            Mock -ModuleName PortableVM Write-PvmFile { throw 'no write' }
            Write-PvmVirtualBoxRecord -Context $script:context -Version '7.2'
            Should -Invoke -CommandName Write-PvmFile -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'clears what a cut-off write of it left, with <Left>, and writes it' -ForEach @(@{ Left = 'the new version beside it' }, @{ Left = 'the old version beside a missing record' }) {
            Set-TestSystem Linux
            $null = New-Item -ItemType Directory -Path (Split-Path $script:record) -Force
            if ($Left -like 'the new*') {
                [IO.File]::WriteAllText($script:record, "linux 7.2`n")
                [IO.File]::WriteAllText("$script:record.pvm-tmp", "windows 7.2`n")
            } else {
                [IO.File]::WriteAllText("$script:record.pvm-old", "windows 7.1`n")
            }
            (Read-PvmVirtualBoxRecord -Path $script:record).State | Should -BeExactly 'Damaged'
            Write-PvmVirtualBoxRecord -Context $script:context -Version '7.2'
            [IO.File]::ReadAllText($script:record) | Should -BeExactly "linux 7.2`n"
            "$script:record.pvm-tmp" | Should -Not -Exist
            "$script:record.pvm-old" | Should -Not -Exist
            (Read-PvmVirtualBoxRecord -Path $script:record).State | Should -BeExactly 'Read'
            [IO.File]::ReadAllText($script:log) | Should -Match 'Removed what a cut-off write of the VirtualBox record left beside it'
        }

        It 'is written without a version as the system alone on <System>, also over one with a version' -ForEach @(@{ System = 'Windows'; Word = 'windows' }, @{ System = 'Linux'; Word = 'linux' }) {
            Set-TestSystem $System
            Write-PvmVirtualBoxRecord -Context $script:context -Version ''
            [IO.File]::ReadAllText($script:record) | Should -BeExactly "$Word`n"
            $read = Read-PvmVirtualBoxRecord -Path $script:record
            $read.State | Should -BeExactly 'Read'
            $read.System | Should -BeExactly $Word
            $read.Version | Should -BeExactly ''
            [IO.File]::WriteAllText($script:record, "$Word 7.2`n")
            Write-PvmVirtualBoxRecord -Context $script:context -Version ''
            [IO.File]::ReadAllText($script:record) | Should -BeExactly "$Word`n"
        }

        It 'stops at a write that fails, since the start comes after it: <Case>' -ForEach @(
            @{ Case = 'a refused write'; Code = 'ReadOnly'; Cause = 'it is read-only' }
            @{ Case = 'a cut-off write'; Code = 'Leftover'; Cause = 'an earlier write of it did not finish' }
        ) {
            Set-TestSystem Windows
            $script:code = $Code
            Mock -ModuleName PortableVM Write-PvmFile { $failure = [IO.IOException]::new('no write'); $failure.Data['PvmWrite'] = $script:code; throw $failure }
            Get-TestStop { Write-PvmVirtualBoxRecord -Context $script:context -Version '7.2' } |
                Should -BeExactly "The launcher could not record that this PC starts the VM, in LauncherData\state\virtualbox.txt, because $Cause. Without it, the other system could later try to resume a state it cannot. Nothing was started."
        }

        It 'stops at any other failure of the write, and names its cause' {
            Set-TestSystem Linux
            $null = New-Item -ItemType File -Path (Split-Path $script:record) -Force
            Get-TestStop { Write-PvmVirtualBoxRecord -Context $script:context -Version '7.2' } |
                Should -BeLike 'The launcher could not record that this PC starts the VM, in LauncherData\state\virtualbox.txt, because *. Without it, the other system could later try to resume a state it cannot. Nothing was started.'
        }
    }

    Context 'that stops a start' {
        BeforeEach { $script:context = [pscustomobject]@{ Names = $script:names } }

        It 'stops on <This> with <Version> after <System> <Old>: <Stops>' -ForEach @(
            @{ This = 'Windows'; Version = '7.3'; System = 'linux'; Old = '7.2'; Stops = 'Newer' }
            @{ This = 'Windows'; Version = '7.1'; System = 'linux'; Old = '7.2'; Stops = 'Older' }
            @{ This = 'Linux'; Version = '7.3'; System = 'windows'; Old = '7.2'; Stops = 'Newer' }
            @{ This = 'Linux'; Version = '7.10'; System = 'windows'; Old = '7.9'; Stops = 'Newer' }
            @{ This = 'Linux'; Version = '7.9'; System = 'windows'; Old = '7.10'; Stops = 'Older' }
            @{ This = 'Windows'; Version = '7.2'; System = 'linux'; Old = '7.2'; Stops = '' }
            @{ This = 'Windows'; Version = '7.3'; System = 'windows'; Old = '7.2'; Stops = '' }
            @{ This = 'Linux'; Version = '7.1'; System = 'linux'; Old = '7.2'; Stops = '' }
            @{ This = 'Windows'; Version = ''; System = 'linux'; Old = '7.2'; Stops = '' }
        ) {
            Set-TestSystem $This
            $other = if ($System -eq 'linux') { 'Linux' } else { 'Windows' }
            $record = [pscustomobject]@{ State = 'Read'; System = $System; Version = $Old }
            $text = Get-PvmVersionStop -Context $script:context -Version $Version -Record $record
            $start = "VirtualBox on this PC is version $Version, but the VM was last started on $other with VirtualBox $Old. Both systems need the same main version of VirtualBox, so that neither writes the VM's files in a form the other cannot read. "
            switch ($Stops) {
                'Newer' { $text | Should -BeExactly ($start + "Update VirtualBox on $other to $Version and start the VM there once; then it starts here too. Nothing was started.") }
                'Older' { $text | Should -BeExactly ($start + "Update VirtualBox on this PC to $Old, then start the VM again. Nothing was started.") }
                default { $text | Should -BeExactly '' }
            }
        }

        It 'lets a start go without a record it can read: <State>' -ForEach @(@{ State = 'Missing' }, @{ State = 'Damaged' }) {
            Set-TestSystem Windows
            Get-PvmVersionStop -Context $script:context -Version '7.3' -Record ([pscustomobject]@{ State = $State; System = ''; Version = '' }) | Should -BeExactly ''
        }

        It 'lets a start go after the other system without a version in the record, on <This>' -ForEach @(@{ This = 'Windows'; System = 'linux' }, @{ This = 'Linux'; System = 'windows' }) {
            Set-TestSystem $This
            Get-PvmVersionStop -Context $script:context -Version '7.3' -Record ([pscustomobject]@{ State = 'Read'; System = $System; Version = '' }) | Should -BeExactly ''
        }
    }
}

Describe 'Network adapters that this PC lacks' {
    It 'reads the adapters a start needs: <Case>' -ForEach @(
        @{ Case = 'NAT only'; Adapters = '<Adapter slot="0" enabled="true"><NAT/></Adapter>'; Expect = '' }
        @{ Case = 'bridged'; Adapters = '<Adapter slot="1" enabled="true"><DisabledModes><HostOnlyInterface name="x"/></DisabledModes><BridgedInterface name="Example NIC"/></Adapter>'; Expect = '2 bridged Example NIC' }
        @{ Case = 'host-only'; Adapters = '<Adapter slot="2" enabled="true"><HostOnlyInterface name="vboxnet0"/></Adapter>'; Expect = '3 host-only vboxnet0' }
        @{ Case = 'disabled'; Adapters = '<Adapter slot="1" enabled="false"><BridgedInterface name="x"/></Adapter>'; Expect = '' }
        @{ Case = 'not enabled'; Adapters = '<Adapter slot="1"><BridgedInterface name="x"/></Adapter>'; Expect = '' }
        @{ Case = 'only among the disabled modes'; Adapters = '<Adapter slot="1" enabled="true"><DisabledModes><BridgedInterface name="x"/></DisabledModes><NAT/></Adapter>'; Expect = '' }
        @{ Case = 'without a name'; Adapters = '<Adapter slot="1" enabled="true"><BridgedInterface/></Adapter>'; Expect = '' }
        @{ Case = 'an & as XML writes it'; Adapters = '<Adapter slot="0" enabled="true"><BridgedInterface name="A &amp; B"/></Adapter>'; Expect = '1 bridged A & B' }
        @{ Case = 'two'; Adapters = '<Adapter slot="0" enabled="true"><BridgedInterface name="a"/></Adapter><Adapter slot="3" enabled="true"><HostOnlyInterface name="b"/></Adapter>'; Expect = '1 bridged a|4 host-only b' }
    ) {
        $need = @(Get-PvmVboxNetworkNeed -Bytes (Get-TestUtf8 (Get-TestVbox -Adapters $Adapters)))
        (@($need | ForEach-Object { "$($_.Number) $($_.Kind) $($_.Name)" }) -join '|') | Should -BeExactly $Expect
    }

    It 'leaves out the adapters of a snapshot' {
        $snapshot = '<Snapshot uuid="{1}" name="s"><Hardware><Network><Adapter slot="0" enabled="true"><BridgedInterface name="old"/></Adapter></Network></Hardware></Snapshot>'
        @(Get-PvmVboxNetworkNeed -Bytes (Get-TestUtf8 (Get-TestVbox -Inner $snapshot))) | Should -BeNullOrEmpty
    }

    It 'reads none from a .vbox that is gone or no XML' {
        @(Get-PvmVboxNetworkNeed -Bytes $null) | Should -BeNullOrEmpty
        @(Get-PvmVboxNetworkNeed -Bytes (Get-TestUtf8 '<VirtualBox>')) | Should -BeNullOrEmpty
    }

    Context 'that stop a start' {
        BeforeEach {
            $script:context = [pscustomobject]@{ Names = $script:names }
            $script:have = @('Example NIC', 'VirtualBox Host-Only Ethernet Adapter')
            Mock -ModuleName PortableVM Invoke-PvmGetNetworkAdapterName { $script:have }
            $script:end = ' Choose an adapter of this PC for it in VirtualBox, or NAT, which works on every PC; then start the VM again. Nothing was started.'
        }

        It 'let a start with adapters of this PC go, in any case on Windows' {
            Set-TestSystem Windows
            $adapters = '<Adapter slot="0" enabled="true"><BridgedInterface name="example nic"/></Adapter><Adapter slot="1" enabled="true"><HostOnlyInterface name="VirtualBox Host-Only Ethernet Adapter"/></Adapter>'
            Get-PvmAdapterStop -Context $script:context -Bytes (Get-TestUtf8 (Get-TestVbox -Adapters $adapters)) | Should -BeExactly ''
        }

        It 'stop at a bridged adapter that this PC lacks' {
            Set-TestSystem Windows
            Get-PvmAdapterStop -Context $script:context -Bytes (Get-TestUtf8 (Get-TestVbox -Adapters '<Adapter slot="1" enabled="true"><BridgedInterface name="Other NIC"/></Adapter>')) |
                Should -BeExactly ('Network adapter 2 of the VM is bridged to "Other NIC", which this PC does not have.' + $script:end)
        }

        It 'name every adapter that this PC lacks' {
            Set-TestSystem Linux
            $script:have = @('lo', 'eth0')
            $adapters = '<Adapter slot="0" enabled="true"><BridgedInterface name="ETH0"/></Adapter><Adapter slot="2" enabled="true"><HostOnlyInterface name="Vboxnet0"/></Adapter>'
            Get-PvmAdapterStop -Context $script:context -Bytes (Get-TestUtf8 (Get-TestVbox -Adapters $adapters)) |
                Should -BeExactly ('Network adapter 1 of the VM is bridged to "ETH0", which this PC does not have. Network adapter 3 of the VM uses the host-only adapter "Vboxnet0", which this PC does not have.' + $script:end)
        }

        It 'leave out on Linux the host-only adapters that VirtualBox''s service makes when it starts: <Name>' -ForEach @(@{ Name = 'vboxnet0' }, @{ Name = 'vboxnet12' }) {
            Set-TestSystem Linux
            $script:have = @('lo', 'eth0')
            Get-PvmAdapterStop -Context $script:context -Bytes (Get-TestUtf8 (Get-TestVbox -Adapters "<Adapter slot=`"2`" enabled=`"true`"><HostOnlyInterface name=`"$Name`"/></Adapter>")) | Should -BeExactly ''
        }

        It 'stop at such a name when it is <Case>' -ForEach @(
            @{ Case = 'on Windows'; System = 'Windows'; Adapter = '<HostOnlyInterface name="vboxnet0"/>'; Expect = 'uses the host-only adapter "vboxnet0"' }
            @{ Case = 'on Linux with more after the number'; System = 'Linux'; Adapter = '<HostOnlyInterface name="vboxnet0x"/>'; Expect = 'uses the host-only adapter "vboxnet0x"' }
            @{ Case = 'bridged on Linux'; System = 'Linux'; Adapter = '<BridgedInterface name="vboxnet0"/>'; Expect = 'is bridged to "vboxnet0"' }
        ) {
            Set-TestSystem $System
            $script:have = @('lo', 'eth0')
            Get-PvmAdapterStop -Context $script:context -Bytes (Get-TestUtf8 (Get-TestVbox -Adapters "<Adapter slot=`"2`" enabled=`"true`">$Adapter</Adapter>")) |
                Should -BeExactly ("Network adapter 3 of the VM $Expect, which this PC does not have." + $script:end)
        }

        It 'do not ask this PC for a VM with NAT only' {
            Get-PvmAdapterStop -Context $script:context -Bytes (Get-TestUtf8 (Get-TestVbox)) | Should -BeExactly ''
            Should -Invoke -CommandName Invoke-PvmGetNetworkAdapterName -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'let a start go when this PC''s adapters cannot be read' {
            Mock -ModuleName PortableVM Invoke-PvmGetNetworkAdapterName { throw 'no' }
            Get-PvmAdapterStop -Context $script:context -Bytes (Get-TestUtf8 (Get-TestVbox -Adapters '<Adapter slot="1" enabled="true"><BridgedInterface name="Other"/></Adapter>')) | Should -BeExactly ''
        }
    }

    It 'are read through an adapter that a test must mock' {
        { Invoke-PvmGetNetworkAdapterName } | Should -Throw -ExpectedMessage 'Invoke-PvmGetNetworkAdapterName reached this PC during a test; mock it.'
    }
}

Describe 'A VirtualBox start with the shared files' {
    BeforeEach {
        $script:folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path (Join-PvmStickPath -Root $script:folder -Path 'VirtualBox\Test VM') -Force
        $null = New-Item -ItemType Directory -Path (Join-PvmStickPath -Root $script:folder -Path 'LauncherData') -Force
        $script:vbox = Join-PvmStickPath -Root $script:folder -Path 'VirtualBox\Test VM\Test VM.vbox'
        [IO.File]::WriteAllText($script:vbox, (Get-TestVbox))
        $script:windowsList = Join-PvmStickPath -Root $script:folder -Path 'VirtualBox\VirtualBox.xml'
        $script:linuxList = Join-PvmStickPath -Root $script:folder -Path 'VirtualBox-linux\VirtualBox.xml'
        $script:record = Join-PvmStickPath -Root $script:folder -Path 'LauncherData\state\virtualbox.txt'
        $script:log = Join-Path $script:folder 'l.log'
        $script:order = @()
        $script:changes = @()
        $script:version = '7.2.22r175245'
        $script:have = @('Example NIC')
        Mock -ModuleName PortableVM Write-Host {}
        Mock -ModuleName PortableVM Invoke-PvmGetHostSize { [pscustomobject]@{ Cores = 8; Threads = 16; MemoryMB = 32768; FreeMB = 24576 } }
        Mock -ModuleName PortableVM Invoke-PvmSetEnvironment {}
        Mock -ModuleName PortableVM Invoke-PvmTestFile { $true }
        Mock -ModuleName PortableVM Get-PvmVirtualBoxStorageProblem {}
        Mock -ModuleName PortableVM Get-PvmStartLayout { @{} }
        Mock -ModuleName PortableVM Invoke-PvmGetProcess {}
        Mock -ModuleName PortableVM Invoke-PvmTestProcess { $false }
        Mock -ModuleName PortableVM Invoke-PvmGetNetworkAdapterName { $script:have }
        Mock -ModuleName PortableVM Assert-PvmStickUnchanged {}
        Mock -ModuleName PortableVM Get-PvmDriveLetterChange {}
        Mock -ModuleName PortableVM Get-PvmDescriptorChange { [pscustomobject]@{ Path = $Path } }
        Mock -ModuleName PortableVM Save-PvmFileChange { $script:order += 'write'; $script:changes += $Change }
        Mock -ModuleName PortableVM Watch-PvmVm { $script:order += 'watch' }
        Mock -ModuleName PortableVM Sync-PvmFolder {}
        Mock -ModuleName PortableVM Invoke-PvmDisarmAfterStop { $script:order += 'disarm'; $true }
        Mock -ModuleName PortableVM Confirm-PvmResume { $script:order += 'ask' }
        $script:registered = @{ ExitCode = 0; Output = '' }
        Mock -ModuleName PortableVM Invoke-PvmNative {
            switch ($ArgumentList[0]) {
                'list' { [pscustomobject]@{ ExitCode = 0; Output = "`"Test VM`" {$script:uuid}" } }
                'showvminfo' { [pscustomobject]@{ ExitCode = 0; Output = 'VMState="poweroff"' } }
                'startvm' { $script:order += 'start'; [pscustomobject]@{ ExitCode = 0; Output = 'ok' } }
                'registervm' { $script:order += 'register'; $script:registeredPath = $ArgumentList[1]; [pscustomobject]$script:registered }
                '--version' { [pscustomobject]@{ ExitCode = 0; Output = $script:version } }
                default { throw "Unexpected VBoxManage call: $ArgumentList" }
            }
        }
        # Return a context for a start on $System, whose stick folder is $Path there.
        function New-TestContext {
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that builds an object and sets mocks only.')]
            param([string]$System, [string]$Path)
            Set-TestSystem $System
            [pscustomobject]@{
                Root = $script:folder; Backups = (Join-Path $script:folder 'b'); LogPath = $script:log; Names = $script:names; DryRun = $false; WouldStop = ''; StickDisk = [pscustomobject]@{ Number = 3 }
                Settings = @{ VmSizing = 'Off'; VirtualBoxVbox = 'VirtualBox\Test VM\Test VM.vbox'; VirtualBoxHome = 'VirtualBox'; SavedStatePolicy = 'Ask' }
                Location = [pscustomobject]@{ Path = $Path; Letter = $(if ($System -eq 'Windows') { 'E' } else { '' }) }
                VmFiles = [pscustomobject]@{ VirtualBoxVmUuid = $script:uuid; VirtualBoxProblem = ''; VirtualBoxDisk = (Join-PvmStickPath -Root $script:folder -Path 'VirtualBox\Test VM\stick.vmdk') }
                VirtualBoxState = [pscustomobject]@{ State = 'NotSaved' }; Step = ''; Clock = [Diagnostics.Stopwatch]::StartNew(); Times = [ordered]@{}
            }
        }
        $script:run = { Invoke-PvmVirtualBox -Context $script:context -VirtualBoxDir '/usr/lib/virtualbox' -Drive '/dev/sdq' -Decision ([pscustomobject]@{ Stops = @() }) -Snapshot ([pscustomobject]@{ VirtualBoxSigned = $true }) }
    }

    Context 'on Windows' {
        BeforeEach {
            $script:context = New-TestContext -System 'Windows' -Path 'E:\PVM'
            [IO.File]::WriteAllText($script:windowsList, (Get-TestList @(, @($script:uuid, 'E:\PVM\VirtualBox\Test VM\Test VM.vbox'))))
        }

        It 'records the version before any write, and starts as before' {
            Mock -ModuleName PortableVM Save-PvmFileChange { $script:order += "write, record $([IO.File]::Exists($script:record))"; $script:changes += $Change }
            & $script:run | Should -BeExactly 'Started'
            $script:order | Should -BeExactly @('write, record True', 'start', 'watch')
            [IO.File]::ReadAllText($script:record) | Should -BeExactly "windows 7.2`n"
            # VirtualBox is asked for its version once, and the log names it.
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $ArgumentList[0] -eq '--version' }
            [IO.File]::ReadAllText($script:log) | Should -Match 'Started with VirtualBox 7\.2\.22r175245'
            Should -Invoke -CommandName Invoke-PvmSetEnvironment -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $Name -eq 'VBOX_USER_HOME' -and $Value -eq (Join-PvmStickPath -Root $script:folder -Path 'VirtualBox') }
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'registervm' }
            Should -Invoke -CommandName Invoke-PvmGetNetworkAdapterName -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'records nothing in a dry run, or at a stop before the writes' {
            $script:context.DryRun = $true
            & $script:run | Should -BeExactly 'DryRun'
            $script:record | Should -Not -Exist
            $script:context = New-TestContext -System 'Windows' -Path 'E:\PVM'
            [IO.File]::WriteAllText($script:vbox, (Get-TestVbox -Adapters '<Adapter slot="0" enabled="true"><BridgedInterface name="Other NIC"/></Adapter>'))
            $null = Get-TestStop $script:run
            $script:record | Should -Not -Exist
        }

        It 'keeps the record when the start fails after it, and points the disk file away' {
            Mock -ModuleName PortableVM Invoke-PvmNative { [pscustomobject]@{ ExitCode = 1; Output = 'no' } } -ParameterFilter { $ArgumentList[0] -eq 'startvm' }
            Get-TestStop $script:run | Should -BeLike 'VirtualBox could not start the VM:*'
            $script:order | Should -BeExactly @('write', 'disarm')
            [IO.File]::ReadAllText($script:record) | Should -BeExactly "windows 7.2`n"
        }

        It 'stops before any write when the record cannot be written' {
            $null = New-Item -ItemType File -Path (Split-Path $script:record) -Force
            Get-TestStop $script:run | Should -BeLike 'The launcher could not record that this PC starts the VM, in LauncherData\state\virtualbox.txt, because *'
            $script:order | Should -BeNullOrEmpty
        }

        It 'starts with no version when VBoxManage cannot run for it: <Case>' -ForEach @(@{ Case = 'it throws'; Throws = $true }, @{ Case = 'it fails'; Throws = $false }) {
            $script:throws = $Throws
            Mock -ModuleName PortableVM Invoke-PvmNative { if ($script:throws) { throw 'cannot run' } [pscustomobject]@{ ExitCode = 1; Output = 'no' } } -ParameterFilter { $ArgumentList[0] -eq '--version' }
            & $script:run | Should -BeExactly 'Started'
            [IO.File]::ReadAllText($script:record) | Should -BeExactly "windows`n"
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $ArgumentList[0] -eq '--version' }
            [IO.File]::ReadAllText($script:log) | Should -Match '(?m)Started with VirtualBox\r?$'
        }

        It 'does not ask VirtualBox for its version when it may not run it' {
            $script:context.DryRun = $true
            $null = Invoke-PvmVirtualBox -Context $script:context -VirtualBoxDir 'x' -Drive 'x' -Decision ([pscustomobject]@{ Stops = @('Unsigned') }) -Snapshot ([pscustomobject]@{ VirtualBoxSigned = $false; VirtualBoxWhy = '' })
            Should -Invoke -CommandName Invoke-PvmNative -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'stops before any write when Linux started the VM last with another main version' {
            $null = New-Item -ItemType Directory -Path (Split-Path $script:record) -Force
            [IO.File]::WriteAllText($script:record, "linux 7.1`n")
            Get-TestStop $script:run | Should -BeLike 'VirtualBox on this PC is version 7.2, but the VM was last started on Linux with VirtualBox 7.1.*'
            $script:order | Should -BeNullOrEmpty
            [IO.File]::ReadAllText($script:record) | Should -BeExactly "linux 7.1`n"
        }

        It 'stops before the question and any write at a state that Linux saved' {
            [IO.File]::WriteAllText($script:vbox, (Get-TestVbox -System 'linux' -Machine ' stateFile="Snapshots/x.sav"'))
            $script:context.VirtualBoxState.State = 'Saved'
            Get-TestStop $script:run | Should -BeLike 'The VM has a state saved by VirtualBox on Linux, which VirtualBox on Windows cannot resume*'
            $script:order | Should -BeNullOrEmpty
        }

        It 'asks, as before, about a state that Windows saved' {
            [IO.File]::WriteAllText($script:vbox, (Get-TestVbox -System 'windows' -Machine ' stateFile="Snapshots\x.sav"'))
            $script:context.VirtualBoxState.State = 'Saved'
            & $script:run | Should -BeExactly 'Started'
            $script:order | Should -BeExactly @('ask', 'write', 'start', 'watch')
        }

        It 'stops before the question at a state that Linux saved, after Windows rewrote the .vbox' {
            $null = New-Item -ItemType Directory -Path (Split-Path $script:record) -Force
            [IO.File]::WriteAllText($script:record, "linux 7.2`n")
            [IO.File]::WriteAllText($script:vbox, (Get-TestVbox -System 'windows' -Machine ' stateFile="Snapshots\x.sav"'))
            $script:context.VirtualBoxState.State = 'Saved'
            Get-TestStop $script:run | Should -BeLike 'The VM has a state saved by VirtualBox on Linux, which VirtualBox on Windows cannot resume*'
            $script:order | Should -BeNullOrEmpty
        }

        It 'stops before any write at a bridged adapter that this PC lacks' {
            [IO.File]::WriteAllText($script:vbox, (Get-TestVbox -Adapters '<Adapter slot="0" enabled="true"><BridgedInterface name="Other NIC"/></Adapter>'))
            Get-TestStop $script:run | Should -BeLike 'Network adapter 1 of the VM is bridged to "Other NIC", which this PC does not have.*'
            $script:order | Should -BeNullOrEmpty
        }

        It 'stops before any write when the VM list names another .vbox' {
            [IO.File]::WriteAllText($script:windowsList, (Get-TestList @(, @($script:uuid, 'E:\PVM\VirtualBox\Other\Other.vbox'))))
            Get-TestStop $script:run | Should -BeLike 'VirtualBox''s VM list on the stick (VirtualBox.xml) names another .vbox file for the VM*'
            $script:order | Should -BeNullOrEmpty
        }

        It 'checks the VM list as the drive-letter rule leaves it' {
            [IO.File]::WriteAllText($script:windowsList, (Get-TestList @(, @($script:uuid, 'Q:\PVM\VirtualBox\Test VM\Test VM.vbox'))))
            Mock -ModuleName PortableVM Get-PvmDriveLetterChange {
                [pscustomobject]@{ Path = $Path; Old = [byte[]]@(); New = (Get-TestUtf8 (Get-TestList @(, @($script:uuid, 'E:\PVM\VirtualBox\Test VM\Test VM.vbox')))); Action = 'x' }
            } -ParameterFilter { $Path -like '*VirtualBox.xml' }
            & $script:run | Should -BeExactly 'Started'
        }

        It 'moves Linux''s paths in the .vbox to Windows, by the stick folder that Linux''s list names' {
            $null = New-Item -ItemType Directory -Path (Split-Path $script:linuxList) -Force
            [IO.File]::WriteAllText($script:linuxList, (Get-TestList @(, @($script:uuid, "$script:media/PVM/VirtualBox/Test VM/Test VM.vbox")) -System 'linux'))
            [IO.File]::WriteAllText($script:vbox, (Get-TestVbox -Inner "<MediaRegistry><DVDImages><Image uuid=`"{2}`" location=`"$script:media/PVM/iso/x.iso`"/></DVDImages></MediaRegistry>"))
            & $script:run | Should -BeExactly 'Started'
            $vboxChange = @($script:changes | Where-Object { $_.Path -eq $script:vbox })
            $vboxChange.Count | Should -Be 1
            [Text.Encoding]::UTF8.GetString($vboxChange[0].New) | Should -BeLike '*location="E:\PVM\iso\x.iso"*'
            # Windows' own list stays as the drive-letter rule leaves it.
            @($script:changes | Where-Object { $_.Path -eq $script:windowsList }) | Should -BeNullOrEmpty
        }
    }

    Context 'on Linux' {
        BeforeEach {
            $script:context = New-TestContext -System 'Linux' -Path "$script:media/PVM"
            [IO.File]::WriteAllText($script:windowsList, (Get-TestList @(, @($script:uuid, 'E:\PVM\VirtualBox\Test VM\Test VM.vbox'))))
            # This user may open the stick's disk (LinuxStart.Tests.ps1 tests the password step).
            Mock -ModuleName PortableVM Invoke-PvmTestDeviceAccess { $true }
        }

        It 'uses a VirtualBox home of its own, and adds the VM to its list before the start' {
            & $script:run | Should -BeExactly 'Started'
            Should -Invoke -CommandName Invoke-PvmSetEnvironment -ModuleName PortableVM -Times 1 -Exactly -ParameterFilter { $Name -eq 'VBOX_USER_HOME' -and $Value -eq (Split-Path $script:linuxList) }
            $script:order | Should -BeExactly @('write', 'register', 'start', 'watch')
            $script:registeredPath | Should -BeExactly $script:vbox
            Split-Path $script:linuxList | Should -Exist
            [IO.File]::ReadAllText($script:record) | Should -BeExactly "linux 7.2`n"
            # Windows' list is not Linux's to change.
            @($script:changes | Where-Object { $_.Path -eq $script:windowsList }) | Should -BeNullOrEmpty
            Should -Invoke -CommandName Get-PvmDriveLetterChange -ModuleName PortableVM -Times 0 -Exactly
        }

        It 'says in a dry run that it would add the VM, and adds nothing' {
            $script:context.DryRun = $true
            & $script:run | Should -BeExactly 'DryRun'
            $script:order | Should -BeExactly @('write')
            [IO.File]::ReadAllText($script:log) | Should -Match 'DRY RUN - would add the VM to VirtualBox''s VM list for Linux'
            Split-Path $script:linuxList | Should -Not -Exist
        }

        It 'stops, and points the disk file away, when VirtualBox cannot add the VM' {
            $script:registered = @{ ExitCode = 1; Output = 'VBoxManage: error: Could not find a registered machine' }
            Get-TestStop $script:run | Should -BeExactly "VirtualBox could not add the VM to its VM list for Linux:`n`nVBoxManage: error: Could not find a registered machine"
            $script:order | Should -BeExactly @('write', 'register', 'disarm')
        }

        It 'moves its list''s paths to the stick''s mount point now, and adds nothing' {
            $null = New-Item -ItemType Directory -Path (Split-Path $script:linuxList) -Force
            $old = '/' + 'media/example-other/DATA/PVM'
            [IO.File]::WriteAllText($script:linuxList, (Get-TestList @(, @($script:uuid, "$old/VirtualBox/Test VM/Test VM.vbox")) -System 'linux'))
            & $script:run | Should -BeExactly 'Started'
            $script:order | Should -BeExactly @('write', 'write', 'start', 'watch')
            $listChange = @($script:changes | Where-Object { $_.Path -eq $script:linuxList })
            [Text.Encoding]::UTF8.GetString($listChange[0].New) | Should -BeLike "*src=`"$script:media/PVM/VirtualBox/Test VM/Test VM.vbox`"*"
        }

        It 'moves the .vbox''s paths from its list''s old mount point and from Windows in one write' {
            $null = New-Item -ItemType Directory -Path (Split-Path $script:linuxList) -Force
            $old = '/' + 'media/example-other/DATA/PVM'
            [IO.File]::WriteAllText($script:linuxList, (Get-TestList @(, @($script:uuid, "$old/VirtualBox/Test VM/Test VM.vbox")) -System 'linux'))
            [IO.File]::WriteAllText($script:vbox, (Get-TestVbox -Inner "<MediaRegistry><DVDImages><Image uuid=`"{2}`" location=`"$old/iso/a.iso`"/><Image uuid=`"{3}`" location=`"E:\PVM\iso\b.iso`"/></DVDImages></MediaRegistry>"))
            & $script:run | Should -BeExactly 'Started'
            $vboxChange = @($script:changes | Where-Object { $_.Path -eq $script:vbox })
            $vboxChange.Count | Should -Be 1
            $text = [Text.Encoding]::UTF8.GetString($vboxChange[0].New)
            $text | Should -BeLike "*location=`"$script:media/PVM/iso/a.iso`"*"
            $text | Should -BeLike "*location=`"$script:media/PVM/iso/b.iso`"*"
        }

        It 'moves Windows'' paths in the .vbox to Linux, by the stick folder that Windows'' list names' {
            [IO.File]::WriteAllText($script:vbox, (Get-TestVbox -Inner '<MediaRegistry><DVDImages><Image uuid="{2}" location="E:\PVM\iso\x.iso"/></DVDImages></MediaRegistry>'))
            & $script:run | Should -BeExactly 'Started'
            $vboxChange = @($script:changes | Where-Object { $_.Path -eq $script:vbox })
            [Text.Encoding]::UTF8.GetString($vboxChange[0].New) | Should -BeLike "*location=`"$script:media/PVM/iso/x.iso`"*"
        }

        It 'stops before any write when its list names another .vbox for the VM' {
            $null = New-Item -ItemType Directory -Path (Split-Path $script:linuxList) -Force
            [IO.File]::WriteAllText($script:linuxList, (Get-TestList @(, @($script:uuid, "$script:media/PVM/VirtualBox/Other/Other.vbox")) -System 'linux'))
            Get-TestStop $script:run | Should -BeLike 'VirtualBox''s VM list on the stick (VirtualBox.xml) names another .vbox file for the VM*'
            $script:order | Should -BeNullOrEmpty
        }

        It 'stops before any write, and adds nothing, when its list is not UTF-8' {
            $null = New-Item -ItemType Directory -Path (Split-Path $script:linuxList) -Force
            [IO.File]::WriteAllBytes($script:linuxList, [byte[]](Get-TestUtf8 (Get-TestList @() -System 'linux')) + [byte[]](0xFF))
            Get-TestStop $script:run | Should -BeExactly 'VirtualBox''s VM list for Linux (VirtualBox.xml in VirtualBox-linux) is not UTF-8 text, as VirtualBox writes it, so the launcher cannot tell whether it names the VM. Nothing was started.'
            $script:order | Should -BeNullOrEmpty
            $script:record | Should -Not -Exist
        }

        It 'stops before the question and any write at a state that Windows saved' {
            [IO.File]::WriteAllText($script:vbox, (Get-TestVbox -System 'windows' -Machine ' stateFile="Snapshots\x.sav"'))
            $script:context.VirtualBoxState.State = 'Saved'
            Get-TestStop $script:run | Should -BeLike 'The VM has a state saved by VirtualBox on Windows, which VirtualBox on Linux cannot resume*'
            $script:order | Should -BeNullOrEmpty
        }

        It 'stops before any write at a host-only adapter that this PC lacks' {
            [IO.File]::WriteAllText($script:vbox, (Get-TestVbox -Adapters '<Adapter slot="1" enabled="true"><HostOnlyInterface name="VirtualBox Host-Only Ethernet Adapter"/></Adapter>'))
            Get-TestStop $script:run | Should -BeLike 'Network adapter 2 of the VM uses the host-only adapter "VirtualBox Host-Only Ethernet Adapter", which this PC does not have.*'
            $script:order | Should -BeNullOrEmpty
        }

        It 'stops before any write when Windows started the VM last with another main version' {
            $null = New-Item -ItemType Directory -Path (Split-Path $script:record) -Force
            [IO.File]::WriteAllText($script:record, "windows 7.3`n")
            Get-TestStop $script:run | Should -BeLike 'VirtualBox on this PC is version 7.2, but the VM was last started on Windows with VirtualBox 7.3.*Update VirtualBox on this PC to 7.3, then start the VM again. Nothing was started.'
            $script:order | Should -BeNullOrEmpty
        }
    }
}

Describe 'The running system''s network adapters' {
    BeforeAll { $env:PVM_TEST = '0' }
    AfterAll { $env:PVM_TEST = '1' }

    It 'include the loopback on Linux' -Tag 'LinuxOnly' {
        Invoke-PvmGetNetworkAdapterName | Should -Contain 'lo'
    }

    It 'are named as VirtualBox names them on Windows' -Tag 'WindowsOnly' {
        $names = @(Invoke-PvmGetNetworkAdapterName)
        $names.Count | Should -BeGreaterThan 0
        $names | Should -Not -Contain ''
    }
}
