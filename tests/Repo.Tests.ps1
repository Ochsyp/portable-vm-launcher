# Repository rules that keep private data out and the files usable on Windows: what git tracks,
# how it stores text, that the sources are ASCII and parse in Windows PowerShell 5.1, static
# guards on what the launcher and the tools may do, and that tools\Find-PrivateData.ps1 finds
# what it should. The file checks read git's index, so a new file counts once it is staged. The
# repository standard's own suites test its hooks and its privacy scan. The Find-PrivateData
# checks build small sample repositories in TestDrive; their private-looking values are put
# together at run time, so this file itself passes the privacy scan.

BeforeAll {
    $script:repoRoot = Split-Path $PSScriptRoot -Parent
    $script:tracked = @(& git -C $script:repoRoot -c core.quotePath=false ls-files)
    $script:launcher = Join-Path $script:repoRoot 'src\Start-PortableVM.ps1'
    $script:module = Join-Path $script:repoRoot 'src\PortableVM.psm1'
    $script:example = Join-Path $script:repoRoot 'examples\settings.example.psd1'
    # The PowerShell sources of the launcher and the tools, as full paths.
    $script:sources = @($script:tracked | Where-Object { $_ -match '^(src|tools)/[^/]+\.(ps1|psm1)$' } |
            ForEach-Object { Join-Path $script:repoRoot $_ })
    $script:utf8 = New-Object System.Text.UTF8Encoding $false
    # A name with a letter outside ASCII, as a denylisted name can have.
    $script:sampleName = 'K' + [char]0x00E9 + 'l' + [char]0x00F8 + 'n' + [char]0x00EF

    # Return the syntax tree of the PowerShell file $Path.
    function Get-SourceAst {
        param([string]$Path)
        $tokens = $null
        $parseErrors = $null
        [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$parseErrors)
    }

    # Return the name of the innermost function around the syntax tree node $Ast, or '' at the top
    # level.
    function Get-SourceFunctionName {
        param($Ast)
        for ($parent = $Ast.Parent; $null -ne $parent; $parent = $parent.Parent) {
            if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst]) { return $parent.Name }
        }
        ''
    }

    # Return where the syntax tree $Ast deletes, moves, copies or swaps a file or folder by itself,
    # as '<member> in <function>': a member named Delete, MoveTo, CopyTo, Encrypt or Decrypt on
    # anything, as on an item from Get-Item, and Move, Copy or Replace on a File or Directory type.
    function Get-SourceFileChange {
        param($Ast)
        foreach ($member in $Ast.FindAll({ $args[0] -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)) {
            $name = $member.Member.Extent.Text
            $type = if ($member.Expression -is [System.Management.Automation.Language.TypeExpressionAst]) { $member.Expression.TypeName.FullName } else { '' }
            $anywhere = @('Delete', 'MoveTo', 'CopyTo', 'Encrypt', 'Decrypt') -contains $name
            $onType = $type -match '(?i)(^|\.)(File|Directory|FileInfo|DirectoryInfo)$' -and @('Move', 'Copy', 'Replace') -contains $name
            if ($anywhere -or $onType) { "$name in $(Get-SourceFunctionName -Ast $member)" }
        }
    }

    # Return where the syntax tree $Ast writes a file other than through the module's safe write,
    # as '<what> in <function>': a member of a File or FileInfo type that writes or opens a file, a
    # FileStream, StreamWriter or BinaryWriter made with ::new or New-Object, the cmdlets that write
    # files, and a redirection to a file.
    function Get-SourceFileWrite {
        param($Ast)
        foreach ($member in $Ast.FindAll({ $args[0] -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)) {
            $name = $member.Member.Extent.Text
            $type = if ($member.Expression -is [System.Management.Automation.Language.TypeExpressionAst]) { $member.Expression.TypeName.FullName } else { '' }
            if ($type -match '(?i)(^|\.)(File|FileInfo)$' -and $name -match '(?i)^((Write|Append)All(Text|Lines|Bytes)|Create|CreateText|AppendText|OpenWrite|Open|Copy)$') {
                "$name in $(Get-SourceFunctionName -Ast $member)"
            } elseif ($name -eq 'new' -and $type -match '(?i)(^|\.)(FileStream|StreamWriter|BinaryWriter)$') {
                "$($Matches[2]) in $(Get-SourceFunctionName -Ast $member)"
            } elseif ($name -eq 'Create' -and $type -match '(?i)(^|\.)FileSystemAclExtensions$') {
                "FileSystemAclExtensions in $(Get-SourceFunctionName -Ast $member)"
            }
        }
        foreach ($command in $Ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true)) {
            $name = $command.GetCommandName()
            if (@('Set-Content', 'Add-Content', 'Out-File', 'Copy-Item', 'Tee-Object', 'Export-Clixml', 'Export-Csv') -contains $name) {
                "$name in $(Get-SourceFunctionName -Ast $command)"
            } elseif ($name -eq 'New-Object' -and $command.Extent.Text -match '(?i)\b(FileStream|StreamWriter|BinaryWriter)\b') {
                "$($Matches[1]) in $(Get-SourceFunctionName -Ast $command)"
            }
        }
        foreach ($redirection in $Ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FileRedirectionAst] }, $true)) {
            $target = $redirection.Location
            if ($target -is [System.Management.Automation.Language.VariableExpressionAst] -and $target.VariablePath.UserPath -eq 'null') { continue }
            "redirection in $(Get-SourceFunctionName -Ast $redirection)"
        }
    }

    # Return the commands that the syntax tree $Ast calls, each with its Name, Line and Function,
    # the innermost function around the call ('' at the top level).
    function Get-SourceCommand {
        param($Ast)
        foreach ($command in $Ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true)) {
            $function = ''
            for ($parent = $command.Parent; $null -ne $parent; $parent = $parent.Parent) {
                if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst]) { $function = $parent.Name; break }
            }
            [pscustomobject]@{
                Name     = $command.GetCommandName()
                Operator = $command.InvocationOperator
                Line     = $command.Extent.StartLineNumber
                Function = $function
            }
        }
    }

    # Run git with $Arguments in the repository at $Path; throw when git fails.
    function Invoke-SampleGit {
        param([string]$Path, [string[]]$Arguments)
        $output = & git -C $Path -c core.autocrlf=false -c commit.gpgsign=false @Arguments 2>&1
        if ($LASTEXITCODE -ne 0) { throw "git $($Arguments[0]) failed: $output" }
    }

    # Create an empty repository at $Path with a test identity, and write the files in $Files
    # (relative path = content) as UTF-8 without a BOM.
    function Initialize-SampleRepository {
        param([string]$Path, [hashtable]$Files)
        $null = New-Item -ItemType Directory -Path $Path -Force
        Invoke-SampleGit -Path $Path -Arguments @('init', '-q')
        Invoke-SampleGit -Path $Path -Arguments @('config', 'user.name', 'Test')
        Invoke-SampleGit -Path $Path -Arguments @('config', 'user.email', 'test@example.com')
        foreach ($name in $Files.Keys) {
            [IO.File]::WriteAllText((Join-Path $Path $name), $Files[$name], $script:utf8)
        }
    }

    # Run tools/Find-PrivateData.ps1 -History on the repository at $Path in a new Windows
    # PowerShell; return its exit code and its lines.
    function Invoke-FindPrivateData {
        param([string]$Path)
        $tool = Join-Path $script:repoRoot 'tools\Find-PrivateData.ps1'
        $lines = @(& powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $tool -RepositoryPath $Path -History 2>&1 |
            ForEach-Object { "$_" })
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Lines = $lines }
    }
}

Describe 'Tracked files' {
    It 'include the launcher and its tools, so the other checks have something to check' {
        foreach ($path in 'src/Start-PortableVM.ps1', 'src/PortableVM.psm1', 'tools/Deploy-PortableVM.ps1',
            'tools/Get-StickInventory.ps1', 'tools/Compare-StickDryRun.ps1', 'tools/StickTools.ps1', 'tools/Test-StickState.ps1', 'tools/New-StickSettings.ps1', 'examples/settings.example.psd1', 'tests/Settings.Tests.ps1') {
            $script:tracked | Should -Contain $path
        }
    }

    It 'include no real settings, logs, backups or VM files' {
        $private = '(^|/)settings[^/]*\.psd1|(^|/)LauncherData/|\.log$|\.log\.[0-9]|\.bak$|\.orig$|\.launcher-backup$|\.pvm-tmp$|' +
            '(^|/)VirtualBox\.xml|(^|/)VBox[^/]*\.log|\.(vmx|vmxf|vmsd|vmss|vmem|vmdk|nvram|vbox|vbox-prev|vbox-tmp|vdi|vhd|vhdx|sav)$'
        $script:tracked | Where-Object { $_ -match $private -and $_ -notmatch '(^|/)settings\.example\.psd1$' } |
            Should -BeNullOrEmpty
    }

    It 'store text with LF line endings' {
        $eol = @(& git -C $script:repoRoot -c core.quotePath=false ls-files --eol)
        $eol | Where-Object { $_ -match '^i/(crlf|mixed)\s' } | Should -BeNullOrEmpty
    }

    It 'keep PowerShell and batch sources ASCII, without a BOM' {
        $sources = $script:tracked | Where-Object { $_ -match '\.(ps1|psm1|psd1|cmd|bat)$' }
        $notAscii = foreach ($path in $sources) {
            $bytes = [IO.File]::ReadAllBytes((Join-Path $script:repoRoot $path))
            if (@($bytes | Where-Object { $_ -gt 0x7F }).Count -gt 0) { $path }
        }
        $notAscii | Should -BeNullOrEmpty
    }
}

