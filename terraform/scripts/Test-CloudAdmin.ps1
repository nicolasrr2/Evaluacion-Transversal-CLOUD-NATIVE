[CmdletBinding()]
param(
    [string]$RabbitAdminUrl,
    [string]$KafkaAdminUrl,
    [string]$RabbitManagementUrl,
    [securestring]$RabbitManagementPassword,
    [string]$RabbitManagementUser,
    [switch]$Authorize,
    [switch]$TestMode
)
$ErrorActionPreference = "Stop"
$created = @{ RabbitQueues=@(); RabbitExchanges=@(); RabbitBindings=@(); KafkaTopics=@() }
. (Join-Path $PSScriptRoot "Rabbit-Management-Request.ps1")

function Invoke-JsonRequest([string]$Method,[string]$Url,[object]$Body=$null) {
    $params = @{ Uri=$Url; Method=$Method; UseBasicParsing=$true; ContentType="application/json" }
    if ($null -ne $Body) { $params.Body = ($Body | ConvertTo-Json -Depth 5) }
    try {
        $response = Invoke-WebRequest @params
        return [pscustomobject]@{ Status=[int]$response.StatusCode; Body=$response.Content }
    } catch {
        $status = 0
        if ($_.Exception.Response) { $status = [int]$_.Exception.Response.StatusCode.value__ }
        return [pscustomobject]@{ Status=$status; Body=$null; Error=$_.Exception.Message }
    }
}

function Get-JsonValue([object]$Object,[string]$Name) {
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) { return $Object[$Name] }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -ne $property) { return $property.Value }
    return $null
}

function Test-KafkaTopicDescription([object]$Description) {
    $errors = @()
    if ([int](Get-JsonValue $Description "partitionCount") -ne 4) {
        $errors += "partitionCount must be 4"
    }
    if ([int](Get-JsonValue $Description "replicationFactor") -ne 3) {
        $errors += "replicationFactor must be 3"
    }
    $config = Get-JsonValue $Description "config"
    if ([string](Get-JsonValue $config "retention.ms") -ne "600000") {
        $errors += "retention.ms must be 600000"
    }
    if ([string](Get-JsonValue $config "min.insync.replicas") -ne "2") {
        $errors += "min.insync.replicas must be 2"
    }
    return [pscustomobject]@{
        IsValid = ($errors.Count -eq 0)
        Errors  = $errors
    }
}

function Assert-CloudAdminSuccess([string]$OperationFailure,[string[]]$CleanupFailures) {
    if ($OperationFailure -or @($CleanupFailures).Count -gt 0) {
        $messages = @()
        if ($OperationFailure) { $messages += $OperationFailure }
        $messages += @($CleanupFailures)
        throw ($messages -join "; ")
    }
}

