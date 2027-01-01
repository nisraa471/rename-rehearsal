# Dependency-free tests. Works in a fresh temp folder and exits 1 on failure.
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\RenameRehearsal.psd1') -Force

$base = Join-Path ([IO.Path]::GetTempPath()) ('rr-tests-' + [guid]::NewGuid().ToString('N'))
$script:passed = 0
$script:failed = 0

# Creates a folder where each file contains its own original name.
function New-Box([string[]]$Names) {
    $dir = Join-Path $base ([guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($dir)
    foreach ($n in $Names) { [IO.File]::WriteAllText((Join-Path $dir $n), $n) }
    return $dir
}
# "name=content" for every non-journal file, sorted.
function Get-State([string]$Dir) {
    $all = @(Get-ChildItem -LiteralPath $Dir -Force -File | Where-Object { $_.Name -notlike '.rename-rehearsal-*' } |
        ForEach-Object { $_.Name + '=' + [IO.File]::ReadAllText($_.FullName) })
    [Array]::Sort($all, [StringComparer]::Ordinal)
    return ($all -join ' ')
}
function Assert-Equal($Actual, $Expected) {
    if ("$Actual" -cne "$Expected") { throw "expected [$Expected] but got [$Actual]" }
}
function Assert-Throws([scriptblock]$Code, [string]$Like) {
    try { & $Code | Out-Null } catch {
        if ($_.Exception.Message -notlike $Like) { throw "wrong error: $($_.Exception.Message)" }
        return
    }
    throw 'expected an error'
}
function Test([string]$Name, [scriptblock]$Body) {
    try { & $Body; $script:passed++; Write-Host "ok    $Name" }
    catch { $script:failed++; Write-Host "FAIL  $Name - $($_.Exception.Message)" }
}

try {
    Test 'planning changes nothing and keeps extensions' {
        $d = New-Box 'a txt.txt', 'b.txt'
        $p = @(Get-RenamePlan $d -Find 'txt' -Replace 'doc')
        Assert-Equal $p.Count 1
        Assert-Equal $p[0].NewName 'a doc.txt'
        Assert-Equal (Get-State $d) 'a txt.txt=a txt.txt b.txt=b.txt'
    }
    Test 'counter follows natural order' {
        $d = New-Box 'img10.png', 'img2.png', 'img1.png'
        $p = Get-RenamePlan $d -Find '^img\d+$' -Replace 'p{n:00}'
        Assert-Equal (($p | ForEach-Object { $_.OldName + '>' + $_.NewName }) -join ' ') 'img1.png>p01.png img2.png>p02.png img10.png>p03.png'
    }
    Test 'counter directly after a group is not read as another group' {
        $d = New-Box 'cat.txt'
        Assert-Equal (Get-RenamePlan $d -Find '(c)at' -Replace '$1{n}' -Start 5).NewName 'c5.txt'
    }
    Test 'named group called n still works' {
        $d = New-Box 'cat.txt'
        Assert-Equal (Get-RenamePlan $d -Find '(?<n>c)at' -Replace '${n}ow').NewName 'cow.txt'
    }
    Test 'date token uses the last-modified date' {
        $d = New-Box 'x.txt'
        [IO.File]::SetLastWriteTime((Join-Path $d 'x.txt'), [datetime]'2024-02-29T12:00:00')
        Assert-Equal (Get-RenamePlan $d -Find '^' -Replace '{date}_').NewName '2024-02-29_x.txt'
        Assert-Equal (Get-RenamePlan $d -Find '^' -Replace '{date:yyyyMM}-').NewName '202402-x.txt'
    }
    Test 'literal mode ignores regex syntax' {
        $d = New-Box 'a(1).txt', 'a1.txt'
        $p = @(Get-RenamePlan $d -Find '(1)' -Replace '$1' -Literal)
        Assert-Equal $p.Count 1
        Assert-Equal $p[0].NewName 'a$1.txt'
    }
    Test 'chain 1 to 2 to 3 works and undoes' {
        $d = New-Box 'f1', 'f2', 'f3'
        $before = Get-State $d
        $r = Get-RenamePlan $d -Find '^f\d$' -Replace 'f{n}' -Start 2 | Invoke-RenamePlan
        Assert-Equal $r.Renamed 3
        Assert-Equal (Get-State $d) 'f2=f1 f3=f2 f4=f3'
        Assert-Equal (Undo-RenamePlan $d).Restored 3
        Assert-Equal (Get-State $d) $before
        Assert-Throws { Undo-RenamePlan $d } 'No undo journal*'
    }
    Test 'swap works' {
        $d = New-Box 'f1', 'f2'
        Get-RenamePlan $d -Find '\d' -Replace '{n}' -Start 2 -Step -1 | Invoke-RenamePlan | Out-Null
        Assert-Equal (Get-State $d) 'f1=f2 f2=f1'
    }
    Test 'case-only rename works' {
        $d = New-Box 'Readme.txt'
        Get-RenamePlan $d -Find 'Readme' -Replace 'README' | Invoke-RenamePlan | Out-Null
        Assert-Equal (Get-State $d) 'README.txt=Readme.txt'
    }
    Test 'two files wanting one name are refused' {
        $d = New-Box 'a1.txt', 'a2.txt', 'b3.txt'
        $p = Get-RenamePlan $d -Find '\d'
        Assert-Equal ($p.Status -join ' ') 'Conflict Conflict Ready'
        Assert-Throws { $p | Invoke-RenamePlan } '2 of 3 renames have problems*'
        $r = $p | Invoke-RenamePlan -SkipProblems
        Assert-Equal "$($r.Renamed) $($r.Skipped)" '1 2'
        Assert-Equal (Get-State $d) 'a1.txt=a1.txt a2.txt=a2.txt b.txt=b3.txt'
    }
    Test 'a folder with the wanted name is a conflict' {
        $d = New-Box 'x1'
        [void][IO.Directory]::CreateDirectory((Join-Path $d 'x'))
        Assert-Equal (Get-RenamePlan $d -Find '1').Status 'Conflict'
    }
    Test 'a blocked file also blocks the chain behind it' {
        # f2 wants f3, but f3 is filtered out and stays; so f1 cannot become f2.
        $d = New-Box 'f1', 'f2', 'f3'
        $p = Get-RenamePlan $d -Find '\d' -Replace '{n}' -Start 2 -Filter 'f[12]'
        Assert-Equal ($p.Status -join ' ') 'Conflict Conflict'
    }
    Test 'invalid names are flagged' {
        $d = New-Box 'x.txt'
        foreach ($bad in 'a:b', 'nul', '') {
            Assert-Equal (Get-RenamePlan $d -Find '^x$' -Replace $bad).Status 'Invalid'
        }
    }
    Test 'WhatIf changes nothing and leaves no journal' {
        $d = New-Box 'a b.txt'
        Get-RenamePlan $d -Find ' ' -Replace '_' | Invoke-RenamePlan -WhatIf | Out-Null
        Assert-Equal @(Get-ChildItem -LiteralPath $d -Force).Count 1
        Assert-Equal (Get-State $d) 'a b.txt=a b.txt'
    }
    Test 'a stale plan is refused' {
        $d = New-Box 'a1.txt'
        $p = Get-RenamePlan $d -Find '1'
        [IO.File]::WriteAllText((Join-Path $d 'a.txt'), 'new')
        Assert-Throws { $p | Invoke-RenamePlan } 'Name is already taken*'
    }
    Test 'a locked file rolls everything back' {
        $d = New-Box 'f1', 'f2', 'f3'
        $before = Get-State $d
        $p = Get-RenamePlan $d -Find 'f' -Replace 'g'
        $lock = [IO.File]::Open((Join-Path $d 'f3'), 'Open', 'Read', 'None')
        try { Assert-Throws { $p | Invoke-RenamePlan } '*rolled back*' } finally { $lock.Dispose() }
        Assert-Equal (Get-State $d) $before
        Assert-Equal @(Get-ChildItem -LiteralPath $d -Force).Count 3
    }
    Test 'undo refuses to overwrite a newer file' {
        $d = New-Box 'f1'
        Get-RenamePlan $d -Find '1' -Replace '2' | Invoke-RenamePlan | Out-Null
        [IO.File]::WriteAllText((Join-Path $d 'f1'), 'newer')
        Assert-Throws { Undo-RenamePlan $d } 'Name is already taken*'
        Assert-Equal (Get-State $d) 'f1=newer f2=f1'
    }
    Test 'recursion, brackets and non-English names' {
        $d = New-Box 'x [1].txt'
        $sub = Join-Path $d 'sub [a]'
        [void][IO.Directory]::CreateDirectory($sub)
        $word = -join [char[]](0x0645, 0x0644, 0x0641)   # an Arabic word
        [IO.File]::WriteAllText((Join-Path $sub "$word 1.txt"), 'z')
        Get-RenamePlan $d -Find ' ' -Replace '_' -Recurse | Invoke-RenamePlan | Out-Null
        Assert-Equal (Get-State $d) 'x_[1].txt=x [1].txt'
        Assert-Equal (Get-State $sub) "${word}_1.txt=z"
        Undo-RenamePlan $d | Out-Null
        Assert-Equal (Get-State $sub) "$word 1.txt=z"
    }
}
finally {
    if ([IO.Directory]::Exists($base)) { [IO.Directory]::Delete($base, $true) }
}
Write-Host ''
Write-Host "$script:passed passed, $script:failed failed"
if ($script:failed) { exit 1 }