Describe 'The release zip' {
    BeforeAll {
        # The files git archive puts in the release zip: each tracked file that is not marked
        # export-ignore, itself or by a folder above it. They are copied from the working tree into
        # a folder with no .git and no clone above it, as a user unpacks the zip.
        $script:zipTree = Join-Path $TestDrive 'zip'
        $paths = foreach ($file in $script:tracked) {
            $parts = $file -split '/'
            for ($i = 1; $i -lt $parts.Count; $i++) { ($parts[0..($i - 1)] -join '/') + '/' }
            $file
        }
        $ignored = @(& git -C $script:repoRoot -c core.quotePath=false check-attr export-ignore -- @($paths | Sort-Object -Unique) |
                Where-Object { $_ -match ': export-ignore: set$' } | ForEach-Object { $_ -replace ': export-ignore: set$', '' })
        $script:shipped = @($script:tracked | Where-Object {
                $file = $_
                -not ($ignored | Where-Object { $file -eq $_ -or ($_.EndsWith('/') -and $file.StartsWith($_)) })
            })
        foreach ($file in $script:shipped) {
            $destination = Join-Path $script:zipTree $file
            $null = New-Item -ItemType Directory -Path (Split-Path $destination -Parent) -Force
            Copy-Item -LiteralPath (Join-Path $script:repoRoot $file) -Destination $destination
        }
        # This test's own PowerShell runs each tool, as a user on this system would.
        $script:engine = (Get-Process -Id $PID).Path
        $script:missing = Join-Path $TestDrive 'no such folder'

        # Run the tool $Tool from the zip's folder with $Arguments; return its exit code and lines.
        function Invoke-ZipTool {
            param([string]$Tool, [string[]]$Arguments)
            $policy = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { @('-ExecutionPolicy', 'Bypass') } else { @() }
            $lines = @(& $script:engine -NoLogo -NoProfile -NonInteractive @policy -File (Join-Path $script:zipTree $Tool) @Arguments 2>&1 | ForEach-Object { "$_" })
            [pscustomobject]@{ ExitCode = $LASTEXITCODE; Lines = $lines }
        }
    }

    It 'leave out only files that ci/release-check refuses, so the check fails if one comes back' {
        # The patterns of release-check's case branch that refuses a clone-only file. A case
        # pattern's * also matches a slash, and it heeds case, as -clike does.
        $text = [IO.File]::ReadAllText((Join-Path $script:repoRoot 'ci/release-check'))
        $branch = [regex]::Match($text, '(?s)case \$file in\s+(.+?)\)\s+fail "the zip holds')
        $branch.Success | Should -BeTrue
        $patterns = @($branch.Groups[1].Value -split '\|' | ForEach-Object { $_.Replace('\', '').Trim() } | Where-Object { $_ })
        $unnamed = @($script:tracked | Where-Object { $script:shipped -notcontains $_ } | Where-Object {
                $file = $_
                -not ($patterns | Where-Object { $file -clike $_ })
            })
        $unnamed | Should -BeNullOrEmpty
    }

    It 'hold the launcher, the user tools, the shared stick tools and the user docs, and none of the clone-only tools' {
        foreach ($path in 'src/Start-PortableVM.ps1', 'src/PortableVM.psm1', 'tools/Deploy-PortableVM.ps1', 'tools/Get-StickInventory.ps1',
            'tools/Test-StickState.ps1', 'tools/New-StickSettings.ps1', 'tools/StickTools.ps1', 'Start VM.cmd', 'Start VM.desktop', 'VERSION',
            'docs/how-it-works.md', 'docs/install-and-update.md', 'docs/reference.md') {
            $script:shipped | Should -Contain $path
        }
        foreach ($path in 'tools/Compare-StickDryRun.ps1', 'tools/Find-PrivateData.ps1', 'tests/Repo.Tests.ps1', 'CONTRIBUTING.md') {
            $script:shipped | Should -Not -Contain $path
        }
    }

    It 'let each shipped script load only files that the zip holds' {
        $sources = @($script:shipped | Where-Object { $_ -match '\.(ps1|psm1)$' })
        $sources | Should -Not -BeNullOrEmpty
        $misses = foreach ($source in $sources) {
            $ast = Get-SourceAst -Path (Join-Path $script:zipTree $source)
            $folder = Split-Path (Join-Path $script:zipTree $source) -Parent
            # Join-Path with a script's own folder (its $PSScriptRoot, or $Here in the launcher) or
            # the clone's top folder ($RepositoryPath) and a fixed name.
            $joins = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] -and $args[0].GetCommandName() -eq 'Join-Path' -and
                    $args[0].CommandElements.Count -eq 3 -and $args[0].CommandElements[1] -is [System.Management.Automation.Language.VariableExpressionAst] -and
                    $args[0].CommandElements[2] -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true)
            foreach ($join in $joins) {
                $base = $join.CommandElements[1].VariablePath.UserPath
                $name = $join.CommandElements[2].Value
                $root = switch ($base) { 'PSScriptRoot' { $folder } 'Here' { $folder } 'RepositoryPath' { $script:zipTree } default { $null } }
                # The deploy looks for .git to tell a clone from an unpacked zip.
                if ($null -eq $root -or $name -eq '.git') { continue }
                if (-not (Test-Path -LiteralPath (Join-Path $root ($name -replace '\\', '/')))) { "$source line $($join.Extent.StartLineNumber): $name" }
            }
        }
        @($misses) | Should -BeNullOrEmpty
    }

    It 'let the stick tools find each Compare helper and constant they use in their own file or the shared one' {
        $sharedAst = Get-SourceAst -Path (Join-Path $script:zipTree 'tools/StickTools.ps1')
        $misses = foreach ($tool in 'tools/Test-StickState.ps1', 'tools/New-StickSettings.ps1', 'tools/StickTools.ps1') {
            $ast = Get-SourceAst -Path (Join-Path $script:zipTree $tool)
            $defined = foreach ($scope in $ast, $sharedAst) {
                $scope.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name }
                $scope.FindAll({ $args[0] -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                        $args[0].Left -is [System.Management.Automation.Language.VariableExpressionAst] }, $true) | ForEach-Object { '$' + $_.Left.VariablePath.UserPath }
                $scope.FindAll({ $args[0] -is [System.Management.Automation.Language.ParameterAst] }, $true) | ForEach-Object { '$' + $_.Name.VariablePath.UserPath }
            }
            $used = @($ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ -match '-Compare' }) +
            @($ast.FindAll({ $args[0] -is [System.Management.Automation.Language.VariableExpressionAst] }, $true) | ForEach-Object { '$' + $_.VariablePath.UserPath } | Where-Object { $_ -cmatch '^\$Compare' })
            $used | Sort-Object -Unique | Where-Object { $defined -notcontains $_ } | ForEach-Object { "$tool uses $_" }
        }
        @($misses) | Should -BeNullOrEmpty
    }

    It 'let the user tools run from the zip past loading: <Tool>' -ForEach @(
        @{ Tool = 'tools/Test-StickState.ps1'; Extra = @(); Code = 2; Last = 'RESULT: FAILED - the -Target folder does not exist' }
        @{ Tool = 'tools/New-StickSettings.ps1'; Extra = @('-Compare'); Code = 2; Last = 'RESULT: FAILED - the -Target folder does not exist' }
        @{ Tool = 'tools/Deploy-PortableVM.ps1'; Extra = @('-WhatIf'); Code = 1
            Last = 'Deploy-PortableVM: The -Target folder does not exist. Give the folder on the stick that holds the Launcher and LauncherData folders.' }
    ) {
        # A folder that does not exist: each tool loads its files, then stops before it reads a disk.
        $result = Invoke-ZipTool -Tool $Tool -Arguments (@('-Target', $script:missing) + $Extra)
        ($result.Lines -join "`n") | Should -Not -Match 'is not recognized'
        $result.Lines[-1] | Should -BeExactly $Last -Because ($result.Lines -join "`n")
        $result.ExitCode | Should -Be $Code
    }

    It 'let the launcher''s module load from the zip' {
        $module = Join-Path $script:zipTree 'src/PortableVM.psm1'
        $lines = @(& $script:engine -NoLogo -NoProfile -NonInteractive -Command "Import-Module -Name '$module' -ErrorAction Stop; 'loaded'" 2>&1 | ForEach-Object { "$_" })
        $lines[-1] | Should -BeExactly 'loaded' -Because ($lines -join "`n")
    }
}

