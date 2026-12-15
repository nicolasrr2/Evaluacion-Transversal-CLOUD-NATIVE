[CmdletBinding()]
param(
    [string]$AccountId="370935937254",
    [string]$Region="us-east-1",
    [string]$AmplifyAppId="dtxusjagr41he",
    [string]$AmplifyBranch="main",
    [string]$Commit,
    [switch]$AuthorizeDeployment,
    [switch]$TestMode
)
$ErrorActionPreference="Stop"
Add-Type -AssemblyName System.IO.Compression.FileSystem
$repo=Split-Path -Parent(Split-Path -Parent $PSScriptRoot)
Set-Location $repo

function Checked([string]$Operation,[scriptblock]$Action) {
    & $Action
    if($LASTEXITCODE-ne0){throw "$Operation fallo con exit code $LASTEXITCODE"}
}
function AwsChecked([string]$Operation,[scriptblock]$Action) {
    $raw=& $Action
    if($LASTEXITCODE-ne0){throw "$Operation fallo con exit code $LASTEXITCODE"}
    return $raw
}

if($TestMode){Write-Host "PASS - Test mode sin npm, AWS ni Amplify";return}
if(-not$Commit){$Commit=git rev-parse HEAD;if($LASTEXITCODE-ne0){throw "No fue posible obtener HEAD"}}
$status=git status --porcelain;if($LASTEXITCODE-ne0){throw "Git status fallo"}
if($status){throw "El trabajo no esta limpio"}
git cat-file -e "$Commit^{commit}";if($LASTEXITCODE-ne0){throw "Commit no existe"}
$head=git rev-parse HEAD;if($LASTEXITCODE-ne0){throw "Git rev-parse fallo"}
if($head-ne$Commit){throw "El commit solicitado no coincide con HEAD"}

$callerJson=AwsChecked "AWS STS" { aws sts get-caller-identity --region $Region --output json }
$caller=$callerJson|ConvertFrom-Json
if($caller.Account-ne$AccountId){throw "Cuenta AWS inesperada"}

$appJson=AwsChecked "Amplify get-app" { aws amplify get-app --app-id $AmplifyAppId --region $Region --output json }
$app=$appJson|ConvertFrom-Json
if(-not$app.app.appId-or$app.app.appId-ne$AmplifyAppId){throw "Amplify appId incorrecto"}
$branchJson=AwsChecked "Amplify get-branch" { aws amplify get-branch --app-id $AmplifyAppId --branch-name $AmplifyBranch --region $Region --output json }
$branch=$branchJson|ConvertFrom-Json
if($branch.branch.branchName-ne$AmplifyBranch){throw "Rama Amplify incorrecta"}

$poolJson=AwsChecked "Cognito pools" { aws cognito-idp list-user-pools --max-results 60 --region $Region --output json }
$pools=($poolJson|ConvertFrom-Json).UserPools
$pool=@($pools|Where-Object{$_.Name-like"*pedidos360*" -or $_.Name-like"*dsy1107*"}|Select-Object -First 1)
if($pool.Count-ne1){throw "Cognito pool EFT no encontrado"}

$apisJson=AwsChecked "API Gateway list" { aws apigatewayv2 get-apis --region $Region --output json }
$apis=($apisJson|ConvertFrom-Json).Items
$api=@($apis|Where-Object{$_.Name-eq"dsy1107-romo3219801-api"}|Select-Object -First 1)
if($api.Count-ne1){throw "API Gateway EFT no encontrada"}

$runtime=Get-Content -Raw -LiteralPath "frontend\public\config.json"|ConvertFrom-Json
foreach($name in @("COGNITO_DOMAIN","COGNITO_CLIENT_ID","REDIRECT_URI","API_URL")){
    if(-not$runtime.PSObject.Properties[$name]-or[string]::IsNullOrWhiteSpace([string]$runtime.$name)){throw "Falta propiedad runtime $name"}
}
if([string]$runtime.API_URL-ne[string]$api[0].ApiEndpoint){throw "API_URL no coincide con API Gateway"}
if([string]$runtime.REDIRECT_URI-ne"https://main.dtxusjagr41he.amplifyapp.com/"){throw "REDIRECT_URI no coincide con Amplify"}
if($runtime.API_URL-notmatch'^https://' -or$runtime.REDIRECT_URI-notmatch'^https://'){throw "HTTPS requerido"}
if($runtime.PSObject.Properties["CLIENT_SECRET"]){throw "Client secret detectado"}

