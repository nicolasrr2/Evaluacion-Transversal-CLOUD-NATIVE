[CmdletBinding()]
param(
    [string]$ManifestPath,
    [string]$StatePath = "$HOME\EFT-private\20261214-185509\terraform.tfstate",
    [switch]$AuthorizePlan,
    [switch]$TestMode
)

$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Set-Location $repo

function Assert-TerraformExit([string]$Operation) {
    if ($LASTEXITCODE -ne 0) { throw "$Operation fallo con exit code $LASTEXITCODE" }
}

if (-not $ManifestPath) { throw "Se requiere -ManifestPath" }
if (-not (Test-Path -LiteralPath $ManifestPath)) { throw "No existe el manifiesto" }
if (-not (Test-Path -LiteralPath $StatePath) -and -not $TestMode) { throw "No existe el state autoritativo indicado" }

try { $manifest = Get-Content -Raw -LiteralPath $ManifestPath -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop }
catch { throw "Manifiesto JSON invalido" }
if (-not $manifest) { throw "Manifiesto vacio" }
if ($manifest.accountId -ne "370935937254") { throw "Cuenta del manifiesto incorrecta" }
if ($manifest.region -ne "us-east-1") { throw "Region del manifiesto incorrecta" }
if (-not $manifest.commit -or -not $manifest.images -or @($manifest.images).Count -eq 0) { throw "Manifiesto vacio o incompleto" }
if (@($manifest.images).Count -ne 1) { throw "Esta preparacion acepta exactamente un modulo" }

$image = $manifest.images[0]
if ($image.module -ne "backend") { throw "Modulo desconocido: $($image.module)" }
if ($image.repository -ne "dsy1107-romo3219801-backend") { throw "Repositorio inesperado" }
if ($image.digest -notmatch '^sha256:[0-9a-f]{64}$') { throw "Digest invalido" }
if ($image.tag -ne $manifest.commit) { throw "El tag no corresponde al commit del manifiesto" }

if ($TestMode) {
    Write-Host "PASS - Test mode, manifiesto valido"
    return
}

$accountJson = aws sts get-caller-identity --region us-east-1 --output json
if ($LASTEXITCODE -ne 0) { throw "No fue posible verificar la cuenta AWS" }
$account = ($accountJson | ConvertFrom-Json).Account
if ($account -ne "370935937254") { throw "Cuenta AWS inesperada" }

$ecrDigest = aws ecr describe-images --repository-name $image.repository --image-ids imageTag=$image.tag --region us-east-1 --query "imageDetails[0].imageDigest" --output text
if ($LASTEXITCODE -ne 0) { throw "No fue posible consultar ECR" }
if ($ecrDigest -ne $image.digest) { throw "El digest del manifiesto no coincide con ECR" }

terraform -chdir=terraform fmt -check -recursive
Assert-TerraformExit "Terraform fmt"
terraform -chdir=terraform validate
Assert-TerraformExit "Terraform validate"

if (-not $AuthorizePlan) {
    Write-Host "VALIDACION PASS - Use -AuthorizePlan para generar el plan"
    return
}
$confirmation = Read-Host "Escriba PREPARE-ECS-BACKEND"
if ($confirmation -ne "PREPARE-ECS-BACKEND") { throw "Autorizacion no confirmada" }

$planDir = Join-Path (Split-Path -Parent $StatePath) "prepared-backend-$([DateTimeOffset]::UtcNow.ToString('yyyyMMdd-HHmmss'))"
New-Item -ItemType Directory -Force -Path $planDir | Out-Null
Copy-Item -Path (Join-Path $repo "terraform\*") -Destination $planDir -Recurse -Force

$tfFile = Join-Path $planDir "ecs.tf"
$text = Get-Content -Raw -LiteralPath $tfFile
$pattern = '("\${aws_ecr_repository\.backend\.repository_url}@sha256:[0-9a-f]{64}")'
$replacement = '"${aws_ecr_repository.backend.repository_url}@' + $image.digest + '"'
$updated = [regex]::Replace($text, $pattern, $replacement)
if ($updated -eq $text) { throw "No se encontro exactamente una referencia backend en ecs.tf" }
$matches = [regex]::Matches($text, $pattern)
if ($matches.Count -ne 1) { throw "Se esperaba exactamente una referencia backend; encontradas: $($matches.Count)" }
Set-Content -LiteralPath $tfFile -Value $updated -Encoding UTF8 -NoNewline

terraform -chdir=$planDir init -backend=false -lockfile=readonly
Assert-TerraformExit "Terraform init privado"
terraform -chdir=$planDir fmt -check -recursive
Assert-TerraformExit "Terraform fmt privado"
terraform -chdir=$planDir validate
Assert-TerraformExit "Terraform validate privado"

$planPath = Join-Path $planDir "ecs-backend-eft.tfplan"
terraform -chdir=$planDir plan -state="$StatePath" -lock=true -out="$planPath"
Assert-TerraformExit "Terraform plan"

$planJsonText = terraform -chdir=$planDir show -json "$planPath"
if ($LASTEXITCODE -ne 0) { throw "Terraform show fallo" }
$planJson = $planJsonText | ConvertFrom-Json

$allowed = @(
    "aws_ecs_task_definition.backend",
    "aws_ecs_service.backend"
)
$blocked = @()
foreach ($change in @($planJson.resource_changes)) {
    $address = [string]$change.address
    $actions = @($change.change.actions)
    $isAllowed = $allowed -contains $address
    if (-not $isAllowed -and ($actions -contains "delete" -or $actions -contains "create")) {
        $blocked += "${address}:$($actions -join ',')"
    }
    if ($actions -contains "delete" -and $isAllowed -and $address -eq "aws_ecs_service.backend") {
        $blocked += "${address}:$($actions -join ',')"
    }
}
if ($blocked.Count -gt 0) { throw "Cambios bloqueados fuera del objetivo backend: $($blocked -join '; ')" }

Write-Host "PLAN PASS: $planPath"
Write-Host "ESTADO AUTORITATIVO: $StatePath"
Write-Host "INCORPORAR DIGEST APROBADO POSTERIORMENTE A terraform/ecs.tf"
