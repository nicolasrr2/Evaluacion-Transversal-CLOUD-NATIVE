[CmdletBinding()]
param(
    [string]$AccountId = "370935937254",
    [string]$Region = "us-east-1",
    [string]$ApiUrl = "https://rg1s7zzjuc.execute-api.us-east-1.amazonaws.com",
    [string]$RabbitAdminUrl,
    [string]$KafkaAdminUrl,
    [string]$RabbitManagementUrl,
    [securestring]$SolicitanteToken,
    [securestring]$AprobadorToken,
    [switch]$AuthorizePublish,
    [switch]$TestMode,
    [int]$MaxAttempts = 12,
    [int]$RetrySeconds = 5
)

$ErrorActionPreference = "Stop"
$results = @()
function Record([string]$Name,[string]$Status,[string]$Detail="") {
    $script:results += [pscustomobject]@{ Check=$Name; Status=$Status; Detail=$Detail }
    Write-Host "$Status - $Name - $Detail"
}
function ToPlain([securestring]$Value) {
    if (-not $Value) { return $null }
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Value)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
}
function Invoke-Api([string]$Method,[string]$Path,[object]$Body,$SecureToken) {
    $headers = @{}
    $plain = ToPlain $SecureToken
    if ($plain) { $headers["Authorization"] = "Bearer $plain" }
    $params = @{ Uri="$ApiUrl$Path"; Method=$Method; Headers=$headers; ContentType="application/json"; UseBasicParsing=$true }
    if ($null -ne $Body) { $params.Body = ($Body | ConvertTo-Json -Depth 5) }
    try {
        $response = Invoke-WebRequest @params
        return [pscustomobject]@{ Status=[int]$response.StatusCode; Body=($response.Content | ConvertFrom-Json -ErrorAction SilentlyContinue) }
    } catch {
        $status = 0
        if ($_.Exception.Response) { $status = [int]$_.Exception.Response.StatusCode.value__ }
        return [pscustomobject]@{ Status=$status; Body=$null; Error=$_.Exception.Message }
    } finally {
        if ($plain) { $plain = [string]::Empty }
    }
}
function Get-LogEvidence([string]$LogGroup,[string]$Filter,[int]$Limit=100) {
    $raw = aws logs filter-log-events --log-group-name $LogGroup --filter-pattern $Filter --limit $Limit --region $Region --output json 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $raw) { return $null }
    return ($raw | ConvertFrom-Json).events
}

if ($TestMode) {
    Record "Test mode" "PASS" "Sin llamadas AWS ni mensajes publicados"
    $results | ConvertTo-Json -Depth 4
    return
}

if ($ApiUrl -notmatch '^https://') { throw "API_URL debe usar HTTPS" }
$caller = aws sts get-caller-identity --region $Region --output json 2>$null | ConvertFrom-Json
if (-not $caller -or $caller.Account -ne $AccountId) {
    Record "Cuenta AWS" "BLOCKED" "Credenciales ausentes o cuenta incorrecta"
    $results | ConvertTo-Json -Depth 4
    return
}
Record "Cuenta AWS" "PASS" $caller.Account

if (-not $AuthorizePublish) {
    Record "Publicacion de prueba" "NOT RUN" "Use -AuthorizePublish y tokens Cognito protegidos"
    $results | ConvertTo-Json -Depth 4
    return
}
$confirmation = Read-Host "Escriba PUBLISH-MESSAGING-EFT para autorizar"
if ($confirmation -ne "PUBLISH-MESSAGING-EFT") { throw "Autorizacion no confirmada" }
if (-not $SolicitanteToken -or -not $AprobadorToken) {
    Record "Sesiones Cognito" "BLOCKED" "Se requieren SecureString de solicitante y aprobador"
    $results | ConvertTo-Json -Depth 4
    return
}

