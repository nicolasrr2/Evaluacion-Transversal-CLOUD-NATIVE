[CmdletBinding()]
param(
    [string]$HostName,
    [string]$Database,
    [string]$User,
    [securestring]$Password,
    [switch]$ReadOnly
)
$ErrorActionPreference = "Stop"
if (-not $ReadOnly) { throw "Este control solo admite ejecucion de solo lectura" }
if (-not $HostName -or -not $Database -or -not $User -or -not $Password) { Write-Host "NOT RUN - indique HostName, Database, User y Password protegida"; return }
if (-not (Get-Command psql -ErrorAction SilentlyContinue)) { Write-Host "BLOCKED - psql no esta disponible"; return }
if ($Password) {
    $ptr=[Runtime.InteropServices.Marshal]::SecureStringToBSTR($Password)
    try { $plain=[Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
}
$env:PGPASSWORD=$plain

$sql = @'
SELECT column_name, character_maximum_length
FROM information_schema.columns
WHERE table_schema='public'
  AND table_name='solicitudes'
  AND column_name IN ('tipo','motivo','comentario_aprobador');

SELECT
  (SELECT COUNT(*) FROM solicitudes WHERE length(tipo) > 80) AS tipo_over_80,
  (SELECT COUNT(*) FROM solicitudes WHERE length(motivo) > 500) AS motivo_over_500,
  (SELECT COUNT(*) FROM solicitudes WHERE length(coalesce(comentario_aprobador,'')) > 1000) AS comentario_over_1000;
'@
$temp = Join-Path $env:TEMP "pedidos360-pg-check-$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()).sql"
Set-Content -LiteralPath $temp -Value $sql -Encoding ASCII -NoNewline
try {
    $output = psql --host=$HostName --dbname=$Database --username=$User --set=ON_ERROR_STOP=1 --file=$temp
    if ($LASTEXITCODE -ne 0) { throw "Consulta PostgreSQL fallida" }
    $output | Write-Output
    Write-Host "PASS - Consulta solo lectura completada"
} finally {
    Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
    if ($plain) { $plain = [string]::Empty }
    Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
}
