[CmdletBinding()]
param(
    [string]$ProjectName = "pedidos360-eft",
    [string]$KafkaUiUrl = "http://127.0.0.1:18088"
)

$ErrorActionPreference = "Stop"
$composeFile = Join-Path $PSScriptRoot "docker-compose.yml"
$composePrefix = @("compose", "-p", $ProjectName, "-f", $composeFile)
$bootstrap = "kafka1:29092,kafka2:29092,kafka3:29092"
$topics = @(
    "pedidos360.solicitudes.events",
    "pedidos360.solicitudes.analytics",
    "pedidos360.solicitudes.events.DLT",
    "pedidos360.solicitudes.analytics.DLT"
)

function Invoke-Compose {
    param([string[]]$Arguments)

    $composeArguments = $script:composePrefix + $Arguments
    $output = & docker @composeArguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Docker Compose command failed (exit $LASTEXITCODE): $($Arguments -join ' ')`n$($output -join "`n")"
    }
    return $output
}

function Get-ServiceContainerId {
    param([string]$Service)

    $containerId = (Invoke-Compose @("ps", "-q", $Service) | Out-String).Trim()
    if ([string]::IsNullOrWhiteSpace($containerId)) {
        throw "Compose service '$Service' is not running in project '$ProjectName'."
    }
    return $containerId
}

function Assert-ServiceHealthy {
    param([string]$Service)

    $containerId = Get-ServiceContainerId $Service
    $state = & docker inspect $containerId --format "{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}" 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Could not inspect Compose service '$Service': $($state -join "`n")"
    }
    $status = ($state -join "").Trim()
    if ($status -ne "running|healthy") {
        throw "Compose service '$Service' is not healthy (state=$status)."
    }
    Write-Output "HEALTHY $Service"
}