Describe 'Launcher sources' {
    It 'parse in Windows PowerShell 5.1, every tracked PowerShell file' {
        $files = @($script:tracked | Where-Object { $_ -match '\.(ps1|psm1|psd1)$' })
        $files | Should -Contain 'src/PortableVM.psm1'
        $broken = foreach ($path in $files) {
            $tokens = $null
            $parseErrors = $null
            $null = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:repoRoot $path), [ref]$tokens, [ref]$parseErrors)
            if ($parseErrors) { "${path}: $($parseErrors[0].Message)" }
        }
        $broken | Should -BeNullOrEmpty
    }

    It 'include the script Start VM.cmd starts, which the deploy tool puts in Launcher' {
        $cmd = Get-Content -LiteralPath (Join-Path $script:repoRoot 'Start VM.cmd') -Raw
        $cmd | Should -Match ([regex]::Escape('-File "%~dp0Launcher\Start-PortableVM.ps1"'))
    }

    It 'ask before a resume and before a fix of a cut-off write, with No as the default answer' {
        $text = [IO.File]::ReadAllText($script:launcher)
        $text | Should -Match 'function Show-Question[\s\S]*MessageBoxButtons\]::YesNo[\s\S]*MessageBoxDefaultButton\]::Button2'
        $text | Should -Match ([regex]::Escape('$ask = { param([string]$Question, [string]$Caption) Show-Question -Message $Question -Caption $Caption }'))
        $text | Should -Match ([regex]::Escape('Invoke-PortableVM -LauncherPath $Here -DryRun:$DryRun -AskResume $ask -AskFix $ask'))
    }

    It 'keep the administrator-rights block of the script exactly as reviewed, so a change needs a new hash' {
        # The 12 lines from '# --- Administrator rights', joined with LF. The run with administrator
        # rights starts hidden, not minimized, because it watches the VM while it runs.
        $adminBlockSha256 = '59675acfdd0516a114604bdea93e2ff18ead8c96791edbc82a9de25447364964'
        $lines = [IO.File]::ReadAllLines($script:launcher)
        $first = [Array]::IndexOf($lines, '# --- Administrator rights -------------------------------------------------------------')
        $first | Should -BeGreaterThan 0
        $block = [Text.Encoding]::ASCII.GetBytes(($lines[$first..($first + 11)] -join "`n"))
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $actual = ($sha.ComputeHash($block) | ForEach-Object { $_.ToString('x2') }) -join '' }
        finally { $sha.Dispose() }
        $actual | Should -BeExactly $adminBlockSha256
    }

    It 'start the run with administrator rights hidden, since it watches the VM while it runs' {
        $elevate = (Get-SourceAst -Path $script:launcher).Find({
                $args[0] -is [System.Management.Automation.Language.CommandAst] -and $args[0].GetCommandName() -eq 'Start-Process' -and $args[0].Extent.Text -match 'RunAs'
            }, $true)
        $elevate | Should -Not -BeNullOrEmpty
        $elevate.Extent.Text | Should -Match '-WindowStyle Hidden\b'
        $elevate.Extent.Text | Should -Match ([regex]::Escape("'-WindowStyle', 'Hidden'"))
        $elevate.Extent.Text | Should -Not -Match 'Minimized'
    }

    It 'keep the start line of Start VM.cmd as it was before the redesign' {
        $lines = [IO.File]::ReadAllLines((Join-Path $script:repoRoot 'Start VM.cmd'))
        $lines[-1] | Should -BeExactly 'start "" /min powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0Launcher\Start-PortableVM.ps1"'
    }

    It 'include Start VM.desktop beside Start VM.cmd, which starts the same script on Linux from the folder it is in' {
        $path = Join-Path $script:repoRoot 'Start VM.desktop'
        $bytes = [IO.File]::ReadAllBytes($path)
        # The desktop entry format wants LF and plain text.
        @($bytes | Where-Object { $_ -eq 13 -or $_ -gt 126 }).Count | Should -Be 0
        $lines = [Text.Encoding]::ASCII.GetString($bytes).TrimEnd("`n") -split "`n"
        $lines[0] | Should -BeExactly '[Desktop Entry]'
        $lines | Should -Contain 'Type=Application'
        $lines | Should -Contain 'Name=Start VM'
        $lines | Should -Contain 'Terminal=false'
        # %k is the entry's own path; %% is a percent sign, so sh gets ${1%/*}, the entry's folder.
        $lines | Should -Contain 'Exec=sh -c ''exec pwsh -NoProfile -File "${1%%/*}/Launcher/Start-PortableVM.ps1"'' sh %k'
        @($lines | Where-Object { $_ -like 'Exec=*' }).Count | Should -Be 1
    }

    It 'are described for Linux as they run: the deploy copies Start VM.desktop, and the password window and the read-only check are named' {
        $readme = [IO.File]::ReadAllText((Join-Path $script:repoRoot 'README.md')).Replace("`r`n", "`n")
        $linux = [regex]::Match($readme, '(?s)\n### On Linux\n(.*?)\n## ').Groups[1].Value
        $linux | Should -Not -BeNullOrEmpty
        $words = ($linux -replace '\s+', ' ')
        foreach ($text in @('PowerShell 7.4 or newer (`pwsh`)', 'Without `pwsh` a double-click on the launcher file shows nothing', 'The deploy puts it there and marks it hidden',
                'The deploy itself runs on Windows only', '"Authenticate" window with Cancel and Authenticate', 'pwsh -NoProfile -File ./tools/Test-StickState.ps1 -Target /media/<user>/<stick>',
                'until the stick is unplugged or ejected, or the PC restarts')) {
            $words.Contains($text) | Should -BeTrue -Because $text
        }
        $readme | Should -Not -Match 'does not copy it yet'
    }

    It 'leave the script on Linux before its administrator-rights block, and run the launcher there the same way' {
        $statements = @((Get-SourceAst -Path $script:launcher).EndBlock.Statements)
        $texts = @($statements | ForEach-Object { $_.Extent.Text })
        $linux = @(0..($texts.Count - 1) | Where-Object { $texts[$_] -ceq 'if (-not $script:OnWindows) { exit (Invoke-Start) }' })
        $identity = @(0..($texts.Count - 1) | Where-Object { $texts[$_] -clike '$identity = *' })
        $linux.Count | Should -Be 1
        $linux[0] | Should -BeLessThan $identity[0]
        $texts[-1] | Should -BeExactly 'exit (Invoke-Start)'
        $texts | Should -Contain '$script:OnWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT'
    }

    It 'give every function a comment on the line above it' {
        $missing = foreach ($path in $script:sources) {
            $lines = [IO.File]::ReadAllLines($path)
            foreach ($function in (Get-SourceAst -Path $path).FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
                $line = $function.Extent.StartLineNumber
                if ($line -lt 2 -or $lines[$line - 2] -notmatch '^\s*#') { "$(Split-Path $path -Leaf): $($function.Name)" }
            }
        }
        $missing | Should -BeNullOrEmpty
    }
}

