[CmdletBinding()]
param(
    [string]$BackendUrl = "http://127.0.0.1:8080",
    [string]$MetricsUrl = "http://127.0.0.1:28085",
    [string]$DatabaseProjectName = "pedidos360-eft-db",
    [string]$RabbitProjectName = "pedidos360-eft-rabbitmq",
    [string]$KafkaProjectName = "pedidos360-eft"
)

$ErrorActionPreference = "Stop"
$repositoryRoot = Split-Path -Parent $PSScriptRoot
$databaseComposeFile = Join-Path $repositoryRoot "backend\docker-compose.yml"
$databaseEnvFile = Join-Path $repositoryRoot "backend\.env"
$rabbitComposeFile = Join-Path $repositoryRoot "rabbitmq\docker-compose.yml"
$rabbitEnvFile = Join-Path $repositoryRoot "rabbitmq\.env"
$kafkaComposeFile = Join-Path $PSScriptRoot "docker-compose.yml"
$databaseCompose = @(
    "compose", "--env-file", $databaseEnvFile,
    "-p", $DatabaseProjectName, "-f", $databaseComposeFile
)
$rabbitCompose = @(
    "compose", "--env-file", $rabbitEnvFile, "--profile", "apps",
    "-p", $RabbitProjectName, "-f", $rabbitComposeFile
)
$kafkaCompose = @(
    "compose", "--profile", "apps",
    "-p", $KafkaProjectName, "-f", $kafkaComposeFile
)
$testRunId = [Guid]::NewGuid().ToString("N")
$requesterSubject = "eft-e2e-$testRunId"
$temporaryDirectory = Join-Path $env:TEMP "pedidos360-eft-e2e-$testRunId"
$startedProcesses = New-Object System.Collections.Generic.List[System.Diagnostics.Process]
$jwksServer = $null
$rsa = $null
$invalidSignatureRsa = $null
$triggerName = "eft_rollback_$testRunId"
$functionName = "eft_rollback_fn_$testRunId"
$triggerCreated = $false
$databaseConfig = @{}
$rabbitConfig = @{}
$managedEnvironmentVariables = @(
    "DB_URL", "DB_USERNAME", "DB_PASSWORD", "RABBITMQ_ADDRESSES",
    "RABBITMQ_USERNAME", "RABBITMQ_PASSWORD", "KAFKA_ENABLED",
    "KAFKA_BOOTSTRAP_SERVERS", "COGNITO_ISSUER", "COGNITO_CLIENT_ID"
)
$previousEnvironment = @{}
foreach ($name in $managedEnvironmentVariables) {
    $previousEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, "Process")
}

function Read-LocalEnvFile {
    param([string]$Path, [string[]]$RequiredKeys)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Missing ignored local credentials file: $Path. Copy its .env.example and set local values."
    }

    $values = @{}
    foreach ($line in Get-Content -LiteralPath $Path) {
        if ($line -match '^\s*([^#=\s]+)\s*=\s*(.*)\s*$') {
            $values[$matches[1]] = $matches[2]
        }
    }
    foreach ($key in $RequiredKeys) {
        if ([string]::IsNullOrWhiteSpace($values[$key]) -or
                $values[$key] -like "*REEMPLAZAR*" -or
                $values[$key] -like "*CAMBIAR_*") {
            throw "Set a local non-placeholder value for $key in the ignored environment file."
        }
    }
    return $values
}

function Test-TcpPort {
    param([int]$Port)

    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $task = $client.BeginConnect("127.0.0.1", $Port, $null, $null)
        if ($task.AsyncWaitHandle.WaitOne(500)) {
            try {
                $client.EndConnect($task)
                return $true
            }
            catch [System.Net.Sockets.SocketException] {
                return $false
            }
        }
        return $false
    }
    finally {
        $client.Dispose()
    }
}

function Assert-PortFree {
    param([int]$Port)
    if (Test-TcpPort $Port) {
        throw "Required local port $Port is already in use; no container or process was changed."
    }
    Write-Output "PORT_AVAILABLE $Port"
}

function Assert-PortReachable {
    param([int]$Port)
    if (-not (Test-TcpPort $Port)) {
        throw "Required EFT service is not reachable on local port $Port."
    }
}

function Get-AvailableMemoryGiB {
    $os = Get-CimInstance Win32_OperatingSystem
    return [double]($os.FreePhysicalMemory / 1MB)
}