$temp=Join-Path $env:TEMP "pedidos360-src-$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())"
New-Item -ItemType Directory -Force -Path $temp|Out-Null
try {
    $archive=Join-Path $temp "source.tar"
    git archive --format=tar --output=$archive $Commit
    if($LASTEXITCODE-ne0){throw "Git archive fallo"}
    tar -xf $archive -C $temp
    if($LASTEXITCODE-ne0){throw "Tar extract fallo"}
    $frontend=Join-Path $temp "frontend"
    Push-Location $frontend
    try {
        Checked "npm ci" { npm ci }
        Checked "npm test" { npm test -- --watch=false --browsers=ChromeHeadless }
        Checked "npm build" { npm run build }
    } finally { Pop-Location }

    $angular=$frontend|ForEach-Object{Get-Content -Raw (Join-Path $_ "angular.json")|ConvertFrom-Json}
    $outputDir=Join-Path $frontend "dist\frontend\browser"
    if(-not(Test-Path (Join-Path $outputDir "index.html"))){throw "index.html no encontrado"}
    if(-not(Test-Path (Join-Path $outputDir "config.json"))){throw "config.json no encontrado"}
    $buildConfig=Get-Content -Raw (Join-Path $outputDir "config.json")|ConvertFrom-Json
    if([string]$buildConfig.API_URL-ne[string]$runtime.API_URL){throw "config.json build no coincide"}

    $zip=Join-Path $env:TEMP "pedidos360-$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()).zip"
    Compress-Archive -Path (Join-Path $outputDir "*") -DestinationPath $zip -Force
    $entries=[System.IO.Compression.ZipFile]::OpenRead($zip).Entries.FullName
    if($entries-notcontains"index.html"){throw "ZIP sin index.html"}
    if($entries-notcontains"config.json"){throw "ZIP sin config.json"}

    if(-not$AuthorizeDeployment){
        Remove-Item $zip -Force -ErrorAction SilentlyContinue
        Write-Host "PREPARACION PASS - use -AuthorizeDeployment"
        return
    }
    $confirmed=Read-Host "Escriba DEPLOY-FRONTEND-EFT"
    if($confirmed-ne"DEPLOY-FRONTEND-EFT"){throw "Autorizacion no confirmada"}

    $deploymentJson=AwsChecked "Amplify create-deployment" { aws amplify create-deployment --app-id $AmplifyAppId --branch-name $AmplifyBranch --region $Region --output json }
    $deployment=$deploymentJson|ConvertFrom-Json
    if(-not$deployment.jobId-or-not$deployment.zipUploadUrl){throw "Respuesta create-deployment incompleta"}
    $upload=Invoke-WebRequest -Uri $deployment.zipUploadUrl -Method Put -InFile $zip -ContentType "application/zip"
    if($upload.StatusCode-ne200){throw "Carga ZIP fallo"}

    AwsChecked "Amplify start-deployment" { aws amplify start-deployment --app-id $AmplifyAppId --branch-name $AmplifyBranch --job-id $deployment.jobId --region $Region --output json }
    for($i=0;$i-lt60;$i++){
        $statusJson=AwsChecked "Amplify get-job" { aws amplify get-job --app-id $AmplifyAppId --branch-name $AmplifyBranch --job-id $deployment.jobId --region $Region --query 'job.summary.status' --output text }
        $jobStatus=$statusJson.Trim()
        if($jobStatus-eq"SUCCEED"){break}
        if($jobStatus -in @("FAILED","CANCELLED")){throw "Amplify $jobStatus"}
        Start-Sleep -Seconds 5
    }
    if($jobStatus-ne"SUCCEED"){throw "Amplify timeout"}

    $base=$runtime.REDIRECT_URI.TrimEnd('/')
    foreach($route in @($base+"/",$base+"/solicitante",$base+"/aprobador",$base+"/login")){
        $probe=Invoke-WebRequest -Uri $route -UseBasicParsing -TimeoutSec 30
        if($probe.StatusCode-ne200){throw "Ruta SPA no responde"}
    }
    $published=Invoke-WebRequest -Uri ($base+"/config.json") -UseBasicParsing -TimeoutSec 30
    $publishedJson=$published.Content|ConvertFrom-Json
    if([string]$publishedJson.API_URL-ne[string]$runtime.API_URL){throw "Configuracion publicada no coincide"}
    Write-Host "DEPLOYMENT PASS - SUCCEED y rutas verificadas"
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    if($zip){Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue}
}
