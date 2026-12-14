[CmdletBinding()]
param(
    [string]$ProjectName = "pedidos360-eft-rabbitmq",
    [string]$AdminBaseUrl = "http://127.0.0.1:28084",
    [string]$ManagementBaseUrl = "http://127.0.0.1:25682"
)

$ErrorActionPreference = "Stop"
$composeFile = Join-Path $PSScriptRoot "docker-compose.yml"
$envFile = Join-Path $PSScriptRoot ".env"
$composePrefix = @(
    "compose",
    "--env-file", $envFile,
    "-p", $ProjectName,
    "-f", $composeFile
)
$credentialValues = @{}
$resourceFlags = @{
    Queue = $false
    Direct = $false
    Topic = $false
    DirectBinding = $false
    TopicBinding = $false
}

function Read-RabbitCredentials {
    if (-not (Test-Path -LiteralPath $script:envFile)) {
        throw "Missing ignored credentials file: $script:envFile."
    }
    foreach ($line in Get-Content -LiteralPath $script:envFile) {
        if ($line -match '^\s*([^#=\s]+)\s*=\s*(.*)\s*$') {
            $script:credentialValues[$matches[1]] = $matches[2]
        }
    }
    foreach ($key in @("RABBITMQ_USER", "RABBITMQ_PASSWORD", "RABBITMQ_ERLANG_COOKIE")) {
        if ([string]::IsNullOrWhiteSpace($script:credentialValues[$key]) -or
                $script:credentialValues[$key] -like "CAMBIAR_*") {
            throw "Set local non-placeholder values for RabbitMQ credentials in rabbitmq/.env."
        }
    }
}

function Get-AuthHeaders {
    $token = [Convert]::ToBase64String(
        [Text.Encoding]::UTF8.GetBytes(
            "$($script:credentialValues['RABBITMQ_USER']):$($script:credentialValues['RABBITMQ_PASSWORD'])"
        )
    )
    return @{ Authorization = "Basic $token" }
}

function Invoke-Admin {
    param(
        [string]$Method,
        [string]$Path,
        [object]$Body
    )
    $parameters = @{
        Method = $Method
        Uri = "$script:AdminBaseUrl$Path"
        TimeoutSec = 10
    }
    if ($null -ne $Body) {
        $parameters.ContentType = "application/json"
        $parameters.Body = $Body | ConvertTo-Json -Depth 8
    }
    return Invoke-RestMethod @parameters
}

function Invoke-Management {
    param(
        [string]$Method,
        [string]$Path,
        [object]$Body
    )
    $parameters = @{
        Method = $Method
        Uri = "$script:ManagementBaseUrl$Path"
        Headers = Get-AuthHeaders
        TimeoutSec = 10
    }
    if ($null -ne $Body) {
        $parameters.ContentType = "application/json"
        $parameters.Body = $Body | ConvertTo-Json -Depth 8
    }
    return Invoke-RestMethod @parameters
}

function Assert-ExpectedHttpStatus {
    param(
        [string]$Uri,
        [int]$ExpectedStatus,
        [hashtable]$Headers
    )
    try {
        Invoke-RestMethod -Method Delete -Uri $Uri -Headers $Headers -TimeoutSec 10 | Out-Null
        throw "Expected HTTP $ExpectedStatus from $Uri, but the request succeeded."
    }
    catch {
        $status = 0
        if ($null -ne $_.Exception.Response -and
                $null -ne $_.Exception.Response.StatusCode) {
            $status = [int]$_.Exception.Response.StatusCode
        }
        if ($status -ne $ExpectedStatus) {
            throw "Expected HTTP $ExpectedStatus from $Uri; received $status."
        }
    }
}

function Get-ComposeLogs {
    param([string[]]$Services)
    $arguments = $script:composePrefix + @("logs", "--since", "5m", "--no-color") + $Services
    $output = & docker @arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Could not read EFT RabbitMQ application logs: $($output -join "`n")"
    }
    return $output -join "`n"
}

function Wait-ForAdminHealth {
    $deadline = [DateTime]::UtcNow.AddSeconds(150)
    do {
        try {
            $health = Invoke-RestMethod `
                -Uri "$script:AdminBaseUrl/actuator/health" `
                -TimeoutSec 5
            if ($health.status -eq "UP") {
                return
            }
        }
        catch [System.Net.WebException] {
            Start-Sleep -Seconds 3
        }
        if ([DateTime]::UtcNow -lt $deadline) {
            Start-Sleep -Seconds 3
        }
    } while ([DateTime]::UtcNow -lt $deadline)
    throw "Timed out waiting for Rabbit Admin health."
}

