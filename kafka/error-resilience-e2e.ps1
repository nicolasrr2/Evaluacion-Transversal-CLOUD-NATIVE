$ErrorActionPreference = 'Stop'

$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$projectName = 'pedidos360-eft'
$composeFile = Join-Path $PSScriptRoot 'docker-compose.yml'
$composePrefix = @('compose', '-p', $projectName, '-f', $composeFile)
$bootstrap = 'kafka1:29092,kafka2:29092,kafka3:29092'
$hostBootstrap = 'localhost:19092,localhost:19093,localhost:19094'
$suffix = [Guid]::NewGuid().ToString('N').Substring(0, 10)
$prefix = "eft-lab-$suffix"
$eventsTopic = "$prefix-events"
$analyticsTopic = "$prefix-analytics"
$exhaustEventsTopic = "$prefix-retry-events"
$exhaustAnalyticsTopic = "$prefix-retry-analytics"
$metricsPort = 18085
$analyticsPort = 18084
$exhaustAnalyticsPort = 18086
$logDirectory = Join-Path ([System.IO.Path]::GetTempPath()) "pedidos360-$suffix"
$managedEnvironmentVariables = @(
    'KAFKA_ENABLED', 'KAFKA_BOOTSTRAP_SERVERS', 'KAFKA_CONSUMER_GROUP_ID',
    'KAFKA_SOLICITUDES_EVENTS_TOPIC', 'KAFKA_SOLICITUDES_ANALYTICS_TOPIC',
    'KAFKA_MAX_RETRIES', 'KAFKA_RETRY_INITIAL_INTERVAL', 'KAFKA_RETRY_MAX_INTERVAL',
    'KAFKA_RETRY_MULTIPLIER', 'KAFKA_PUBLISH_TIMEOUT', 'METRICS_DATASOURCE_URL'
)
$previousEnvironment = @{}
foreach ($name in $managedEnvironmentVariables) {
    $previousEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
}
$metricsProcessId = $null
$analyticsProcessId = $null
$retryProcessId = $null
$temporaryTopics = @(
    $eventsTopic,
    "$eventsTopic.DLT",
    $analyticsTopic,
    "$analyticsTopic.DLT",
    $exhaustEventsTopic,
    "$exhaustEventsTopic.DLT"
)
$temporaryGroups = @(
    "$prefix-analytics",
    "$prefix-metrics",
    "$prefix-retry-exhaust"
)

New-Item -ItemType Directory -Path $logDirectory | Out-Null

function Invoke-KafkaCommand {
    param([string[]] $Arguments)

    $composeArguments = $script:composePrefix + @('exec', '-T', 'kafka1') + $Arguments
    $output = & docker @composeArguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Kafka command failed ($LASTEXITCODE): $($Arguments -join ' ')`n$($output -join "`n")"
    }
    return $output
}

function New-LabTopic {
    param([string] $Name)

    Invoke-KafkaCommand @(
        'kafka-topics', '--bootstrap-server', $script:bootstrap,
        '--create', '--topic', $Name, '--partitions', '1', '--replication-factor', '3'
    ) | Out-Null
    Invoke-KafkaCommand @(
        'kafka-configs', '--bootstrap-server', $script:bootstrap, '--alter',
        '--entity-type', 'topics', '--entity-name', $Name,
        '--add-config', 'min.insync.replicas=2,cleanup.policy=delete,retention.ms=3600000'
    ) | Out-Null
}

function Get-LabTopicCount {
    param([string] $Name)

    $offsets = Invoke-KafkaCommand @(
        'kafka-get-offsets', '--bootstrap-server', $script:bootstrap,
        '--topic', $Name, '--time', '-1'
    )
    $count = [long]0
    foreach ($line in $offsets) {
        $parts = "$line".Split(':')
        $count += [long]$parts[$parts.Length - 1]
    }
    return $count
}

function Wait-LabTopicCount {
    param(
        [string] $Name,
        [long] $Expected,
        [int] $TimeoutSeconds = 20
    )

    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    while ((Get-LabTopicCount $Name) -lt $Expected) {
        if ($timer.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
            throw "Timed out waiting for $Expected records in $Name; found $(Get-LabTopicCount $Name)."
        }
        Start-Sleep -Milliseconds 250
    }
}

