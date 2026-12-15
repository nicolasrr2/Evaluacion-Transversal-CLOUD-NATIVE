[CmdletBinding()]
param(
    [string]$AccountId = "370935937254",
    [string]$Region = "us-east-1",
    [string]$AmplifyAppId = "dtxusjagr41he",
    [string]$AmplifyBranch = "main",
    [string]$Commit,
    [string]$BuildProvenanceCommit,
    [string]$ResumeJobId,
    [string]$VerificationZip,
    [string]$ExpectedZipSha256 = "76e059d8f8922e592a6ad8ed368a30e4c0db7c7f4e91796d00a745157dee2c3a",
    [switch]$AuthorizeDeployment,
    [switch]$ReuseExistingBuild,
    [switch]$VerifyOnly,
    [switch]$TestMode
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.IO.Compression.FileSystem
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Set-Location $repo

$requiredEntries = @(
    "index.html",
    "config.json",
    "main-FOTLDOK7.js",
    "polyfills-5CFQRCPP.js",
    "styles-A2OF6NRD.css"
)

function Checked([string]$Operation, [scriptblock]$Action) {
    & $Action
    if ($LASTEXITCODE -ne 0) {
        throw "$Operation failed with exit code $LASTEXITCODE."
    }
}

function AwsChecked([string]$Operation, [scriptblock]$Action) {
    $raw = & $Action 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "$Operation failed with exit code $LASTEXITCODE."
    }
    return $raw
}

function Assert-RuntimeConfig($Config, $ExpectedConfig) {
    foreach ($name in @("COGNITO_DOMAIN", "COGNITO_CLIENT_ID", "REDIRECT_URI", "API_URL")) {
        if (-not $Config.PSObject.Properties[$name] -or
            [string]::IsNullOrWhiteSpace([string]$Config.$name)) {
            throw "Runtime configuration is missing $name."
        }
        if ([string]$Config.$name -ne [string]$ExpectedConfig.$name) {
            throw "Runtime configuration mismatch for $name."
        }
    }
    if ($Config.PSObject.Properties["CLIENT_SECRET"]) {
        throw "A Cognito client secret must not be included in the browser package."
    }
    if ([string]$Config.API_URL -notmatch '^https://' -or
        [string]$Config.COGNITO_DOMAIN -notmatch '^https://' -or
        [string]$Config.REDIRECT_URI -notmatch '^https://') {
        throw "HTTPS is required for public runtime endpoints."
    }
}

function Get-ValidatedZipInfo([string]$Path) {
    $zipArchive = [System.IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $entries = @($zipArchive.Entries | ForEach-Object { $_.FullName })

        foreach ($entry in $zipArchive.Entries) {
            if ($entry.FullName.EndsWith("/")) {
                continue
            }
            $entryStream = $entry.Open()
            try {
                $buffer = New-Object byte[] 81920
                while ($entryStream.Read($buffer, 0, $buffer.Length) -gt 0) { }
            } finally {
                $entryStream.Dispose()
            }
        }

        if ($entries -notcontains "config.json") {
            throw "ZIP does not contain config.json at its root."
        }
        $configEntry = $zipArchive.GetEntry("config.json")
        $configStream = $configEntry.Open()
        try {
            $reader = New-Object System.IO.StreamReader($configStream)
            try {
                $config = $reader.ReadToEnd() | ConvertFrom-Json
            } finally {
                $reader.Dispose()
            }
        } finally {
            $configStream.Dispose()
        }
    } finally {
        $zipArchive.Dispose()
    }

    $missing = @($requiredEntries | Where-Object { $entries -notcontains $_ })
    if ($missing.Count -gt 0) {
        throw "ZIP is missing required root entries: $($missing -join ', ')."
    }

    $exclusiveStream = [System.IO.File]::Open(
        $Path,
        [System.IO.FileMode]::Open,
        [System.IO.FileAccess]::Read,
        [System.IO.FileShare]::None
    )
    try {
        if ($exclusiveStream.Length -le 0) {
            throw "ZIP is empty."
        }
    } finally {
        $exclusiveStream.Dispose()
    }

    return [pscustomobject]@{
        Entries = $entries
        Config  = $config
        Sha256  = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    }
}