function Wait-ForLog {
    param(
        [string[]]$Services,
        [string]$Needle,
        [int]$TimeoutSeconds = 45
    )
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        if ((Get-ComposeLogs $Services).Contains($Needle)) {
            return
        }
        Start-Sleep -Seconds 2
    } while ([DateTime]::UtcNow -lt $deadline)
    throw "Timed out waiting for expected application log marker '$Needle'."
}

function Publish-Message {
    param(
        [string]$Exchange,
        [string]$RoutingKey,
        [string]$MessageId,
        [string]$Payload
    )
    $path = "/api/exchanges/%2F/$Exchange/publish"
    $response = Invoke-Management "Post" $path @{
        properties = @{
            delivery_mode = 2
            message_id = $MessageId
            content_type = "application/json"
        }
        routing_key = $RoutingKey
        payload = $Payload
        payload_encoding = "string"
    }
    if ($response.routed -ne $true) {
        throw "Message was not routed by exchange '$Exchange' with key '$RoutingKey'."
    }
}

Read-RabbitCredentials
Wait-ForAdminHealth

$suffix = [Guid]::NewGuid().ToString("N")
$temporaryQueue = "eft.rabbit.e2e.$suffix.queue"
$temporaryDirect = "eft.rabbit.e2e.$suffix.direct"
$temporaryTopic = "eft.rabbit.e2e.$suffix.topic"
$directKey = "eft.audit.test"
$topicKey = "eft.test.#"
$managementHeaders = Get-AuthHeaders
$queueApiPath = "/api/queues/%2F/$temporaryQueue"
$directBindingPath = "/api/bindings/%2F/e/$temporaryDirect/q/$temporaryQueue"
$topicBindingPath = "/api/bindings/%2F/e/$temporaryTopic/q/$temporaryQueue"

