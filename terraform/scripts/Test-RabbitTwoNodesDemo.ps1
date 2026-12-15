[CmdletBinding()]
param(
    [switch]$Start,
    [switch]$Cleanup,
    [switch]$Authorize,
    [switch]$TestMode,
    [string]$DemoUser="eftdemo",
    [securestring]$DemoPassword,
    [securestring]$ErlangCookie
)
$ErrorActionPreference="Stop"
$repo=Split-Path -Parent(Split-Path -Parent $PSScriptRoot)
$compose=Join-Path $repo "rabbitmq\docker-compose.demo-two-nodes.yml"
$project="pedidos360-rabbitmq-demo-two-nodes"

function Plain([securestring]$Value) {
    if(-not$Value){return $null}
    $ptr=[Runtime.InteropServices.Marshal]::SecureStringToBSTR($Value)
    try{return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)}finally{[Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr)}
}

function Wait-DemoNode([string]$Service,[string]$Node) {
    $lastOutput=""
    for($i=0;$i-lt30;$i++){
        try {
            $output=docker compose --project-name $project -f $compose exec -T $Service rabbitmq-diagnostics -q ping 2>&1
            $exitCode=$LASTEXITCODE
            if($exitCode-eq0){Write-Host "READY - $Node";return}
            $lastOutput=$output -join " "
        } catch {
            $exitCode=1
            $lastOutput=$_.Exception.Message
        }
        Start-Sleep -Seconds 2
    }
    throw "$Node no quedo healthy (exit $exitCode): $lastOutput"
}

function Get-DemoClusterEvidence([object]$StatusOutput) {
    $json = @($StatusOutput) -join [Environment]::NewLine
    try {
        $cluster = ConvertFrom-Json -InputObject $json -ErrorAction Stop
    } catch {
        throw "cluster_status devolvio JSON invalido: $($_.Exception.Message)"
    }

    $expectedNodes = @("rabbit@demo-rabbitmq-1", "rabbit@demo-rabbitmq-2")
    $runningNodes = @($cluster.running_nodes | ForEach-Object { [string]$_ })
    $diskNodes = @($cluster.disk_nodes | ForEach-Object { [string]$_ })
    if ($runningNodes.Count -ne 2 -or
        @($expectedNodes | Where-Object { $runningNodes -notcontains $_ }).Count -gt 0) {
        throw "El cluster no contiene exactamente los dos nodos esperados en running_nodes."
    }
    if ($diskNodes.Count -ne 2 -or
        @($expectedNodes | Where-Object { $diskNodes -notcontains $_ }).Count -gt 0) {
        throw "El cluster no contiene exactamente los dos nodos esperados en disk_nodes."
    }

    if ($null -eq $cluster.PSObject.Properties["partitions"] -or $null -eq $cluster.partitions) {
        throw "cluster_status no incluyo evidencia de particiones."
    }
    if ($cluster.partitions -is [System.Array]) {
        $partitionCount = $cluster.partitions.Count
    } else {
        $partitionCount = 0
        foreach ($partition in $cluster.partitions.PSObject.Properties) {
            $partitionCount += @($partition.Value).Count
        }
    }
    if ($partitionCount -ne 0) {
        throw "Se detectaron particiones de red en el cluster."
    }

    return [pscustomobject]@{
        RunningNodes = $runningNodes
        DiskNodes    = $diskNodes
        Partitions   = $partitionCount
    }
}

function Get-DemoHttpErrorDetails([System.Management.Automation.ErrorRecord]$ErrorRecord) {
    $response = $ErrorRecord.Exception.Response
    $statusCode = 0
    if ($response -and $response.StatusCode) {
        try { $statusCode = [int]$response.StatusCode } catch { }
    }

    $bodyText = ""
    if ($ErrorRecord.ErrorDetails -and $ErrorRecord.ErrorDetails.Message) {
        $bodyText = [string]$ErrorRecord.ErrorDetails.Message
    }
    if ([string]::IsNullOrWhiteSpace($bodyText) -and $response) {
        try {
            $stream = $response.GetResponseStream()
            if ($null -ne $stream) {
                $reader = New-Object System.IO.StreamReader($stream)
                try { $bodyText = $reader.ReadToEnd() } finally { $reader.Dispose() }
            }
        } catch {
            $bodyText = "Response body unavailable: $($_.Exception.Message)"
        }
    }

    return [pscustomobject]@{
        StatusCode = $statusCode
        Body       = $bodyText.Trim()
    }
}