function Invoke-Compose {
    param([string[]]$Prefix, [string[]]$Arguments)

    $allArguments = $Prefix + $Arguments
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $output = & docker @allArguments 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    if ($exitCode -ne 0) {
        throw "Compose command failed (exit $exitCode): $($Arguments -join ' ')`n$($output -join "`n")"
    }
    return ($output -join "`n").Trim()
}

function Get-ComposeContainer {
    param(
        [string[]]$Prefix,
        [string]$Service,
        [int]$ExpectedCount = 1
    )

    $text = Invoke-Compose $Prefix @("ps", "-q", $Service)
    $ids = @($text -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($ids.Count -ne $ExpectedCount) {
        throw "Expected $ExpectedCount Compose container(s) for service '$Service', found $($ids.Count)."
    }
    foreach ($id in $ids) {
        $state = & docker inspect $id --format "{{.State.Status}}" 2>&1
        if ($LASTEXITCODE -ne 0 -or ($state -join "").Trim() -ne "running") {
            throw "Compose service '$Service' is not running: $($state -join "`n")"
        }
    }
    return $ids[0]
}

function Invoke-Psql {
    param([string]$Sql)

    $output = Invoke-Compose $script:databaseCompose @(
        "exec", "-T", "postgres", "psql", "-q", "-t", "-A",
        "-U", $script:databaseConfig["POSTGRES_USER"],
        "-d", $script:databaseConfig["POSTGRES_DB"],
        "-v", "ON_ERROR_STOP=1", "-c", $Sql
    )
    return $output.Trim()
}

function Get-RabbitHeaders {
    $basic = [Convert]::ToBase64String(
        [Text.Encoding]::UTF8.GetBytes(
            "$($script:rabbitConfig['RABBITMQ_USER']):$($script:rabbitConfig['RABBITMQ_PASSWORD'])"
        )
    )
    return @{ Authorization = "Basic $basic" }
}

function Invoke-RabbitManagement {
    param([string]$Path)

    return Invoke-RestMethod `
        -Uri "http://127.0.0.1:25682$Path" `
        -Headers (Get-RabbitHeaders) `
        -TimeoutSec 10
}

function Get-RabbitServiceLogs {
    param([string]$Service)
    return Invoke-Compose $script:rabbitCompose @(
        "logs", "--since", "10m", "--no-color", $Service
    )
}

function Get-KafkaServiceLogs {
    param([string]$Service)
    return Invoke-Compose $script:kafkaCompose @(
        "logs", "--since", "10m", "--no-color", $Service
    )
}

function Get-Base64Url {
    param([byte[]]$Value)
    return [Convert]::ToBase64String($Value).TrimEnd("=").Replace("+", "-").Replace("/", "_")
}

function New-TestToken {
    param(
        [string]$Issuer,
        [string]$ClientId,
        [string]$Subject,
        [string[]]$Groups,
        [string]$Scopes,
        [long]$LifetimeSeconds = 900,
        [Security.Cryptography.RSACryptoServiceProvider]$SigningKey = $script:rsa
    )

    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $header = @{ alg = "RS256"; kid = "eft-local-test"; typ = "JWT" } |
        ConvertTo-Json -Compress
    $claims = @{
        iss = $Issuer
        sub = $Subject
        email = "$Subject@example.invalid"
        iat = $now
        exp = $now + $LifetimeSeconds
        aud = $ClientId
        client_id = $ClientId
        scope = $Scopes
        "cognito:groups" = $Groups
    } | ConvertTo-Json -Compress -Depth 5

    $unsigned = "$(Get-Base64Url ([Text.Encoding]::UTF8.GetBytes($header))).$(Get-Base64Url ([Text.Encoding]::UTF8.GetBytes($claims)))"
    $signature = $SigningKey.SignData(
        [Text.Encoding]::UTF8.GetBytes($unsigned),
        [Security.Cryptography.HashAlgorithmName]::SHA256,
        [Security.Cryptography.RSASignaturePadding]::Pkcs1
    )
    return "$unsigned.$(Get-Base64Url $signature)"
}

function Start-LocalJwksServer {
    param([int]$Port, [string]$Json)

    if (-not ("Pedidos360EftLocalJwksServer" -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Net;
using System.Text;
using System.Threading;

public sealed class Pedidos360EftLocalJwksServer : IDisposable
{
    private readonly HttpListener listener = new HttpListener();
    private readonly string jwksJson;
    private Thread worker;

    public Pedidos360EftLocalJwksServer(int port, string jwksJson)
    {
        this.jwksJson = jwksJson;
        listener.Prefixes.Add("http://127.0.0.1:" + port + "/");
    }

    public void Start()
    {
        listener.Start();
        worker = new Thread(Serve) { IsBackground = true };
        worker.Start();
    }

    private void Serve()
    {
        while (listener.IsListening)
        {
            HttpListenerContext context;
            try { context = listener.GetContext(); }
            catch (HttpListenerException) { break; }
            catch (ObjectDisposedException) { break; }

            if (context.Request.Url.AbsolutePath == "/eft-local/.well-known/jwks.json")
            {
                byte[] body = Encoding.UTF8.GetBytes(jwksJson);
                context.Response.StatusCode = 200;
                context.Response.ContentType = "application/json";
                context.Response.ContentLength64 = body.Length;
                context.Response.OutputStream.Write(body, 0, body.Length);
            }
            else
            {
                context.Response.StatusCode = 404;
            }
            context.Response.Close();
        }
    }

    public void Dispose()
    {
        if (listener.IsListening) listener.Stop();
        if (worker != null) worker.Join(TimeSpan.FromSeconds(2));
        listener.Close();
    }
}
'@
    }
    $server = [Pedidos360EftLocalJwksServer]::new($Port, $Json)
    $server.Start()
    return $server
}

function Start-BackendJar {
    param([string]$ModulePath, [int]$Port)

    $moduleDirectory = Join-Path $repositoryRoot $ModulePath
    $jar = Get-ChildItem (Join-Path $moduleDirectory "target") -Filter "*.jar" |
        Where-Object { $_.Name -notlike "*.original" } |
        Select-Object -First 1
    if ($null -eq $jar) {
        throw "Packaged backend JAR missing under $moduleDirectory; run mvn -B clean verify first."
    }
    if ([string]::IsNullOrWhiteSpace($env:JAVA_HOME)) {
        throw "JAVA_HOME is not set; backend test process was not started."
    }

    $stdout = Join-Path $temporaryDirectory "backend.out.log"
    $stderr = Join-Path $temporaryDirectory "backend.err.log"
    $java = Join-Path $env:JAVA_HOME "bin\java.exe"
    $process = Start-Process -FilePath $java `
        -ArgumentList @("-jar", $jar.FullName, "--server.port=$Port") `
        -WorkingDirectory $moduleDirectory `
        -RedirectStandardOutput $stdout `
        -RedirectStandardError $stderr `
        -PassThru -WindowStyle Hidden
    $startedProcesses.Add($process)
    return @{ Process = $process; Stdout = $stdout; Stderr = $stderr }
}

function Wait-ForHttp {
    param([string]$Uri, [int]$TimeoutSeconds = 90)

    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $lastError = $null
    while ([DateTime]::UtcNow -lt $deadline) {
        try {
            return Invoke-RestMethod -Uri $Uri -TimeoutSec 3
        }
        catch {
            $lastError = $_.Exception.Message
            Start-Sleep -Milliseconds 500
        }
    }
    throw "Readiness check timed out for $Uri. Last error: $lastError"
}

function Wait-ForLog {
    param([string]$Path, [string]$Text, [int]$TimeoutSeconds = 45)

    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        if ((Test-Path -LiteralPath $Path) -and
                (Get-Content -LiteralPath $Path -Raw).Contains($Text)) {
            return
        }
        Start-Sleep -Milliseconds 300
    }
    throw "Expected application log marker not found: $Text"
}

function Wait-ForComposeLog {
    param(
        [ValidateSet("rabbit", "kafka")]
        [string]$Stack,
        [string]$Service,
        [string]$Text,
        [int]$TimeoutSeconds = 60
    )

    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        $logs = if ($Stack -eq "rabbit") {
            Get-RabbitServiceLogs $Service
        }
        else {
            Get-KafkaServiceLogs $Service
        }
        if ($logs.Contains($Text)) {
            return
        }
        Start-Sleep -Seconds 1
    } while ([DateTime]::UtcNow -lt $deadline)
    throw "Timed out waiting for '$Stack/$Service' log marker '$Text'."
}

function Get-HttpStatus {
    param([scriptblock]$Request)

    try {
        $null = & $Request
        return 200
    }
    catch {
        if ($_.Exception.Response -and $_.Exception.Response.StatusCode) {
            return [int]$_.Exception.Response.StatusCode
        }
        throw
    }
}

function Assert-Equal {
    param($Actual, $Expected, [string]$Message)
    if ($Actual -ne $Expected) {
        throw "$Message (expected '$Expected', got '$Actual')"
    }
}

function Get-KafkaRecords {
    param([string]$Topic)

    $arguments = $script:kafkaCompose + @(
        "exec", "-T", "kafka1", "kafka-console-consumer",
        "--bootstrap-server", "kafka1:29092",
        "--topic", $Topic,
        "--from-beginning",
        "--timeout-ms", "4000",
        "--max-messages", "10000",
        "--property", "print.key=true",
        "--property", "key.separator=|"
    )
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $output = & docker @arguments 2>&1
        $consumerExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }

    $records = @()
    foreach ($line in $output) {
        $text = $line.ToString()
        $separator = $text.IndexOf("|")
        if ($separator -lt 1) {
            continue
        }
        try {
            $value = $text.Substring($separator + 1) | ConvertFrom-Json
            $records += [PSCustomObject]@{
                Key = $text.Substring(0, $separator)
                Value = $value
            }
        }
        catch {
            continue
        }
    }
    if ($consumerExitCode -ne 0 -and $records.Count -eq 0) {
        throw "Kafka read failed for '$Topic' (exit $consumerExitCode): $($output -join "`n")"
    }
    return $records
}

function Assert-HttpError {
    param(
        [int]$ExpectedStatus,
        [string]$Description,
        [scriptblock]$Request
    )
    $status = Get-HttpStatus $Request
    Assert-Equal $status $ExpectedStatus $Description
}

try {
    New-Item -ItemType Directory -Path $temporaryDirectory | Out-Null
    $memoryGiB = Get-AvailableMemoryGiB
    Write-Output ("HOST_MEMORY_FREE_GIB {0:N2}" -f $memoryGiB)
    if ($memoryGiB -lt 1.25) {
        throw "At least 1.25 GiB free memory is required for the local backend process."
    }

    $databaseConfig = Read-LocalEnvFile `
        -Path $databaseEnvFile `
        -RequiredKeys @("POSTGRES_DB", "POSTGRES_USER", "POSTGRES_PASSWORD")
    $rabbitConfig = Read-LocalEnvFile `
        -Path $rabbitEnvFile `
        -RequiredKeys @("RABBITMQ_USER", "RABBITMQ_PASSWORD", "RABBITMQ_ERLANG_COOKIE")
    foreach ($path in @($databaseEnvFile, $rabbitEnvFile)) {
        $ignored = & git -C $repositoryRoot check-ignore -q $path
        if ($LASTEXITCODE -ne 0) {
            throw "Local credentials file is not ignored by Git: $path"
        }
    }

    $existingDatabaseContainers = Invoke-Compose $databaseCompose @("ps", "-q", "postgres")
    $existingDatabaseIds = @(
        $existingDatabaseContainers -split '\r?\n' |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    )
    if ($existingDatabaseIds.Count -gt 1) {
        throw "Expected at most one PostgreSQL container for project '$DatabaseProjectName'."
    }
    if ($existingDatabaseIds.Count -eq 1) {
        $databaseState = & docker inspect $existingDatabaseIds[0] --format "{{.State.Status}}" 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "Could not inspect the existing EFT PostgreSQL container."
        }
        if (($databaseState -join "").Trim() -eq "running") {
            Assert-PortReachable 15432
        }
        else {
            Assert-PortFree 15432
        }
    }
    else {
        Assert-PortFree 15432
    }
    Assert-PortFree 8080
    foreach ($port in @(19092, 19093, 19094, 25672, 25673, 25674, 25682)) {
        Assert-PortReachable $port
    }
    Assert-PortReachable 28085

    Invoke-Compose $databaseCompose @("up", "-d", "postgres") | Out-Null
    $databaseContainerId = Get-ComposeContainer $databaseCompose "postgres"
    $deadline = [DateTime]::UtcNow.AddSeconds(90)
    do {
        $health = & docker inspect $databaseContainerId --format "{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}" 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "Could not inspect the EFT PostgreSQL health state."
        }
        if (($health -join "").Trim() -eq "healthy") {
            break
        }
        Start-Sleep -Seconds 2
    } while ([DateTime]::UtcNow -lt $deadline)
    if (($health -join "").Trim() -ne "healthy") {
        throw "EFT PostgreSQL did not become healthy within 90 seconds."
    }
    Assert-PortReachable 15432
    $null = Invoke-Psql "SELECT 1"
    Write-Output "EFT_POSTGRES_READY"

    foreach ($service in @("rabbitmq-1", "rabbitmq-2", "rabbitmq-3", "notificaciones-service", "documentos-service", "auditoria-service")) {
        $null = Get-ComposeContainer $rabbitCompose $service
    }
    foreach ($service in @("kafka1", "kafka2", "kafka3", "analytics-service", "metrics-service")) {
        $null = Get-ComposeContainer $kafkaCompose $service
    }
    $queuesToCheck = @(
        "pedidos360.notificaciones.queue",
        "pedidos360.documentos.queue",
        "pedidos360.auditoria.queue"
    )
    foreach ($queueName in $queuesToCheck) {
        $queue = Invoke-RabbitManagement "/api/queues/%2F/$queueName"
        Assert-Equal $queue.consumers 1 "A single EFT consumer must own queue '$queueName'"
        if ($queue.messages_ready -ne 0 -or $queue.messages_unacknowledged -ne 0) {
            throw "Queue '$queueName' must be empty before the correlated flow; no messages were consumed or deleted."
        }
    }
    Write-Output "EFT_CONSUMERS_READY singleConsumerPerRabbitQueue kafkaComposeAppsActive"

    $tcpListener = [System.Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $tcpListener.Start()
    $jwksPort = ([Net.IPEndPoint]$tcpListener.LocalEndpoint).Port
    $tcpListener.Stop()

    $issuer = "http://127.0.0.1:$jwksPort/eft-local"
    $clientId = "pedidos360-eft-local-test"
    $rsa = [Security.Cryptography.RSACryptoServiceProvider]::new(2048)
    $publicKey = $rsa.ExportParameters($false)
    $jwks = @{
        keys = @(@{
            kty = "RSA"
            use = "sig"
            alg = "RS256"
            kid = "eft-local-test"
            n = Get-Base64Url $publicKey.Modulus
            e = Get-Base64Url $publicKey.Exponent
        })
    } | ConvertTo-Json -Compress -Depth 5
    $jwksServer = Start-LocalJwksServer -Port $jwksPort -Json $jwks

    $env:DB_URL = "jdbc:postgresql://localhost:15432/$($databaseConfig['POSTGRES_DB'])"
    $env:DB_USERNAME = $databaseConfig["POSTGRES_USER"]
    $env:DB_PASSWORD = $databaseConfig["POSTGRES_PASSWORD"]
    $env:RABBITMQ_ADDRESSES = "localhost:25672,localhost:25673,localhost:25674"
    $env:RABBITMQ_USERNAME = $rabbitConfig["RABBITMQ_USER"]
    $env:RABBITMQ_PASSWORD = $rabbitConfig["RABBITMQ_PASSWORD"]
    $env:KAFKA_ENABLED = "true"
    $env:KAFKA_BOOTSTRAP_SERVERS = "localhost:19092,localhost:19093,localhost:19094"
    $env:COGNITO_ISSUER = $issuer
    $env:COGNITO_CLIENT_ID = $clientId

    $jwksResponse = Wait-ForHttp "$issuer/.well-known/jwks.json" 15
    Assert-Equal $jwksResponse.keys[0].kid "eft-local-test" "EFT local JWT issuer JWKS key id"

    $backendApp = Start-BackendJar -ModulePath "backend" -Port 8080
    $null = Wait-ForHttp "$BackendUrl/actuator/health" 120
    Write-Output "BACKEND_READY"

    $requesterToken = New-TestToken -Issuer $issuer -ClientId $clientId `
        -Subject $requesterSubject -Groups @("solicitantes") `
        -Scopes "solicitudes/read solicitudes/write"
    $approverToken = New-TestToken -Issuer $issuer -ClientId $clientId `
        -Subject "eft-approver-$testRunId" -Groups @("aprobadores") `
        -Scopes "solicitudes/read solicitudes/approve"
    $otherOwnerToken = New-TestToken -Issuer $issuer -ClientId $clientId `
        -Subject "eft-other-$testRunId" -Groups @("solicitantes") `
        -Scopes "solicitudes/read solicitudes/write"
    $requesterHeaders = @{ Authorization = "Bearer $requesterToken" }
    $approverHeaders = @{ Authorization = "Bearer $approverToken" }
    $otherOwnerHeaders = @{ Authorization = "Bearer $otherOwnerToken" }

    Assert-HttpError 401 "Missing bearer token must be rejected" {
        Invoke-WebRequest -Method Get -Uri "$BackendUrl/solicitudes/pendientes" -UseBasicParsing
    }
    Assert-HttpError 401 "Malformed bearer token must be rejected" {
        Invoke-WebRequest -Method Get -Uri "$BackendUrl/solicitudes/mias" `
            -Headers @{ Authorization = "Bearer not-a-jwt" } -UseBasicParsing
    }
    $expiredToken = New-TestToken -Issuer $issuer -ClientId $clientId `
        -Subject "eft-expired-$testRunId" -Groups @("solicitantes") `
        -Scopes "solicitudes/read solicitudes/write" -LifetimeSeconds -60
    Assert-HttpError 401 "Expired signed JWT must be rejected" {
        Invoke-WebRequest -Method Get -Uri "$BackendUrl/solicitudes/mias" `
            -Headers @{ Authorization = "Bearer $expiredToken" } -UseBasicParsing
    }
    $wrongAudienceToken = New-TestToken -Issuer $issuer -ClientId "wrong-eft-client" `
        -Subject "eft-wrong-audience-$testRunId" -Groups @("solicitantes") `
        -Scopes "solicitudes/read solicitudes/write"
    Assert-HttpError 401 "JWT with incorrect audience must be rejected" {
        Invoke-WebRequest -Method Get -Uri "$BackendUrl/solicitudes/mias" `
            -Headers @{ Authorization = "Bearer $wrongAudienceToken" } -UseBasicParsing
    }
    $invalidSignatureRsa = [Security.Cryptography.RSACryptoServiceProvider]::new(2048)
    $invalidSignatureToken = New-TestToken -Issuer $issuer -ClientId $clientId `
        -Subject "eft-invalid-signature-$testRunId" -Groups @("solicitantes") `
        -Scopes "solicitudes/read solicitudes/write" -SigningKey $invalidSignatureRsa
    Assert-HttpError 401 "JWT with invalid signature must be rejected" {
        Invoke-WebRequest -Method Get -Uri "$BackendUrl/solicitudes/mias" `
            -Headers @{ Authorization = "Bearer $invalidSignatureToken" } -UseBasicParsing
    }
    Assert-HttpError 403 "Requester role cannot read approver queue" {
        Invoke-WebRequest -Method Get -Uri "$BackendUrl/solicitudes/pendientes" `
            -Headers $requesterHeaders -UseBasicParsing
    }
    Write-Output "JWT_VALIDATION_PASS validSignedTokenAccepted invalidMissingExpiredAudienceSignatureRejected"

    $today = [DateTime]::UtcNow.Date
    $dateStart = $today.ToString("yyyy-MM-dd")
    $dateEnd = $today.AddDays(1).ToString("yyyy-MM-dd")
    $flow = @(
        @{ label = "APPROVAL"; decision = "APROBADA"; type = "EFT_E2E_APPROVAL"; comment = "EFT approval test" },
        @{ label = "REJECTION"; decision = "RECHAZADA"; type = "EFT_E2E_REJECTION"; comment = "EFT rejection test" }
    )
    $requests = New-Object System.Collections.Generic.List[object]

    foreach ($case in $flow) {
        $body = @{
            tipo = $case.type
            fechaInicio = $dateStart
            fechaFin = $dateEnd
            motivo = "EFT integration flow $testRunId"
        } | ConvertTo-Json
        $created = Invoke-RestMethod -Method Post -Uri "$BackendUrl/solicitudes" `
            -Headers $requesterHeaders -ContentType "application/json" -Body $body
        Assert-Equal $created.estado "PENDIENTE" "$($case.label) request begins pending"

        Assert-HttpError 403 "Requester cannot decide requests" {
            Invoke-WebRequest -Method Patch -Uri "$BackendUrl/solicitudes/$($created.id)/decision" `
                -Headers $requesterHeaders -ContentType "application/json" `
                -Body (@{ decision = $case.decision; comentario = "forbidden" } | ConvertTo-Json) `
                -UseBasicParsing
        }
        Assert-HttpError 403 "Non-owner cannot read a request" {
            Invoke-WebRequest -Method Get -Uri "$BackendUrl/solicitudes/$($created.id)" `
                -Headers $otherOwnerHeaders -UseBasicParsing
        }

        $decisionBody = @{
            decision = $case.decision
            comentario = $case.comment
        } | ConvertTo-Json
        $decided = Invoke-RestMethod -Method Patch `
            -Uri "$BackendUrl/solicitudes/$($created.id)/decision" `
            -Headers $approverHeaders -ContentType "application/json" -Body $decisionBody
        Assert-Equal $decided.estado $case.decision "$($case.label) decision"
        $readBack = Invoke-RestMethod -Uri "$BackendUrl/solicitudes/$($created.id)" `
            -Headers $approverHeaders
        Assert-Equal $readBack.estado $case.decision "$($case.label) HTTP read-back"

        $row = Invoke-Psql "SELECT estado || '|' || creado_por || '|' || tipo FROM solicitudes WHERE id = $($created.id)"
        Assert-Equal $row "$($case.decision)|$requesterSubject|$($case.type)" `
            "$($case.label) PostgreSQL persistence"
        $requests.Add([PSCustomObject]@{
            Label = $case.label
            Id = [long]$created.id
            FinalStatus = $case.decision
            Type = $case.type
        })
    }

    $crudBody = @{
        tipo = "EFT_E2E_CRUD"
        fechaInicio = $dateStart
        fechaFin = $dateEnd
        motivo = "CRUD integration $testRunId"
    } | ConvertTo-Json
    $crudCreated = Invoke-RestMethod -Method Post -Uri "$BackendUrl/solicitudes" `
        -Headers $requesterHeaders -ContentType "application/json" -Body $crudBody
    $crudUpdate = @{
        tipo = "EFT_E2E_CRUD_UPDATED"
        fechaInicio = $dateStart
        fechaFin = $dateEnd
        motivo = "CRUD updated $testRunId"
    } | ConvertTo-Json
    $crudUpdated = Invoke-RestMethod -Method Put `
        -Uri "$BackendUrl/solicitudes/$($crudCreated.id)" `
        -Headers $requesterHeaders -ContentType "application/json" -Body $crudUpdate
    Assert-Equal $crudUpdated.tipo "EFT_E2E_CRUD_UPDATED" "Owner update"
    $crudRead = Invoke-RestMethod -Uri "$BackendUrl/solicitudes/$($crudCreated.id)" `
        -Headers $requesterHeaders
    Assert-Equal $crudRead.tipo "EFT_E2E_CRUD_UPDATED" "CRUD updated read-back"
    $null = Invoke-WebRequest -Method Delete `
        -Uri "$BackendUrl/solicitudes/$($crudCreated.id)" `
        -Headers $requesterHeaders -UseBasicParsing
    Assert-Equal (Invoke-Psql "SELECT count(*) FROM solicitudes WHERE id = $($crudCreated.id)") `
        "0" "Owner delete persisted"
    Write-Output "SOLICITUD_CRUD_PASS create read update delete ownerAuthorization"

    $rabbitEvents = @()
    foreach ($request in $requests) {
        $expectedState = "PENDIENTE"
        if ($request.FinalStatus -eq "APROBADA") {
            $expectedAction = "SOLICITUD_APROBADA"
            $decisionRoute = "solicitud.aprobada"
        }
        else {
            $expectedAction = "SOLICITUD_RECHAZADA"
            $decisionRoute = "solicitud.rechazada"
        }
        $expectedRabbitEvents = @(
            @{ Status = "PENDIENTE"; Route = "solicitud.creada"; Action = "SOLICITUD_CREADA" },
            @{ Status = $request.FinalStatus; Route = $decisionRoute; Action = $expectedAction }
        )
        foreach ($expected in $expectedRabbitEvents) {
            $marker = "solicitudId=$($request.Id)"
            $rabbitDeadline = [DateTime]::UtcNow.AddSeconds(30)
            $backendLogText = ""
            do {
                $backendLogText = Get-Content $backendApp.Stdout -Raw
                $line = ($backendLogText -split '\r?\n' |
                    Where-Object {
                        $_.Contains("Evento RabbitMQ enviado post-commit:") -and
                        $_.Contains($marker) -and
                        $_.Contains("routingKey=$($expected.Route)")
                    } | Select-Object -Last 1)
                if ($line) {
                    break
                }
                Start-Sleep -Milliseconds 300
            } while ([DateTime]::UtcNow -lt $rabbitDeadline)
            if (-not $line -or $line -notmatch 'eventId=([0-9a-fA-F-]{36})') {
                throw "Backend did not report post-commit Rabbit send for request $($request.Id), route $($expected.Route)."
            }
            $eventId = $matches[1]
            $rabbitEvents += [PSCustomObject]@{
                SolicitudId = $request.Id
                EventId = $eventId
                State = $expected.Status
                Action = $expected.Action
            }

            Wait-ForComposeLog -Stack rabbit -Service "notificaciones-service" `
                -Text "Notificacion procesada: eventId=$eventId, solicitudId=$($request.Id)"
            Wait-ForComposeLog -Stack rabbit -Service "auditoria-service" `
                -Text "AUDIT_EVENT eventId=$eventId solicitudId=$($request.Id) action=$($expected.Action)"
            if ($expected.Status -eq "APROBADA") {
                Wait-ForComposeLog -Stack rabbit -Service "documentos-service" `
                    -Text "Documento generado: eventId=$eventId, solicitudId=$($request.Id)"
            }
        }
    }
    Write-Output "RABBITMQ_POST_COMMIT_PASS notifications=4 documents=1 audit=4"

    $baselineMetrics = Invoke-RestMethod -Uri "$MetricsUrl/api/metrics" -TimeoutSec 10
    $sourceRecords = Get-KafkaRecords -Topic "pedidos360.solicitudes.events"
    $analyticsRecords = Get-KafkaRecords -Topic "pedidos360.solicitudes.analytics"
    foreach ($request in $requests) {
        $source = @($sourceRecords | Where-Object { $_.Key -eq "$($request.Id)" })
        Assert-Equal $source.Count 2 "Source Kafka events for solicitudId=$($request.Id)"
        $createdEvent = $source | Where-Object { $_.Value.status -eq "PENDIENTE" } | Select-Object -First 1
        $decisionEvent = $source |
            Where-Object { $_.Value.status -eq $request.FinalStatus } |
            Select-Object -First 1
        if ($null -eq $createdEvent -or $null -eq $decisionEvent) {
            throw "Kafka event states do not match request $($request.Id)."
        }
        foreach ($sourceEvent in @($createdEvent, $decisionEvent)) {
            if ([string]::IsNullOrWhiteSpace($sourceEvent.Value.eventId) -or
                    "$($sourceEvent.Value.solicitudId)" -ne $sourceEvent.Key) {
                throw "Kafka event id/key validation failed for request $($request.Id)."
            }
            Wait-ForComposeLog -Stack kafka -Service "analytics-service" `
                -Text "eventId=$($sourceEvent.Value.eventId)" -TimeoutSeconds 60
        }

        $expectedSourceIds = @(
            $createdEvent.Value.eventId,
            $decisionEvent.Value.eventId
        )
        $derived = @($analyticsRecords | Where-Object {
            "$($_.Value.solicitudId)" -eq "$($request.Id)" -and
            $expectedSourceIds -contains $_.Value.sourceEventId
        })
        if ($derived.Count -ne 2) {
            throw "Analytics topic does not contain both derived events for solicitudId=$($request.Id)."
        }

        $deadline = [DateTime]::UtcNow.AddSeconds(90)
        do {
            $requestMetrics = Invoke-RestMethod `
                -Uri "$MetricsUrl/api/metrics/requests/$($request.Id)" `
                -TimeoutSec 10
            if ($requestMetrics.Count -ge 2) {
                break
            }
            Start-Sleep -Seconds 1
        } while ([DateTime]::UtcNow -lt $deadline)
        Assert-Equal $requestMetrics.Count 2 "Persisted metrics for solicitudId=$($request.Id)"
        foreach ($metric in $requestMetrics) {
            if ($expectedSourceIds -notcontains $metric.sourceEventId) {
                throw "Metrics event does not correlate to source Kafka events for solicitudId=$($request.Id)."
            }
            Wait-ForComposeLog -Stack kafka -Service "metrics-service" `
                -Text "solicitudId=$($request.Id)" -TimeoutSeconds 60
        }
    }
    Write-Output "KAFKA_ANALYTICS_METRICS_PASS sourceEvents=4 analyticsEvents=4 persistedMetrics=4"

    $rollbackSql = @"
CREATE FUNCTION $functionName() RETURNS trigger LANGUAGE plpgsql AS `$`$
BEGIN
    IF NEW.tipo = 'EFT_ROLLBACK_TEST' THEN
        RAISE EXCEPTION 'intentional EFT rollback test';
    END IF;
    RETURN NEW;
END
`$`$;
CREATE CONSTRAINT TRIGGER $triggerName
AFTER INSERT OR UPDATE ON solicitudes
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION $functionName();
"@
    Invoke-Psql $rollbackSql | Out-Null
    $triggerCreated = $true
    $sequence = (Invoke-Psql "SELECT pg_get_serial_sequence('solicitudes', 'id')").Trim('"')
    $sequenceName = $sequence -replace '^public\.', ''
    $rollbackBody = @{
        tipo = "EFT_ROLLBACK_TEST"
        fechaInicio = $dateStart
        fechaFin = $dateEnd
        motivo = "EFT rollback $testRunId"
    } | ConvertTo-Json
    Assert-HttpError 500 "Deferred PostgreSQL constraint must roll back the request" {
        Invoke-WebRequest -Method Post -Uri "$BackendUrl/solicitudes" `
            -Headers $requesterHeaders -ContentType "application/json" `
            -Body $rollbackBody -UseBasicParsing
    }
    $rollbackId = [long](Invoke-Psql "SELECT last_value FROM $sequenceName")
    Assert-Equal (Invoke-Psql "SELECT count(*) FROM solicitudes WHERE id = $rollbackId") `
        "0" "Rolled-back PostgreSQL request must not persist"
    Start-Sleep -Seconds 3
    $sourceAfterRollback = Get-KafkaRecords -Topic "pedidos360.solicitudes.events"
    if (@($sourceAfterRollback | Where-Object { $_.Key -eq "$rollbackId" }).Count -ne 0) {
        throw "Kafka contains an event for rolled-back solicitudId=$rollbackId."
    }
    foreach ($service in @("notificaciones-service", "documentos-service", "auditoria-service")) {
        if ((Get-RabbitServiceLogs $service).Contains("solicitudId=$rollbackId")) {
            throw "RabbitMQ consumer '$service' received rolled-back solicitudId=$rollbackId."
        }
    }
    foreach ($queueName in $queuesToCheck) {
        $queue = Invoke-RabbitManagement "/api/queues/%2F/$queueName"
        if ($queue.messages_ready -ne 0 -or $queue.messages_unacknowledged -ne 0) {
            throw "RabbitMQ queue '$queueName' contains an unconsumed message after rollback."
        }
    }
    Write-Output "ROLLBACK_PASS solicitudId=$rollbackId postgresRow=false kafkaPublished=false rabbitPublished=false"

    foreach ($request in $requests) {
        Write-Output "BUSINESS_FLOW label=$($request.Label) solicitudId=$($request.Id) finalStatus=$($request.FinalStatus) postgres=PASS rabbitNotifications=PASS rabbitAudit=PASS kafkaEvents=2 analyticsEvents=2 persistedMetrics=2"
    }
    Write-Output "AUTH localSignedJwt=RS256 valid=PASS missing=401 invalid=401 expired=401 wrongAudience=401 invalidSignature=401 rolesAndOwner=PASS"
}
catch {
    if (Test-Path -LiteralPath $temporaryDirectory) {
        foreach ($logPath in (Get-ChildItem $temporaryDirectory -Filter "*.log" -ErrorAction SilentlyContinue)) {
            Write-Output "===== $($logPath.Name) (last 80 lines) ====="
            Get-Content $logPath.FullName -Tail 80
        }
    }
    throw
}
finally {
    if ($triggerCreated) {
        try {
            Invoke-Psql "DROP TRIGGER IF EXISTS $triggerName ON solicitudes; DROP FUNCTION IF EXISTS $functionName();" | Out-Null
        }
        catch {
            Write-Warning "Could not remove the exact temporary rollback trigger/function created by this run."
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($requesterSubject) -and
            $databaseConfig.ContainsKey("POSTGRES_DB") -and
            (Test-Path -LiteralPath $databaseEnvFile)) {
        try {
            Invoke-Psql "DELETE FROM solicitudes WHERE creado_por = '$requesterSubject';" | Out-Null
        }
        catch {
            Write-Warning "Could not remove this run's own PostgreSQL solicitudes."
        }
    }

    try {
        foreach ($process in $startedProcesses) {
            $process.Refresh()
            if (-not $process.HasExited) {
                Stop-Process -Id $process.Id
                $process.WaitForExit(10000) | Out-Null
                $process.Refresh()
                if (-not $process.HasExited) {
                    throw "EFT E2E backend process $($process.Id) did not stop."
                }
            }
        }
    }
    finally {
        if ($null -ne $jwksServer) {
            $jwksServer.Dispose()
        }
        if ($null -ne $rsa) {
            $rsa.Dispose()
        }
        if ($null -ne $invalidSignatureRsa) {
            $invalidSignatureRsa.Dispose()
        }
        foreach ($name in $managedEnvironmentVariables) {
            [Environment]::SetEnvironmentVariable($name, $previousEnvironment[$name], "Process")
        }
        if (Test-Path -LiteralPath $temporaryDirectory) {
            Remove-Item -LiteralPath $temporaryDirectory -Recurse -Force
        }
    }
}
