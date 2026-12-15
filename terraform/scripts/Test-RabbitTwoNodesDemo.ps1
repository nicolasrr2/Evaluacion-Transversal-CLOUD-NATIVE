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

if($TestMode){Write-Host "PASS - Test mode sin Docker ni recursos";return}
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

    $ready=$false
    for($i=0;$i-lt30;$i++){
        docker compose --project-name $project -f $compose exec -T demo-rabbitmq-1 rabbitmq-diagnostics -q ping 2>$null
        if($LASTEXITCODE-eq0){$ready=$true;break}
        Start-Sleep -Seconds 2
    }
    if(-not$ready){throw "Nodo 1 no quedo healthy"}
    docker compose --project-name $project -f $compose exec -T demo-rabbitmq-2 rabbitmqctl -n rabbit@demo-rabbitmq-2 stop_app
    if($LASTEXITCODE-ne0){throw "No se pudo detener app nodo 2"}
    docker compose --project-name $project -f $compose exec -T demo-rabbitmq-2 rabbitmqctl -n rabbit@demo-rabbitmq-2 join_cluster rabbit@demo-rabbitmq-1
    if($LASTEXITCODE-ne0){throw "Join cluster fallo"}
    docker compose --project-name $project -f $compose exec -T demo-rabbitmq-2 rabbitmqctl -n rabbit@demo-rabbitmq-2 start_app
    if($LASTEXITCODE-ne0){throw "No se pudo iniciar app nodo 2"}
    $status=docker compose --project-name $project -f $compose exec -T demo-rabbitmq-1 rabbitmqctl -n rabbit@demo-rabbitmq-1 cluster_status --formatter json
    if($LASTEXITCODE-ne0){throw "cluster_status fallo"}
    if($status-notmatch "demo-rabbitmq-1"-or$status-notmatch "demo-rabbitmq-2"){throw "Ambos nodos no aparecen"}

    $suffix=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $queue="eft-demo-temp-$suffix";$exchange="eft-demo-temp-$suffix.exchange";$routing="eft.demo.$suffix";$payload="eft-demo-message-$suffix"
    $auth=[Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("$DemoUser`:$password"))
    $headers=@{Authorization="Basic $auth"}
    Invoke-RestMethod -Method Put -Uri "http://127.0.0.1:15685/api/exchanges/%2F/$exchange" -Headers $headers -ContentType "application/json" -Body '{"type":"direct","durable":false,"auto_delete":false}'
    Invoke-RestMethod -Method Put -Uri "http://127.0.0.1:15685/api/queues/%2F/$queue" -Headers $headers -ContentType "application/json" -Body '{"durable":false,"auto_delete":false,"arguments":{}}'
    Invoke-RestMethod -Method Post -Uri "http://127.0.0.1:15685/api/bindings/%2F/e/$exchange/q/$queue" -Headers $headers -ContentType "application/json" -Body (@{routing_key=$routing;arguments=@{}}|ConvertTo-Json)
    $published=Invoke-RestMethod -Method Post -Uri "http://127.0.0.1:15685/api/exchanges/%2F/$exchange/publish" -Headers $headers -ContentType "application/json" -Body (@{routing_key=$routing;payload=$payload;payload_encoding="string"}|ConvertTo-Json)
    if(-not$published.routed){throw "Mensaje no enruto"}
    $got=Invoke-RestMethod -Method Post -Uri "http://127.0.0.1:15685/api/queues/%2F/$queue/get" -Headers $headers -ContentType "application/json" -Body '{"count":1,"ackmode":"ack_requeue_false","encoding":"auto"}'
    if(-not$got-or[string]$got[0].payload-ne$payload){throw "Contenido consumido no coincide"}
    Invoke-RestMethod -Method Delete -Uri "http://127.0.0.1:15685/api/queues/%2F/$queue" -Headers $headers
    Invoke-RestMethod -Method Delete -Uri "http://127.0.0.1:15685/api/exchanges/%2F/$exchange" -Headers $headers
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
