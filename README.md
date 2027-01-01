# rename-rehearsal

A small PowerShell module for renaming many files at once without surprises. You see the full plan first, collisions are caught before anything moves, and you can undo the whole thing afterwards.

- **Preview first**: planning never touches a file.
- **Catches trouble early**: two files heading for the same name, names already taken, and names Windows does not allow.
- **Handles awkward cases**: swaps, chains like `1 -> 2 -> 3`, and case-only changes.
- **All or nothing**: if a file is locked halfway through, every rename is rolled back.
- **Undo**: each run leaves a small journal file that puts the old names back.

No dependencies. Tested on Windows PowerShell 5.1.

## Install

```powershell
git clone https://github.com/nisraa471/rename-rehearsal
Import-Module .\rename-rehearsal\RenameRehearsal.psd1
```

If Windows blocks the script, allow it for the current window only:

```powershell
Set-ExecutionPolicy -Scope Process RemoteSigned
```

## Example

Rehearse:

```powershell
Get-RenamePlan .\photos -Find '^IMG_\d+$' -Replace 'trip-{n:000}'
```

```
Status OldName    NewName      Reason
------ -------    -------      ------
Ready  IMG_8.jpg  trip-001.jpg
Ready  IMG_9.jpg  trip-002.jpg
Ready  IMG_10.jpg trip-003.jpg
```

Happy with it? Run it:

```powershell
Get-RenamePlan .\photos -Find '^IMG_\d+$' -Replace 'trip-{n:000}' | Invoke-RenamePlan
```

Changed your mind?

```powershell
Undo-RenamePlan .\photos
```

A plan with a problem says so, and will not run:

```
Status   OldName     NewName   Reason
------   -------     -------   ------
Conflict draft 1.txt draft.txt several files would get this name
Conflict draft 2.txt draft.txt several files would get this name
```

## More recipes

```powershell
# Spaces to underscores, in subfolders too
Get-RenamePlan . -Find ' ' -Replace '_' -Recurse

# Put the last-modified date in front
Get-RenamePlan . -Find '^' -Replace '{date}_' -Filter *.pdf

# Swap "Surname, Name" around
Get-RenamePlan . -Find '^(\w+), (\w+)$' -Replace '$2 $1'

# Plain text, no regex
Get-RenamePlan . -Find '(copy)' -Replace '' -Literal
```

## Reference

`Get-RenamePlan [-Path] <folder> -Find <regex> [-Replace <text>]`

| Option | Meaning |
|---|---|
| `-Filter` | Only files matching this wildcard |
| `-Literal` | Treat `-Find` as plain text |
| `-CaseSensitive` | Match upper and lower case exactly |
| `-IncludeExtension` | Let the pattern change the extension too |
| `-Recurse` | Include subfolders |
| `-Start`, `-Step` | First value and increment of `{n}` |

| In `-Replace` | Becomes |
|---|---|
| `$1`, `${name}` | A group from the pattern |
| `{n}`, `{n:000}` | A counter, in natural order (2 before 10), restarting in each folder |
| `{date}`, `{date:yyyy-MM}` | The file's last-modified date |

`Invoke-RenamePlan` takes the plan from the pipeline. `-SkipProblems` renames only the `Ready` files. `-WhatIf` and `-Confirm` work as usual.

`Undo-RenamePlan [-Path] <folder or journal>` undoes the newest run in that folder, or the exact journal you point to. Run it again to step back further.

## Good to know

- Only files are renamed, never folders. Hidden files are left alone.
- Journals are named `.rename-rehearsal-<time>.json` and contain full folder paths, so undo stops working if you move the folder. Delete them once you no longer need to undo.

## Tests

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
```

## License

MIT
