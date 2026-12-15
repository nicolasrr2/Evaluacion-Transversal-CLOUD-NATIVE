[CmdletBinding()]
param([switch]$NoPesterInstall)
$ErrorActionPreference = "Stop"
$pester = Get-Module -ListAvailable Pester | Sort-Object Version -Descending | Select-Object -First 1
if (-not $pester) {
    if ($NoPesterInstall) { throw "Pester no disponible" }
    throw "Pester no disponible. Instale Pester antes de ejecutar las pruebas."
}
Import-Module Pester -MinimumVersion $pester.Version
$test1 = Join-Path $PSScriptRoot "Script-Contract.Tests.ps1"
$test2 = Join-Path $PSScriptRoot "Executable-Failure.Tests.ps1"
$result = Invoke-Pester -Script @($test1,$test2) -PassThru
if ($result.FailedCount -gt 0) { exit 1 }
