[CmdletBinding()]
param(
    [string]$ProjectName = "pedidos360-eft-rabbitmq",
    [string]$ManagementBaseUrl = "http://127.0.0.1:25682",
    [switch]$ClusterOnly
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
$expectedNodes = @("rabbit@rabbitmq-1", "rabbit@rabbitmq-2", "rabbit@rabbitmq-3")

function Invoke-Compose {
    param([string[]]$Arguments)

    $allArguments = $script:composePrefix + $Arguments
    $output = & docker @allArguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Docker Compose failed (exit $LASTEXITCODE): $($Arguments -join ' ')`n$($output -join "`n")"
    }
    return ($output -join "`n").Trim()
}

function Read-RabbitCredentials {
    if (-not (Test-Path -LiteralPath $script:envFile)) {
        throw "Missing ignored credentials file: $script:envFile. Copy .env.example to .env and set local values."
    }
    $values = @{}
    foreach ($line in Get-Content -LiteralPath $script:envFile) {
        if ($line -match '^\s*([^#=\s]+)\s*=\s*(.*)\s*$') {
            $values[$matches[1]] = $matches[2]
        }
    }
    foreach ($key in @("RABBITMQ_USER", "RABBITMQ_PASSWORD", "RABBITMQ_ERLANG_COOKIE")) {
        if ([string]::IsNullOrWhiteSpace($values[$key]) -or $values[$key] -like "CAMBIAR_*") {
            throw "Set a local non-placeholder value for $key in rabbitmq/.env."
        }
    }
    return @{
        User = $values["RABBITMQ_USER"]
        Password = $values["RABBITMQ_PASSWORD"]
    }
}

function Invoke-ManagementGet {
    param(
        [string]$BaseUrl,
        [string]$Path
    )
    $credentials = Read-RabbitCredentials
    $token = [Convert]::ToBase64String(
        [Text.Encoding]::UTF8.GetBytes("$($credentials.User):$($credentials.Password)")
    )
    return Invoke-RestMethod `
        -Uri "$BaseUrl$Path" `
        -Headers @{ Authorization = "Basic $token" } `
        -TimeoutSec 10
}

function Assert-ServiceHealthy {
    param([string]$Service)

    $containerId = (Invoke-Compose @("ps", "-q", $Service)).Trim()
    if ([string]::IsNullOrWhiteSpace($containerId)) {
        throw "Compose service '$Service' is not running in project '$ProjectName'."
    }
    $deadline = [DateTime]::UtcNow.AddSeconds(150)
    do {
        $state = & docker inspect $containerId --format "{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}" 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "Could not inspect service '$Service': $($state -join "`n")"
        }
        $stateText = ($state -join "").Trim()
        if ($stateText -eq "running|healthy") {
            Write-Output "HEALTHY $Service"
            return
        }
        if ($stateText -like "exited|*" -or $stateText -like "dead|*") {
            throw "Service '$Service' stopped before becoming healthy (state=$stateText)."
        }
        Start-Sleep -Seconds 3
    } while ([DateTime]::UtcNow -lt $deadline)
    if ($stateText -ne "running|healthy") {
        throw "Timed out waiting for '$Service' to become healthy (state=$stateText)."
    }
}

foreach ($service in @("rabbitmq-1", "rabbitmq-2", "rabbitmq-3")) {
    Assert-ServiceHealthy $service
}

$managementPorts = @(25682, 25683, 25684)
foreach ($port in $managementPorts) {
    $baseUrl = "http://127.0.0.1:$port"
    $nodes = Invoke-ManagementGet $baseUrl "/api/nodes"
    $running = @($nodes | Where-Object {
        $_.running.ToString() -eq "True"
    } | ForEach-Object { $_.name } | Sort-Object -Unique)
    $missingNodes = @()
    foreach ($expectedNode in $expectedNodes) {
        if ($running -notcontains $expectedNode) {
            $missingNodes += $expectedNode
        }
    }
    if ($missingNodes.Count -gt 0 -or $running.Count -ne $expectedNodes.Count) {
        throw "Management endpoint $port does not report the same three running cluster nodes: $($running -join ',')."
    }
    Write-Output "CLUSTER_MEMBERS port=$port nodes=$($running -join ',')"
}

if ($ClusterOnly) {
    Write-Output "RABBITMQ_CLUSTER_VALIDATION_PASS"
    return
}

