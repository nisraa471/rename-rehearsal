# RenameRehearsal: plan a bulk rename, run it safely, undo it later.
Set-StrictMode -Version 2.0

$script:JournalPrefix = '.rename-rehearsal-'
$script:IgnoreCase = [StringComparer]::OrdinalIgnoreCase

# Returns why a file name is not allowed on Windows, or $null if it is fine.
function Get-NameProblem([string]$Name) {
    if ($Name.Trim() -eq '') { return 'name would be empty' }
    if ($Name.IndexOfAny([char[]]'<>:"/\|?*') -ge 0 -or $Name -match '[\x00-\x1f]') {
        return 'contains a character not allowed in file names'
    }
    if ($Name -match '[. ]$') { return 'ends with a dot or a space' }
    if ($Name -match '^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)') { return 'is a reserved Windows name' }
    if ($Name.Length -gt 255) { return 'is longer than 255 characters' }
    return $null
}

# Sort key that puts "img2" before "img10": pad every run of digits.
function Get-NaturalKey([string]$Name) {
    $key = New-Object Text.StringBuilder
    foreach ($part in [regex]::Matches($Name, '[0-9]+|[^0-9]+')) {
        $text = $part.Value
        if ($text -match '^[0-9]') { $text = $text.PadLeft(20, '0') }
        [void]$key.Append($text)
    }
    return $key.ToString()
}

# Splits a replacement into plain text and {n} / {date} tokens. Keeping them
# apart matters: pasting a counter into the string first would turn '$1{n}'
# into '$15', which the regex engine reads as group 15.
function Split-Replacement([string]$Replace) {
    $pos = 0
    foreach ($m in [regex]::Matches($Replace, '(?<!\$)\{(n|date)(?::([^{}]+))?\}')) {
        if ($m.Index -gt $pos) {
            [pscustomobject]@{ Kind = 'text'; Value = $Replace.Substring($pos, $m.Index - $pos) }
        }
        [pscustomobject]@{ Kind = $m.Groups[1].Value; Value = $m.Groups[2].Value }
        $pos = $m.Index + $m.Length
    }
    if ($pos -lt $Replace.Length) {
        [pscustomobject]@{ Kind = 'text'; Value = $Replace.Substring($pos) }
    }
}

# Moves files in two steps (old -> temporary -> new), so swaps, chains such as
# 1 -> 2 -> 3, and case-only changes all work. Any failure rolls everything back.
function Move-InTwoSteps([object[]]$Moves) {
    $done = New-Object Collections.Generic.List[object]
    try {
        foreach ($m in $Moves) {
            [IO.File]::Move($m.From, $m.Temp)
            $done.Add(@($m.From, $m.Temp))
        }
        foreach ($m in $Moves) {
            [IO.File]::Move($m.Temp, $m.To)
            $done.Add(@($m.Temp, $m.To))
        }
    }
    catch {
        $reason = $_.Exception.GetBaseException().Message
        $stuck = @()
        for ($i = $done.Count - 1; $i -ge 0; $i--) {
            try { [IO.File]::Move($done[$i][1], $done[$i][0]) }
            catch { $stuck += $done[$i][1] }
        }
        if ($stuck.Count) {
            throw "Rename failed ($reason) and these files could not be put back: $($stuck -join ', ')"
        }
        throw "Rename failed and was rolled back: $reason"
    }
}

# Checks a set of moves against what is on disk right now.
function Assert-MovesPossible([object[]]$Moves) {
    $sources = New-Object 'Collections.Generic.HashSet[string]' $script:IgnoreCase
    $targets = New-Object 'Collections.Generic.HashSet[string]' $script:IgnoreCase
    foreach ($m in $Moves) {
        if (-not [IO.File]::Exists($m.From)) { throw "File is no longer there: $($m.From)" }
        if (-not $sources.Add($m.From)) { throw "File is listed twice: $($m.From)" }
    }
    foreach ($m in $Moves) {
        if (-not $targets.Add($m.To)) { throw "Two files would become: $($m.To)" }
        $exists = [IO.File]::Exists($m.To) -or [IO.Directory]::Exists($m.To)
        if ($exists -and -not $sources.Contains($m.To)) { throw "Name is already taken: $($m.To)" }
    }
}

function New-Move([string]$Folder, [string]$From, [string]$To) {
    [pscustomobject]@{
        From = [IO.Path]::Combine($Folder, $From)
        Temp = [IO.Path]::Combine($Folder, '~rr-' + [guid]::NewGuid().ToString('N'))
        To   = [IO.Path]::Combine($Folder, $To)
    }
}

