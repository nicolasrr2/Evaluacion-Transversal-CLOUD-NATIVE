[CmdletBinding()]
param(
    [string]$BaseUrl = "http://127.0.0.1:28086",
    [string]$ProjectName = "pedidos360-eft"
)

$ErrorActionPreference = "Stop"
$composeFile = Join-Path $PSScriptRoot "docker-compose.yml"
$composePrefix = @("compose", "-p", $ProjectName, "-f", $composeFile)
$topic = "ev3-admin-test-" + [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
$group = "ev3-admin-test-group-" + [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
$base = $BaseUrl.TrimEnd("/")
$consumerProcess = $null
$topicCreated = $false
$groupCreated = $false
$topicMayExist = $false
$groupMayExist = $false
$operationError = $null
$cleanupErrors = New-Object System.Collections.Generic.List[string]

function Invoke-Json([string]$Method, [string]$Uri, [object]$Body) {
    if ($null -eq $Body) {
        return Invoke-RestMethod -Method $Method -Uri $Uri -TimeoutSec 15
    }
    return Invoke-RestMethod -Method $Method -Uri $Uri -ContentType "application/json" `
        -Body (ConvertTo-Json $Body -Compress -Depth 5) -TimeoutSec 15
}

function Assert-HttpStatus(
    [string]$Method,
    [string]$Uri,
    [object]$Body,
    [int]$ExpectedStatus,
    [string]$Label
) {
    try {
        $null = Invoke-Json $Method $Uri $Body
    } catch {
        $response = $_.Exception.Response
        if ($null -eq $response) {
            throw "$Label failed without an HTTP response: $($_.Exception.Message)"
        }
        $actualStatus = [int]$response.StatusCode
        if ($actualStatus -ne $ExpectedStatus) {
            throw "$Label returned HTTP $actualStatus; expected HTTP $ExpectedStatus."
        }
        Write-Output "$Label HTTP=$actualStatus"
        return
    }
    throw "$Label unexpectedly succeeded; expected HTTP $ExpectedStatus."
}

function Invoke-KafkaCli([string[]]$Arguments) {
    $previousErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $composeArguments = $script:composePrefix + @("exec", "-T", "kafka1") + $Arguments
        $output = & docker @composeArguments 2>&1
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    if ($exitCode -ne 0) {
        throw "Kafka CLI failed (exit $exitCode): $($Arguments -join ' ')`n$($output -join "`n")"
    }
    return $output -join "`n"
}

function Wait-ConsumerGroupMembers([bool]$ExpectedActive, [int]$TimeoutSeconds = 25) {
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $lastState = "unknown"
    while ([DateTime]::UtcNow -lt $deadline) {
        try {
            $info = Invoke-Json "GET" "$base/admin/groups/$group" $null
            $memberCount = @($info.members).Count
            $lastState = "$($info.state), members=$memberCount"
            if (($ExpectedActive -and $memberCount -gt 0) -or
                    (-not $ExpectedActive -and $memberCount -eq 0)) {
                return $info
            }
        } catch {
            $lastState = $_.Exception.Message
        }
        Start-Sleep -Milliseconds 250
    }
    throw "Timed out waiting for consumer group active=$ExpectedActive; last state: $lastState"
}

function Wait-TopicListed([int]$TimeoutSeconds = 15) {
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $lastState = "not listed"
    while ([DateTime]::UtcNow -lt $deadline) {
        try {
            $topics = Invoke-Json "GET" "$base/admin/topics" $null
            if (@($topics | Where-Object { $_.name -eq $topic }).Count -eq 1) {
                return
            }
            $lastState = "topic not yet listed"
        } catch {
            $lastState = $_.Exception.Message
        }
        Start-Sleep -Milliseconds 250
    }
    throw "Temporary topic '$topic' did not appear in GET /admin/topics; last state: $lastState"
}

try {
    $containerId = (& docker @composePrefix ps -q kafka1 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($containerId)) {
        throw "Required Kafka service kafka1 is not running in Compose project '$ProjectName'."
    }
    $containerState = & docker inspect $containerId --format "{{.State.Status}}" 2>&1
    if ($LASTEXITCODE -ne 0 -or $containerState -ne "running") {
        throw "Required Kafka service kafka1 is not running in Compose project '$ProjectName'."
    }

    $cluster = Invoke-Json "GET" "$base/admin/cluster" $null
    Write-Output ("CLUSTER brokerCount=" + @($cluster.brokers).Count)

    $topicMayExist = $true
    $created = Invoke-Json "POST" "$base/admin/topics" @{
        name = $topic
        partitions = 1
        replicationFactor = 3
        config = @{
            "cleanup.policy" = "delete"
            "retention.ms" = "60000"
            "min.insync.replicas" = "2"
        }
    }
    $topicCreated = $true
    Write-Output ("CREATE " + ($created | ConvertTo-Json -Compress))

    Wait-TopicListed

    $before = Invoke-KafkaCli @(
        "kafka-topics", "--bootstrap-server", "kafka1:29092",
        "--describe", "--topic", $topic
    )
    if ($before -notmatch "PartitionCount:\s*1" -or $before -notmatch "ReplicationFactor:\s*3") {
        throw "Initial topic partition or replication values are incorrect: $before"
    }
    Write-Output "BEFORE:"
    Write-Output $before

    $configured = Invoke-Json "PUT" "$base/admin/topics/$topic/config" @{
        retentionMs = 120000
        cleanupPolicy = "delete"
        minInSyncReplicas = 2
    }
    Write-Output ("CONFIG " + ($configured | ConvertTo-Json -Compress))

    $partitioned = Invoke-Json "PUT" "$base/admin/topics/$topic/partitions" @{
        partitions = 2
    }
    Write-Output ("PARTITIONS " + ($partitioned | ConvertTo-Json -Compress))

    $effectiveConfig = Invoke-KafkaCli @(
        "kafka-configs", "--bootstrap-server", "kafka1:29092",
        "--describe", "--entity-type", "topics", "--entity-name", $topic
    )
    foreach ($expectedConfig in @(
        "retention\.ms=120000",
        "cleanup\.policy=delete",
        "min\.insync\.replicas=2"
    )) {
        if ($effectiveConfig -notmatch $expectedConfig) {
            throw "Effective topic config did not include '$expectedConfig': $effectiveConfig"
        }
    }
    $after = Invoke-KafkaCli @(
        "kafka-topics", "--bootstrap-server", "kafka1:29092",
        "--describe", "--topic", $topic
    )
    if ($after -notmatch "PartitionCount:\s*2" -or $after -notmatch "ReplicationFactor:\s*3") {
        throw "Updated topic partition or replication values are incorrect: $after"
    }
    Write-Output "CONFIG EFFECTIVE:"
    Write-Output $effectiveConfig
    Write-Output "AFTER:"
    Write-Output $after

    Assert-HttpStatus "POST" "$base/admin/topics" @{
        name = $topic
        partitions = 1
        replicationFactor = 3
    } 409 "DUPLICATE"

    $groupMayExist = $true
    $consumerArguments = $composePrefix + @(
        "exec", "-T", "kafka1", "kafka-console-consumer",
        "--bootstrap-server", "kafka1:29092",
        "--topic", $topic,
        "--group", $group,
        "--consumer-property", "session.timeout.ms=6000",
        "--consumer-property", "heartbeat.interval.ms=2000",
        "--timeout-ms", "10000"
    )
    $consumerProcess = Start-Process -FilePath "docker" -ArgumentList $consumerArguments -PassThru -WindowStyle Hidden
    $activeGroup = Wait-ConsumerGroupMembers $true
    $groupCreated = $true

    $listedGroups = Invoke-Json "GET" "$base/admin/groups" $null
    if (@($listedGroups | Where-Object { $_.groupId -eq $group }).Count -ne 1) {
        throw "Temporary consumer group was not returned by GET /admin/groups."
    }
    $record = "eft-admin-" + [Guid]::NewGuid().ToString("N")
    $producerArguments = $composePrefix + @(
        "exec", "-T", "-i", "kafka1", "kafka-console-producer",
        "--bootstrap-server", "kafka1:29092",
        "--topic", $topic
    )
    $record | & docker @producerArguments
    if ($LASTEXITCODE -ne 0) {
        throw "Could not publish the temporary record to '$topic'."
    }

    $offsets = $null
    $offsetDeadline = [DateTime]::UtcNow.AddSeconds(12)
    do {
        $offsets = Invoke-Json "GET" "$base/admin/groups/$group/offsets" $null
        if (@($offsets | Where-Object { $_.topic -eq $topic }).Count -gt 0) {
            break
        }
        Start-Sleep -Milliseconds 250
    } while ([DateTime]::UtcNow -lt $offsetDeadline)
    if (@($offsets | Where-Object { $_.topic -eq $topic }).Count -lt 1) {
        throw "Active group offsets did not include the temporary topic."
    }
    Write-Output ("GROUP " + ($activeGroup | ConvertTo-Json -Compress))
    Write-Output ("OFFSETS " + ($offsets | ConvertTo-Json -Compress))

    $offsetUpdate = @{ offsets = @{ $topic = @{ "0" = 0 } } }
    Assert-HttpStatus "PUT" "$base/admin/groups/$group/offsets" `
        $offsetUpdate 409 "ACTIVE_OFFSET_REJECTED"

    if (-not $consumerProcess.WaitForExit(15000)) {
        throw "Temporary Kafka console consumer did not exit within its bounded timeout."
    }
    if ($consumerProcess.ExitCode -ne 0) {
        throw "Temporary Kafka console consumer exited with code $($consumerProcess.ExitCode)."
    }
    $null = Wait-ConsumerGroupMembers $false

    Assert-HttpStatus "PUT" "$base/admin/groups/$group/offsets" `
        @{ offsets = @{ $topic = @{ "99" = 0 } } } 400 "INVALID_PARTITION"

    $modified = Invoke-Json "PUT" "$base/admin/groups/$group/offsets" $offsetUpdate
    Write-Output ("INACTIVE_OFFSET_UPDATED " + ($modified | ConvertTo-Json -Compress))
    $consumerArguments = $composePrefix + @(
        "exec", "-T", "kafka1", "kafka-console-consumer",
        "--bootstrap-server", "kafka1:29092",
        "--topic", $topic,
        "--group", $group,
        "--consumer-property", "session.timeout.ms=6000",
        "--consumer-property", "heartbeat.interval.ms=2000",
        "--timeout-ms", "10000"
    )
    $consumerProcess = Start-Process -FilePath "docker" -ArgumentList $consumerArguments -PassThru -WindowStyle Hidden
    $null = Wait-ConsumerGroupMembers $true
    $effectiveOffsets = Invoke-Json "GET" "$base/admin/groups/$group/offsets" $null
    $updatedOffset = @($effectiveOffsets | Where-Object {
        $_.topic -eq $topic -and $_.partition -eq 0
    } | Select-Object -First 1)
    if ($updatedOffset.Count -ne 1 -or $updatedOffset[0].committedOffset -ne 0) {
        throw "The updated committed offset was not visible through group inspection."
    }
    Write-Output ("OFFSETS EFFECTIVE " + ($effectiveOffsets | ConvertTo-Json -Compress))
    if (-not $consumerProcess.WaitForExit(15000)) {
        throw "Temporary Kafka console consumer did not exit within its bounded timeout."
    }
    if ($consumerProcess.ExitCode -ne 0) {
        throw "Temporary Kafka console consumer exited with code $($consumerProcess.ExitCode)."
    }
    $null = Wait-ConsumerGroupMembers $false
} catch {
    $operationError = $_
} finally {
    if ($null -ne $consumerProcess -and -not $consumerProcess.HasExited) {
        try {
            Stop-Process -Id $consumerProcess.Id -Force
            $null = $consumerProcess.WaitForExit(5000)
        } catch {
            $cleanupErrors.Add("Could not stop temporary consumer process: $($_.Exception.Message)")
        }
    }

    if ($groupMayExist) {
        try {
            $listedGroups = Invoke-Json "GET" "$base/admin/groups" $null
            if (@($listedGroups | Where-Object { $_.groupId -eq $group }).Count -gt 0) {
                $null = Wait-ConsumerGroupMembers $false 25
                Invoke-Json "DELETE" "$base/admin/groups/$group" $null | Out-Null
            }
        } catch {
            $cleanupErrors.Add("Could not delete temporary group '$group': $($_.Exception.Message)")
        }
    }

    if ($topicMayExist) {
        try {
            $listedTopics = Invoke-Json "GET" "$base/admin/topics" $null
            if (@($listedTopics | Where-Object { $_.name -eq $topic }).Count -gt 0) {
                Invoke-Json "DELETE" "$base/admin/topics/$topic" $null | Out-Null
            }
        } catch {
            $cleanupErrors.Add("Could not delete temporary topic '$topic': $($_.Exception.Message)")
        }
    }
}

if ($cleanupErrors.Count -gt 0) {
    throw ("Temporary resource cleanup failed: " + ($cleanupErrors -join "; "))
}
if ($null -ne $operationError) {
    throw $operationError
}
if ($topicCreated) {
    $remainingTopics = Invoke-Json "GET" "$base/admin/topics" $null
    if (@($remainingTopics | Where-Object { $_.name -eq $topic }).Count -ne 0) {
        throw "Temporary topic '$topic' is still present after cleanup."
    }
}
if ($groupCreated) {
    $remainingGroups = Invoke-Json "GET" "$base/admin/groups" $null
    if (@($remainingGroups | Where-Object { $_.groupId -eq $group }).Count -ne 0) {
        throw "Temporary group '$group' is still present after cleanup."
    }
}
Write-Output "CLEANUP_OK"
