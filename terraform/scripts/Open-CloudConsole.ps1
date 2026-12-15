[CmdletBinding()]
param(
    [ValidateSet("rabbitmq","kafka","rabbit-admin","kafka-admin","metrics")][string]$Target,
    [string]$AccountId="370935937254",
    [string]$Region="us-east-1",
    [string]$Cluster="dsy1107-romo3219801-cluster",
    [switch]$TestMode
)
$ErrorActionPreference="Stop"
$instance=@{rabbitmq="i-076d0a8942e0598d2";kafka="i-0b856ebabe64b6f72"}
$ports=@{rabbitmq=15672;kafka=18088;"rabbit-admin"=8084;"kafka-admin"=8086;metrics=8085}
$id=if($Target-eq"kafka"){$instance.kafka}elseif($Target-eq"rabbitmq"){$instance.rabbitmq}else{$instance.rabbitmq}

if($TestMode){
    if(-not$ports[$Target]){throw "Puerto no configurado"}
    Write-Host "PASS - Test mode, objetivo e instancia conocidos"
    return
}
$caller=aws sts get-caller-identity --region $Region --output json 2>$null | ConvertFrom-Json
if($LASTEXITCODE-ne0-or-not$caller-or$caller.Account-ne$AccountId){Write-Host "FAIL - Cuenta o credenciales invalidas";return}
if(-not(Get-Command session-manager-plugin -ErrorAction SilentlyContinue)){Write-Host "BLOCKED - Session Manager Plugin no instalado";return}

$ecsService=@{ "rabbit-admin"="dsy1107-romo3219801-rabbit-admin-service"; "kafka-admin"="dsy1107-romo3219801-kafka-admin-service"; "metrics"="dsy1107-romo3219801-metrics-service" }
if($Target -in @("rabbit-admin","kafka-admin","metrics")){
    $tasks=aws ecs list-tasks --cluster $Cluster --service-name $ecsService[$Target] --desired-status RUNNING --region $Region --output json 2>$null|ConvertFrom-Json
    if($LASTEXITCODE-ne0 -or -not $tasks -or $tasks.taskArns.Count-eq0){Write-Host "BLOCKED - No hay tarea ECS RUNNING";return}
    $details=aws ecs describe-tasks --cluster $Cluster --tasks $tasks.taskArns --region $Region --output json 2>$null|ConvertFrom-Json
    $ip=$details.tasks[0].containers[0].networkInterfaces[0].privateIpv4Address
    if(-not$ip){Write-Host "BLOCKED - IP privada ECS no disponible";return}
    Write-Host "PASS - Tarea ECS encontrada"
    Write-Host "Puerto local independiente: $($ports[$Target])"
    Write-Host "aws ssm start-session --target $id --document-name AWS-StartPortForwardingSessionToRemoteHost --parameters `"host=$ip,portNumber=$($ports[$Target]),localPortNumber=$($ports[$Target])`""
} else {
    $ec2Target=if($Target-eq"kafka"){$instance.kafka}else{$instance.rabbitmq}
    $remotePort=if($Target-eq"kafka"){18088}else{15672}
    $info=aws ssm describe-instance-information --filters Key=InstanceIds,Values=$ec2Target --query 'InstanceInformationList[0]' --output json 2>$null|ConvertFrom-Json
    if($LASTEXITCODE-ne0-or-not$info){Write-Host "BLOCKED - SSM no pudo comprobar la EC2";return}
    if($info.PingStatus-ne"Online"){Write-Host "FAIL - EC2 no esta Online en SSM";return}
    Write-Host "PASS - EC2 disponible en SSM"
    Write-Host "aws ssm start-session --target $ec2Target --document-name AWS-StartPortForwardingSession --parameters `"portNumber=$remotePort,localPortNumber=$($ports[$Target])`""
}