function Send-LabRecord {
    param(
        [string] $Topic,
        [string] $Key,
        [string] $Json
    )

    $line = "$Key`:$Json"
    $composeArguments = $script:composePrefix + @(
        'exec', '-T', '-i', 'kafka1', 'kafka-console-producer',
        '--bootstrap-server', $script:bootstrap, '--topic', $Topic,
        '--property', 'parse.key=true', '--property', 'key.separator=:'
    )
    $line | & docker @composeArguments
    if ($LASTEXITCODE -ne 0) {
        throw "Could not publish synthetic lab event to $Topic."
    }
}

function Start-LabService {
    param(
        [string] $Jar,
        [string] $Port,
        [string] $Group,
        [string] $InputTopic,
        [string] $OutputTopic,
        [string] $Name,
        [switch] $MemoryMetrics,
        [string] $MaxRetries = '3'
    )

    $env:KAFKA_ENABLED = 'true'
    $env:KAFKA_BOOTSTRAP_SERVERS = $script:hostBootstrap
    $env:KAFKA_CONSUMER_GROUP_ID = $Group
    $env:KAFKA_SOLICITUDES_EVENTS_TOPIC = $InputTopic
    $env:KAFKA_SOLICITUDES_ANALYTICS_TOPIC = $OutputTopic
    $env:KAFKA_MAX_RETRIES = $MaxRetries
    $env:KAFKA_RETRY_INITIAL_INTERVAL = '250ms'
    $env:KAFKA_RETRY_MAX_INTERVAL = '2s'
    $env:KAFKA_RETRY_MULTIPLIER = '2.0'
    $env:KAFKA_PUBLISH_TIMEOUT = '250ms'
    if ($MemoryMetrics) {
        $env:METRICS_DATASOURCE_URL = "jdbc:h2:mem:ev3-$script:suffix;DB_CLOSE_DELAY=-1"
    }

    $stdout = Join-Path $script:logDirectory "$Name.stdout.log"
    $stderr = Join-Path $script:logDirectory "$Name.stderr.log"
    $arguments = @(
        '-jar', $Jar, "--server.port=$Port",
        '--spring.kafka.producer.properties[max.block.ms]=300'
    )
    $process = Start-Process -FilePath 'java' -ArgumentList $arguments `
        -WorkingDirectory $script:root -PassThru `
        -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    return [int]$process.Id
}

function Wait-MetricsApi {
    param([int] $Port)

    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt 60) {
        try {
            Invoke-RestMethod -Uri "http://localhost:$Port/api/metrics" -TimeoutSec 2 | Out-Null
            return
        }
        catch {
            Start-Sleep -Milliseconds 500
        }
    }
    throw "Metrics Service did not become ready on port $Port."
}

function Get-RequestMetricCount {
    param([int] $Port, [long] $RequestId)

    try {
        $response = Invoke-RestMethod -Uri "http://localhost:$Port/api/metrics/requests/$RequestId" -TimeoutSec 2
        return $response.Count
    }
    catch {
        return 0
    }
}

function Wait-RequestMetric {
    param([int] $Port, [long] $RequestId, [int] $Expected)

    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    while ((Get-RequestMetricCount $Port $RequestId) -lt $Expected) {
        if ($timer.Elapsed.TotalSeconds -ge 20) {
            throw "Metrics did not persist $Expected event(s) for request $RequestId."
        }
        Start-Sleep -Milliseconds 250
    }
}

function Get-ServiceLogs {
    param([string] $Name)

    $stdout = Join-Path $script:logDirectory "$Name.stdout.log"
    $stderr = Join-Path $script:logDirectory "$Name.stderr.log"
    $parts = @()
    if (Test-Path $stdout) { $parts += Get-Content -LiteralPath $stdout -Raw }
    if (Test-Path $stderr) { $parts += Get-Content -LiteralPath $stderr -Raw }
    return $parts -join "`n"
}