try {
    Invoke-Admin "Post" "/admin/queues" @{
        name = $temporaryQueue
        deadLetterExchange = ""
        deadLetterRoutingKey = ""
    } | Out-Null
    $resourceFlags.Queue = $true

    Invoke-Admin "Post" "/admin/exchanges" @{
        name = $temporaryDirect
        type = "direct"
    } | Out-Null
    $resourceFlags.Direct = $true

    Invoke-Admin "Post" "/admin/exchanges" @{
        name = $temporaryTopic
        type = "topic"
    } | Out-Null
    $resourceFlags.Topic = $true

    Invoke-Admin "Post" "/admin/bindings" @{
        exchange = $temporaryDirect
        queue = $temporaryQueue
        routingKey = $directKey
    } | Out-Null
    $resourceFlags.DirectBinding = $true

    Invoke-Admin "Post" "/admin/bindings" @{
        exchange = $temporaryTopic
        queue = $temporaryQueue
        routingKey = $topicKey
    } | Out-Null
    $resourceFlags.TopicBinding = $true

    $directBindings = Invoke-Management "Get" $directBindingPath $null
    $topicBindings = Invoke-Management "Get" $topicBindingPath $null
    if (-not ($directBindings | Where-Object { $_.routing_key -eq $directKey })) {
        throw "Rabbit Admin direct binding was not effective."
    }
    if (-not ($topicBindings | Where-Object { $_.routing_key -eq $topicKey })) {
        throw "Rabbit Admin topic binding was not effective."
    }
    Write-Output "ADMIN_CREATE_BIND_VERIFY_PASS"

    Assert-ExpectedHttpStatus `
        "$AdminBaseUrl/admin/queues/pedidos360.auditoria.queue" `
        409 `
        @{}
    Write-Output "ESSENTIAL_RESOURCE_PROTECTION_PASS"

    $eventId = [Guid]::NewGuid().ToString()
    $solicitudId = Get-Random -Minimum 100000 -Maximum 999999
    $occurredAt = [DateTime]::UtcNow.ToString("o")
    $businessEvent = @{
        eventId = $eventId
        solicitudId = $solicitudId
        tipo = "EFT_VALIDATION"
        estado = "APROBADA"
        creadoPor = "eft-validation"
        creadoPorEmail = $null
        comentarioAprobador = $null
        ocurridoEn = $occurredAt
    } | ConvertTo-Json -Compress
    $auditEvent = @{
        eventId = $eventId
        solicitudId = $solicitudId
        accion = "SOLICITUD_APROBADA"
        estado = "APROBADA"
        ocurridoEn = $occurredAt
        origen = "rabbitmq-e2e"
    } | ConvertTo-Json -Compress

    Publish-Message "pedidos360.solicitudes.events" "solicitud.aprobada" $eventId $businessEvent
    Publish-Message "pedidos360.solicitudes.audit" "solicitud.aprobada" $eventId $auditEvent
    Wait-ForLog @("notificaciones-service") "Notificacion procesada: eventId=$eventId"
    Wait-ForLog @("documentos-service") "Documento generado: eventId=$eventId"
    Wait-ForLog @("auditoria-service") "AUDIT_EVENT eventId=$eventId"
    Write-Output "BUSINESS_PRODUCE_CONSUME_PASS eventId=$eventId"

    $invalidCases = @(
        @{
            Exchange = "pedidos360.solicitudes.events"
            RoutingKey = "solicitud.creada"
            Queue = "pedidos360.notificaciones.queue"
            Services = @("notificaciones-service")
        },
        @{
            Exchange = "pedidos360.solicitudes.events"
            RoutingKey = "solicitud.aprobada"
            Queue = "pedidos360.documentos.queue"
            Services = @("documentos-service")
        },
        @{
            Exchange = "pedidos360.solicitudes.audit"
            RoutingKey = "solicitud.rechazada"
            Queue = "pedidos360.auditoria.queue"
            Services = @("auditoria-service")
        }
    )
    foreach ($testCase in $invalidCases) {
        $invalidId = [Guid]::NewGuid().ToString()
        Publish-Message `
            $testCase.Exchange `
            $testCase.RoutingKey `
            $invalidId `
            "{invalid-json"
        Wait-ForLog `
            $testCase.Services `
            "DLQ_RECORD eventId=$invalidId reason=rejected origin=$($testCase.Queue)"
        Write-Output "DLQ_RECORDED queue=$($testCase.Queue) eventId=$invalidId"
    }

    $queues = Invoke-Management "Get" "/api/queues/%2F" $null
    foreach ($name in @(
            "pedidos360.notificaciones.dlq",
            "pedidos360.documentos.dlq",
            "pedidos360.auditoria.dlq"
        )) {
        $queue = $queues | Where-Object { $_.name -eq $name } | Select-Object -First 1
        if ($null -eq $queue -or $queue.messages_ready -ne 0) {
            throw "DLQ '$name' still contains messages or is missing."
        }
    }
    Write-Output "DLQ_ALL_CONSUMED_PASS"
}
finally {
    $cleanupErrors = @()
    if ($resourceFlags.TopicBinding) {
        try {
            Invoke-Admin "Delete" "/admin/bindings" @{
                exchange = $temporaryTopic
                queue = $temporaryQueue
                routingKey = $topicKey
            } | Out-Null
        }
        catch { $cleanupErrors += "topic binding" }
    }
    if ($resourceFlags.DirectBinding) {
        try {
            Invoke-Admin "Delete" "/admin/bindings" @{
                exchange = $temporaryDirect
                queue = $temporaryQueue
                routingKey = $directKey
            } | Out-Null
        }
        catch { $cleanupErrors += "direct binding" }
    }
    if ($resourceFlags.Queue) {
        try {
            Invoke-Admin "Delete" "/admin/queues/$temporaryQueue" $null | Out-Null
        }
        catch { $cleanupErrors += "queue" }
    }
    if ($resourceFlags.Topic) {
        try {
            Invoke-Admin "Delete" "/admin/exchanges/$temporaryTopic" $null | Out-Null
        }
        catch { $cleanupErrors += "topic exchange" }
    }
    if ($resourceFlags.Direct) {
        try {
            Invoke-Admin "Delete" "/admin/exchanges/$temporaryDirect" $null | Out-Null
        }
        catch { $cleanupErrors += "direct exchange" }
    }
    if ($cleanupErrors.Count -gt 0) {
        throw "Temporary Rabbit Admin resources could not be cleaned: $($cleanupErrors -join ', ')."
    }
}

if ($resourceFlags.Queue -or $resourceFlags.Direct -or $resourceFlags.Topic) {
    $remainingQueues = Invoke-Management "Get" "/api/queues/%2F" $null
    $remainingExchanges = Invoke-Management "Get" "/api/exchanges/%2F" $null
    $remainingBindings = Invoke-Management "Get" "/api/bindings/%2F" $null
    if ($remainingQueues | Where-Object { $_.name -eq $temporaryQueue }) {
        throw "Temporary queue cleanup verification failed."
    }
    if ($remainingExchanges | Where-Object {
            $_.name -eq $temporaryDirect -or $_.name -eq $temporaryTopic
        }) {
        throw "Temporary exchange cleanup verification failed."
    }
    if ($remainingBindings | Where-Object {
            $_.destination -eq $temporaryQueue
        }) {
        throw "Temporary binding cleanup verification failed."
    }
    Write-Output "CLEANUP_OK"
}
