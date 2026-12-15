[CmdletBinding()]
param(
    [string]$AccountId = "370935937254",
    [string]$Region = "us-east-1",
    [string[]]$Modules = @("backend"),
    [string]$Commit = "cf84b7c613955bfb35e0142319b81f6f980dff6d",
    [string]$ManifestPath,
    [switch]$AuthorizePublish,
    [switch]$TestMode
)

$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

function Assert-ExitCode([string]$Operation) {
    if ($LASTEXITCODE -ne 0) { throw "$Operation fallo con exit code $LASTEXITCODE" }
}
function Invoke-Checked([scriptblock]$Action,[string]$Operation) {
    & $Action
    Assert-ExitCode $Operation
}

$catalog = [ordered]@{
    backend = "dsy1107-romo3219801-backend"
}

if ($Modules.Count -ne 1 -or $Modules[0] -ne "backend") {
    throw "Esta actualización solo admite el módulo backend"
}

if ($TestMode) {
    Write-Host "PASS - Test mode sin Git, AWS, Maven o Docker"
    return
}

Invoke-Checked { git -C $repo cat-file -t $Commit } "Git cat-file"
Invoke-Checked { aws sts get-caller-identity --region $Region --output json } "AWS STS"
$callerJson = aws sts get-caller-identity --region $Region --output json
Assert-ExitCode "AWS STS"
$caller = $callerJson | ConvertFrom-Json
if ($caller.Account -ne $AccountId) { throw "Cuenta AWS inesperada: $($caller.Account)" }

if (-not $AuthorizePublish) {
    Write-Host "NOT RUN - use -AuthorizePublish para publicar"
    return
}
$confirmed = Read-Host "Escriba PUBLISH-BACKEND-$($Commit.Substring(0,12))"
if ($confirmed -ne "PUBLISH-BACKEND-$($Commit.Substring(0,12))") { throw "Autorizacion no confirmada" }

$temp = Join-Path $env:TEMP "pedidos360-clean-$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())"
New-Item -ItemType Directory -Force -Path $temp | Out-Null
try {
    $archive = Join-Path $temp "source.tar"
    git -C $repo archive --format=tar --output=$archive $Commit
    Assert-ExitCode "Git archive"
    tar -xf $archive -C $temp
    Assert-ExitCode "Tar extract"
    $source = Join-Path $temp "backend"
    if (-not (Test-Path (Join-Path $source "pom.xml"))) { throw "El commit no contiene backend/pom.xml" }

    Push-Location $source
    try {
        Invoke-Checked { mvn -B clean verify } "Maven backend"
    } finally { Pop-Location }

    $registry = "$AccountId.dkr.ecr.$Region.amazonaws.com"
    $repoName = $catalog["backend"]
    $login = "aws ecr get-login-password --region $Region | docker login --username AWS --password-stdin $registry"
    Invoke-Checked { cmd.exe /d /c $login } "Docker login ECR"

    $uri = "$registry/$repoName"
    Invoke-Checked { docker build --platform linux/amd64 --tag "${uri}:$Commit" --tag "${uri}:eft-$($Commit.Substring(0,12))" --file "$source/Dockerfile" $source } "Docker build backend"
    Invoke-Checked { docker push "${uri}:$Commit" } "Docker push SHA backend"
    Invoke-Checked { docker push "${uri}:eft-$($Commit.Substring(0,12))" } "Docker push EFT tag backend"

    $digest = aws ecr describe-images --repository-name $repoName --image-ids imageTag=$Commit --region $Region --query "imageDetails[0].imageDigest" --output text
    Assert-ExitCode "AWS ECR describe-images"
    if ($digest -notmatch '^sha256:[0-9a-f]{64}$') { throw "Digest ECR invalido: $digest" }

    $manifest = [ordered]@{
        accountId=$AccountId
        region=$Region
        commit=$Commit
        images=@(@{
            module="backend"
            repository=$repoName
            digest=$digest
            tag=$Commit
        })
    }
    if (-not $ManifestPath) { $ManifestPath = Join-Path $env:USERPROFILE "EFT-private\image-manifest-backend-$Commit.json" }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $ManifestPath) | Out-Null
    $manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $ManifestPath -Encoding UTF8
    Write-Host "PASS - Backend publicado y manifiesto generado"
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}