$failed = $true
try {
    $analyticsJar = Get-ChildItem (Join-Path $root 'microservices\analytics-service\target\*.jar') |
        Where-Object { $_.Name -notmatch 'original|sources|javadoc' } |
        Select-Object -First 1
    $metricsJar = Get-ChildItem (Join-Path $root 'microservices\metrics-service\target\*.jar') |
        Where-Object { $_.Name -notmatch 'original|sources|javadoc' } |
        Select-Object -First 1
    if ($null -eq $analyticsJar -or $null -eq $metricsJar) {
        throw 'Build the analytics-service and metrics-service jars before running this script.'
    }

    foreach ($topic in $temporaryTopics) {
        if ($topic -notlike "$prefix*") {
            throw "Refusing to create a topic outside the temporary prefix: $topic"
        }
    }
    foreach ($topic in @(
        $eventsTopic, "$eventsTopic.DLT", "$analyticsTopic.DLT",
        $exhaustEventsTopic, "$exhaustEventsTopic.DLT"
    )) {
        New-LabTopic $topic
    }

    $metricsProcessId = Start-LabService $metricsJar.FullName "$metricsPort" "$prefix-metrics" `
        $eventsTopic $analyticsTopic 'metrics' -MemoryMetrics
    Wait-MetricsApi $metricsPort

    $analyticsProcessId = Start-LabService $analyticsJar.FullName "$analyticsPort" "$prefix-analytics" `
        $eventsTopic $analyticsTopic 'analytics' -MaxRetries '6'
    Start-Sleep -Seconds 5

    $occurredAt = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $startDate = [DateTime]::UtcNow.Date.AddDays(-2).ToString('yyyy-MM-dd')
    $endDate = [DateTime]::UtcNow.Date.ToString('yyyy-MM-dd')
    $requestId = [long](Get-Random -Minimum 100000000 -Maximum 2000000000)
    $eventId = [Guid]::NewGuid().ToString()
    $validSolicitud = [ordered]@{
        eventId = $eventId
        solicitudId = $requestId
        eventType = 'SOLICITUD_CREATED'
        occurredAt = $occurredAt
        schemaVersion = 1
        status = 'PENDIENTE'
        requestType = 'EV3_LAB'
        fechaInicio = $startDate
        fechaFin = $endDate
    } | ConvertTo-Json -Compress

    Send-LabRecord $eventsTopic 'malformed-json' '{"eventId":'
    $invalidSolicitud = [ordered]@{
        eventId = ''
        solicitudId = $requestId + 1
        eventType = 'SOLICITUD_CREATED'
        occurredAt = $occurredAt
        schemaVersion = 1
        status = 'PENDIENTE'
        requestType = 'EV3_LAB'
        fechaInicio = $startDate
        fechaFin = $endDate
    } | ConvertTo-Json -Compress
    Send-LabRecord $eventsTopic 'invalid-dto' $invalidSolicitud
    $nullEventIdSolicitud = [ordered]@{
        eventId = $null
        solicitudId = $requestId + 3
        eventType = 'SOLICITUD_CREATED'
        occurredAt = $occurredAt
        schemaVersion = 1
        status = 'PENDIENTE'
        requestType = 'EV3_LAB'
        fechaInicio = $startDate
        fechaFin = $endDate
    } | ConvertTo-Json -Compress
    Send-LabRecord $eventsTopic 'null-event-id' $nullEventIdSolicitud
    $unknownSolicitud = [ordered]@{
        eventId = [Guid]::NewGuid().ToString()
        solicitudId = $requestId + 2
        eventType = 'UNKNOWN_LAB_TYPE'
        occurredAt = $occurredAt
        schemaVersion = 1
        status = 'PENDIENTE'
        requestType = 'EV3_LAB'
        fechaInicio = $startDate
        fechaFin = $endDate
    } | ConvertTo-Json -Compress
    Send-LabRecord $eventsTopic 'unknown-type' $unknownSolicitud
    $mismatchedSolicitud = [ordered]@{
        eventId = [Guid]::NewGuid().ToString()
        solicitudId = $requestId + 4
        eventType = 'SOLICITUD_CREATED'
        occurredAt = $occurredAt
        schemaVersion = 1
        status = 'APROBADA'
        requestType = 'EV3_LAB'
        fechaInicio = $startDate
        fechaFin = $endDate
    } | ConvertTo-Json -Compress
    Send-LabRecord $eventsTopic 'mismatched-type-status' $mismatchedSolicitud
    Wait-LabTopicCount "$eventsTopic.DLT" 5

    Send-LabRecord $eventsTopic "$requestId" $validSolicitud
    Start-Sleep -Milliseconds 900
    New-LabTopic $analyticsTopic
    Wait-LabTopicCount $analyticsTopic 1
    Wait-RequestMetric $metricsPort $requestId 1
    $derivedCountAfterRecovery = Get-LabTopicCount $analyticsTopic
    if ($derivedCountAfterRecovery -ne 1) {
        throw "Expected one derived event after recovery; found $derivedCountAfterRecovery."
    }

    $analyticsEventId = [Guid]::NewGuid().ToString()
    $validAnalytics = [ordered]@{
        eventId = $analyticsEventId
        sourceEventId = $eventId
        solicitudId = $requestId
        eventType = 'SOLICITUD_ANALYTICS'
        status = 'PENDIENTE'
        requestType = 'EV3_LAB'
        solicitudDurationDays = 2
        occurredAt = $occurredAt
        schemaVersion = 1
    } | ConvertTo-Json -Compress

    Send-LabRecord $eventsTopic "$requestId" $validSolicitud
    Start-Sleep -Seconds 2
    if ((Get-LabTopicCount $analyticsTopic) -ne $derivedCountAfterRecovery) {
        throw 'A duplicate source event produced a second analytics event.'
    }

    $invalidAnalytics = [ordered]@{
        eventId = ''
        sourceEventId = [Guid]::NewGuid().ToString()
        solicitudId = $requestId + 10
        eventType = 'SOLICITUD_ANALYTICS'
        status = 'PENDIENTE'
        requestType = 'EV3_LAB'
        solicitudDurationDays = 1
        occurredAt = $occurredAt
        schemaVersion = 1
    } | ConvertTo-Json -Compress
    Send-LabRecord $analyticsTopic 'invalid-dto' $invalidAnalytics
    $unknownAnalytics = [ordered]@{
        eventId = [Guid]::NewGuid().ToString()
        sourceEventId = [Guid]::NewGuid().ToString()
        solicitudId = $requestId + 11
        eventType = 'UNKNOWN_LAB_TYPE'
        status = 'PENDIENTE'
        requestType = 'EV3_LAB'
        solicitudDurationDays = 1
        occurredAt = $occurredAt
        schemaVersion = 1
    } | ConvertTo-Json -Compress
    Send-LabRecord $analyticsTopic 'unknown-type' $unknownAnalytics
    Send-LabRecord $analyticsTopic 'malformed-json' '{"eventId":'
    Wait-LabTopicCount "$analyticsTopic.DLT" 3

    $duplicateMetrics = "$analyticsTopic`:$validAnalytics"
    $composeArguments = $composePrefix + @(
        'exec', '-T', '-i', 'kafka1', 'kafka-console-producer',
        '--bootstrap-server', $bootstrap, '--topic', $analyticsTopic,
        '--property', 'parse.key=true', '--property', 'key.separator=:'
    )
    $duplicateMetrics | & docker @composeArguments
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not publish the synthetic duplicate analytics records.'
    }
    $duplicateMetrics | & docker @composeArguments
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not publish the second synthetic duplicate analytics record.'
    }
    Wait-LabTopicCount "$analyticsTopic.DLT" 3
    Start-Sleep -Seconds 2
    if ((Get-RequestMetricCount $metricsPort $requestId) -ne 1) {
        throw "Duplicate sourceEventId was not deduplicated for request $requestId."
    }

    $retryProcessId = Start-LabService $analyticsJar.FullName "$exhaustAnalyticsPort" "$prefix-retry-exhaust" `
        $exhaustEventsTopic $exhaustAnalyticsTopic 'retry-exhausted'
    Start-Sleep -Seconds 5
    $exhaustedEvent = $validSolicitud | ConvertFrom-Json
    $exhaustedEvent.eventId = [Guid]::NewGuid().ToString()
    $exhaustedEvent.solicitudId = $requestId + 20
    $exhaustedJson = $exhaustedEvent | ConvertTo-Json -Compress
    Send-LabRecord $exhaustEventsTopic "$($requestId + 20)" $exhaustedJson
    Wait-LabTopicCount "$exhaustEventsTopic.DLT" 1 30

    $retryLogs = Get-ServiceLogs 'analytics'
    if ($retryLogs -notmatch 'TimeoutException|not present in metadata|No se confirmó la publicación analítica') {
        throw 'The output-topic outage was not visible in analytics logs; retry behavior is unverified.'
    }
    $failed = $false
    Write-Output "PASS: synthetic analytics JSON/DTO/type DLT records: $(Get-LabTopicCount "$eventsTopic.DLT")"
    Write-Output "PASS: null eventId and mismatched event type/status were rejected to the DLT"
    Write-Output "PASS: transient output-topic failure recovered; one derived event was published"
    Write-Output "PASS: duplicate source event did not produce another derived event"
    Write-Output "PASS: duplicate eventId/sourceEventId produced one persisted metric for request $requestId"
    Write-Output "PASS: synthetic analytics metrics JSON/DTO/type DLT records: $(Get-LabTopicCount "$analyticsTopic.DLT")"
    Write-Output "PASS: exhausted publisher retries routed the second source event to $exhaustEventsTopic.DLT"
    Write-Output "Synthetic lab only: all messages used unique eft-lab-$suffix topics and an in-memory metrics database."
}
finally {
    $cleanupErrors = @()
    $trackedPids = @{
        'retry-exhausted' = $retryProcessId
        'analytics' = $analyticsProcessId
        'metrics' = $metricsProcessId
    }
    foreach ($name in @('retry-exhausted', 'analytics', 'metrics')) {
        $processIdsToStop = @($trackedPids[$name])
        $stdout = Join-Path $logDirectory "$name.stdout.log"
        if (Test-Path $stdout) {
            $startupLog = Get-Content -LiteralPath $stdout -Raw
            $match = [regex]::Match($startupLog, 'with PID (\d+)')
            if ($match.Success) {
                $processIdsToStop += [int]$match.Groups[1].Value
            }
        }

        foreach ($processId in ($processIdsToStop | Select-Object -Unique)) {
            if ($null -eq $processId -or $processId -le 0) {
                continue
            }
            if (Get-Process -Id $processId -ErrorAction SilentlyContinue) {
                try {
                    Stop-Process -Id $processId
                    $timer = [System.Diagnostics.Stopwatch]::StartNew()
                    while ((Get-Process -Id $processId -ErrorAction SilentlyContinue) -and
                            $timer.Elapsed.TotalSeconds -lt 10) {
                        Start-Sleep -Milliseconds 250
                    }
                    if (Get-Process -Id $processId -ErrorAction SilentlyContinue) {
                        throw "Test JVM $processId did not stop."
                    }
                }
                catch {
                    $cleanupErrors += $_.Exception.Message
                }
            }
        }
    }
    Start-Sleep -Milliseconds 500

    $remainingGroups = @($temporaryGroups)
    $groupCleanupError = $null
    $groupCleanupDeadline = [DateTime]::UtcNow.AddSeconds(60)
    do {
        try {
            $existingGroups = @(
                Invoke-KafkaCommand @(
                    'kafka-consumer-groups', '--bootstrap-server', $bootstrap, '--list'
                ) | ForEach-Object { "$_".Trim() }
            )
            foreach ($group in $temporaryGroups) {
                if ($group -notlike "$prefix-*") {
                    throw "Refusing to delete a consumer group outside the temporary prefix: $group"
                }
                if ($existingGroups -contains $group) {
                    Invoke-KafkaCommand @(
                        'kafka-consumer-groups', '--bootstrap-server', $bootstrap,
                        '--delete', '--group', $group
                    ) | Out-Null
                }
            }
            $remainingList = @(
                Invoke-KafkaCommand @(
                    'kafka-consumer-groups', '--bootstrap-server', $bootstrap, '--list'
                ) | ForEach-Object { "$_".Trim() }
            )
            $remainingGroups = @($temporaryGroups | Where-Object { $remainingList -contains $_ })
            $groupCleanupError = $null
        }
        catch {
            $groupCleanupError = $_.Exception.Message
        }
        if ($remainingGroups.Count -gt 0) {
            Start-Sleep -Seconds 1
        }
    } while ($remainingGroups.Count -gt 0 -and [DateTime]::UtcNow -lt $groupCleanupDeadline)

    if ($remainingGroups.Count -gt 0) {
        $detail = if ($groupCleanupError) { " Last error: $groupCleanupError" } else { "" }
        $cleanupErrors += "Temporary consumer groups remain after cleanup: $($remainingGroups -join ',').$detail"
    }

    foreach ($topic in $temporaryTopics) {
        if ($topic -like "$prefix*") {
            try {
                Invoke-KafkaCommand @(
                    'kafka-topics', '--bootstrap-server', $bootstrap, '--delete', '--topic', $topic
                ) | Out-Null
            }
            catch {
                $cleanupErrors += "Temporary topic cleanup failed for ${topic}: $($_.Exception.Message)"
            }
        }
    }

    foreach ($name in $managedEnvironmentVariables) {
        [Environment]::SetEnvironmentVariable($name, $previousEnvironment[$name], 'Process')
    }

    if ($failed -or $cleanupErrors.Count -gt 0) {
        Write-Warning "Failure logs preserved at $logDirectory"
        foreach ($name in @('analytics', 'metrics', 'retry-exhausted')) {
            $logs = Get-ServiceLogs $name
            if ($logs) {
                Write-Output "---- $name logs ----"
                Write-Output $logs
            }
        }
    }
    elseif (Test-Path $logDirectory) {
        Remove-Item -LiteralPath $logDirectory -Recurse -Force
    }

    if ($cleanupErrors.Count -gt 0) {
        throw ($cleanupErrors -join [Environment]::NewLine)
    }
}