function Invoke-DemoApi([string]$Label,[string]$Method,[string]$Uri,[hashtable]$Headers,[AllowNull()][string]$Body) {
    try {
        if ($null -eq $Body) {
            return Invoke-RestMethod -Method $Method -Uri $Uri -Headers $Headers `
                -TimeoutSec 15 -ErrorAction Stop
        }
        return Invoke-RestMethod -Method $Method -Uri $Uri -Headers $Headers `
            -ContentType "application/json" -Body $Body -TimeoutSec 15 -ErrorAction Stop
    } catch {
        $details = Get-DemoHttpErrorDetails -ErrorRecord $_
        if ($details.StatusCode -gt 0) {
            $detail = "HTTP $($details.StatusCode)"
        } else {
            $detail = $_.Exception.Message
        }
        if ($details.Body) { $detail += "; response: $($details.Body)" }
        throw "$Label failed: $detail"
    }
}

function New-DemoRequests(
    [string]$Exchange,
    [string]$Queue,
    [string]$RoutingKey,
    [string]$Payload
) {
    $base = "http://127.0.0.1:15685/api"
    $vhost = [Uri]::EscapeDataString("/")
    return [pscustomobject]@{
        Exchange = [pscustomobject]@{
            Method = "Put"
            Uri = "$base/exchanges/$vhost/$Exchange"
            Body = (@{type="direct";durable=$false;auto_delete=$false;internal=$false;arguments=@{}} |
                ConvertTo-Json -Depth 5 -Compress)
        }
        Queue = [pscustomobject]@{
            Method = "Put"
            Uri = "$base/queues/$vhost/$Queue"
            Body = (@{durable=$true;auto_delete=$false;arguments=@{}} |
                ConvertTo-Json -Depth 5 -Compress)
        }
        Binding = [pscustomobject]@{
            Method = "Post"
            Uri = "$base/bindings/$vhost/e/$Exchange/q/$Queue"
            Body = (@{routing_key=$RoutingKey;arguments=@{}} |
                ConvertTo-Json -Depth 5 -Compress)
        }
        Publish = [pscustomobject]@{
            Method = "Post"
            Uri = "$base/exchanges/$vhost/$Exchange/publish"
            Body = (@{properties=@{};routing_key=$RoutingKey;payload=$Payload;payload_encoding="string"} |
                ConvertTo-Json -Depth 5 -Compress)
        }
        Consume = [pscustomobject]@{
            Method = "Post"
            Uri = "$base/queues/$vhost/$Queue/get"
            Body = '{"count":1,"ackmode":"ack_requeue_false","encoding":"auto"}'
        }
        DeleteQueue = [pscustomobject]@{
            Method = "Delete"
            Uri = "$base/queues/$vhost/$Queue"
            Body = $null
        }
        DeleteExchange = [pscustomobject]@{
            Method = "Delete"
            Uri = "$base/exchanges/$vhost/$Exchange"
            Body = $null
        }
    }
}

function Test-DemoContracts {
    $requests = New-DemoRequests -Exchange "eft-test.exchange" -Queue "eft-test.queue" `
        -RoutingKey "eft.test" -Payload "eft-test-message"
    if ($requests.Exchange.Method -ne "Put" -or $requests.Queue.Method -ne "Put" -or
        $requests.Binding.Method -ne "Post" -or $requests.Publish.Method -ne "Post" -or
        $requests.Consume.Method -ne "Post" -or
        $requests.Queue.Uri -notmatch "/queues/%2F/") {
        throw "RabbitMQ REST method or vhost contract is invalid."
    }

    $exchangeBody = $requests.Exchange.Body | ConvertFrom-Json
    $queueBody = $requests.Queue.Body | ConvertFrom-Json
    $bindingBody = $requests.Binding.Body | ConvertFrom-Json
    $publishBody = $requests.Publish.Body | ConvertFrom-Json
    $consumeBody = $requests.Consume.Body | ConvertFrom-Json
    if ($exchangeBody.type -ne "direct" -or $exchangeBody.internal -ne $false -or
        $null -eq $exchangeBody.PSObject.Properties["arguments"] -or
        $queueBody.durable -ne $true -or $queueBody.auto_delete -ne $false -or
        $null -eq $queueBody.PSObject.Properties["arguments"] -or
        $bindingBody.routing_key -ne "eft.test" -or
        $null -eq $bindingBody.PSObject.Properties["arguments"] -or
        $null -eq $publishBody.PSObject.Properties["properties"] -or
        $publishBody.payload -ne "eft-test-message" -or
        $consumeBody.count -ne 1 -or $consumeBody.ackmode -ne "ack_requeue_false") {
        throw "RabbitMQ REST JSON payload contract is invalid."
    }

    $validCluster = '{"running_nodes":["rabbit@demo-rabbitmq-1","rabbit@demo-rabbitmq-2"],"disk_nodes":["rabbit@demo-rabbitmq-1","rabbit@demo-rabbitmq-2"],"partitions":[]}'
    $clusterEvidence = Get-DemoClusterEvidence -StatusOutput $validCluster
    $partitionedCluster = '{"running_nodes":["rabbit@demo-rabbitmq-1","rabbit@demo-rabbitmq-2"],"disk_nodes":["rabbit@demo-rabbitmq-1","rabbit@demo-rabbitmq-2"],"partitions":[["rabbit@demo-rabbitmq-1","rabbit@demo-rabbitmq-2"]]}'
    $partitionRejected = $false
    try {
        Get-DemoClusterEvidence -StatusOutput $partitionedCluster | Out-Null
    } catch {
        $partitionRejected = $_.Exception.Message -like "*particiones*"
    }
    if ($clusterEvidence.Partitions -ne 0 -or -not $partitionRejected) {
        throw "RabbitMQ cluster structural validation contract is invalid."
    }

    $syntheticError = New-Object System.Management.Automation.ErrorRecord `
        ([Exception]::new("HTTP request failed")), "SyntheticHttpFailure", `
        ([System.Management.Automation.ErrorCategory]::InvalidOperation), $null
    $syntheticError.ErrorDetails = New-Object System.Management.Automation.ErrorDetails `
        '{"error":"bad_request","reason":"synthetic"}'
    $errorDetails = Get-DemoHttpErrorDetails -ErrorRecord $syntheticError
    if ($errorDetails.Body -ne '{"error":"bad_request","reason":"synthetic"}') {
        throw "HTTP error response body was not preserved."
    }

    return [pscustomobject]@{
        RestContract          = $true
        ClusterValidation     = $true
        HttpErrorBodyCapture  = $true
    }
}

if ($TestMode) {
    $contract = Test-DemoContracts
    Write-Host "PASS - Contratos REST, validacion de cluster y captura HTTP"
    return $contract
}
if(-not$Authorize){Write-Host "NOT RUN - use -Authorize";return}
$confirmation=Read-Host "Escriba DEMO-RABBIT-TWO-NODES"
if($confirmation-ne"DEMO-RABBIT-TWO-NODES"){throw "Autorizacion no confirmada"}
if(-not$DemoPassword){$DemoPassword=Read-Host "Password demo" -AsSecureString}
if(-not$ErlangCookie){$ErlangCookie=Read-Host "Erlang cookie demo" -AsSecureString}
$password=Plain $DemoPassword;$cookie=Plain $ErlangCookie
$env:RABBITMQ_DEMO_USER=$DemoUser;$env:RABBITMQ_DEMO_PASSWORD=$password;$env:RABBITMQ_DEMO_ERLANG_COOKIE=$cookie

Push-Location (Join-Path $repo "rabbitmq")
try {
    if($Cleanup){
        docker compose --project-name $project -f $compose down -v --remove-orphans
        if($LASTEXITCODE-ne0){throw "Docker cleanup fallo"}
        Write-Host "CLEANUP PASS - proyecto aislado"
        return
    }
    if(-not$Start){Write-Host "NOT RUN - use -Start o -Cleanup";return}
    $dockerInfo=docker info --format '{{json .}}' 2>&1
    if($LASTEXITCODE-ne0){throw "Docker no disponible o sin capacidad"}
    docker compose --project-name $project -f $compose config -q
    if($LASTEXITCODE-ne0){throw "Compose demo invalido"}
    docker compose --project-name $project -f $compose up -d
    if($LASTEXITCODE-ne0){throw "Docker compose up fallo"}

    Wait-DemoNode "demo-rabbitmq-1" "rabbit@demo-rabbitmq-1"
    Wait-DemoNode "demo-rabbitmq-2" "rabbit@demo-rabbitmq-2"
    $rabbitVersion = docker compose --project-name $project -f $compose exec -T demo-rabbitmq-1 rabbitmqctl version
    if ($LASTEXITCODE -ne 0 -or -not $rabbitVersion) { throw "No se pudo consultar la version instalada de RabbitMQ" }
    Write-Host "RABBITMQ_VERSION - $rabbitVersion"
    docker compose --project-name $project -f $compose exec -T demo-rabbitmq-2 rabbitmqctl -n rabbit@demo-rabbitmq-2 stop_app
    if($LASTEXITCODE-ne0){throw "No se pudo detener app nodo 2"}
    docker compose --project-name $project -f $compose exec -T demo-rabbitmq-2 rabbitmqctl -n rabbit@demo-rabbitmq-2 join_cluster rabbit@demo-rabbitmq-1
    if($LASTEXITCODE-ne0){throw "Join cluster fallo"}
    docker compose --project-name $project -f $compose exec -T demo-rabbitmq-2 rabbitmqctl -n rabbit@demo-rabbitmq-2 start_app
    if($LASTEXITCODE-ne0){throw "No se pudo iniciar app nodo 2"}
    $status=docker compose --project-name $project -f $compose exec -T demo-rabbitmq-1 rabbitmqctl -n rabbit@demo-rabbitmq-1 cluster_status --formatter json
    if($LASTEXITCODE-ne0){throw "cluster_status fallo"}
    $clusterEvidence = Get-DemoClusterEvidence -StatusOutput $status
    Write-Host ("CLUSTER PASS - running={0}; disk={1}; partitions={2}" -f
        ($clusterEvidence.RunningNodes -join ","), ($clusterEvidence.DiskNodes -join ","),
        $clusterEvidence.Partitions)

    $suffix=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $queue="eft-demo-temp-$suffix";$exchange="eft-demo-temp-$suffix.exchange";$routing="eft.demo.$suffix";$payload="eft-demo-message-$suffix"
    $auth=[Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("$DemoUser`:$password"))
    $headers=@{Authorization="Basic $auth";Accept="application/json"}
    $requests = New-DemoRequests -Exchange $exchange -Queue $queue -RoutingKey $routing -Payload $payload
    $null=Invoke-DemoApi "Create temporary exchange" $requests.Exchange.Method $requests.Exchange.Uri $headers $requests.Exchange.Body
    $null=Invoke-DemoApi "Create temporary queue" $requests.Queue.Method $requests.Queue.Uri $headers $requests.Queue.Body
    $null=Invoke-DemoApi "Bind temporary queue" $requests.Binding.Method $requests.Binding.Uri $headers $requests.Binding.Body
    $published=Invoke-DemoApi "Publish temporary message" $requests.Publish.Method $requests.Publish.Uri $headers $requests.Publish.Body
    if(-not$published.routed){throw "Mensaje no enruto"}
    $got=Invoke-DemoApi "Consume temporary message" $requests.Consume.Method $requests.Consume.Uri $headers $requests.Consume.Body
    if(-not$got-or[string]$got[0].payload-ne$payload){throw "Contenido consumido no coincide"}
    $null=Invoke-DemoApi "Delete temporary queue" $requests.DeleteQueue.Method $requests.DeleteQueue.Uri $headers $requests.DeleteQueue.Body
    $null=Invoke-DemoApi "Delete temporary exchange" $requests.DeleteExchange.Method $requests.DeleteExchange.Uri $headers $requests.DeleteExchange.Body
    Write-Host "PASS - Dos nodos clustereados y contenido temporal coincidente"
} catch {
    Write-Host "FAIL - $($_.Exception.Message)"
    throw
} finally {
    Remove-Item Env:RABBITMQ_DEMO_PASSWORD -ErrorAction SilentlyContinue
    Remove-Item Env:RABBITMQ_DEMO_ERLANG_COOKIE -ErrorAction SilentlyContinue
    Remove-Item Env:RABBITMQ_DEMO_USER -ErrorAction SilentlyContinue
    if($password){$password=[string]::Empty}
    if($cookie){$cookie=[string]::Empty}
    Pop-Location
}
