[CmdletBinding()]
param(
    [string]$AccountId="370935937254",
    [string]$Region="us-east-1",
    [string]$Cluster="dsy1107-romo3219801-cluster",
    [string]$AmplifyAppId="dtxusjagr41he",
    [switch]$TestMode
)
$ErrorActionPreference="Continue"
$results=@()
function Record([string]$Check,[string]$Status,[string]$Detail="") {
    $script:results += [pscustomobject]@{Check=$Check;Status=$Status;Detail=$Detail}
    Write-Host "$Status - $Check - $Detail"
}
function AwsJson([string[]]$Args,[string]$Check) {
    $raw=& aws @Args 2>$null
    if ($LASTEXITCODE-ne0) { Record $Check "BLOCKED" "Comando AWS/IAM fallo"; return $null }
    try { return $raw|ConvertFrom-Json } catch { Record $Check "FAIL" "Respuesta AWS invalida"; return $null }
}

if ($TestMode) { Record "Test mode" "PASS" "Sin consultas AWS"; $results|ConvertTo-Json -Depth 4; return }
$caller=AwsJson @("sts","get-caller-identity","--region",$Region,"--output","json") "Cuenta AWS"
if(-not$caller){$results|ConvertTo-Json -Depth 4;return}
if($caller.Account-ne$AccountId){Record "Cuenta AWS" "FAIL" "Cuenta $($caller.Account), esperada $AccountId";$results|ConvertTo-Json -Depth 4;return}
Record "Cuenta AWS" "PASS" $caller.Account

$expected=@(
"dsy1107-romo3219801-backend-service",
"dsy1107-romo3219801-notificaciones-service",
"dsy1107-romo3219801-documentos-service",
"dsy1107-romo3219801-rabbit-admin-service",
"dsy1107-romo3219801-auditoria-service",
"dsy1107-romo3219801-analytics-service",
"dsy1107-romo3219801-metrics-service",
"dsy1107-romo3219801-kafka-admin-service"
)
foreach($name in $expected){
    $svc=AwsJson @("ecs","describe-services","--cluster",$Cluster,"--services",$name,"--region",$Region,"--output","json") "ECS $name"
    if(-not$svc){continue}
    $item=@($svc.services)[0]
    if(-not$item-or$item.status-ne"ACTIVE"){Record "ECS $name" "FAIL" "No ACTIVE";continue}
    $taskArns=AwsJson @("ecs","list-tasks","--cluster",$Cluster,"--service-name",$name,"--desired-status","RUNNING","--region",$Region,"--output","json") "Tareas $name"
    if(-not$taskArns){continue}
    if($taskArns.taskArns.Count-eq0){Record "ECS $name" "FAIL" "Sin tareas RUNNING";continue}
    $ids=$taskArns.taskArns -join " "
    $tasks=AwsJson @("ecs","describe-tasks","--cluster",$Cluster,"--tasks",$taskArns.taskArns,"--region",$Region,"--output","json") "Describe $name"
    $running=@($tasks.tasks|Where-Object{$_.lastStatus-eq"RUNNING"})
    if($running.Count-eq0){Record "ECS $name" "FAIL" "describe-tasks sin RUNNING"}
    elseif($running.Count-ne$taskArns.taskArns.Count){Record "ECS $name" "FAIL" "Tareas no todas RUNNING"}
    else{Record "ECS $name" "PASS" "$($running.Count) RUNNING revision $($item.deployments[0].taskDefinition)"}
}

$rds=AwsJson @("rds","describe-db-instances","--region",$Region,"--output","json") "RDS"
if($rds){
    $db=@($rds.DBInstances|Where-Object{$_.DBInstanceIdentifier-eq"dsy1107-romo3219801-postgres"})
    if($db.Count-eq1-and$db[0].DBInstanceStatus-eq"available"){Record "RDS" "PASS" "available"}else{Record "RDS" "FAIL" "Instancia faltante o no available"}
}

