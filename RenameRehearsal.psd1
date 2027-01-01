@{
    RootModule        = 'RenameRehearsal.psm1'
    ModuleVersion     = '1.0.0'
    GUID              = '5b0c1f0e-3f0b-4c57-9a55-7d1f6a2e8c41'
    Author            = 'nisraa471'
    Copyright         = '(c) 2027 nisraa471. MIT License.'
    Description       = 'Rehearse a bulk file rename, catch collisions before they happen, and undo it afterwards.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('Get-RenamePlan', 'Invoke-RenamePlan', 'Undo-RenamePlan')
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