$suffix = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$request = @{
    tipo="EFT-VALIDACION-MESSAGE-$suffix"
    fechaInicio=[DateTime]::UtcNow.ToString("yyyy-MM-dd")
    fechaFin=[DateTime]::UtcNow.AddDays(1).ToString("yyyy-MM-dd")
    motivo="Prueba mensajeria cloud controlada $suffix"
}
$created = Invoke-Api POST "/solicitudes" $request $SolicitanteToken
if ($created.Status -lt 200 -or $created.Status -ge 300 -or -not $created.Body.id) {
    Record "Produccion Rabbit/Kafka" "FAIL" "Backend no creo la solicitud; HTTP $($created.Status)"
    $results | ConvertTo-Json -Depth 4
    return
}
$solicitudId = [long]$created.Body.id
Record "Produccion backend" "PASS" "Solicitud real creada: $solicitudId"

$rabbitPatterns = @(
    @{Name="Notificaciones ACK";Group="/ecs/dsy1107-romo3219801-notificaciones";Filter="`"ACK enviado: solicitudId=$solicitudId`""}
    @{Name="Auditoria ACK";Group="/ecs/dsy1107-romo3219801-auditoria";Filter="`"AUDIT_EVENT solicitudId=$solicitudId`""}
)
foreach ($check in $rabbitPatterns) {
    $found = $null
    for ($attempt=1; $attempt -le $MaxAttempts; $attempt++) {
        $found = Get-LogEvidence $check.Group $check.Filter
        if ($found) { break }
        Start-Sleep -Seconds $RetrySeconds
    }
    if ($found) { Record $check.Name "PASS" "Evidence encontrada en CloudWatch" }
    else { Record $check.Name "BLOCKED" "Sin evidencia en el limite de reintentos" }
}

$decision = Invoke-Api PATCH "/solicitudes/$solicitudId/decision" @{
    decision="APROBADA"; comentario="Evidencia EFT controlada $suffix"
} $AprobadorToken
if ($decision.Status -ge 200 -and $decision.Status -lt 300) {
    Record "Aprobacion backend" "PASS" "Solicitud $solicitudId aprobada"
} else {
    Record "Aprobacion backend" "FAIL" "HTTP $($decision.Status)"
}

$documentFound=$null
for ($attempt=1; $attempt -le $MaxAttempts; $attempt++) {
    $documentFound=Get-LogEvidence "/ecs/dsy1107-romo3219801-documentos" "`"ACK documento enviado: solicitudId=$solicitudId`""
    if ($documentFound) { break }
    Start-Sleep -Seconds $RetrySeconds
}
if ($documentFound) { Record "Documentos ACK" "PASS" "Evidencia posterior a aprobacion" }
else { Record "Documentos ACK" "BLOCKED" "Sin evidencia en el limite de reintentos" }

$kafkaPatterns = @(
    @{Name="Kafka Analytics";Group="/ecs/dsy1107-romo3219801-analytics";Filter="Evento analitico publicado solicitudId=$solicitudId"}
    @{Name="Kafka Metrics";Group="/ecs/dsy1107-romo3219801-metrics";Filter="Metrica persistida solicitudId=$solicitudId"}
)
foreach ($check in $kafkaPatterns) {
    $found = $null
    for ($attempt=1; $attempt -le $MaxAttempts; $attempt++) {
        $found = Get-LogEvidence $check.Group $check.Filter
        if ($found) { break }
        Start-Sleep -Seconds $RetrySeconds
    }
    if ($found) { Record $check.Name "PASS" "Evidence encontrada en CloudWatch" }
    else { Record $check.Name "BLOCKED" "Sin evidencia en el limite de reintentos" }
}

if ($RabbitAdminUrl) {
    Record "RabbitMQ admin endpoint" "NOT RUN" "Validacion separada mediante Test-CloudAdmin.ps1"
}
if ($KafkaAdminUrl) {
    Record "Kafka admin endpoint" "NOT RUN" "Validacion separada mediante Test-CloudAdmin.ps1"
}
Record "DLQ RabbitMQ negativas" "NOT RUN" "Requiere procedimiento manual aislado sin modificar topologia de negocio"
Record "DLT Kafka negativas" "NOT RUN" "Requiere payload sintético autorizado y aislamiento temporal"
$results | ConvertTo-Json -Depth 5