function Test-CloudAdminContracts {
    $publish = New-RabbitManagementPublishRequest -BaseUrl "http://127.0.0.1:15685" `
        -Exchange "eft-contract.exchange" -RoutingKey "eft.contract" -Payload "eft-admin-contract"
    $publishBody = $publish.Body | ConvertFrom-Json
    if ($publish.Method -ne "Post" -or $publish.ContentType -ne "application/json" -or
        $publish.Uri -notmatch "/api/exchanges/%2F/eft-contract\.exchange/publish" -or
        $null -eq $publishBody.PSObject.Properties["properties"] -or
        @($publishBody.properties.PSObject.Properties).Count -ne 0 -or
        $publishBody.routing_key -ne "eft.contract" -or
        $publishBody.payload -ne "eft-admin-contract" -or
        $publishBody.payload_encoding -ne "string") {
        throw "Rabbit Management publish contract is invalid."
    }

    $validDescription = @{
        partitionCount = 4
        replicationFactor = 3
        config = @{"retention.ms"="600000";"min.insync.replicas"="2"}
    }
    $invalidDescription = @{
        partitionCount = 3
        replicationFactor = 2
        config = @{"retention.ms"="300000";"min.insync.replicas"="1"}
    }
    if (-not (Test-KafkaTopicDescription $validDescription).IsValid -or
        (Test-KafkaTopicDescription $invalidDescription).IsValid) {
        throw "Kafka topic description contract is invalid."
    }

    $operationFailureRejected = $false
    try { Assert-CloudAdminSuccess "simulated operation failure" @() }
    catch { $operationFailureRejected = $true }
    $cleanupFailureRejected = $false
    try { Assert-CloudAdminSuccess $null @("simulated cleanup failure") }
    catch { $cleanupFailureRejected = $true }
    if (-not $operationFailureRejected -or -not $cleanupFailureRejected) {
        throw "Cloud Admin failures must produce a failed result."
    }

    return [pscustomobject]@{
        RabbitPublishContract = $true
        KafkaDescriptionContract = $true
        FailuresAreFatal = $true
    }
}

if ($TestMode) {
    $contract = Test-CloudAdminContracts
    Write-Host "PASS - Contratos Rabbit Management, Kafka y errores"
    return $contract
}
if (-not $Authorize) {
    Write-Host "NOT RUN - use -Authorize para operaciones temporales"
    return
}
$confirmation = Read-Host "Escriba ADMIN-TEMP-EFT"
if ($confirmation -ne "ADMIN-TEMP-EFT") { throw "Autorizacion no confirmada" }

$suffix = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$rabbitPrefix = "eft-admin-test-$suffix"
$kafkaPrefix = "ev3-admin-test-$suffix"

try {
    if (-not $RabbitAdminUrl) { Write-Host "BLOCKED - Rabbit Admin URL no indicada" }
    else {
        $exchange = "$rabbitPrefix.exchange"
        $queue = "$rabbitPrefix.queue"
        $routing = "$rabbitPrefix.routing"
        $exResult = Invoke-JsonRequest POST "$RabbitAdminUrl/admin/exchanges" @{name=$exchange;type="direct"}
        if ($exResult.Status -lt 200 -or $exResult.Status -ge 300) { throw "Rabbit exchange: HTTP $($exResult.Status)" }
        $created.RabbitExchanges += $exchange

        $qResult = Invoke-JsonRequest POST "$RabbitAdminUrl/admin/queues" @{name=$queue;deadLetterExchange="";deadLetterRoutingKey=""}
        if ($qResult.Status -lt 200 -or $qResult.Status -ge 300) { throw "Rabbit queue: HTTP $($qResult.Status)" }
        $created.RabbitQueues += $queue

        $bResult = Invoke-JsonRequest POST "$RabbitAdminUrl/admin/bindings" @{exchange=$exchange;queue=$queue;routingKey=$routing}
        if ($bResult.Status -lt 200 -or $bResult.Status -ge 300) { throw "Rabbit binding: HTTP $($bResult.Status)" }
        $messageId="eft-admin-$suffix"
        $created.RabbitBindings += @{exchange=$exchange;queue=$queue;routingKey=$routing}

        Write-Host "PASS - Rabbit exchange, queue y binding temporales creados"
        if ($RabbitManagementUrl) {
            $plainPassword = $null
            if ($RabbitManagementPassword) {
                $ptr=[Runtime.InteropServices.Marshal]::SecureStringToBSTR($RabbitManagementPassword)
                try { $plainPassword=[Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
            }
            if ($RabbitManagementUser -and $plainPassword) {
                try {
                    $auth=[Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("$RabbitManagementUser`:$plainPassword"))
                    $headers=@{Authorization="Basic $auth"}
                    $publishRequest = New-RabbitManagementPublishRequest -BaseUrl $RabbitManagementUrl `
                        -Exchange $exchange -RoutingKey $routing -Payload $messageId
                    $publish=Invoke-RestMethod -Method $publishRequest.Method -Uri $publishRequest.Uri `
                        -Headers $headers -ContentType $publishRequest.ContentType -Body $publishRequest.Body `
                        -UseBasicParsing -ErrorAction Stop
                    if (-not $publish.routed) { throw "Rabbit mensaje no enrutado" }
                    $got=Invoke-RestMethod -Method Post -Uri "$RabbitManagementUrl/api/queues/%2F/$queue/get" `
                        -Headers $headers -ContentType "application/json" `
                        -Body '{"count":1,"ackmode":"ack_requeue_false","encoding":"auto"}' `
                        -UseBasicParsing -ErrorAction Stop
                    if (-not $got -or $got.Count -eq 0) { throw "Rabbit mensaje temporal no recuperado" }
                    if ([string]$got[0].payload -ne $messageId) { throw "Contenido Rabbit temporal no coincide" }
                    Write-Host "PASS - Enrutamiento Rabbit temporal confirmado"
                } finally {
                    if ($plainPassword) { $plainPassword=[string]::Empty }
                }
            } else { Write-Warning "BLOCKED - Credenciales Management protegidas no indicadas" }
        } else { Write-Warning "BLOCKED - Rabbit Management URL no indicada; routing no comprobado" }
    }

    if (-not $KafkaAdminUrl) { Write-Host "BLOCKED - Kafka Admin URL no indicada" }
    else {
        $topic = $kafkaPrefix
        $createdResult = Invoke-JsonRequest POST "$KafkaAdminUrl/admin/topics" @{
            name=$topic; partitions=3; replicationFactor=3; config=@{"retention.ms"="600000";"cleanup.policy"="delete"}
        }
        if ($createdResult.Status -lt 200 -or $createdResult.Status -ge 300) { throw "Kafka topic: HTTP $($createdResult.Status)" }
        $created.KafkaTopics += $topic

        $initial = Invoke-JsonRequest GET "$KafkaAdminUrl/admin/topics/$topic"
        if ($initial.Status -lt 200 -or $initial.Status -ge 300) { throw "Kafka topic inicial: HTTP $($initial.Status)" }
        $configUpdate = Invoke-JsonRequest PUT "$KafkaAdminUrl/admin/topics/$topic/config" @{retentionMs=600000;cleanupPolicy="delete";minInSyncReplicas=2}
        if ($configUpdate.Status -lt 200 -or $configUpdate.Status -ge 300) { throw "Kafka configuracion: HTTP $($configUpdate.Status)" }
        $partitionUpdate = Invoke-JsonRequest PUT "$KafkaAdminUrl/admin/topics/$topic/partitions" @{partitions=4}
        if ($partitionUpdate.Status -lt 200 -or $partitionUpdate.Status -ge 300) { throw "Kafka particiones: HTTP $($partitionUpdate.Status)" }
        $description = Invoke-JsonRequest GET "$KafkaAdminUrl/admin/topics/$topic"
        if ($description.Status -ge 200 -and $description.Status -lt 300) {
            try { $details = $description.Body | ConvertFrom-Json -ErrorAction Stop }
            catch { throw "Kafka topic description returned invalid JSON" }
            $validation = Test-KafkaTopicDescription $details
            if (-not $validation.IsValid) {
                throw "Kafka topic description mismatch: $($validation.Errors -join ', ')"
            }
            Write-Host "PASS - Kafka topic temporal creado, consultado, retenido y particionado"
        } else { throw "Kafka topic describe: HTTP $($description.Status)" }
    }
} catch {
    $operationFailure = $_.Exception.Message
    Write-Host "FAIL - $operationFailure"
} finally {
    $cleanupFailures = @()
    foreach ($binding in $created.RabbitBindings) {
        try {
            $cleanup = Invoke-JsonRequest DELETE "$RabbitAdminUrl/admin/bindings" $binding
            if ($cleanup.Status -ne 204 -and $cleanup.Status -ne 404) {
                $cleanupFailures += "binding cleanup HTTP $($cleanup.Status)"
            }
        } catch { $cleanupFailures += "binding cleanup request failed" }
    }
    foreach ($queue in $created.RabbitQueues) {
        try {
            $cleanup = Invoke-JsonRequest DELETE "$RabbitAdminUrl/admin/queues/$queue"
            if ($cleanup.Status -ne 204 -and $cleanup.Status -ne 404) {
                $cleanupFailures += "queue cleanup HTTP $($cleanup.Status)"
            }
        } catch { $cleanupFailures += "queue cleanup request failed" }
    }
    foreach ($exchange in $created.RabbitExchanges) {
        try {
            $cleanup = Invoke-JsonRequest DELETE "$RabbitAdminUrl/admin/exchanges/$exchange"
            if ($cleanup.Status -ne 204 -and $cleanup.Status -ne 404) {
                $cleanupFailures += "exchange cleanup HTTP $($cleanup.Status)"
            }
        } catch { $cleanupFailures += "exchange cleanup request failed" }
    }
    foreach ($topic in $created.KafkaTopics) {
        try {
            $cleanup = Invoke-JsonRequest DELETE "$KafkaAdminUrl/admin/topics/$topic"
            if ($cleanup.Status -ne 204 -and $cleanup.Status -ne 404) {
                $cleanupFailures += "topic cleanup HTTP $($cleanup.Status)"
            } else {
                $gone = Invoke-JsonRequest GET "$KafkaAdminUrl/admin/topics/$topic"
                if ($gone.Status -ne 404) {
                    $cleanupFailures += "topic cleanup verification HTTP $($gone.Status)"
                }
            }
        } catch {
            $cleanupFailures += "topic cleanup request failed"
        }
    }
    foreach ($failure in $cleanupFailures) { Write-Host "CLEANUP FAIL - $failure" }
    if ($cleanupFailures.Count -eq 0) {
        Write-Host "CLEANUP - Recursos temporales creados por esta ejecucion procesados"
    }
}
Assert-CloudAdminSuccess $operationFailure $cleanupFailures