$lbs=AwsJson @("elbv2","describe-load-balancers","--region",$Region,"--output","json") "ALB"
if($lbs){
    $targetGroups=AwsJson @("elbv2","describe-target-groups","--region",$Region,"--output","json") "Target groups"
    if($targetGroups){
        foreach($tg in $targetGroups.TargetGroups){
            $health=AwsJson @("elbv2","describe-target-health","--target-group-arn",$tg.TargetGroupArn,"--region",$Region,"--output","json") "ALB health $($tg.TargetGroupName)"
            if($health){
                $healthy=@($health.TargetHealthDescriptions|Where-Object{$_.TargetHealth.State-eq"healthy"})
                if($healthy.Count-ge1){Record "ALB $($tg.TargetGroupName)" "PASS" "$($healthy.Count) healthy"}else{Record "ALB $($tg.TargetGroupName)" "FAIL" "Sin target healthy"}
            }
        }
    }
}

$pools=AwsJson @("cognito-idp","list-user-pools","--max-results","60","--region",$Region,"--output","json") "Cognito"
if($pools){
    $pool=@($pools.UserPools|Where-Object{$_.Name-like"*pedidos360*" -or $_.Name-like"*dsy1107*"})
    if($pool.Count-eq0){Record "Cognito" "FAIL" "Pool esperado no encontrado"}else{Record "Cognito" "PASS" "Pool encontrado"}
}

$apis=AwsJson @("apigatewayv2","get-apis","--region",$Region,"--output","json") "API Gateway"
if($apis){
    $api=@($apis.Items|Where-Object{$_.Name-eq"dsy1107-romo3219801-api"})
    if($api.Count-eq1){
        Record "API Gateway" "PASS" "API encontrada"
        $routes=AwsJson @("apigatewayv2","get-routes","--api-id",$api[0].ApiId,"--region",$Region,"--output","json") "Rutas API"
        if($routes){
            $authorized=@($routes.Items|Where-Object{$_.AuthorizationType-eq"JWT"})
            if($authorized.Count-ge7){Record "API rutas/JWT" "PASS" "$($authorized.Count) rutas JWT"}else{Record "API rutas/JWT" "FAIL" "Solo $($authorized.Count) rutas JWT"}
        }
        $links=AwsJson @("apigatewayv2","get-vpc-links","--region",$Region,"--output","json") "VPC Link"
        if($links){if(@($links.Items|Where-Object{$_.Status-eq"AVAILABLE"}).Count-ge1){Record "VPC Link" "PASS"}else{Record "VPC Link" "FAIL"}}
    }else{Record "API Gateway" "FAIL" "API esperada no encontrada"}
}

$instances=AwsJson @("ec2","describe-instances","--instance-ids","i-076d0a8942e0598d2","i-0b856ebabe64b6f72","--region",$Region,"--output","json") "EC2"
if($instances){
    $flat=@($instances.Reservations|ForEach-Object{$_.Instances}|ForEach-Object{$_})
    foreach($i in $flat){
        if($i.State.Name-eq"running"){Record "EC2 $($i.InstanceId)" "PASS" "running"}else{Record "EC2 $($i.InstanceId)" "FAIL" "$($i.State.Name)"}
    }
}

$ssm=AwsJson @("ssm","describe-instance-information","--region",$Region,"--output","json") "SSM"
if($ssm){
    $online=@($ssm.InstanceInformationList|Where-Object{$_.PingStatus-eq"Online" -and ($_.InstanceId-eq"i-076d0a8942e0598d2" -or $_.InstanceId-eq"i-0b856ebabe64b6f72")})
    if($online.Count-eq2){Record "SSM" "PASS" "Ambas EC2 online"}elseif($online.Count-eq0){Record "SSM" "FAIL" "Ninguna EC2 online"}else{Record "SSM" "BLOCKED" "Solo $($online.Count) EC2 online"}
}

$amplify=AwsJson @("amplify","get-app","--app-id",$AmplifyAppId,"--region",$Region,"--output","json") "Amplify"
if($amplify){
    if($amplify.app.appId-eq$AmplifyAppId){Record "Amplify" "PASS" $amplify.app.appId}else{Record "Amplify" "FAIL" "appId no coincide"}
}
$results|ConvertTo-Json -Depth 5
