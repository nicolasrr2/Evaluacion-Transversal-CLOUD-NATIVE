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
function New-CloudWatchFilter([string]$Marker,[string]$RequestId) {
    if ($RequestId -notmatch '^\d+$') { throw "Request ID must be numeric" }
    return ('"{0}" "solicitudId={1}"' -f $Marker,$RequestId)
}
function Test-CloudWatchEvent([object]$Event,[string]$Marker,[string]$RequestId,[long]$StartTime,[long]$EndTime) {
    if ($null -eq $Event -or $null -eq $Event.timestamp -or $null -eq $Event.message) { return $false }
    $timestamp = [long]$Event.timestamp
    if ($timestamp -lt $StartTime -or $timestamp -gt $EndTime) { return $false }
    $message = [string]$Event.message
    $exactId = 'solicitudId=' + [regex]::Escape($RequestId) + '(?=,|\s|$)'
    return ($message.Contains($Marker) -and $message -match $exactId)
}
function Get-LogEvidence([string]$LogGroup,[string]$Marker,[string]$RequestId,[int]$Limit=100) {
    $endTime = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    if ($script:logQueryStartTime -le 0) {
        return [pscustomobject]@{ Events=@(); Error="Log query start time was not initialized" }
    }
    $filter = New-CloudWatchFilter $Marker $RequestId
    $raw = aws logs filter-log-events --log-group-name $LogGroup --filter-pattern $filter `
        --start-time $script:logQueryStartTime --end-time $endTime --limit $Limit `
        --region $Region --output json 2>$null
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        return [pscustomobject]@{ Events=@(); Error="CloudWatch query failed (exit $exitCode)" }
    }
    if (-not $raw) { return [pscustomobject]@{ Events=@(); Error=$null } }
    try { $response = $raw | ConvertFrom-Json -ErrorAction Stop }
    catch { return [pscustomobject]@{ Events=@(); Error="CloudWatch returned invalid JSON" } }
    $matchingEvents = @()
    foreach ($event in @($response.events)) {
        if (Test-CloudWatchEvent $event $Marker $RequestId $script:logQueryStartTime $endTime) {
            $matchingEvents += $event
        }
    }
    return [pscustomobject]@{ Events=$matchingEvents; Error=$null }
}
function Test-CloudMessagingContracts {
    $requestId = "12345"
    $startTime = 1000
    $endTime = 3000
    $analyticsMarker = "Evento anal$([char]0x00ED)tico publicado:"
    $metricsMarker = "M$([char]0x00E9)trica persistida:"
    $samples = @(
        [pscustomobject]@{ Marker="AUDIT_EVENT"; Message="AUDIT_EVENT eventId=evt-1 solicitudId=12345 action=APROBADA state=APROBADA origin=api occurredAt=2026-12-15T00:00:00Z"; Timestamp=2000 }
        [pscustomobject]@{ Marker=$analyticsMarker; Message="$analyticsMarker topic=events, partition=1, offset=3, eventId=evt-1, solicitudId=12345"; Timestamp=2001 }
        [pscustomobject]@{ Marker=$metricsMarker; Message="$metricsMarker topic=analytics, partition=1, offset=4, eventId=evt-1, solicitudId=12345"; Timestamp=2002 }
    )
    foreach ($sample in $samples) {
        if (-not (Test-CloudWatchEvent $sample $sample.Marker $requestId $startTime $endTime)) {
            throw "CloudWatch sample did not match its event marker and request ID."
        }
    }
    $wrongId = [pscustomobject]@{ Marker="AUDIT_EVENT"; Message="AUDIT_EVENT eventId=evt-2 solicitudId=123456 action=APROBADA"; Timestamp=2000 }
    $oldEvent = [pscustomobject]@{ Marker="AUDIT_EVENT"; Message="AUDIT_EVENT eventId=evt-3 solicitudId=12345 action=APROBADA"; Timestamp=999 }
    if ((Test-CloudWatchEvent $wrongId "AUDIT_EVENT" $requestId $startTime $endTime) -or
        (Test-CloudWatchEvent $oldEvent "AUDIT_EVENT" $requestId $startTime $endTime)) {
        throw "CloudWatch matching accepted a different request ID or out-of-window event."
    }
    $filter = New-CloudWatchFilter $analyticsMarker $requestId
    if ($filter -notlike "*$analyticsMarker*" -or $filter -notlike '*solicitudId=12345*') {
        throw "CloudWatch filter is missing the actual message marker or exact request ID."
    }
    return [pscustomobject]@{
        ActualEventMessages = $true
        ExactRequestId = $true
        ExecutionWindow = $true
    }
}