Describe 'Static guards' {
    It 'let the module define functions only, so importing it runs nothing, after it sets strict mode' {
        $statements = (Get-SourceAst -Path $script:module).EndBlock.Statements
        $statements[0].Extent.Text | Should -BeExactly 'Set-StrictMode -Version 3.0'
        $other = $statements | Where-Object {
            $_ -isnot [System.Management.Automation.Language.FunctionDefinitionAst] -and
            $_.Extent.Text -notin @('Set-StrictMode -Version 3.0', "`$ErrorActionPreference = 'Stop'")
        }
        $other | ForEach-Object { $_.Extent.Text } | Should -BeNullOrEmpty
    }

    It 'leave exits, dialogs and prompts in src to Start-PortableVM.ps1, and the administrator prompt to it and one function of the stick-check tool' {
        $others = @($script:sources | Where-Object { $_ -like (Join-Path $script:repoRoot 'src\*') -and $_ -ne $script:launcher })
        $others | Should -Contain $script:module
        foreach ($path in $others) {
            (Get-SourceAst -Path $path).FindAll({ $args[0] -is [System.Management.Automation.Language.ExitStatementAst] }, $true) | Should -BeNullOrEmpty
        }
        $dialogs = 'System\.Windows\.Forms|System\.Windows\.MessageBox|PresentationFramework|Microsoft\.VisualBasic|WScript\.Shell|Read-Host|\.UI\.Prompt|Out-GridView|RunAs'
        $compare = Join-Path $script:repoRoot 'tools\Compare-StickDryRun.ps1'
        $script:sources | Should -Contain $compare
        $script:sources | Where-Object { $_ -ne $script:launcher -and $_ -ne $compare -and [IO.File]::ReadAllText($_) -match $dialogs } | Should -BeNullOrEmpty
        # The stick-check tool runs itself again with administrator rights, once, and shows nothing else.
        $elevate = (Get-SourceAst -Path $compare).Find({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Invoke-CompareElevated' }, $true)
        [IO.File]::ReadAllText($compare).Replace($elevate.Extent.Text, '') | Should -Not -Match $dialogs
        ($elevate.Extent.Text -replace 'RunAs', '') | Should -Not -Match $dialogs
        ([regex]::Matches($elevate.Extent.Text, 'RunAs')).Count | Should -Be 1
    }

    It 'let only the adapters in the module read the PC or run programs' {
        $adapters = 'Invoke-PvmGetPartition', 'Invoke-PvmGetDiskPartition', 'Invoke-PvmGetDisk', 'Invoke-PvmGetProcess', 'Invoke-PvmGetHostSize', 'Invoke-PvmGetFreeSpace', 'Invoke-PvmTestProcess', 'Invoke-PvmGetDeviceGuard',
        'Invoke-PvmGetRegistryValue', 'Invoke-PvmNative', 'Invoke-PvmStartProcess', 'Invoke-PvmSetEnvironment', 'Invoke-PvmSleep',
        'Invoke-PvmTestAdministrator', 'Invoke-PvmEnterLock', 'Invoke-PvmExitLock', 'Invoke-PvmGetSignature'
        $reads = 'Get-Partition', 'Get-Disk', 'Get-Volume', 'Get-PhysicalDisk', 'Get-CimInstance', 'Get-WmiObject', 'Get-Process',
        'Get-ItemProperty', 'Get-ItemPropertyValue', 'Start-Process', 'Start-Sleep', 'Invoke-CimMethod', 'Invoke-WmiMethod', 'Get-AuthenticodeSignature'
        $ast = Get-SourceAst -Path $script:module
        $outside = Get-SourceCommand -Ast $ast | Where-Object {
            (($reads -contains $_.Name) -and $adapters -notcontains $_.Function) -or
            ($_.Operator -eq 'Ampersand' -and $_.Function -ne 'Invoke-PvmNative')
        }
        $outside | ForEach-Object { "$($_.Name) at line $($_.Line) in $($_.Function)" } | Should -BeNullOrEmpty
        # .NET types that reach processes, the registry or WMI directly.
        $types = $ast.FindAll({
                $args[0] -is [System.Management.Automation.Language.TypeExpressionAst] -or
                $args[0] -is [System.Management.Automation.Language.TypeConstraintAst]
            }, $true) | ForEach-Object { $_.TypeName.FullName }
        $types | Where-Object { $_ -match '(?i)Diagnostics\.Process|Win32\.Registry|^System\.Management(?!\.Automation)' } | Should -BeNullOrEmpty
    }

    It 'never change disks, partitions or volumes, nor delete VirtualBox media' -Tag 'WindowsOnly' {
        # Every Storage command that is not a Get, and the generic CIM and WMI writers.
        $storage = @(Get-Command -Module Storage -ErrorAction SilentlyContinue | Where-Object { $_.Verb -ne 'Get' } | ForEach-Object { $_.Name })
        $storage.Count | Should -BeGreaterThan 20
        $changes = $storage + @('Invoke-CimMethod', 'Invoke-WmiMethod', 'Set-CimInstance', 'Set-WmiInstance', 'Remove-CimInstance', 'Remove-WmiObject')
        $found = foreach ($path in $script:sources) {
            Get-SourceCommand -Ast (Get-SourceAst -Path $path) | Where-Object { $changes -contains $_.Name } |
                ForEach-Object { "$(Split-Path $path -Leaf): $($_.Name)" }
            if ([IO.File]::ReadAllText($path) -match '(?i)\b(diskpart|mountvol|bcdedit)(\.exe)?\b|--delete') { "$(Split-Path $path -Leaf): a disk tool or --delete" }
        }
        $found | Should -BeNullOrEmpty
    }

    It 'keep the inventory tool read-only' {
        $ast = Get-SourceAst -Path (Join-Path $script:repoRoot 'tools\Get-StickInventory.ps1')
        $writers = 'Set-Content', 'Add-Content', 'Out-File', 'New-Item', 'Remove-Item', 'Move-Item', 'Copy-Item', 'Rename-Item', 'Set-Item',
        'Set-ItemProperty', 'New-ItemProperty', 'Remove-ItemProperty', 'Clear-Content', 'Clear-Item', 'Start-Process', 'Invoke-Expression',
        'Export-Csv', 'Export-Clixml', 'Tee-Object', 'Start-Transcript', 'Set-Acl'
        Get-SourceCommand -Ast $ast | Where-Object { $writers -contains $_.Name } | ForEach-Object { $_.Name } | Should -BeNullOrEmpty
        $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FileRedirectionAst] }, $true) | Should -BeNullOrEmpty
        # The .NET members the tool calls, all of which only read; a new one is added here on purpose.
        $allowed = 'Close', 'Create', 'Equals', 'GetAttribute', 'GetFullPath', 'GetInvalidPathChars', 'GetType', 'IndexOfAny', 'IsPathRooted',
        'Load', 'Matches', 'new', 'ReadAllText', 'SelectNodes', 'ToLowerInvariant', 'Trim', 'TrimEnd'
        $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true) |
            ForEach-Object { $_.Member.Extent.Text } | Where-Object { $allowed -cnotcontains $_ } | Should -BeNullOrEmpty
    }

    It 'let the deploy tool delete only its own older copy, in one function, one file at a time and without recursion' {
        $ast = Get-SourceAst -Path (Join-Path $script:repoRoot 'tools\Deploy-PortableVM.ps1')
        $deletes = @($ast.FindAll({ $args[0] -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $args[0].Member.Extent.Text -eq 'Delete' }, $true))
        @($deletes | ForEach-Object { $_.Extent.Text -replace '\(.*', '' } | Sort-Object) | Should -BeExactly @('[IO.Directory]::Delete', '[IO.File]::Delete')
        @($deletes | ForEach-Object { Get-SourceFunctionName -Ast $_ } | Sort-Object -Unique) | Should -BeExactly @('Remove-DeployOwnCopy')
        $folderDelete = $deletes | Where-Object { $_.Extent.Text -like '`[IO.Directory`]*' }
        $folderDelete.Arguments.Count | Should -Be 2
        $folderDelete.Arguments[1].Extent.Text | Should -BeExactly '$false'
        # One caller, which names the folder only through the one fixed name.
        $calls = @(Get-SourceCommand -Ast $ast | Where-Object { $_.Name -eq 'Remove-DeployOwnCopy' })
        $calls.Count | Should -Be 1
        $calls[0].Function | Should -BeExactly 'Complete-DeployRemoval'
        $caller = $ast.Find({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Complete-DeployRemoval' }, $true)
        $caller.Extent.Text | Should -Match ([regex]::Escape('$folder = Join-Path $Target $RemovalFolderName'))
        $names = @($ast.FindAll({ $args[0] -is [System.Management.Automation.Language.AssignmentStatementAst] -and $args[0].Left.Extent.Text -eq '$RemovalFolderName' }, $true))
        $names.Count | Should -Be 1
        $names[0].Right.Extent.Text | Should -BeExactly "'Launcher.previous.remove'"
    }

    It 'keep the deploy tool from any other delete: no Remove-Item, Clear-* or -Force that replaces, and files written only through the safe write' {
        $ast = Get-SourceAst -Path (Join-Path $script:repoRoot 'tools\Deploy-PortableVM.ps1')
        Get-SourceCommand -Ast $ast | Where-Object { $_.Name -in 'Remove-Item', 'Clear-Content', 'Clear-Item' } | Should -BeNullOrEmpty
        # Besides the guarded delete above, a rename is the one change the tool makes by itself.
        @(Get-SourceFileChange -Ast $ast | Sort-Object) | Should -BeExactly @('Delete in Remove-DeployOwnCopy', 'Delete in Remove-DeployOwnCopy', 'Move in Rename-DeployItem')
        # Move-Item -Force would replace, and so delete, an existing file.
        $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandParameterAst] -and $args[0].ParameterName -eq 'Force' }, $true) |
            Where-Object { $_.Parent.GetCommandName() -ne 'Import-Module' -and $_.Parent.GetCommandName() -ne 'New-Item' -and $_.Parent.GetCommandName() -ne 'Get-ChildItem' } |
            ForEach-Object { "$($_.Parent.GetCommandName()) at line $($_.Extent.StartLineNumber)" } | Should -BeNullOrEmpty
        # The tool writes files only through the module's safe write; the one stream it opens, in
        # one of three ways for the engine and the system, checks access.
        @(Get-SourceFileWrite -Ast $ast | Sort-Object -Unique) |
            Should -BeExactly @('FileStream in Assert-DeployWriteAccess', 'FileSystemAclExtensions in Assert-DeployWriteAccess', 'Open in Assert-DeployWriteAccess')
        @(Get-SourceCommand -Ast $ast | Where-Object { $_.Name -eq 'Write-PvmFile' }).Count | Should -BeGreaterThan 0
        # The one attribute it sets is Hidden, on Start VM.desktop at the stick's root, in one
        # function; no other attribute of any file changes.
        $attributes = @($ast.FindAll({ $args[0] -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $args[0].Member.Extent.Text -match '(?i)\A(set_)?Attributes?\z|\ASetAttributes\z' }, $true))
        @($attributes | ForEach-Object { ($_.Extent.Text -replace '\(.*', '') + ' in ' + (Get-SourceFunctionName -Ast $_) }) | Should -BeExactly @('[IO.File]::SetAttributes in Write-DeployDesktopFile')
        $attributes[0].Arguments[0].Extent.Text | Should -BeExactly '$path'
        $attributes[0].Arguments[1].Extent.Text | Should -BeExactly '([IO.File]::GetAttributes($path) -bor [IO.FileAttributes]::Hidden)'
        $setter = $ast.Find({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Write-DeployDesktopFile' }, $true)
        @($setter.FindAll({ $args[0] -is [System.Management.Automation.Language.AssignmentStatementAst] -and $args[0].Left.Extent.Text -eq '$path' }, $true) | ForEach-Object { $_.Right.Extent.Text }) |
            Should -BeExactly @('Join-Path $Target $DesktopName')
        @($ast.FindAll({ $args[0] -is [System.Management.Automation.Language.AssignmentStatementAst] -and $args[0].Left.Extent.Text -match '(?i)\.Attributes\z' }, $true)) | Should -BeNullOrEmpty
        Get-SourceCommand -Ast $ast | Where-Object { $_.Name -in 'Set-ItemProperty', 'attrib', 'attrib.exe' } | Should -BeNullOrEmpty
    }

    It 'let the stick-check tool change the stick only through the deploy tool and the safe write of the settings' {
        $ast = Get-SourceAst -Path (Join-Path $script:repoRoot 'tools\Compare-StickDryRun.ps1')
        # It deletes, copies and renames nothing by itself, and writes files in one function, below
        # its output folder.
        Get-SourceFileChange -Ast $ast | Should -BeNullOrEmpty
        @(Get-SourceFileWrite -Ast $ast | Sort-Object -Unique) | Should -BeExactly @('WriteAllBytes in Save-CompareFile', 'WriteAllLines in Save-CompareFile')
        $commands = @(Get-SourceCommand -Ast $ast)
        $writers = 'Remove-Item', 'Rename-Item', 'Copy-Item', 'Clear-Content', 'Clear-Item', 'Set-Content', 'Add-Content', 'Out-File', 'Set-Item', 'Set-ItemProperty',
        'New-ItemProperty', 'Remove-ItemProperty', 'Tee-Object', 'Export-Csv', 'Export-Clixml', 'Start-Transcript', 'Set-Acl', 'Invoke-Expression'
        $commands | Where-Object { $writers -contains $_.Name } | ForEach-Object { $_.Name } | Should -BeNullOrEmpty
        @($commands | Where-Object { $_.Name -eq 'Save-CompareFile' } | ForEach-Object { $_.Function } | Sort-Object -Unique) | Should -BeExactly @('', 'Invoke-StickCompare', 'Write-CompareHypervisor')
        @($commands | Where-Object { $_.Name -eq 'New-Item' } | ForEach-Object { $_.Function }) | Should -BeExactly @('Get-CompareRunFolder')
        # Move-Item moves only the saved bytes of the settings, on the PC, into the run folder.
        $moves = @($ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] -and $args[0].GetCommandName() -eq 'Move-Item' }, $true))
        @($moves | ForEach-Object { Get-SourceFunctionName -Ast $_ } | Sort-Object) | Should -BeExactly @('Invoke-CompareCheck', 'Undo-CompareHypervisor')
        @($moves | ForEach-Object { $_.Extent.Text -replace ' -Destination .*', '' } | Sort-Object) | Should -BeExactly @('Move-Item -LiteralPath $pending', 'Move-Item -LiteralPath $PendingPath')
        # The stick changes only through the safe write of the settings and the deploy tool.
        @($commands | Where-Object { $_.Name -eq 'Write-PvmFile' } | ForEach-Object { $_.Function } | Sort-Object) | Should -BeExactly @('Undo-CompareHypervisor', 'Write-CompareHypervisor')
        @($commands | Where-Object { $_.Operator -eq 'Ampersand' } | ForEach-Object { $_.Function } | Sort-Object -Unique) | Should -BeExactly @('Invoke-CompareDeploy', 'Invoke-CompareGit', 'Invoke-CompareLauncher')
        @($commands | Where-Object { $_.Name -eq 'Start-Process' } | ForEach-Object { $_.Function }) | Should -BeExactly @('Invoke-CompareElevated')
        $functions = @{}
        foreach ($definition in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) { $functions[$definition.Name] = $definition.Extent.Text }
        $functions['Invoke-CompareLauncher'] | Should -Match ([regex]::Escape("-File `$script -DryRun *>&1"))
        $functions['Invoke-CompareDeploy'] | Should -Match ([regex]::Escape("'tools\Deploy-PortableVM.ps1'"))
        $functions['Invoke-CompareDeploy'] | Should -Not -Match 'MigrateSettings'
    }

    It 'keep the stick check read-only: it writes, moves, deletes and starts nothing' {
        $path = Join-Path $script:repoRoot 'tools\Test-StickState.ps1'
        $ast = Get-SourceAst -Path $path
        Get-SourceFileChange -Ast $ast | Should -BeNullOrEmpty
        Get-SourceFileWrite -Ast $ast | Should -BeNullOrEmpty
        $forbidden = 'Set-Content', 'Add-Content', 'Out-File', 'New-Item', 'Remove-Item', 'Move-Item', 'Copy-Item', 'Rename-Item', 'Set-Item',
        'Set-ItemProperty', 'New-ItemProperty', 'Remove-ItemProperty', 'Clear-Content', 'Clear-Item', 'Start-Process', 'Invoke-Expression',
        'Export-Csv', 'Export-Clixml', 'Tee-Object', 'Start-Transcript', 'Set-Acl', 'Write-PvmFile', 'Write-PvmLog', 'Invoke-PortableVM',
        'Invoke-PvmLaunch', 'Set-PvmDiskDescriptor', 'Save-PvmFileChange', 'Move-PvmOldLog', 'Save-CompareFile', 'Invoke-StickCompare',
        'Invoke-CompareCheck', 'Invoke-CompareDeploy', 'Invoke-CompareLauncher', 'Invoke-CompareElevated', 'Write-CompareHypervisor', 'Undo-CompareHypervisor'
        $commands = @(Get-SourceCommand -Ast $ast)
        $commands | Where-Object { $forbidden -contains $_.Name } | ForEach-Object { "$($_.Name) at line $($_.Line)" } | Should -BeNullOrEmpty
        # It runs no program, and dot-sources only the shared stick tools, which the zip ships too.
        @($commands | Where-Object { $_.Operator -eq 'Ampersand' }) | Should -BeNullOrEmpty
        @($commands | Where-Object { $_.Operator -eq 'Dot' } | ForEach-Object { $_.Function }) | Should -BeExactly @('')
        [IO.File]::ReadAllText($path) | Should -Match ([regex]::Escape(". (Join-Path `$PSScriptRoot 'StickTools.ps1')"))
    }

    It 'keep the shared stick tools read-only, without parameters, and running nothing by themselves' {
        $path = Join-Path $script:repoRoot 'tools\StickTools.ps1'
        $ast = Get-SourceAst -Path $path
        Get-SourceFileChange -Ast $ast | Should -BeNullOrEmpty
        Get-SourceFileWrite -Ast $ast | Should -BeNullOrEmpty
        # Its param block only carries the analyzer's notes; a parameter would reset a tool's own.
        @($ast.ParamBlock.Parameters) | Should -BeNullOrEmpty
        # At the top only assignments and function definitions, so dot-sourcing it runs nothing.
        @($ast.EndBlock.Statements | Where-Object { $_ -isnot [System.Management.Automation.Language.AssignmentStatementAst] -and
                $_ -isnot [System.Management.Automation.Language.FunctionDefinitionAst] } | ForEach-Object { $_.Extent.Text }) | Should -BeNullOrEmpty
        $forbidden = 'Set-Content', 'Add-Content', 'Out-File', 'New-Item', 'Remove-Item', 'Move-Item', 'Copy-Item', 'Rename-Item', 'Set-Item',
        'Set-ItemProperty', 'New-ItemProperty', 'Remove-ItemProperty', 'Clear-Content', 'Clear-Item', 'Start-Process', 'Invoke-Expression',
        'Export-Csv', 'Export-Clixml', 'Tee-Object', 'Start-Transcript', 'Set-Acl', 'Write-PvmFile', 'Write-PvmLog', 'Save-PvmFileChange'
        $commands = @(Get-SourceCommand -Ast $ast)
        $commands | Where-Object { $forbidden -contains $_.Name } | ForEach-Object { "$($_.Name) at line $($_.Line)" } | Should -BeNullOrEmpty
        @($commands | Where-Object { $_.Operator -eq 'Ampersand' -or $_.Operator -eq 'Dot' }) | Should -BeNullOrEmpty
    }

    It 'let the setup tool write on the stick only its new settings file and, when asked, host I/O cache in the .vbox, through the safe write, and elsewhere only its copy on the PC' {
        $ast = Get-SourceAst -Path (Join-Path $script:repoRoot 'tools\New-StickSettings.ps1')
        Get-SourceFileChange -Ast $ast | Should -BeNullOrEmpty
        @(Get-SourceFileWrite -Ast $ast | Sort-Object -Unique) | Should -BeExactly @('WriteAllBytes in Save-SetupFile')
        $commands = @(Get-SourceCommand -Ast $ast)
        @($commands | Where-Object { $_.Name -eq 'Write-PvmFile' } | ForEach-Object { $_.Function }) | Should -BeExactly @('Invoke-StickSetup')
        @($commands | Where-Object { $_.Name -eq 'Save-SetupFile' } | ForEach-Object { $_.Function }) | Should -BeExactly @('Invoke-StickSetup')
        # The one change it makes to a VM file, after an explicit switch: host I/O cache on, through
        # the safe write with copies.
        @($commands | Where-Object { $_.Name -eq 'Save-PvmFileChange' } | ForEach-Object { $_.Function }) | Should -BeExactly @('Set-SetupHostIOCache')
        @($commands | Where-Object { $_.Name -eq 'Set-SetupHostIOCache' } | ForEach-Object { $_.Function }) | Should -BeExactly @('Invoke-StickSetup')
        $forbidden = 'Set-Content', 'Add-Content', 'Out-File', 'New-Item', 'Remove-Item', 'Move-Item', 'Copy-Item', 'Rename-Item', 'Set-Item',
        'Set-ItemProperty', 'New-ItemProperty', 'Remove-ItemProperty', 'Clear-Content', 'Clear-Item', 'Start-Process', 'Invoke-Expression',
        'Export-Csv', 'Export-Clixml', 'Tee-Object', 'Start-Transcript', 'Set-Acl', 'Invoke-PortableVM', 'Invoke-PvmLaunch',
        'Set-PvmDiskDescriptor', 'Invoke-PvmNative', 'Invoke-PvmStartProcess', 'Invoke-StickCompare', 'Invoke-CompareCheck', 'Invoke-CompareDeploy'
        $commands | Where-Object { $forbidden -contains $_.Name } | ForEach-Object { "$($_.Name) at line $($_.Line)" } | Should -BeNullOrEmpty
        # It runs no program, and dot-sources only the shared stick tools, which the zip ships too.
        @($commands | Where-Object { $_.Operator -eq 'Ampersand' }) | Should -BeNullOrEmpty
        @($commands | Where-Object { $_.Operator -eq 'Dot' } | ForEach-Object { $_.Function }) | Should -BeExactly @('')
        $text = [IO.File]::ReadAllText((Join-Path $script:repoRoot 'tools\New-StickSettings.ps1'))
        $text | Should -Match ([regex]::Escape(". (Join-Path `$PSScriptRoot 'StickTools.ps1')"))
    }

    It 'catch the ways a source could change or write a file past the safe write: <Code>' -ForEach @(
        @{ Code = 'function F { ([IO.FileInfo]$p).Delete() }'; Change = 'Delete in F'; Write = '' }
        @{ Code = 'function F { (Get-Item -LiteralPath $p).Delete() }'; Change = 'Delete in F'; Write = '' }
        @{ Code = 'function F { $item.MoveTo($q) }'; Change = 'MoveTo in F'; Write = '' }
        @{ Code = 'function F { [IO.Directory]::Move($p, $q) }'; Change = 'Move in F'; Write = '' }
        @{ Code = 'function F { [System.IO.File]::Replace($a, $b, $c) }'; Change = 'Replace in F'; Write = '' }
        @{ Code = 'function F { [IO.File]::Open($p, ''Create'') }'; Change = ''; Write = 'Open in F' }
        @{ Code = 'function F { [System.IO.File]::WriteAllText($p, ''x'') }'; Change = ''; Write = 'WriteAllText in F' }
        @{ Code = 'function F { New-Object IO.FileStream $p, Create }'; Change = ''; Write = 'FileStream in F' }
        @{ Code = 'function F { [System.IO.FileStream]::new($p, ''Create'') }'; Change = ''; Write = 'FileStream in F' }
        @{ Code = 'function F { [IO.StreamWriter]::new($p) }'; Change = ''; Write = 'StreamWriter in F' }
        @{ Code = 'function F { [System.IO.FileSystemAclExtensions]::Create($i, ''Create'', $r, ''None'', 4096, ''None'', $null) }'; Change = ''; Write = 'FileSystemAclExtensions in F' }
        @{ Code = 'function F { ''x'' > $p }'; Change = ''; Write = 'redirection in F' }
        @{ Code = 'function F { ''x'' | Set-Content -LiteralPath $p }'; Change = ''; Write = 'Set-Content in F' }
        @{ Code = 'function F { ''x'' > $null; $text.Replace(''a'', ''b'') }'; Change = ''; Write = '' }
    ) {
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($Code, [ref]$null, [ref]$null)
        @(Get-SourceFileChange -Ast $ast) | Should -BeExactly @(@($Change) | Where-Object { $_ })
        @(Get-SourceFileWrite -Ast $ast) | Should -BeExactly @(@($Write) | Where-Object { $_ })
    }

    It 'branch on -DryRun in the module only where a dry run must differ' {
        # A new branch needs a change of this map on purpose.
        $counts = @{}
        foreach ($node in (Get-SourceAst -Path $script:module).FindAll({
                    ($args[0] -is [System.Management.Automation.Language.VariableExpressionAst] -and $args[0].VariablePath.UserPath -eq 'DryRun' -and
                    $args[0].Parent -isnot [System.Management.Automation.Language.ParameterAst]) -or
                    ($args[0] -is [System.Management.Automation.Language.MemberExpressionAst] -and
                    $args[0].Member -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $args[0].Member.Value -eq 'DryRun')
                }, $true)) {
            for ($parent = $node.Parent; $null -ne $parent -and $parent -isnot [System.Management.Automation.Language.FunctionDefinitionAst]; $parent = $parent.Parent) {}
            $name = if ($parent) { $parent.Name } else { '' }
            $counts[$name] = 1 + [int]$counts[$name]
        }
        $expected = @{ 'Invoke-PvmStopUnlessDryRun' = 1; 'Confirm-PvmResume' = 1; 'Confirm-PvmLeftoverFix' = 1; 'Invoke-PvmVMware' = 4; 'Invoke-PvmVirtualBox' = 3; 'Invoke-PortableVM' = 4; 'Grant-PvmDiskAccess' = 1 }
        @($counts.Keys | Sort-Object | ForEach-Object { "$_=$($counts[$_])" }) | Should -BeExactly @($expected.Keys | Sort-Object | ForEach-Object { "$_=$($expected[$_])" })
    }

    It 'keep the mutex and the rights check in their helpers' {
        foreach ($case in @(
                @{ Path = $script:module; Pattern = 'Threading\.Mutex|MutexRights|AbandonedMutexException'; Allowed = @('Enter-PvmMutex') }
                @{ Path = $script:module; Pattern = 'Security\.Principal'; Allowed = @('Invoke-PvmTestAdministrator') }
                @{ Path = $script:launcher; Pattern = 'Threading\.Mutex|MutexRights'; Allowed = @('Test-LockHeld') }
                # '' is the administrator-rights block at the script's top level.
                @{ Path = $script:launcher; Pattern = 'Security\.Principal'; Allowed = @('Test-Administrator', '') }
            )) {
            $places = foreach ($type in (Get-SourceAst -Path $case.Path).FindAll({
                        $args[0] -is [System.Management.Automation.Language.TypeExpressionAst] -or $args[0] -is [System.Management.Automation.Language.TypeConstraintAst]
                    }, $true)) {
                if ($type.TypeName.FullName -notmatch $case.Pattern) { continue }
                for ($parent = $type.Parent; $null -ne $parent -and $parent -isnot [System.Management.Automation.Language.FunctionDefinitionAst]; $parent = $parent.Parent) {}
                if ($parent) { $parent.Name } else { '' }
            }
            @($places).Count | Should -BeGreaterThan 0
            @($places | Where-Object { $case.Allowed -notcontains $_ }) | Should -BeNullOrEmpty
        }
    }

    It 'let the module delete only the copies of its safe writes, and move or swap a file only to put the log aside, in the safe write and in the guided fix' {
        $ast = Get-SourceAst -Path $script:module
        Get-SourceCommand -Ast $ast | Where-Object { $_.Name -in 'Remove-Item', 'Move-Item', 'Rename-Item', 'Clear-Content', 'Clear-Item' } |
            ForEach-Object { "$($_.Name) at line $($_.Line)" } | Should -BeNullOrEmpty
        # A new place that deletes, moves, copies or swaps a file needs a change of this map on purpose.
        @(Get-SourceFileChange -Ast $ast | Sort-Object) | Should -BeExactly @('Delete in Remove-PvmWriteCopy', 'Move in Move-PvmLeftoverFile', 'Move in Move-PvmOldLog', 'Move in Write-PvmFile', 'Replace in Switch-PvmFile')
        # The guided fix moves files only through Repair-PvmLeftover, which checks each move
        # against the file whose write was cut off and its two copies, and runs only after a Yes.
        @(Get-SourceCommand -Ast $ast | Where-Object { $_.Name -eq 'Move-PvmLeftoverFile' } | ForEach-Object { $_.Function } | Sort-Object -Unique) | Should -BeExactly @('Repair-PvmLeftover')
        @(Get-SourceCommand -Ast $ast | Where-Object { $_.Name -eq 'Repair-PvmLeftover' } | ForEach-Object { $_.Function }) | Should -BeExactly @('Assert-PvmNoWrittenLeftover')
    }

    It 'let the module write files only through Write-PvmFile, the log aside' {
        # The streams of the log, of the check of its format and of the safe write itself.
        @(Get-SourceFileWrite -Ast (Get-SourceAst -Path $script:module) | Sort-Object -Unique) |
            Should -BeExactly @('FileStream in Open-PvmAppendStream', 'FileStream in Test-PvmLogFormat', 'FileStream in Write-PvmFile',
                'FileSystemAclExtensions in Open-PvmAppendStream')
    }

    It 'end in the script''s one trap, logged with its details and shown, with exit code 1, what no step of the script handles' {
        $traps = @((Get-SourceAst -Path $script:launcher).EndBlock.Traps | Where-Object { $_ })
        $traps.Count | Should -Be 1
        $last = $traps[0].Body.Statements[-1]
        $last | Should -BeOfType ([System.Management.Automation.Language.ExitStatementAst])
        $last.Pipeline.Extent.Text | Should -BeExactly '1'
        $traps[0].Body.Statements[0].Extent.Text | Should -BeExactly '$script:AskingForRights = $false'
        $traps[0].Body.Statements[1].Extent.Text | Should -BeExactly '$message = "Unexpected error in Start-PortableVM.ps1: $($_.Exception.Message)"'
        # The error is logged with its details, the message says when that failed, and a failure of
        # the log line itself cannot end the trap before its message and exit code.
        $traps[0].Body.Statements[2].Extent.Text | Should -BeExactly '$problem = try { Add-StopLine -Message $message -ErrorRecord $_ } catch { Get-ErrorCause -Exception $_.Exception }'
        $traps[0].Body.Statements[3].Extent.Text | Should -BeExactly '$message = Add-LogNote -Message $message -Problem $problem'
        $commands = @($traps[0].Body.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true))
        @($commands | Where-Object { $_.GetCommandName() -eq 'Show-Message' }).Count | Should -Be 1
    }

    It 'word every log cause after "because" in the module through Format-PvmBecause' {
        # A new sentence with a cause after "because" needs a change of these counts on purpose.
        # Errors go through Format-PvmBecause, also in Get-PvmWriteCause and the guided fix's $cause.
        # Format-PvmDescriptorReason and the VM size's $Why word reasons that are no errors.
        $text = [IO.File]::ReadAllText($script:module)
        [regex]::Matches($text, 'because \$').Count | Should -Be 7
        [regex]::Matches($text, 'VM size left as it is, because \$Why\.').Count | Should -Be 1
        [regex]::Matches($text, 'because \$\((Format-PvmBecause -Cause|Get-PvmWriteCause -ErrorRecord|Format-PvmDescriptorReason -Kinds) ').Count | Should -Be 5
        [regex]::Matches($text, '\$cause = Format-PvmBecause -Cause \(Get-PvmPathCause -Path \$step\.Path -ErrorRecord \$_\)').Count | Should -Be 1
    }

    It 'check the lock in the script before its administrator-rights block, and end the script there when another run holds it' {
        $statements = @((Get-SourceAst -Path $script:launcher).EndBlock.Statements)
        $texts = @($statements | ForEach-Object { $_.Extent.Text })
        $request = @(0..($texts.Count - 1) | Where-Object { $texts[$_] -ceq '$busy = Invoke-RightsRequest' })
        $identity = @(0..($texts.Count - 1) | Where-Object { $texts[$_] -clike '$identity = *' })
        $request.Count | Should -Be 1
        $identity.Count | Should -Be 1
        $request[0] | Should -BeLessThan $identity[0]
        $check = $statements[$request[0] + 1]
        $check | Should -BeOfType ([System.Management.Automation.Language.IfStatementAst])
        $check.Clauses[0].Item1.Extent.Text | Should -BeExactly '$null -ne $busy'
        $end = $check.Clauses[0].Item2.Statements[-1]
        $end | Should -BeOfType ([System.Management.Automation.Language.ExitStatementAst])
        $end.Pipeline.Extent.Text | Should -BeExactly '$busy.ExitCode'
    }

    It 'append a log text in one write that other launcher processes cannot break up: <Function>' -ForEach @(
        @{ File = 'src\PortableVM.psm1'; Function = 'Write-PvmLog'; Open = 'Open-PvmAppendStream'; Encoding = 'Get-PvmAnsiEncoding' }
        @{ File = 'src\Start-PortableVM.ps1'; Function = 'Add-LogLine'; Open = 'Open-AppendStream'; Encoding = 'Get-AnsiEncoding' }
    ) {
        $name = $Function
        $definition = (Get-SourceAst -Path (Join-Path $script:repoRoot $File)).Find({
                $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq $name
            }, $true)
        $definition | Should -Not -BeNullOrEmpty
        $members = @($definition.FindAll({ $args[0] -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true))
        @(Get-SourceCommand -Ast $definition | Where-Object { $_.Name -eq $Open }).Count | Should -Be 1
        @(Get-SourceFileWrite -Ast $definition) | Should -BeNullOrEmpty
        $writes = @($members | Where-Object { $_.Member.Extent.Text -match '^(Write|WriteByte|BeginWrite|WriteAsync|Flush|(Append|Write)All(Text|Lines|Bytes))$' })
        @($writes | ForEach-Object { $_.Extent.Text }) | Should -BeExactly @('$stream.Write($bytes, 0, $bytes.Length)')
        # The one write runs once: no loop and no script block lies around it.
        for ($parent = $writes[0].Parent; -not [object]::ReferenceEquals($parent, $definition); $parent = $parent.Parent) {
            $parent | Should -Not -BeOfType ([System.Management.Automation.Language.LoopStatementAst])
            $parent | Should -Not -BeOfType ([System.Management.Automation.Language.ScriptBlockExpressionAst])
        }
        # The text of all lines of the message becomes the bytes of that write.
        @($members | Where-Object { $_.Member.Extent.Text -eq 'GetBytes' } | ForEach-Object { $_.Extent.Text }) | Should -BeExactly @("($Encoding).GetBytes(`$text + `"``r``n`")")
        Get-SourceCommand -Ast $definition | Where-Object { $_.Name -in 'Add-Content', 'Set-Content', 'Out-File', 'Tee-Object' } | Should -BeNullOrEmpty
    }

    It 'open the log only to append, sharing it with other writers and with the move aside: <Function>' -ForEach @(
        @{ File = 'src\PortableVM.psm1'; Function = 'Open-PvmAppendStream' }
        @{ File = 'src\Start-PortableVM.ps1'; Function = 'Open-AppendStream' }
    ) {
        $name = $Function
        $definition = (Get-SourceAst -Path (Join-Path $script:repoRoot $File)).Find({
                $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq $name
            }, $true)
        $definition | Should -Not -BeNullOrEmpty
        # Other writers may append, and a run may move the log aside, while the file is open.
        @($definition.FindAll({ $args[0] -is [System.Management.Automation.Language.AssignmentStatementAst] -and $args[0].Left.Extent.Text -eq '$share' }, $true) |
                ForEach-Object { $_.Right.Extent.Text }) | Should -BeExactly @('[IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete')
        $opens = @($definition.FindAll({ $args[0] -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $args[0].Member.Extent.Text -in 'new', 'Create' }, $true) |
                Where-Object { $_.Expression.TypeName.FullName -in 'IO.FileStream', 'System.IO.FileSystemAclExtensions' })
        # .NET Framework, .NET on Windows, and .NET elsewhere.
        @($opens | ForEach-Object { $_.Expression.TypeName.FullName }) | Should -BeExactly @('IO.FileStream', 'System.IO.FileSystemAclExtensions', 'IO.FileStream')
        foreach ($open in $opens) {
            $open.Arguments[1].Extent.Text | Should -BeExactly '[IO.FileMode]::Append'
            $open.Arguments[3].Extent.Text | Should -BeExactly '$share'
        }
        # On Windows the handle may only append, so Windows writes each write at the end in one piece.
        $opens[0].Arguments[2].Extent.Text | Should -BeExactly '[Security.AccessControl.FileSystemRights]::AppendData'
        $opens[1].Arguments[2].Extent.Text | Should -BeExactly '[Security.AccessControl.FileSystemRights]::AppendData'
    }

    It 'remove PVM_TEST in the script only at its top level, so that a test that calls one of its functions keeps it' {
        $removes = @(Get-SourceCommand -Ast (Get-SourceAst -Path $script:launcher) | Where-Object { $_.Name -eq 'Remove-Item' })
        $removes.Count | Should -BeGreaterThan 0
        $removes | Where-Object { $_.Function -ne '' } | ForEach-Object { "Remove-Item in $($_.Function)" } | Should -BeNullOrEmpty
    }

    It 'show dialogs in the script only from Show-Dialog and Show-Question' {
        $places = foreach ($node in (Get-SourceAst -Path $script:launcher).FindAll({
                    (($args[0] -is [System.Management.Automation.Language.TypeExpressionAst] -or $args[0] -is [System.Management.Automation.Language.TypeConstraintAst]) -and
                    $args[0].TypeName.FullName -match 'Windows\.Forms') -or
                    ($args[0] -is [System.Management.Automation.Language.CommandAst] -and $args[0].GetCommandName() -eq 'Add-Type')
                }, $true)) {
            for ($parent = $node.Parent; $null -ne $parent -and $parent -isnot [System.Management.Automation.Language.FunctionDefinitionAst]; $parent = $parent.Parent) {}
            if ($parent) { $parent.Name } else { '' }
        }
        @($places).Count | Should -BeGreaterThan 0
        @($places | Where-Object { $_ -notin 'Show-Dialog', 'Show-Question' }) | Should -BeNullOrEmpty
    }
}

Describe 'The checks script' {
    BeforeAll {
        # Load Get-PesterProblem from tests\run-checks.ps1 by its syntax tree, so the script itself
        # does not run.
        $checks = Get-SourceAst -Path (Join-Path $script:repoRoot 'tests\run-checks.ps1')
        $definition = $checks.Find({
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-PesterProblem'
            }, $true)
        . ([scriptblock]::Create($definition.Extent.Text))
        $script:noResult = 'Pester: the run returned no result*'
        # Return a Pester result with these counts; every count not given is 0.
        $script:newResult = {
            param([hashtable]$Counts)
            $result = [ordered]@{
                PassedCount = 0; FailedCount = 0; SkippedCount = 0
                FailedBlocksCount = 0; FailedContainersCount = 0
            }
            foreach ($name in $Counts.Keys) { $result[$name] = $Counts[$name] }
            [pscustomobject]$result
        }
    }

    It 'fails a run that returned no result' {
        @(Get-PesterProblem -Result $null) | Should -HaveCount 1
        Get-PesterProblem -Result $null | Should -BeLike $script:noResult
        Get-PesterProblem -Result ([pscustomobject]@{}) | Should -BeLike $script:noResult
        Get-PesterProblem -Result @() | Should -BeLike $script:noResult
    }

    It 'passes a run in which tests passed and none failed' {
        Get-PesterProblem -Result (& $script:newResult @{ PassedCount = 3 }) | Should -BeNullOrEmpty
        Get-PesterProblem -Result (& $script:newResult @{ PassedCount = 3; SkippedCount = 1 }) | Should -BeNullOrEmpty
    }

    It 'fails a run with a failed test, a failed block or container, or no test passed' {
        Get-PesterProblem -Result (& $script:newResult @{ PassedCount = 3; FailedCount = 1 }) | Should -BeLike '*1 test(s) failed*'
        Get-PesterProblem -Result (& $script:newResult @{ PassedCount = 3; FailedBlocksCount = 1 }) | Should -BeLike '*FailedBlocks=1*'
        Get-PesterProblem -Result (& $script:newResult @{ PassedCount = 3; FailedContainersCount = 1 }) | Should -BeLike '*FailedContainers=1*'
        Get-PesterProblem -Result (& $script:newResult @{}) | Should -BeExactly 'Pester: no test passed.'
    }

    It 'fails a run with a skipped test only with -FailOnSkip' {
        $skipped = & $script:newResult @{ PassedCount = 3; SkippedCount = 2 }
        Get-PesterProblem -Result $skipped -FailOnSkip | Should -BeLike '*2 test(s) skipped*'
    }

    It 'fails the script on every line Get-PesterProblem returns' {
        # run-checks.ps1 sets its exit code from what Get-PesterProblem returns.
        $text = [IO.File]::ReadAllText((Join-Path $script:repoRoot 'tests\run-checks.ps1'))
        $text | Should -Match '\$problems = @\(Get-PesterProblem -Result \$result -FailOnSkip:\$FailOnSkip\)'
        $text | Should -Match '(?s)if \(\$problems\.Count -gt 0\) \{\s+\$problems\s+\$failed = \$true'
    }
}

Describe 'Example settings' {
    BeforeAll {
        $script:settings = Import-PowerShellDataFile -LiteralPath $script:example
        Import-Module $script:module -Force
        $script:schema = @(Get-PvmSettingSchema | ForEach-Object { $_.Name })
        Remove-Module PortableVM
    }

    It 'has exactly the keys of settings schema 2, those the VM''s files give and the fixed VM size as comments, and not the keys no longer used' {
        $fromVm = 'VirtualBoxVmUuid', 'VirtualBoxDisk', 'VMwareDisk', 'VmCpus', 'VmMemoryGB'
        # HideDataPartition and ProtectBootArea do nothing; the schema keeps them so that a file that
        # names them passes.
        $unused = @('HideDataPartition', 'ProtectBootArea')
        (@($script:settings.Keys | Sort-Object) -join ', ') | Should -BeExactly (@($script:schema | Where-Object { $fromVm -notcontains $_ -and $unused -notcontains $_ } | Sort-Object) -join ', ')
        $text = [IO.File]::ReadAllText($script:example)
        foreach ($key in $fromVm) { $text | Should -Match ('(?m)^    #' + $key + ' +=') }
        foreach ($key in $unused) { $text | Should -Not -Match $key }
    }

    It 'names only keys of the schema where the module reads a setting' {
        # The module reads every setting as $settings['Key'].
        $source = Get-Content -LiteralPath $script:module -Raw
        $read = @([regex]::Matches($source, "(?i)\`$settings\['(\w+)'\]") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
        $read.Count | Should -BeGreaterThan 10
        $read | Where-Object { $script:schema -notcontains $_ } | Should -BeNullOrEmpty
    }

    It 'holds a signature no disk can match, which the settings check refuses until real values are in' {
        # The launcher compares the setting with the disk's signature as 8 hex digits, or 'none'.
        $script:settings.StickMbrSignature | Should -Not -Match '^([0-9A-Fa-f]{8}|none)$'
    }

    It 'uses the synthetic 5ca1ab1e UUID' {
        [IO.File]::ReadAllText($script:example) | Should -Match "(?m)^    #VirtualBoxVmUuid = '5ca1ab1e-"
    }
}

Describe 'Find-PrivateData' -Tag 'WindowsOnly' {
    BeforeAll {
        # Find-PrivateData reads every denylist the standard's hooks read; these tests give it an
        # empty global git configuration and per-user folder, so no list of this PC is read.
        $script:previousEnv = @{ GIT_CONFIG_GLOBAL = $env:GIT_CONFIG_GLOBAL; XDG_CONFIG_HOME = $env:XDG_CONFIG_HOME; PRIVACY_DENYLIST = $env:PRIVACY_DENYLIST }
        $script:emptyGlobal = Join-Path $TestDrive 'empty.gitconfig'
        [IO.File]::WriteAllText($script:emptyGlobal, '')
        $env:GIT_CONFIG_GLOBAL = $script:emptyGlobal
        $env:XDG_CONFIG_HOME = Join-Path $TestDrive 'xdg'
        $env:PRIVACY_DENYLIST = $null
    }

    AfterAll {
        foreach ($name in $script:previousEnv.Keys) { Set-Item -Path "env:$name" -Value $script:previousEnv[$name] }
    }

    It 'reads the lists that git config names in privacy.denylist and the per-user list, as the standard''s hooks do' {
        $sample = Join-Path $TestDrive 'find-config-list'
        Initialize-SampleRepository -Path $sample -Files @{ 'configured.txt' = "made by $script:sampleName"; 'peruser.txt' = 'made by Peruser Name' }
        Invoke-SampleGit -Path $sample -Arguments @('add', '-A')
        $list = Join-Path $TestDrive 'configured-denylist'
        [IO.File]::WriteAllText($list, "# a comment`n$script:sampleName`n", $script:utf8)
        Invoke-SampleGit -Path $sample -Arguments @('config', 'privacy.denylist', ($list -replace '\\', '/'))
        $null = New-Item -ItemType Directory -Path (Join-Path $env:XDG_CONFIG_HOME 'git-privacy') -Force
        [IO.File]::WriteAllText((Join-Path $env:XDG_CONFIG_HOME 'git-privacy\denylist'), "Peruser Name`n", $script:utf8)
        $result = Invoke-FindPrivateData -Path $sample
        $result.ExitCode | Should -Be 1
        $text = $result.Lines -join "`n"
        $text | Should -Match 'is in index: configured\.txt'
        $text | Should -Match 'is in index: peruser\.txt'
        $text.Contains($script:sampleName) | Should -BeFalse
        Remove-Item -LiteralPath (Join-Path $env:XDG_CONFIG_HOME 'git-privacy\denylist')
    }

    It 'finds a denylisted name outside ASCII in contents, file names, messages and ref names, and never prints it' {
        $sample = Join-Path $TestDrive 'find-name'
        Initialize-SampleRepository -Path $sample -Files @{
            'notes.txt'              = "made by $script:sampleName"
            "$script:sampleName.txt" = 'nothing private inside'
        }
        Invoke-SampleGit -Path $sample -Arguments @('add', '-A')
        Invoke-SampleGit -Path $sample -Arguments @('commit', '-q', '-m', "note for $script:sampleName")
        Invoke-SampleGit -Path $sample -Arguments @('branch', "feat/$script:sampleName")
        [IO.File]::WriteAllText((Join-Path $sample '.git\info\privacy-denylist'), "$script:sampleName`n", $script:utf8)
        $result = Invoke-FindPrivateData -Path $sample
        $result.ExitCode | Should -Be 1
        $text = $result.Lines -join "`n"
        $text | Should -Match 'is in index: notes\.txt'
        $text | Should -Match 'is in index path: <value>\.txt'
        $text | Should -Match 'is in message of commit [0-9a-f]+'
        $text | Should -Match 'is in a ref name'
        $text.Contains($script:sampleName) | Should -BeFalse
    }

    It 'matches a number from the settings only as a whole number, and skips short ones' {
        $sample = Join-Path $TestDrive 'find-number'
        Initialize-SampleRepository -Path $sample -Files @{
            'whole.txt'  = 'size 1234567890 sectors'
            'longer.txt' = 'id 912345678901 and start 2048'
        }
        Invoke-SampleGit -Path $sample -Arguments @('add', '-A')
        # Written after the add, so the settings file stays untracked, as the real one does.
        $null = New-Item -ItemType Directory -Path (Join-Path $sample 'Launcher')
        [IO.File]::WriteAllText((Join-Path $sample 'Launcher\settings.psd1'), '@{ StickSectors = 1234567890; DataPartitionStart = 2048 }', $script:utf8)
        $result = Invoke-FindPrivateData -Path $sample
        $result.ExitCode | Should -Be 1
        $text = $result.Lines -join "`n"
        $text | Should -Match 'a value of StickSectors is in index: whole\.txt'
        $text | Should -Not -Match 'longer\.txt'
        $text | Should -Not -Match 'DataPartitionStart'
    }

    It 'reads LauncherData\settings.psd1 too, and finds the VM''s and the guest''s names but not the neutral defaults' {
        $sample = Join-Path $TestDrive 'find-names'
        Initialize-SampleRepository -Path $sample -Files @{
            'vm.txt'      = 'started Test Machine today'
            'guest.txt'   = 'the guest is Sample OS'
            'neutral.txt' = 'the VM and the guest'
        }
        Invoke-SampleGit -Path $sample -Arguments @('add', '-A')
        $null = New-Item -ItemType Directory -Path (Join-Path $sample 'LauncherData')
        [IO.File]::WriteAllText((Join-Path $sample 'LauncherData\settings.psd1'), "@{ SchemaVersion = 2; VmDisplayName = 'Test Machine'; GuestName = 'Sample OS' }", $script:utf8)
        $result = Invoke-FindPrivateData -Path $sample
        $result.ExitCode | Should -Be 1
        $text = $result.Lines -join "`n"
        $text | Should -Match 'a value of VmDisplayName is in index: vm\.txt'
        $text | Should -Match 'a value of GuestName is in index: guest\.txt'
        $text | Should -Not -Match 'neutral\.txt'

        [IO.File]::WriteAllText((Join-Path $sample 'LauncherData\settings.psd1'), "@{ SchemaVersion = 2; VmDisplayName = 'the VM'; GuestName = 'the guest' }", $script:utf8)
        (Invoke-FindPrivateData -Path $sample).ExitCode | Should -Be 0
    }

    It 'reads a settings file saved as UTF-8 without a byte order mark as UTF-8, so a name outside ASCII is found' {
        $sample = Join-Path $TestDrive 'find-utf8'
        Initialize-SampleRepository -Path $sample -Files @{ 'guest.txt' = "the guest is $script:sampleName OS" }
        Invoke-SampleGit -Path $sample -Arguments @('add', '-A')
        $null = New-Item -ItemType Directory -Path (Join-Path $sample 'LauncherData')
        [IO.File]::WriteAllText((Join-Path $sample 'LauncherData\settings.psd1'), "@{ SchemaVersion = 2; GuestName = '$script:sampleName OS' }", $script:utf8)
        $result = Invoke-FindPrivateData -Path $sample
        $result.ExitCode | Should -Be 1
        ($result.Lines -join "`n") | Should -Match 'a value of GuestName is in index: guest\.txt'
    }

    It 'stops with exit code 2 when -SettingsPath names a file that is not there' {
        $sample = Join-Path $TestDrive 'find-missing'
        Initialize-SampleRepository -Path $sample -Files @{ 'a.txt' = 'text' }
        $tool = Join-Path $script:repoRoot 'tools\Find-PrivateData.ps1'
        $lines = @(& powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $tool -RepositoryPath $sample -SettingsPath (Join-Path $sample 'none.psd1') 2>&1 | ForEach-Object { "$_" })
        $LASTEXITCODE | Should -Be 2
        ($lines -join "`n") | Should -Match '-SettingsPath names no file'
    }

    It 'reads a relative -SettingsPath from PowerShell''s location, not from the process''s folder' {
        $sample = Join-Path $TestDrive 'find-relative'
        Initialize-SampleRepository -Path $sample -Files @{ 'guest.txt' = 'the guest is Sample OS' }
        Invoke-SampleGit -Path $sample -Arguments @('add', '-A')
        # Written after the add, so the settings file stays untracked.
        [IO.File]::WriteAllText((Join-Path $sample 's.psd1'), "@{ GuestName = 'Sample OS' }", $script:utf8)
        $tool = Join-Path $script:repoRoot 'tools\Find-PrivateData.ps1'
        $command = "Set-Location -LiteralPath '$sample'; & '$tool' -RepositoryPath . -SettingsPath .\s.psd1; exit `$LASTEXITCODE"
        $lines = @(& powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command $command 2>&1 | ForEach-Object { "$_" })
        $LASTEXITCODE | Should -Be 1
        ($lines -join "`n") | Should -Match 'a value of GuestName is in index: guest\.txt'
    }

    It 'runs on its own clone when no -RepositoryPath is given, as pre-push calls it' {
        $tool = Join-Path $script:repoRoot 'tools\Find-PrivateData.ps1'
        $null = & powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $tool 2>&1
        # 0 or 1 depend on this clone's settings file and denylist; 2 means the check could not run.
        $LASTEXITCODE | Should -BeIn @(0, 1)
    }

    It 'has nothing to look for without a settings file or a denylist' {
        $sample = Join-Path $TestDrive 'find-nothing'
        Initialize-SampleRepository -Path $sample -Files @{ 'a.txt' = 'text' }
        $result = Invoke-FindPrivateData -Path $sample
        $result.ExitCode | Should -Be 0
        ($result.Lines -join "`n") | Should -Match 'nothing to look for'
    }
}