$expectedQueues = @(
    "pedidos360.notificaciones.queue",
    "pedidos360.documentos.queue",
    "pedidos360.auditoria.queue",
    "pedidos360.notificaciones.dlq",
    "pedidos360.documentos.dlq",
    "pedidos360.auditoria.dlq"
)
$deadline = [DateTime]::UtcNow.AddSeconds(150)
$queues = @()
do {
    $queues = Invoke-ManagementGet $ManagementBaseUrl "/api/queues/%2F"
    $ready = $true
    foreach ($name in $expectedQueues) {
        $queue = $queues | Where-Object { $_.name -eq $name } | Select-Object -First 1
        if ($null -eq $queue -or $queue.type -ne "quorum" -or $queue.consumers -lt 1) {
            $ready = $false
            break
        }
    }
    if (-not $ready) {
        Start-Sleep -Seconds 3
    }
} while (-not $ready -and [DateTime]::UtcNow -lt $deadline)
if (-not $ready) {
    throw "Timed out waiting for all six quorum queues and their active consumers."
}

foreach ($name in $expectedQueues) {
    $queue = $queues | Where-Object { $_.name -eq $name } | Select-Object -First 1
    if ($null -eq $queue -or $queue.type -ne "quorum") {
        throw "Required quorum queue '$name' is missing."
    }
    if ($queue.consumers -lt 1) {
        throw "Required queue '$name' has no active consumer."
    }
    Write-Output "QUEUE_READY $name type=$($queue.type) consumers=$($queue.consumers)"
}

$bindings = Invoke-ManagementGet $ManagementBaseUrl "/api/bindings/%2F"
$exchanges = Invoke-ManagementGet $ManagementBaseUrl "/api/exchanges/%2F"
foreach ($expectedExchange in @(
        @{ Name = "pedidos360.solicitudes.events"; Type = "topic" },
        @{ Name = "pedidos360.dlx"; Type = "topic" },
        @{ Name = "pedidos360.solicitudes.audit"; Type = "direct" }
    )) {
    $exchange = $exchanges |
        Where-Object { $_.name -eq $expectedExchange.Name } |
        Select-Object -First 1
    if ($null -eq $exchange -or $exchange.type -ne $expectedExchange.Type) {
        throw "Exchange '$($expectedExchange.Name)' must exist as type '$($expectedExchange.Type)'."
    }
}

$eventsBindings = $bindings | Where-Object {
    $_.source -eq "pedidos360.solicitudes.events"
}
$eventBindings = @($eventsBindings | Where-Object {
    $_.destination_type -eq "queue" -and
    $_.destination -in @("pedidos360.notificaciones.queue", "pedidos360.documentos.queue")
})
if ($eventBindings.Count -lt 4) {
    throw "Topic exchange is missing expected notification/document bindings."
}
$expectedTopicBindings = @(
    "pedidos360.notificaciones.queue|solicitud.creada",
    "pedidos360.notificaciones.queue|solicitud.aprobada",
    "pedidos360.notificaciones.queue|solicitud.rechazada",
    "pedidos360.documentos.queue|solicitud.aprobada"
)
foreach ($expectedBinding in $expectedTopicBindings) {
    if (-not ($eventBindings | Where-Object {
                "$($_.destination)|$($_.routing_key)" -eq $expectedBinding
            })) {
        throw "Topic exchange binding is missing: $expectedBinding."
    }
}

$auditBindings = $bindings | Where-Object {
    $_.source -eq "pedidos360.solicitudes.audit"
}
$auditRoutes = @($auditBindings | Where-Object {
    $_.destination_type -eq "queue" -and
    $_.destination -eq "pedidos360.auditoria.queue"
} | ForEach-Object { $_.routing_key } | Sort-Object -Unique)
if (($auditRoutes -join ",") -ne "solicitud.aprobada,solicitud.creada,solicitud.rechazada") {
    throw "Direct audit exchange has unexpected routing keys: $($auditRoutes -join ',')."
}
$dlqBindings = @($bindings | Where-Object {
    $_.source -eq "pedidos360.dlx" -and
    $_.destination_type -eq "queue" -and
    $_.destination -in @(
        "pedidos360.notificaciones.dlq",
        "pedidos360.documentos.dlq",
        "pedidos360.auditoria.dlq"
    )
})
$expectedDlqBindings = @(
    "pedidos360.notificaciones.dlq|notificaciones.dead",
    "pedidos360.documentos.dlq|documentos.dead",
    "pedidos360.auditoria.dlq|auditoria.dead"
)
foreach ($expectedBinding in $expectedDlqBindings) {
    if (-not ($dlqBindings | Where-Object {
                "$($_.destination)|$($_.routing_key)" -eq $expectedBinding
            })) {
        throw "DLQ exchange binding is missing: $expectedBinding."
    }
}
Write-Output "EXCHANGES_READY topic=2 direct=1"
Write-Output "BINDINGS_READY topic=$($eventBindings.Count) audit=$($auditRoutes -join ',') dlq=$($dlqBindings.Count)"
Write-Output "RABBITMQ_CLUSTER_VALIDATION_PASS"