if ($TestMode) {
    $contract = Test-CloudMessagingContracts
    Record "Test mode" "PASS" "Sin llamadas AWS ni mensajes publicados"
    Record "CloudWatch event filters" "PASS" "Mensajes reales, solicitud exacta y ventana de ejecucion"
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
$script:logQueryStartTime = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
$created = Invoke-Api POST "/solicitudes" $request $SolicitanteToken
if ($created.Status -lt 200 -or $created.Status -ge 300 -or -not $created.Body.id) {
    Record "Produccion Rabbit/Kafka" "FAIL" "Backend no creo la solicitud; HTTP $($created.Status)"
    $results | ConvertTo-Json -Depth 4
    return
}
$solicitudId = [long]$created.Body.id
Record "Produccion backend" "PASS" "Solicitud real creada: $solicitudId"

$rabbitPatterns = @(
    @{Name="Notificaciones ACK";Group="/ecs/dsy1107-romo3219801-notificaciones";Marker="ACK enviado:"}
    @{Name="Auditoria ACK";Group="/ecs/dsy1107-romo3219801-auditoria";Marker="AUDIT_EVENT"}
)
foreach ($check in $rabbitPatterns) {
    $found = $null
    $queryError = $null
    for ($attempt=1; $attempt -le $MaxAttempts; $attempt++) {
        $evidence = Get-LogEvidence $check.Group $check.Marker "$solicitudId"
        if ($evidence.Error) { $queryError = $evidence.Error; break }
        $found = $evidence.Events
        if ($found.Count -gt 0) { break }
        Start-Sleep -Seconds $RetrySeconds
    }
    if ($queryError) { Record $check.Name "FAIL" $queryError }
    elseif ($found.Count -gt 0) { Record $check.Name "PASS" "Evidence encontrada en CloudWatch" }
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
$documentQueryError=$null
for ($attempt=1; $attempt -le $MaxAttempts; $attempt++) {
    $documentEvidence=Get-LogEvidence "/ecs/dsy1107-romo3219801-documentos" "ACK documento enviado:" "$solicitudId"
    if ($documentEvidence.Error) { $documentQueryError=$documentEvidence.Error; break }
    $documentFound=$documentEvidence.Events
    if ($documentFound.Count -gt 0) { break }
    Start-Sleep -Seconds $RetrySeconds
}
if ($documentQueryError) { Record "Documentos ACK" "FAIL" $documentQueryError }
elseif ($documentFound.Count -gt 0) { Record "Documentos ACK" "PASS" "Evidencia posterior a aprobacion" }
else { Record "Documentos ACK" "BLOCKED" "Sin evidencia en el limite de reintentos" }

$analyticsMarker = "Evento anal$([char]0x00ED)tico publicado:"
$metricsMarker = "M$([char]0x00E9)trica persistida:"
$kafkaPatterns = @(
    @{Name="Kafka Analytics";Group="/ecs/dsy1107-romo3219801-analytics";Marker=$analyticsMarker}
    @{Name="Kafka Metrics";Group="/ecs/dsy1107-romo3219801-metrics";Marker=$metricsMarker}
)
foreach ($check in $kafkaPatterns) {
    $found = $null
    $queryError = $null
    for ($attempt=1; $attempt -le $MaxAttempts; $attempt++) {
        $evidence = Get-LogEvidence $check.Group $check.Marker "$solicitudId"
        if ($evidence.Error) { $queryError = $evidence.Error; break }
        $found = $evidence.Events
        if ($found.Count -gt 0) { break }
        Start-Sleep -Seconds $RetrySeconds
    }
    if ($queryError) { Record $check.Name "FAIL" $queryError }
    elseif ($found.Count -gt 0) { Record $check.Name "PASS" "Evidence encontrada en CloudWatch" }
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