function Export-ZipEntry([string]$ZipPath, [string]$EntryName, [string]$Destination) {
    $archive = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        $entry = $archive.GetEntry($EntryName)
        if ($null -eq $entry) {
            throw "ZIP entry not found: $EntryName."
        }
        $source = $entry.Open()
        try {
            $target = [System.IO.File]::Create($Destination)
            try {
                $source.CopyTo($target)
            } finally {
                $target.Dispose()
            }
        } finally {
            $source.Dispose()
        }
    } finally {
        $archive.Dispose()
    }
}

function Invoke-PublicGet([string]$Uri, [string]$Resource, [string]$OutFile) {
    try {
        if ($OutFile) {
            $response = Invoke-WebRequest -Uri $Uri -Method Get -OutFile $OutFile `
                -PassThru -UseBasicParsing -TimeoutSec 30 -ErrorAction Stop
        } else {
            $response = Invoke-WebRequest -Uri $Uri -Method Get `
                -UseBasicParsing -TimeoutSec 30 -ErrorAction Stop
        }
    } catch {
        $statusCode = $null
        if ($_.Exception.Response -and $_.Exception.Response.StatusCode) {
            $statusCode = [int]$_.Exception.Response.StatusCode
        }
        if ($statusCode) {
            throw "$Resource returned HTTP $statusCode."
        }
        throw "$Resource request failed; response details were withheld."
    }

    if ($null -eq $response -or $null -eq $response.StatusCode) {
        throw "$Resource did not return HTTP response metadata."
    }
    if ([int]$response.StatusCode -lt 200 -or [int]$response.StatusCode -ge 300) {
        throw "$Resource returned HTTP $([int]$response.StatusCode)."
    }
    return $response
}

function Upload-AmplifyZip([string]$UploadUrl, [string]$ZipPath) {
    try {
        $response = Invoke-WebRequest -Uri $UploadUrl -Method Put -InFile $ZipPath `
            -ContentType "application/zip" -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
    } catch {
        $statusCode = $null
        if ($_.Exception.Response -and $_.Exception.Response.StatusCode) {
            $statusCode = [int]$_.Exception.Response.StatusCode
        }
        if ($statusCode) {
            throw "Amplify ZIP upload failed with HTTP $statusCode; the signed URL was withheld."
        }
        throw "Amplify ZIP upload failed; the signed URL and response details were withheld."
    }

    if ([int]$response.StatusCode -lt 200 -or [int]$response.StatusCode -ge 300) {
        throw "Amplify ZIP upload failed with HTTP $([int]$response.StatusCode); the signed URL was withheld."
    }
}

function Get-AmplifyJobs {
    $json = AwsChecked "Amplify list-jobs" {
        aws amplify list-jobs --app-id $AmplifyAppId --branch-name $AmplifyBranch `
            --region $Region --max-results 20 --output json
    }
    return @(($json | ConvertFrom-Json).jobSummaries)
}

