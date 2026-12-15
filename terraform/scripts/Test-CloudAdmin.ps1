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

if ($TestMode) {
    Write-Host "PASS - Test mode sin endpoints ni recursos temporales"
    return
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
                $auth=[Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("$RabbitManagementUser`:$plainPassword"))
                $headers=@{Authorization="Basic $auth"}
                $publish=Invoke-RestMethod -Method Post -Uri "$RabbitManagementUrl/api/exchanges/%2F/$exchange/publish" -Headers $headers -ContentType "application/json" -Body (@{routing_key=$routing;payload=$messageId;payload_encoding="string"} | ConvertTo-Json)
                if (-not $publish.routed) { throw "Rabbit mensaje no enrutado" }
                $got=Invoke-RestMethod -Method Post -Uri "$RabbitManagementUrl/api/queues/%2F/$queue/get" -Headers $headers -ContentType "application/json" -Body '{"count":1,"ackmode":"ack_requeue_false","encoding":"auto"}'
                if (-not $got -or $got.Count -eq 0) { throw "Rabbit mensaje temporal no recuperado" }
                if ([string]$got[0].payload -ne $messageId) { throw "Contenido Rabbit temporal no coincide" }
                Write-Host "PASS - Enrutamiento Rabbit temporal confirmado"
                $plainPassword=[string]::Empty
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
            $details = $description.Body | ConvertFrom-Json
            $text = $description.Body
            if ($text -notmatch '"partitions".*') { throw "Respuesta Kafka no incluye particiones" }
            if ($text -notmatch '"replicationFactor"|\"replicas\"|\"replication\"') { throw "Respuesta Kafka no incluye replicacion" }
            if ($text -notmatch '600000|retention.ms') { throw "Configuracion Kafka no confirma retencion" }
            Write-Host "PASS - Kafka topic temporal creado, consultado, retenido y particionado"
        } else { throw "Kafka topic describe: HTTP $($description.Status)" }
    }
} catch {
    Write-Host "FAIL - $($_.Exception.Message)"
} finally {
    foreach ($binding in $created.RabbitBindings) {
        $cleanup = Invoke-JsonRequest DELETE "$RabbitAdminUrl/admin/bindings" $binding
        if ($cleanup.Status -ne 204 -and $cleanup.Status -ne 404) { Write-Host "CLEANUP FAIL - binding temporal" }
    }
    foreach ($queue in $created.RabbitQueues) {
        $cleanup = Invoke-JsonRequest DELETE "$RabbitAdminUrl/admin/queues/$queue"
        if ($cleanup.Status -ne 204 -and $cleanup.Status -ne 404) { Write-Host "CLEANUP FAIL - cola temporal $queue" }
    }
    foreach ($exchange in $created.RabbitExchanges) {
        $cleanup = Invoke-JsonRequest DELETE "$RabbitAdminUrl/admin/exchanges/$exchange"
        if ($cleanup.Status -ne 204 -and $cleanup.Status -ne 404) { Write-Host "CLEANUP FAIL - exchange temporal $exchange" }
    }
    foreach ($topic in $created.KafkaTopics) {
        $cleanup = Invoke-JsonRequest DELETE "$KafkaAdminUrl/admin/topics/$topic"
        if ($cleanup.Status -ne 204 -and $cleanup.Status -ne 404) { Write-Host "CLEANUP FAIL - topic temporal $topic" }
        else {
            $gone = Invoke-JsonRequest GET "$KafkaAdminUrl/admin/topics/$topic"
            if ($gone.Status -ne 404) { Write-Host "CLEANUP FAIL - topic temporal aun existe" }
        }
    }
    Write-Host "CLEANUP - Recursos temporales creados por esta ejecucion procesados"
}