function Get-RenamePlan {
    <#
    .SYNOPSIS
    Shows what a bulk rename would do, without touching any file.
    .DESCRIPTION
    Each result has a Status: Ready, Conflict or Invalid, with a Reason for the
    last two. Files whose name would not change are left out.
    Extensions are kept as they are unless -IncludeExtension is used.
    .PARAMETER Find
    Regular expression to look for (plain text with -Literal).
    .PARAMETER Replace
    Replacement. Supports $1 or ${name} groups, plus {n}, {n:000}, {date} and
    {date:yyyy-MM} (the file's last-modified date).
    .EXAMPLE
    Get-RenamePlan .\photos -Find '^IMG_\d+$' -Replace 'trip-{n:000}'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)][string]$Path = '.',
        [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$Find,
        [AllowEmptyString()][string]$Replace = '',
        [string]$Filter = '*',
        [switch]$Literal,
        [switch]$CaseSensitive,
        [switch]$IncludeExtension,
        [switch]$Recurse,
        [int]$Start = 1,
        [int]$Step = 1
    )

    $root = (Get-Item -LiteralPath $Path -Force -ErrorAction Stop)
    if ($root -isnot [IO.DirectoryInfo]) { throw "Not a folder: $Path" }

    $pattern = $Find
    if ($Literal) { $pattern = [regex]::Escape($Find) }
    $options = [Text.RegularExpressions.RegexOptions]::CultureInvariant
    if (-not $CaseSensitive) { $options = $options -bor [Text.RegularExpressions.RegexOptions]::IgnoreCase }
    $regex = New-Object Text.RegularExpressions.Regex $pattern, $options
    $segments = @(Split-Replacement $Replace)
    $invariant = [Globalization.CultureInfo]::InvariantCulture

    $folders = @($root.FullName)
    if ($Recurse) {
        $folders += @(Get-ChildItem -LiteralPath $root.FullName -Directory -Recurse |
            Sort-Object FullName | ForEach-Object { $_.FullName })
    }

    foreach ($folder in $folders) {
        # -Force so hidden files still count as names that are already taken.
        $entries = @(Get-ChildItem -LiteralPath $folder -Force)
        $files = @($entries | Where-Object {
                $_ -is [IO.FileInfo] -and $_.Name -like $Filter -and
                -not ($_.Attributes -band [IO.FileAttributes]::Hidden) -and
                -not $_.Name.StartsWith($script:JournalPrefix)
            } | Sort-Object @{ Expression = { Get-NaturalKey $_.Name } })

        $counter = $Start
        $plan = New-Object Collections.Generic.List[object]
        foreach ($file in $files) {
            $subject = $file.BaseName
            $suffix = $file.Extension
            if ($IncludeExtension) { $subject = $file.Name; $suffix = '' }

            $found = $regex.Matches($subject)
            if ($found.Count -eq 0) { continue }

            $built = New-Object Text.StringBuilder
            $pos = 0
            foreach ($m in $found) {
                [void]$built.Append($subject.Substring($pos, $m.Index - $pos))
                foreach ($s in $segments) {
                    $piece = $s.Value
                    if ($s.Kind -eq 'n') {
                        $piece = $counter.ToString($s.Value, $invariant)
                    }
                    elseif ($s.Kind -eq 'date') {
                        $format = $s.Value
                        if (-not $format) { $format = 'yyyy-MM-dd' }
                        $piece = $file.LastWriteTime.ToString($format, $invariant)
                    }
                    elseif (-not $Literal) { $piece = $m.Result($s.Value) }
                    [void]$built.Append($piece)
                }
                $pos = $m.Index + $m.Length
            }
            [void]$built.Append($subject.Substring($pos))
            $counter += $Step

            $newName = $built.ToString()
            $problem = $null
            if ($newName.Trim() -eq '') { $problem = 'name would be empty' }
            $newName += $suffix
            if ($newName -ceq $file.Name) { continue }
            if (-not $problem) { $problem = Get-NameProblem $newName }

            $status = 'Ready'
            if ($problem) { $status = 'Invalid' }
            $item = [pscustomobject]@{
                PSTypeName = 'RenameRehearsal.Item'
                Status     = $status
                OldName    = $file.Name
                NewName    = $newName
                Reason     = $problem
                Folder     = $folder
                Root       = $root.FullName
            }
            $plan.Add($item)
        }

        # Two files aiming for one name: neither is safe.
        $wanted = New-Object 'Collections.Generic.Dictionary[string,int]' $script:IgnoreCase
        foreach ($p in $plan) {
            if ($p.Status -ne 'Ready') { continue }
            $count = 0
            [void]$wanted.TryGetValue($p.NewName, [ref]$count)
            $wanted[$p.NewName] = $count + 1
        }
        foreach ($p in $plan) {
            if ($p.Status -eq 'Ready' -and $wanted[$p.NewName] -gt 1) {
                $p.Status = 'Conflict'
                $p.Reason = 'several files would get this name'
            }
        }

        # A blocked file stays put, which can block the file that wanted its
        # name, and so on. Repeat until nothing changes.
        do {
            $changed = $false
            $staying = New-Object 'Collections.Generic.HashSet[string]' $script:IgnoreCase
            foreach ($e in $entries) { [void]$staying.Add($e.Name) }
            foreach ($p in $plan) { if ($p.Status -eq 'Ready') { [void]$staying.Remove($p.OldName) } }
            foreach ($p in $plan) {
                if ($p.Status -eq 'Ready' -and $staying.Contains($p.NewName)) {
                    $p.Status = 'Conflict'
                    $p.Reason = 'name is already taken'
                    $changed = $true
                }
            }
        } while ($changed)

        $plan
    }
}