function Wait-TopicsInitializer {
    $deadline = [DateTime]::UtcNow.AddSeconds(90)
    while ([DateTime]::UtcNow -lt $deadline) {
        $containerId = (Invoke-Compose @("ps", "-a", "-q", "kafka-topics-init") | Out-String).Trim()
        if (-not [string]::IsNullOrWhiteSpace($containerId)) {
            $result = & docker inspect $containerId --format "{{.State.Status}}|{{.State.ExitCode}}" 2>&1
            if ($LASTEXITCODE -ne 0) {
                throw "Could not inspect kafka-topics-init: $($result -join "`n")"
            }
            $resultText = ($result -join "").Trim()
            if ($resultText -eq "exited|0") {
                Write-Output "TOPICS_INITIALIZED"
                return
            }
            if ($resultText -like "exited|*") {
                throw "kafka-topics-init failed ($resultText)."
            }
        }
        Start-Sleep -Seconds 2
    }
    throw "Timed out waiting for kafka-topics-init to complete successfully."
}

function Get-SortedBrokerIds {
    param([string]$Value)

    return (($Value -split ",") | ForEach-Object { [int]$_ } | Sort-Object) -join ","
}

foreach ($service in @("zookeeper1", "zookeeper2", "zookeeper3", "kafka1", "kafka2", "kafka3")) {
    Assert-ServiceHealthy $service
}

$leaders = 0
$followers = 0
foreach ($service in @("zookeeper1", "zookeeper2", "zookeeper3")) {
    $status = Invoke-Compose @(
        "exec", "-T", $service, "bash", "-lc", "echo srvr | nc -w 2 localhost 2181"
    )
    $statusText = $status -join "`n"
    if ($statusText -match "(?m)^Mode:\s*leader\s*$") {
        $leaders++
    }
    elseif ($statusText -match "(?m)^Mode:\s*follower\s*$") {
        $followers++
    }
    else {
        throw "Could not determine ZooKeeper role for '$service': $statusText"
    }
    Write-Output "ZOOKEEPER_ROLE $service $($Matches[0].Trim())"
}
if ($leaders -ne 1 -or $followers -ne 2) {
    throw "ZooKeeper ensemble role count is invalid (leaders=$leaders, followers=$followers)."
}
Write-Output "ZOOKEEPER_ENSEMBLE leader=1 followers=2"

$brokers = Invoke-Compose @(
    "exec", "-T", "kafka1", "kafka-broker-api-versions", "--bootstrap-server", $bootstrap
)
$brokerIds = @([regex]::Matches(($brokers -join "`n"), "\bid:\s*(\d+)") |
    ForEach-Object { [int]$_.Groups[1].Value } | Sort-Object -Unique)
if (($brokerIds -join ",") -ne "1,2,3") {
    throw "Expected broker IDs 1,2,3; registered IDs were '$($brokerIds -join ',')'."
}
Write-Output "BROKERS_REGISTERED ids=$($brokerIds -join ',')"

Wait-TopicsInitializer
foreach ($topic in $topics) {
    $description = Invoke-Compose @(
        "exec", "-T", "kafka1", "kafka-topics",
        "--bootstrap-server", $bootstrap, "--describe", "--topic", $topic
    )
    $descriptionText = $description -join "`n"
    if ($descriptionText -notmatch "PartitionCount:\s*3" -or
            $descriptionText -notmatch "ReplicationFactor:\s*3" -or
            $descriptionText -notmatch "min\.insync\.replicas=2") {
        throw "Topic '$topic' must have 3 partitions, RF=3 and min.insync.replicas=2: $descriptionText"
    }

    $partitions = @([regex]::Matches(
        $descriptionText,
        "Partition:\s*(\d+)\s+Leader:\s*(\d+)\s+Replicas:\s*([\d,]+)\s+Isr:\s*([\d,]+)"
    ))
    if ($partitions.Count -ne 3) {
        throw "Topic '$topic' has $($partitions.Count) partition rows; expected 3."
    }
    $partitionIds = @()
    foreach ($partition in $partitions) {
        $partitionIds += [int]$partition.Groups[1].Value
        $replicas = Get-SortedBrokerIds $partition.Groups[3].Value
        $isr = Get-SortedBrokerIds $partition.Groups[4].Value
        if ($replicas -ne "1,2,3" -or $isr -ne "1,2,3") {
            throw "Topic '$topic' partition $($partition.Groups[1].Value) has replicas='$replicas', ISR='$isr'."
        }
    }
    if ((($partitionIds | Sort-Object) -join ",") -ne "0,1,2") {
        throw "Topic '$topic' does not contain partitions 0,1,2."
    }
    Write-Output "TOPIC_OK $topic partitions=3 replicas=3 min.insync.replicas=2 isr=complete"
}

$uiBaseUrl = $KafkaUiUrl.TrimEnd("/")
try {
    $uiClusters = Invoke-RestMethod -Uri "$uiBaseUrl/api/clusters" -TimeoutSec 10
}
catch {
    throw "Kafka UI API is not accessible at '$uiBaseUrl/api/clusters': $($_.Exception.Message)"
}
$uiCluster = @($uiClusters | Where-Object { $_.name -eq "Pedidos360-EFT" })
if ($uiCluster.Count -ne 1 -or $uiCluster[0].status -ne "online" -or $uiCluster[0].brokerCount -ne 3) {
    throw "Kafka UI does not report Pedidos360-EFT online with three brokers: $($uiCluster | ConvertTo-Json -Compress)"
}

try {
    $uiBrokers = Invoke-RestMethod -Uri "$uiBaseUrl/api/clusters/Pedidos360-EFT/brokers" -TimeoutSec 10
}
catch {
    throw "Could not read Kafka UI broker metadata: $($_.Exception.Message)"
}
$uiBrokerIds = @($uiBrokers | ForEach-Object { [int]$_.id } | Sort-Object -Unique)
if (($uiBrokerIds -join ",") -ne "1,2,3") {
    throw "Kafka UI reports broker IDs '$($uiBrokerIds -join ',')'; expected 1,2,3."
}
foreach ($broker in $uiBrokers) {
    $expectedHost = "kafka$($broker.id)"
    if ($broker.host -ne $expectedHost -or $broker.port -ne 29092) {
        throw "Kafka UI broker $($broker.id) endpoint is '$($broker.host):$($broker.port)'; expected '${expectedHost}:29092'."
    }
}
Write-Output "KAFKA_UI_OK url=$uiBaseUrl status=online brokers=$($uiBrokerIds -join ',')"
Write-Output "CLUSTER_VALIDATION_PASS"