function Get-AmplifyJobStatus([string]$JobId) {
    $status = AwsChecked "Amplify get-job" {
        aws amplify get-job --app-id $AmplifyAppId --branch-name $AmplifyBranch `
            --job-id $JobId --region $Region --query "job.summary.status" --output text
    }
    return ([string]$status).Trim()
}

function Save-DeploymentJournal([string]$JobId, [string]$UploadUrl, [string]$ZipPath, [string]$ZipHash) {
    $secureUrlPath = Join-Path $privateRoot "job-$JobId.upload.dpapi"
    $journalPath = Join-Path $privateRoot "job-$JobId.json"
    $secureUrl = ConvertTo-SecureString -String $UploadUrl -AsPlainText -Force
    try {
        $encryptedUrl = ConvertFrom-SecureString -SecureString $secureUrl
        Set-Content -LiteralPath $secureUrlPath -Value $encryptedUrl -Encoding ASCII
    } finally {
        $secureUrl.Dispose()
    }
    [pscustomobject]@{
        JobId  = $JobId
        Commit = $Commit
        Zip    = $ZipPath
        Sha256 = $ZipHash
    } | ConvertTo-Json | Set-Content -LiteralPath $journalPath -Encoding UTF8
}

function Restore-DeploymentJournal([string]$JobId) {
    $secureUrlPath = Join-Path $privateRoot "job-$JobId.upload.dpapi"
    $journalPath = Join-Path $privateRoot "job-$JobId.json"
    if (-not (Test-Path -LiteralPath $secureUrlPath) -or
        -not (Test-Path -LiteralPath $journalPath)) {
        throw "No private upload recovery record exists for Amplify job $JobId."
    }

    $journal = Get-Content -Raw -LiteralPath $journalPath | ConvertFrom-Json
    if ([string]$journal.JobId -ne $JobId -or [string]$journal.Commit -ne $Commit) {
        throw "Recovery record does not match the requested job and commit."
    }
    if (-not (Test-Path -LiteralPath $journal.Zip)) {
        throw "The preserved ZIP for job $JobId is missing."
    }
    $zipInfo = Get-ValidatedZipInfo -Path $journal.Zip
    if ($zipInfo.Sha256 -ne [string]$journal.Sha256) {
        throw "The preserved ZIP hash does not match the recovery record."
    }
    Assert-RuntimeConfig -Config $zipInfo.Config -ExpectedConfig $runtime

    $encryptedUrl = (Get-Content -Raw -LiteralPath $secureUrlPath).Trim()
    $secureUrl = ConvertTo-SecureString -String $encryptedUrl
    $pointer = [IntPtr]::Zero
    try {
        $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureUrl)
        $uploadUrl = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    } finally {
        if ($pointer -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
        }
        $secureUrl.Dispose()
    }

    return [pscustomobject]@{
        JobId     = $JobId
        Zip       = [string]$journal.Zip
        ZipHash   = [string]$journal.Sha256
        UploadUrl = $uploadUrl
    }
}

function Test-ZipLifecycle {
    $testRoot = Join-Path $env:TEMP ("pedidos360-zip-test-" + [guid]::NewGuid().ToString("N"))
    $contentRoot = Join-Path $testRoot "content"
    $zipPath = Join-Path $testRoot "lifecycle.zip"
    New-Item -ItemType Directory -Path $contentRoot -Force | Out-Null
    try {
        foreach ($name in $requiredEntries) {
            $content = if ($name -eq "config.json") {
                '{"COGNITO_DOMAIN":"https://example.auth.us-east-1.amazoncognito.com","COGNITO_CLIENT_ID":"test-client","REDIRECT_URI":"https://main.example.amplifyapp.com/","API_URL":"https://example.execute-api.us-east-1.amazonaws.com"}'
            } else {
                "test artifact: $name"
            }
            [System.IO.File]::WriteAllText((Join-Path $contentRoot $name), $content)
        }
        [System.IO.Compression.ZipFile]::CreateFromDirectory($contentRoot, $zipPath)
        $info = Get-ValidatedZipInfo -Path $zipPath
        if ($info.Entries.Count -ne $requiredEntries.Count) {
            throw "ZIP lifecycle test did not validate all expected entries."
        }
        Write-Host "PASS - ZIP entries validated, ZipArchive disposed, and exclusive file access reacquired."
    } finally {
        Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Verify-PublishedFrontend(
    [string]$JobId,
    [string]$ZipPath,
    [string]$ExpectedZipHash
) {
    $jobStatus = Get-AmplifyJobStatus -JobId $JobId
    if ($jobStatus -ne "SUCCEED") {
        throw "Amplify job $JobId is $jobStatus; public verification requires SUCCEED."
    }

    $zipInfo = Get-ValidatedZipInfo -Path $ZipPath
    if ($ExpectedZipHash -and $zipInfo.Sha256 -ne $ExpectedZipHash.ToLowerInvariant()) {
        throw "Verification ZIP SHA256 does not match the expected digest."
    }
    Assert-RuntimeConfig -Config $zipInfo.Config -ExpectedConfig $expectedConfig

    $base = $runtime.REDIRECT_URI.TrimEnd("/")
    $root = Invoke-PublicGet -Uri ($base + "/") -Resource "Public home page"
    if ($root.StatusCode -ne 200 -or [string]$root.Content -notmatch '(?i)<app-root(?:\s|>)') {
        throw "Public home page did not return HTTP 200 with the Angular app root."
    }

    $routeEvidence = @()
    foreach ($route in @(
        "/",
        "/login",
        "/dashboard",
        "/solicitante",
        "/aprobador",
        "/solicitudes/eft-smoke",
        "/acceso-denegado"
    )) {
        $response = Invoke-PublicGet -Uri ($base + $route) -Resource "SPA route $route"
        $isAngularHtml = [string]$response.Content -match '(?i)<app-root(?:\s|>)'
        if (-not $isAngularHtml) {
            throw "SPA route $route did not return the Angular application shell."
        }
        $routeEvidence += [pscustomobject]@{
            path       = $route
            httpStatus = [int]$response.StatusCode
            appRoot    = $isAngularHtml
        }
    }

    $configResponse = Invoke-PublicGet -Uri ($base + "/config.json") -Resource "Published config.json"
    if ([string]$configResponse.Headers["Content-Type"] -notmatch '(?i)application/json') {
        throw "Published config.json has an unexpected content type."
    }
    $publishedConfig = $configResponse.Content | ConvertFrom-Json
    Assert-RuntimeConfig -Config $publishedConfig -ExpectedConfig $expectedConfig

    $downloadRoot = Join-Path $privateRoot "verify-job-$JobId"
    New-Item -ItemType Directory -Path $downloadRoot -Force | Out-Null
    $assetEvidence = @()
    try {
        foreach ($asset in @("main-FOTLDOK7.js", "polyfills-5CFQRCPP.js", "styles-A2OF6NRD.css")) {
            $zipFile = Join-Path $downloadRoot ("zip-" + $asset)
            $publishedFile = Join-Path $downloadRoot ("published-" + $asset)
            Export-ZipEntry -ZipPath $ZipPath -EntryName $asset -Destination $zipFile
            $response = Invoke-PublicGet -Uri ($base + "/" + $asset) `
                -Resource "Published asset $asset" -OutFile $publishedFile

            $contentType = [string]$response.Headers["Content-Type"]
            if ($asset -like "*.js" -and $contentType -notmatch '(?i)(javascript|ecmascript)') {
                throw "Published JavaScript asset $asset has an unexpected content type."
            }
            if ($asset -like "*.css" -and $contentType -notmatch '(?i)text/css') {
                throw "Published stylesheet $asset has an unexpected content type."
            }

            $content = [System.IO.File]::ReadAllText($publishedFile, [System.Text.Encoding]::UTF8).TrimStart()
            if ($content -match '(?i)^<(?:!doctype|html)') {
                throw "Published asset $asset returned an HTML fallback."
            }
            $zipHash = (Get-FileHash -LiteralPath $zipFile -Algorithm SHA256).Hash.ToLowerInvariant()
            $publishedHash = (Get-FileHash -LiteralPath $publishedFile -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($zipHash -ne $publishedHash) {
                throw "Published asset $asset SHA256 does not match the deployment ZIP."
            }

            $assetEvidence += [pscustomobject]@{
                file            = $asset
                httpStatus      = [int]$response.StatusCode
                contentType     = $contentType
                zipSha256       = $zipHash
                publishedSha256 = $publishedHash
                hashMatch       = $true
                notHtml         = $true
            }
        }
    } finally {
        Remove-Item -LiteralPath $downloadRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    $evidencePath = Join-Path $privateRoot "evidence-job-$JobId.json"
    [pscustomobject]@{
        verifiedAt        = (Get-Date).ToString("o")
        accountId         = $AccountId
        appId             = $AmplifyAppId
        branch            = $AmplifyBranch
        jobId             = $JobId
        jobStatus         = $jobStatus
        zipSha256         = $zipInfo.Sha256
        zipIntegrity      = $true
        homeHttpStatus    = [int]$root.StatusCode
        homeHasAngularApp = $true
        configHttpStatus  = [int]$configResponse.StatusCode
        configMatchesZip  = $true
        configMatchesAws  = $true
        spaRoutes         = $routeEvidence
        assets            = $assetEvidence
    } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $evidencePath -Encoding UTF8

    return [pscustomobject]@{
        JobId        = $JobId
        JobStatus    = $jobStatus
        ZipSha256    = $zipInfo.Sha256
        EvidencePath = $evidencePath
        Routes       = $routeEvidence
        Assets       = $assetEvidence
    }
}

if ($TestMode) {
    Test-ZipLifecycle
    return
}

if (-not $Commit) {
    $Commit = git rev-parse HEAD
    if ($LASTEXITCODE -ne 0) {
        throw "Could not read the current Git commit."
    }
}
$Commit = $Commit.Trim()
$status = git status --porcelain
if ($LASTEXITCODE -ne 0) {
    throw "Git status failed."
}
$unexpectedChanges = @($status | Where-Object {
    $changedPath = $_.Substring(3).Replace("\", "/")
    $changedPath -ne "terraform/scripts/Deploy-Frontend.ps1"
})
if ($unexpectedChanges.Count -gt 0) {
    throw "Only a local change to Deploy-Frontend.ps1 is allowed; application and infrastructure changes must be clean."
}
git cat-file -e "$Commit^{commit}"
if ($LASTEXITCODE -ne 0) {
    throw "Requested commit does not exist."
}
$head = git rev-parse HEAD
if ($LASTEXITCODE -ne 0 -or $head.Trim() -ne $Commit) {
    throw "Requested commit does not match HEAD."
}

$privateRoot = Join-Path $env:LOCALAPPDATA "Pedidos360\Amplify\$AmplifyAppId-$AmplifyBranch"
New-Item -ItemType Directory -Path $privateRoot -Force | Out-Null

$callerJson = AwsChecked "AWS STS" {
    aws sts get-caller-identity --region $Region --output json
}
$caller = $callerJson | ConvertFrom-Json
if ($caller.Account -ne $AccountId) {
    throw "Unexpected AWS account."
}

$appJson = AwsChecked "Amplify get-app" {
    aws amplify get-app --app-id $AmplifyAppId --region $Region --output json
}
$app = ($appJson | ConvertFrom-Json).app
if (-not $app.appId -or $app.appId -ne $AmplifyAppId) {
    throw "Amplify appId mismatch."
}
$branchJson = AwsChecked "Amplify get-branch" {
    aws amplify get-branch --app-id $AmplifyAppId --branch-name $AmplifyBranch `
        --region $Region --output json
}
$branch = ($branchJson | ConvertFrom-Json).branch
if ($branch.branchName -ne $AmplifyBranch) {
    throw "Amplify branch mismatch."
}

$jobs = @(Get-AmplifyJobs)
$activeJobs = @($jobs | Where-Object { $_.status -in @("PENDING", "PROVISIONING", "RUNNING", "CANCELLING") })
$runtime = Get-Content -Raw -LiteralPath "frontend\public\config.json" | ConvertFrom-Json
$apisJson = AwsChecked "API Gateway list" {
    aws apigatewayv2 get-apis --region $Region --output json
}
$apis = ($apisJson | ConvertFrom-Json).Items
$api = @($apis | Where-Object { $_.Name -eq "dsy1107-romo3219801-api" } | Select-Object -First 1)
if ($api.Count -ne 1 -or [string]$runtime.API_URL -ne [string]$api[0].ApiEndpoint) {
    throw "Runtime API_URL does not match the EFT API Gateway endpoint."
}

$poolsJson = AwsChecked "Cognito pools" {
    aws cognito-idp list-user-pools --max-results 60 --region $Region --output json
}
$pools = ($poolsJson | ConvertFrom-Json).UserPools
$pool = @($pools | Where-Object { $_.Name -like "*pedidos360*" -or $_.Name -like "*dsy1107*" } |
    Select-Object -First 1)
if ($pool.Count -ne 1) {
    throw "EFT Cognito user pool not found."
}
$clientJson = AwsChecked "Cognito client" {
    aws cognito-idp describe-user-pool-client --user-pool-id $pool[0].Id `
        --client-id $runtime.COGNITO_CLIENT_ID --region $Region --output json
}
$client = ($clientJson | ConvertFrom-Json).UserPoolClient
$domain = AwsChecked "Cognito domain" {
    aws cognito-idp describe-user-pool --user-pool-id $pool[0].Id `
        --region $Region --query "UserPool.Domain" --output text
}
$expectedDomain = "https://$($domain.Trim()).auth.$Region.amazoncognito.com"
$expectedRedirect = "https://$AmplifyBranch.$($app.defaultDomain)/"
if ([string]$runtime.COGNITO_DOMAIN -ne $expectedDomain -or
    [string]$runtime.REDIRECT_URI -ne $expectedRedirect -or
    [string]$client.ClientId -ne [string]$runtime.COGNITO_CLIENT_ID -or
    $client.ClientSecret -or
-not $client.AllowedOAuthFlowsUserPoolClient -or
$client.AllowedOAuthFlows -notcontains "code" -or
    $client.CallbackURLs -notcontains [string]$runtime.REDIRECT_URI) {
    throw "Cognito runtime configuration, callback, or public-client settings do not match."
}

$expectedConfig = [pscustomobject]@{
    COGNITO_DOMAIN    = [string]$runtime.COGNITO_DOMAIN
    COGNITO_CLIENT_ID = [string]$runtime.COGNITO_CLIENT_ID
    REDIRECT_URI      = [string]$runtime.REDIRECT_URI
    API_URL           = [string]$runtime.API_URL
}
Assert-RuntimeConfig -Config $runtime -ExpectedConfig $expectedConfig

if ($VerifyOnly) {
    if ($AuthorizeDeployment -or $ReuseExistingBuild -or $ResumeJobId) {
        throw "-VerifyOnly cannot be combined with deployment, build reuse, or job recovery options."
    }

    $latestJob = @($jobs | Select-Object -First 1)
    if ($latestJob.Count -ne 1) {
        throw "No Amplify jobs were found for verification."
    }

    $latestJobId = [string]$latestJob[0].jobId
    $latestStatus = Get-AmplifyJobStatus -JobId $latestJobId
    for ($attempt = 0; $latestStatus -in @("PENDING", "PROVISIONING", "RUNNING") -and $attempt -lt 180; $attempt++) {
        Start-Sleep -Seconds 5
        $latestStatus = Get-AmplifyJobStatus -JobId $latestJobId
    }
    if ($latestStatus -ne "SUCCEED") {
        throw "Latest Amplify job $latestJobId ended verification with status $latestStatus."
    }

    $zip = $VerificationZip
    if (-not $zip) {
        $zip = Join-Path $privateRoot "pedidos360-$Commit.zip"
    }
    if (-not (Test-Path -LiteralPath $zip)) {
        throw "Verification ZIP not found."
    }

    $verification = Verify-PublishedFrontend -JobId $latestJobId `
        -ZipPath $zip -ExpectedZipHash $ExpectedZipSha256
    Write-Host "VERIFY PASS - latest Amplify job $($verification.JobId) SUCCEED."
    Write-Host "ZIP SHA256: $($verification.ZipSha256)"
    foreach ($asset in $verification.Assets) {
        Write-Host ("ASSET PASS - {0}; HTTP {1}; SHA256 {2}" -f
            $asset.file, $asset.httpStatus, $asset.publishedSha256)
    }
    Write-Host "Evidence: $($verification.EvidencePath)"
    return
}

$zip = $null
$uploadUrl = $null
$jobId = $null
$resuming = [bool]$ResumeJobId

if ($resuming) {
    $job = @($jobs | Where-Object { [string]$_.jobId -eq $ResumeJobId } | Select-Object -First 1)
    if ($job.Count -ne 1) {
        throw "Amplify job $ResumeJobId was not found in the recent job list."
    }
    if ($job[0].status -ne "PENDING") {
        throw "Only a PENDING job with a preserved upload record can be resumed."
    }
    if ((Get-AmplifyJobStatus -JobId $ResumeJobId) -ne "PENDING") {
        throw "Amplify job $ResumeJobId is no longer PENDING; refusing to re-upload."
    }
    if (@($activeJobs | Where-Object { [string]$_.jobId -ne $ResumeJobId }).Count -gt 0) {
        throw "Another Amplify job is active; refusing to create or resume a duplicate."
    }
    $recovery = Restore-DeploymentJournal -JobId $ResumeJobId
    $jobId = $recovery.JobId
    $zip = $recovery.Zip
    $uploadUrl = $recovery.UploadUrl
} else {
    if ($ReuseExistingBuild) {
        if (-not $BuildProvenanceCommit -or $BuildProvenanceCommit -ne $Commit) {
            throw "-ReuseExistingBuild requires -BuildProvenanceCommit matching the requested commit."
        }
        $outputDir = Join-Path $repo "frontend\dist\frontend\browser"
        $distFiles = @(Get-ChildItem -LiteralPath $outputDir -File | Select-Object -ExpandProperty Name)
        $missingDist = @($requiredEntries | Where-Object { $distFiles -notcontains $_ })
        if ($missingDist.Count -gt 0) {
            throw "Existing build does not match the approved bundle names: $($missingDist -join ', ')."
        }
        $builtConfig = Get-Content -Raw -LiteralPath (Join-Path $outputDir "config.json") | ConvertFrom-Json
        Assert-RuntimeConfig -Config $builtConfig -ExpectedConfig $expectedConfig
    } else {
        $temp = Join-Path $env:TEMP "pedidos360-src-$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())"
        New-Item -ItemType Directory -Force -Path $temp | Out-Null
        try {
            $archive = Join-Path $temp "source.tar"
            git archive --format=tar --output=$archive $Commit
            if ($LASTEXITCODE -ne 0) {
                throw "Git archive failed."
            }
            tar -xf $archive -C $temp
            if ($LASTEXITCODE -ne 0) {
                throw "Source extraction failed."
            }
            $frontend = Join-Path $temp "frontend"
            Push-Location $frontend
            try {
                Checked "npm ci" { npm ci }
                Checked "Angular tests" { npm test -- --watch=false --browsers=ChromeHeadless }
                Checked "Angular build" { npm run build }
            } finally {
                Pop-Location
            }
            $outputDir = Join-Path $frontend "dist\frontend\browser"
            $builtConfig = Get-Content -Raw -LiteralPath (Join-Path $outputDir "config.json") | ConvertFrom-Json
            Assert-RuntimeConfig -Config $builtConfig -ExpectedConfig $expectedConfig
            $distFiles = @(Get-ChildItem -LiteralPath $outputDir -File | Select-Object -ExpandProperty Name)
            $missingDist = @($requiredEntries | Where-Object { $distFiles -notcontains $_ })
            if ($missingDist.Count -gt 0) {
                throw "Build output is missing expected files: $($missingDist -join ', ')."
            }
        } finally {
            Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    $zip = Join-Path $privateRoot "pedidos360-$Commit.zip"
    if (Test-Path -LiteralPath $zip) {
        Remove-Item -LiteralPath $zip -Force
    }
    Compress-Archive -Path (Join-Path $outputDir "*") -DestinationPath $zip -Force
    $zipInfo = Get-ValidatedZipInfo -Path $zip
    Assert-RuntimeConfig -Config $zipInfo.Config -ExpectedConfig $expectedConfig

    if (-not $AuthorizeDeployment) {
        Write-Host "PREPARATION PASS - private package: $zip"
        Write-Host "Package SHA256: $($zipInfo.Sha256)"
        Write-Host "No Amplify deployment job was created."
        if ($activeJobs.Count -gt 0) {
            $summary = ($activeJobs | ForEach-Object { "$($_.jobId):$($_.status)" }) -join ", "
            Write-Host "Existing active Amplify job(s) left untouched: $summary"
        }
        return
    }
}

if (-not $AuthorizeDeployment) {
    throw "Deployment requires -AuthorizeDeployment."
}
if (-not $resuming -and $activeJobs.Count -gt 0) {
    $summary = ($activeJobs | ForEach-Object { "$($_.jobId):$($_.status)" }) -join ", "
    throw "Amplify has active job(s) $summary. Resume a matching saved job or stop only the confirmed failed job before creating another."
}
$confirmed = Read-Host "Type DEPLOY-FRONTEND-EFT to authorize Amplify deployment"
if ($confirmed -ne "DEPLOY-FRONTEND-EFT") {
    throw "Deployment authorization was not confirmed."
}

if (-not $resuming) {
    $deploymentJson = AwsChecked "Amplify create-deployment" {
        aws amplify create-deployment --app-id $AmplifyAppId --branch-name $AmplifyBranch `
            --region $Region --output json
    }
    $deployment = $deploymentJson | ConvertFrom-Json
    if (-not $deployment.jobId -or -not $deployment.zipUploadUrl) {
        $createdId = if ($deployment.jobId) { [string]$deployment.jobId } else { "unknown" }
        throw "Amplify create-deployment returned incomplete data for job $createdId; no signed URL was displayed."
    }
    $jobId = [string]$deployment.jobId
    $uploadUrl = [string]$deployment.zipUploadUrl
    Save-DeploymentJournal -JobId $jobId -UploadUrl $uploadUrl -ZipPath $zip -ZipHash $zipInfo.Sha256
}

try {
    Upload-AmplifyZip -UploadUrl $uploadUrl -ZipPath $zip
} catch {
    throw "ZIP upload failed for Amplify job $jobId. The private ZIP and recovery record were retained; signed URL withheld."
}

AwsChecked "Amplify start-deployment" {
    aws amplify start-deployment --app-id $AmplifyAppId --branch-name $AmplifyBranch `
        --job-id $jobId --region $Region --output json
} | Out-Null

$jobStatus = ""
for ($attempt = 0; $attempt -lt 180; $attempt++) {
    $jobStatus = Get-AmplifyJobStatus -JobId $jobId
    if ($jobStatus -eq "SUCCEED") {
        break
    }
    if ($jobStatus -in @("FAILED", "CANCELLED")) {
        throw "Amplify job $jobId finished with status $jobStatus; private package retained."
    }
    Start-Sleep -Seconds 5
}
if ($jobStatus -ne "SUCCEED") {
    throw "Amplify job $jobId did not reach SUCCEED before timeout; private package retained."
}

$verification = Verify-PublishedFrontend -JobId $jobId -ZipPath $zip -ExpectedZipHash ""

Remove-Item -LiteralPath (Join-Path $privateRoot "job-$jobId.upload.dpapi") -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath (Join-Path $privateRoot "job-$jobId.json") -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
Write-Host "DEPLOYMENT PASS - Amplify job $jobId SUCCEED; SPA routes, runtime config, and all deployed asset hashes verified."
Write-Host "Evidence: $($verification.EvidencePath)"