function Invoke-RenamePlan {
    <#
    .SYNOPSIS
    Carries out a plan from Get-RenamePlan and writes an undo journal.
    .DESCRIPTION
    Refuses to start if any item is not Ready, unless -SkipProblems is used.
    Supports -WhatIf and -Confirm.
    .EXAMPLE
    Get-RenamePlan . -Find ' ' -Replace '_' | Invoke-RenamePlan
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true, ValueFromPipeline = $true)][object[]]$Plan,
        [switch]$SkipProblems
    )
    begin { $items = New-Object Collections.Generic.List[object] }
    process { foreach ($p in $Plan) { $items.Add($p) } }
    end {
        $ready = @($items | Where-Object { $_.Status -eq 'Ready' })
        $blocked = $items.Count - $ready.Count
        if ($blocked -gt 0 -and -not $SkipProblems) {
            throw "$blocked of $($items.Count) renames have problems. Nothing was changed. Fix the plan or use -SkipProblems."
        }
        if ($ready.Count -eq 0) { Write-Warning 'Nothing to rename.'; return }

        $root = $ready[0].Root
        foreach ($p in $ready) {
            if ($p.Root -ne $root) { throw 'Run one plan at a time: these items come from different folders.' }
            $problem = Get-NameProblem $p.NewName
            if ($problem) { throw "Bad new name '$($p.NewName)': $problem" }
        }
        $moves = @($ready | ForEach-Object { New-Move $_.Folder $_.OldName $_.NewName })
        Assert-MovesPossible $moves

        if (-not $PSCmdlet.ShouldProcess($root, "Rename $($ready.Count) file(s)")) { return }

        # The journal goes first: if it cannot be written, nothing is renamed.
        $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff', [Globalization.CultureInfo]::InvariantCulture)
        $journal = [IO.Path]::Combine($root, "$script:JournalPrefix$stamp.json")
        $content = @{
            version = 1
            renames = @($ready | ForEach-Object {
                    @{ folder = $_.Folder; old = $_.OldName; new = $_.NewName }
                })
        } | ConvertTo-Json -Depth 4
        [IO.File]::WriteAllText($journal, $content)
        try { Move-InTwoSteps $moves }
        catch { [IO.File]::Delete($journal); throw }

        [pscustomobject]@{ Renamed = $ready.Count; Skipped = $blocked; Journal = $journal }
    }
}

function Undo-RenamePlan {
    <#
    .SYNOPSIS
    Puts the old names back using a journal written by Invoke-RenamePlan.
    .DESCRIPTION
    Give it a journal file, or a folder to undo the newest journal in it.
    The journal is deleted once the undo has worked.
    .EXAMPLE
    Undo-RenamePlan .\photos
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Position = 0)][string]$Path = '.')

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item -is [IO.DirectoryInfo]) {
        $folder = $item.FullName
        $item = Get-ChildItem -LiteralPath $folder -Force -File |
            Where-Object { $_.Name.StartsWith($script:JournalPrefix) -and $_.Extension -eq '.json' } |
            Sort-Object Name | Select-Object -Last 1
        if (-not $item) { throw "No undo journal found in $folder" }
    }

    $data = [IO.File]::ReadAllText($item.FullName) | ConvertFrom-Json
    $moves = @($data.renames | ForEach-Object { New-Move $_.folder $_.new $_.old })
    Assert-MovesPossible $moves

    if (-not $PSCmdlet.ShouldProcess($item.FullName, "Undo $($moves.Count) rename(s)")) { return }
    Move-InTwoSteps $moves
    [IO.File]::Delete($item.FullName)
    [pscustomobject]@{ Restored = $moves.Count }
}

# Compact default table; Folder and Root stay available on the objects.
Update-TypeData -TypeName 'RenameRehearsal.Item' -DefaultDisplayPropertySet Status, OldName, NewName, Reason -Force

Export-ModuleMember -Function Get-RenamePlan, Invoke-RenamePlan, Undo-RenamePlan
