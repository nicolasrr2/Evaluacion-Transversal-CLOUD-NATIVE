[CmdletBinding()]
param(
    [string]$BackendUrl = "http://127.0.0.1:8080",
    [string]$MetricsUrl = "http://127.0.0.1:28085",
    [string]$ProjectName = "pedidos360-eft"
)

$ErrorActionPreference = "Stop"
$repositoryRoot = Split-Path -Parent $PSScriptRoot
$composeFile = Join-Path $PSScriptRoot "docker-compose.yml"
$composePrefix = @("compose", "-p", $ProjectName, "-f", $composeFile)
$testRunId = [Guid]::NewGuid().ToString("N")
$temporaryDirectory = Join-Path $env:TEMP "pedidos360-ev3-e2e-$testRunId"
$startedProcesses = New-Object System.Collections.Generic.List[System.Diagnostics.Process]
$jwksServer = $null
$rsa = $null
$triggerName = "ev3_rollback_$testRunId"
$functionName = "ev3_rollback_fn_$testRunId"
$triggerCreated = $false
$managedEnvironmentVariables = @(
    "DB_URL", "DB_USERNAME", "DB_PASSWORD", "RABBITMQ_ADDRESSES",
    "RABBITMQ_USERNAME", "RABBITMQ_PASSWORD", "KAFKA_ENABLED",
    "KAFKA_BOOTSTRAP_SERVERS", "COGNITO_ISSUER", "COGNITO_CLIENT_ID"
)
$previousEnvironment = @{}
foreach ($name in $managedEnvironmentVariables) {
    $previousEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, "Process")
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
        [string]$Scopes
    )

    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $header = @{ alg = "RS256"; kid = "ev3-local-test"; typ = "JWT" } |
        ConvertTo-Json -Compress
    $claims = @{
        iss = $Issuer
        sub = $Subject
        email = "$Subject@example.invalid"
        iat = $now
        exp = $now + 900
        aud = $ClientId
        client_id = $ClientId
        scope = $Scopes
        "cognito:groups" = $Groups
    } | ConvertTo-Json -Compress -Depth 5

    $unsigned = "$(Get-Base64Url ([Text.Encoding]::UTF8.GetBytes($header))).$(Get-Base64Url ([Text.Encoding]::UTF8.GetBytes($claims)))"
    $signature = $rsa.SignData(
        [Text.Encoding]::UTF8.GetBytes($unsigned),
        [Security.Cryptography.HashAlgorithmName]::SHA256,
        [Security.Cryptography.RSASignaturePadding]::Pkcs1
    )

    return "$unsigned.$(Get-Base64Url $signature)"
}

function Invoke-Psql {
    param([string]$Sql)

    $output = & docker exec pedidos360-postgres psql -q -t -A -U pedidos360 -d pedidos360 -v ON_ERROR_STOP=1 -c $Sql 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "PostgreSQL command failed: $($output -join "`n")"
    }

    return ($output -join "`n").Trim()
}

function Wait-ForHttp {
    param(
        [string]$Uri,
        [int]$TimeoutSeconds = 90,
        [hashtable]$Headers = @{}
    )

    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $lastError = $null
    while ([DateTime]::UtcNow -lt $deadline) {
        try {
            $response = Invoke-RestMethod -Uri $Uri -Headers $Headers -TimeoutSec 3
            return $response
        }
        catch {
            $lastError = $_.Exception.Message
            Start-Sleep -Milliseconds 500
        }
    }

    throw "Readiness check timed out for $Uri. Last error: $lastError"
}

function Start-ApplicationJar {
    param(
        [string]$ModulePath,
        [int]$Port,
        [string]$LogName
    )

    $moduleDirectory = Join-Path $repositoryRoot $ModulePath
    $jar = Get-ChildItem (Join-Path $moduleDirectory "target") -Filter "*.jar" |
        Where-Object { $_.Name -notlike "original-*" } |
        Select-Object -First 1
    if ($null -eq $jar) {
        throw "No packaged application JAR found under $moduleDirectory. Run mvn clean verify first."
    }

    $stdout = Join-Path $temporaryDirectory "$LogName.out.log"
    $stderr = Join-Path $temporaryDirectory "$LogName.err.log"
    $process = Start-Process -FilePath (Join-Path $env:JAVA_HOME "bin\java.exe") `
        -ArgumentList @("-jar", $jar.FullName, "--server.port=$Port") `
        -WorkingDirectory $moduleDirectory `
        -RedirectStandardOutput $stdout `
        -RedirectStandardError $stderr `
        -PassThru -WindowStyle Hidden
    $startedProcesses.Add($process)
    return @{ Process = $process; Stdout = $stdout; Stderr = $stderr; Port = $Port }
}

function Get-KafkaRecords {
    param([string]$Topic)

    $previousErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $composeArguments = $script:composePrefix + @(
            "exec", "-T", "kafka1", "kafka-console-consumer",
            "--bootstrap-server", "kafka1:29092",
            "--topic", $Topic,
            "--from-beginning",
            "--timeout-ms", "3000",
            "--max-messages", "10000",
            "--property", "print.key=true",
            "--property", "key.separator=|"
        )
        $output = & docker @composeArguments 2>&1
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

        $key = $text.Substring(0, $separator)
        $json = $text.Substring($separator + 1)
        try {
            $value = $json | ConvertFrom-Json
            $records += [PSCustomObject]@{ Key = $key; Value = $value }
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

function Wait-ForLog {
    param(
        [string]$Path,
        [string]$Text,
        [int]$TimeoutSeconds = 30
    )

    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        if ((Test-Path $Path) -and (Get-Content $Path -Raw).Contains($Text)) {
            return
        }

        Start-Sleep -Milliseconds 250
    }

    throw "Expected log entry not found: $Text"
}

function Assert-Equal {
    param($Actual, $Expected, [string]$Message)

    if ($Actual -ne $Expected) {
        throw "$Message (expected '$Expected', got '$Actual')"
    }
}

try {
    New-Item -ItemType Directory -Path $temporaryDirectory | Out-Null

    foreach ($service in @("kafka1", "kafka2", "kafka3")) {
        $containerId = (& docker @composePrefix ps -q $service 2>$null | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($containerId)) {
            throw "Required Kafka service '$service' is not running in Compose project '$ProjectName'."
        }
        $state = & docker inspect $containerId --format "{{.State.Status}}" 2>$null
        if ($LASTEXITCODE -ne 0 -or $state -ne "running") {
            throw "Required Kafka service '$service' is not running in Compose project '$ProjectName'."
        }
    }

    foreach ($container in @(
        "pedidos360-rabbitmq-1",
        "pedidos360-rabbitmq-2",
        "pedidos360-rabbitmq-3"
    )) {
        $state = & docker inspect $container --format "{{.State.Status}}" 2>$null
        if ($LASTEXITCODE -ne 0 -or $state -ne "running") {
            throw "Required container '$container' is not running. Start the existing stack without removing volumes."
        }
    }

    $databaseState = & docker inspect pedidos360-postgres --format "{{.State.Status}}" 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "The existing pedidos360-postgres container is missing; start the repository's PostgreSQL service first."
    }
    if ($databaseState -ne "running") {
        & docker start pedidos360-postgres | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Could not start the existing pedidos360-postgres container."
        }
    }

    $rabbit = (& docker inspect pedidos360-rabbitmq-1 | ConvertFrom-Json)[0]
    $rabbitEnvironment = $rabbit.Config.Env
    $rabbitUser = ($rabbitEnvironment | Where-Object { $_ -like "RABBITMQ_DEFAULT_USER=*" } | Select-Object -First 1) -replace "^RABBITMQ_DEFAULT_USER=", ""
    $rabbitPassword = ($rabbitEnvironment | Where-Object { $_ -like "RABBITMQ_DEFAULT_PASS=*" } | Select-Object -First 1) -replace "^RABBITMQ_DEFAULT_PASS=", ""
    if ([string]::IsNullOrWhiteSpace($rabbitUser) -or [string]::IsNullOrEmpty($rabbitPassword)) {
        throw "The running RabbitMQ container does not expose its configured local credentials."
    }

    $rabbitBasic = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("$rabbitUser`:$rabbitPassword"))
    $rabbitHeaders = @{ Authorization = "Basic $rabbitBasic" }
    $null = Wait-ForHttp -Uri "http://localhost:15672/api/overview" -Headers $rabbitHeaders
    $null = Invoke-Psql "SELECT 1"

    foreach ($port in @(8080, 8082, 8083)) {
        $probe = New-Object System.Net.Sockets.TcpClient
        try {
            $probe.Connect("127.0.0.1", $port)
            throw "Port $port is already in use; stop only the matching local Pedidos360 app before running this test."
        }
        catch [System.Net.Sockets.SocketException] {
        }
        finally {
            $probe.Dispose()
        }
    }

    $tcpListener = [System.Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $tcpListener.Start()
    $jwksPort = ([Net.IPEndPoint]$tcpListener.LocalEndpoint).Port
    $tcpListener.Stop()

    $issuer = "http://127.0.0.1:$jwksPort/ev3-local"
    $clientId = "pedidos360-local-e2e"
    $rsa = [Security.Cryptography.RSACryptoServiceProvider]::new(2048)
    $publicKey = $rsa.ExportParameters($false)
    $jwks = @{
        keys = @(@{
            kty = "RSA"
            use = "sig"
            alg = "RS256"
            kid = "ev3-local-test"
            n = Get-Base64Url $publicKey.Modulus
            e = Get-Base64Url $publicKey.Exponent
        })
    } | ConvertTo-Json -Compress -Depth 5

    Add-Type -TypeDefinition @'
using System;
using System.Net;
using System.Text;
using System.Threading;

public sealed class Pedidos360LocalJwksServer : IDisposable
{
    private readonly HttpListener listener = new HttpListener();
    private readonly string jwksJson;
    private Thread worker;

    public Pedidos360LocalJwksServer(int port, string jwksJson)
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
            try
            {
                context = listener.GetContext();
            }
            catch (HttpListenerException)
            {
                break;
            }
            catch (ObjectDisposedException)
            {
                break;
            }

            if (context.Request.Url.AbsolutePath == "/ev3-local/.well-known/jwks.json")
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
        if (listener.IsListening)
        {
            listener.Stop();
        }
        if (worker != null)
        {
            worker.Join(TimeSpan.FromSeconds(2));
        }
        listener.Close();
    }
}
'@
    $jwksServer = [Pedidos360LocalJwksServer]::new($jwksPort, $jwks)
    $jwksServer.Start()

    $postgres = (& docker inspect pedidos360-postgres | ConvertFrom-Json)[0]
    $postgresPasswordEntry = $postgres.Config.Env |
        Where-Object { $_ -like "POSTGRES_PASSWORD=*" } |
        Select-Object -First 1
    if ([string]::IsNullOrEmpty($postgresPasswordEntry)) {
        throw "The local PostgreSQL container has no POSTGRES_PASSWORD configuration."
    }

    $env:DB_URL = "jdbc:postgresql://localhost:5432/pedidos360"
    $env:DB_USERNAME = "pedidos360"
    $env:DB_PASSWORD = $postgresPasswordEntry -replace "^POSTGRES_PASSWORD=", ""
    $env:RABBITMQ_ADDRESSES = "localhost:5672,localhost:5673,localhost:5674"
    $env:RABBITMQ_USERNAME = $rabbitUser
    $env:RABBITMQ_PASSWORD = $rabbitPassword
    $env:KAFKA_ENABLED = "true"
    $env:KAFKA_BOOTSTRAP_SERVERS = "localhost:19092,localhost:19093,localhost:19094"
    $env:COGNITO_ISSUER = $issuer
    $env:COGNITO_CLIENT_ID = $clientId

    $jwksResponse = $null
    $jwksDeadline = [DateTime]::UtcNow.AddSeconds(15)
    while ([DateTime]::UtcNow -lt $jwksDeadline -and $null -eq $jwksResponse) {
        try {
            $jwksResponse = Invoke-RestMethod -Uri "$issuer/.well-known/jwks.json" -TimeoutSec 2
        }
        catch {
            Start-Sleep -Milliseconds 250
        }
    }
    if ($null -eq $jwksResponse) {
        throw "The local signed-JWT test issuer did not become reachable."
    }
    Assert-Equal $jwksResponse.keys[0].kid "ev3-local-test" "Local test issuer JWKS key id"

    $notificationApp = Start-ApplicationJar `
        -ModulePath "microservices\notificaciones-service" -Port 8082 -LogName "notifications"
    $documentApp = Start-ApplicationJar `
        -ModulePath "microservices\documentos-service" -Port 8083 -LogName "documents"
    $backendApp = Start-ApplicationJar -ModulePath "backend" -Port 8080 -LogName "backend"

    $null = Wait-ForHttp -Uri "$BackendUrl/actuator/health"

    $queueDeadline = [DateTime]::UtcNow.AddSeconds(60)
    do {
        $notificationQueue = Invoke-RestMethod `
            -Uri "http://localhost:15672/api/queues/%2F/pedidos360.notificaciones.queue" `
            -Headers $rabbitHeaders
        $documentQueue = Invoke-RestMethod `
            -Uri "http://localhost:15672/api/queues/%2F/pedidos360.documentos.queue" `
            -Headers $rabbitHeaders
        if ($notificationQueue.consumers -ge 1 -and $documentQueue.consumers -ge 1) {
            break
        }
        Start-Sleep -Milliseconds 500
    } while ([DateTime]::UtcNow -lt $queueDeadline)
    if ($notificationQueue.consumers -lt 1 -or $documentQueue.consumers -lt 1) {
        throw "RabbitMQ consumers did not attach to both business queues within 60 seconds."
    }

    $requesterSubject = "ev3-e2e-$testRunId"
    $requesterToken = New-TestToken -Issuer $issuer -ClientId $clientId `
        -Subject $requesterSubject -Groups @("solicitantes") `
        -Scopes "solicitudes/read solicitudes/write"
    $approverToken = New-TestToken -Issuer $issuer -ClientId $clientId `
        -Subject "ev3-approver-$testRunId" -Groups @("aprobadores") `
        -Scopes "solicitudes/read solicitudes/approve"
    $requesterHeaders = @{ Authorization = "Bearer $requesterToken" }
    $approverHeaders = @{ Authorization = "Bearer $approverToken" }

    $unauthenticatedStatus = 0
    try {
        $null = Invoke-WebRequest -Method Get -Uri "$BackendUrl/solicitudes/pendientes" -UseBasicParsing
    }
    catch {
        if ($_.Exception.Response -and $_.Exception.Response.StatusCode) {
            $unauthenticatedStatus = [int]$_.Exception.Response.StatusCode
        }
        else {
            throw
        }
    }
    Assert-Equal $unauthenticatedStatus 401 "Missing bearer token must be rejected"

    $forbiddenStatus = 0
    try {
        $null = Invoke-WebRequest -Method Get -Uri "$BackendUrl/solicitudes/pendientes" `
            -Headers $requesterHeaders -UseBasicParsing
    }
    catch {
        if ($_.Exception.Response -and $_.Exception.Response.StatusCode) {
            $forbiddenStatus = [int]$_.Exception.Response.StatusCode
        }
        else {
            throw
        }
    }
    Assert-Equal $forbiddenStatus 403 "A requester token must not access the approver queue"
    $wrongAudienceToken = New-TestToken -Issuer $issuer -ClientId "wrong-local-client" `
        -Subject "ev3-wrong-audience-$testRunId" -Groups @("solicitantes") `
        -Scopes "solicitudes/read solicitudes/write"
    $wrongAudienceStatus = 0
    try {
        $null = Invoke-WebRequest -Method Get -Uri "$BackendUrl/solicitudes/mias" `
            -Headers @{ Authorization = "Bearer $wrongAudienceToken" } -UseBasicParsing
    }
    catch {
        if ($_.Exception.Response -and $_.Exception.Response.StatusCode) {
            $wrongAudienceStatus = [int]$_.Exception.Response.StatusCode
        }
        else {
            throw
        }
    }
    Assert-Equal $wrongAudienceStatus 401 "A signed token for another audience must be rejected"

    $baselineMetrics = Invoke-RestMethod -Uri "$MetricsUrl/api/metrics"
    $today = [DateTime]::UtcNow.Date
    $dateStart = $today.ToString("yyyy-MM-dd")
    $dateEnd = $today.AddDays(1).ToString("yyyy-MM-dd")
    $flow = @(
        @{ label = "A"; decision = "APROBADA"; type = "EV3_E2E_APROBACION"; comment = "Prueba local EV3 aprobada" },
        @{ label = "B"; decision = "RECHAZADA"; type = "EV3_E2E_RECHAZO"; comment = "Prueba local EV3 rechazada" }
    )
    $requests = @()

    foreach ($case in $flow) {
        $body = @{
            tipo = $case.type
            fechaInicio = $dateStart
            fechaFin = $dateEnd
            motivo = "Flujo de prueba local $testRunId"
        } | ConvertTo-Json
        $created = Invoke-RestMethod -Method Post -Uri "$BackendUrl/solicitudes" `
            -Headers $requesterHeaders -ContentType "application/json" -Body $body
        Assert-Equal $created.estado "PENDIENTE" "Solicitud $($case.label) must be pending after creation"

        $decisionForbiddenStatus = 0
        try {
            $null = Invoke-WebRequest -Method Patch -Uri "$BackendUrl/solicitudes/$($created.id)/decision" `
                -Headers $requesterHeaders -ContentType "application/json" `
                -Body (@{ decision = $case.decision; comentario = "Forbidden requester attempt" } | ConvertTo-Json) `
                -UseBasicParsing
        }
        catch {
            if ($_.Exception.Response -and $_.Exception.Response.StatusCode) {
                $decisionForbiddenStatus = [int]$_.Exception.Response.StatusCode
            }
            else {
                throw
            }
        }
        Assert-Equal $decisionForbiddenStatus 403 "A requester must not decide a request"

        $decisionBody = @{
            decision = $case.decision
            comentario = $case.comment
        } | ConvertTo-Json
        $decided = Invoke-RestMethod -Method Patch -Uri "$BackendUrl/solicitudes/$($created.id)/decision" `
            -Headers $approverHeaders -ContentType "application/json" -Body $decisionBody
        Assert-Equal $decided.estado $case.decision "Solicitud $($case.label) final state"

        $readBack = Invoke-RestMethod -Uri "$BackendUrl/solicitudes/$($created.id)" -Headers $approverHeaders
        Assert-Equal $readBack.estado $case.decision "Solicitud $($case.label) persisted HTTP read-back"
        $requests += [PSCustomObject]@{
            Label = $case.label
            Id = [long]$created.id
            FinalStatus = $case.decision
            Type = $case.type
        }
    }

    foreach ($request in $requests) {
        $row = Invoke-Psql "SELECT estado || '|' || creado_por || '|' || tipo FROM solicitudes WHERE id = $($request.Id)"
        $expected = "$($request.FinalStatus)|$requesterSubject|$($request.Type)"
        Assert-Equal $row $expected "Solicitud $($request.Label) PostgreSQL state"
    }

    foreach ($request in $requests) {
        Wait-ForLog -Path $notificationApp.Stdout -Text "ACK enviado: solicitudId=$($request.Id)"
    }
    $approvedRequest = $requests | Where-Object { $_.FinalStatus -eq "APROBADA" } | Select-Object -First 1
    Wait-ForLog -Path $documentApp.Stdout -Text "ACK documento enviado: solicitudId=$($approvedRequest.Id)"
    Wait-ForLog -Path $backendApp.Stdout -Text "routingKey=solicitud.creada"
    Wait-ForLog -Path $backendApp.Stdout -Text "routingKey=solicitud.aprobada"
    Wait-ForLog -Path $backendApp.Stdout -Text "routingKey=solicitud.rechazada"

    $sourceRecords = Get-KafkaRecords -Topic "pedidos360.solicitudes.events"
    $analyticsRecords = Get-KafkaRecords -Topic "pedidos360.solicitudes.analytics"
    foreach ($request in $requests) {
        $source = @($sourceRecords | Where-Object { $_.Key -eq "$($request.Id)" })
        Assert-Equal $source.Count 2 "Solicitud $($request.Label) source Kafka event count"
        $createdEvent = $source | Where-Object { $_.Value.status -eq "PENDIENTE" } | Select-Object -First 1
        $decisionEvent = $source | Where-Object { $_.Value.status -eq $request.FinalStatus } | Select-Object -First 1
        if ($null -eq $createdEvent -or $null -eq $decisionEvent) {
            throw "Kafka DTO statuses do not match request $($request.Id)."
        }
        if ([string]::IsNullOrWhiteSpace($createdEvent.Value.eventId) -or
            [string]::IsNullOrWhiteSpace($decisionEvent.Value.eventId) -or
            $createdEvent.Value.eventId -eq $decisionEvent.Value.eventId) {
            throw "Kafka eventId values are missing or duplicated for request $($request.Id)."
        }
        if ("$($createdEvent.Value.solicitudId)" -ne $createdEvent.Key -or
            "$($decisionEvent.Value.solicitudId)" -ne $decisionEvent.Key) {
            throw "Kafka key and DTO solicitudId differ for request $($request.Id)."
        }

        $expectedEventIds = @($createdEvent.Value.eventId, $decisionEvent.Value.eventId)
        $derived = @($analyticsRecords | Where-Object {
            "$($_.Value.solicitudId)" -eq "$($request.Id)" -and
            $expectedEventIds -contains $_.Value.sourceEventId
        })
        if ($derived.Count -ne 2) {
            throw "Analytics topic does not contain both derived events for solicitudId=$($request.Id)."
        }

        $deadline = [DateTime]::UtcNow.AddSeconds(120)
        do {
            $metrics = Invoke-RestMethod -Uri "$MetricsUrl/api/metrics/requests/$($request.Id)"
            if ($metrics.Count -ge 2) {
                break
            }
            Start-Sleep -Seconds 1
        } while ([DateTime]::UtcNow -lt $deadline)
        Assert-Equal $metrics.Count 2 "Metrics event count for solicitudId=$($request.Id)"

        foreach ($metric in $metrics) {
            if ($expectedEventIds -notcontains $metric.sourceEventId) {
                throw "Metrics sourceEventId does not correlate to source Kafka events for solicitudId=$($request.Id)."
            }
        }
    }

    $uniqueRequestCount = @($requests.Id | Select-Object -Unique).Count
    $metricEventCount = 0
    foreach ($request in $requests) {
        $requestMetrics = Invoke-RestMethod -Uri "$MetricsUrl/api/metrics/requests/$($request.Id)"
        $metricEventCount += $requestMetrics.Count
    }
    Assert-Equal $uniqueRequestCount 2 "Unique requests in the business flow"
    Assert-Equal $metricEventCount 4 "Metric event count for two requests with two events each"
    $currentMetrics = Invoke-RestMethod -Uri "$MetricsUrl/api/metrics"
    if ($currentMetrics.totalEvents -lt ($baselineMetrics.totalEvents + $metricEventCount)) {
        throw "Metrics summary totalEvents did not include the four newly persisted events."
    }

    $rollbackSql = @"
CREATE FUNCTION $functionName() RETURNS trigger LANGUAGE plpgsql AS `$`$
BEGIN
    IF NEW.tipo = 'EV3_ROLLBACK_TEST' THEN
        RAISE EXCEPTION 'intentional local EV3 rollback test';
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
        tipo = "EV3_ROLLBACK_TEST"
        fechaInicio = $dateStart
        fechaFin = $dateEnd
        motivo = "Rollback de prueba local $testRunId"
    } | ConvertTo-Json
    $rollbackStatus = 0
    try {
        $null = Invoke-WebRequest -Method Post -Uri "$BackendUrl/solicitudes" `
            -Headers $requesterHeaders -ContentType "application/json" -Body $rollbackBody `
            -UseBasicParsing
    }
    catch {
        if ($_.Exception.Response -and $_.Exception.Response.StatusCode) {
            $rollbackStatus = [int]$_.Exception.Response.StatusCode
        }
        else {
            throw
        }
    }
    if ($rollbackStatus -lt 500) {
        throw "The intentional deferred-constraint rollback did not return a server error."
    }

    $rollbackIdText = Invoke-Psql "SELECT last_value FROM $sequenceName"
    $rollbackId = [long]$rollbackIdText
    $rollbackRows = Invoke-Psql "SELECT count(*) FROM solicitudes WHERE id = $rollbackId"
    Assert-Equal $rollbackRows "0" "Rolled-back request must not persist"
    Start-Sleep -Seconds 2
    $sourceAfterRollback = Get-KafkaRecords -Topic "pedidos360.solicitudes.events"
    if (@($sourceAfterRollback | Where-Object { $_.Key -eq "$rollbackId" }).Count -ne 0) {
        throw "Kafka published an event for the rolled-back solicitudId=$rollbackId."
    }
    Wait-ForLog -Path $notificationApp.Stdout -Text "ACK enviado: solicitudId=$rollbackId"

    $composeArguments = $composePrefix + @("restart", "metrics-service")
    & docker @composeArguments | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Metrics Service could not be restarted for the persistence check."
    }
    $null = Wait-ForHttp -Uri "$MetricsUrl/api/metrics" -TimeoutSeconds 90
    foreach ($request in $requests) {
        $persistedMetrics = Invoke-RestMethod -Uri "$MetricsUrl/api/metrics/requests/$($request.Id)"
        Assert-Equal $persistedMetrics.Count 2 "Metrics persistence after service restart for solicitudId=$($request.Id)"
    }

    foreach ($request in $requests) {
        Write-Output "BUSINESS_FLOW label=$($request.Label) solicitudId=$($request.Id) finalStatus=$($request.FinalStatus) postgres=PASS rabbitNotifications=ACK kafkaEvents=2 analyticsEvents=2 metricsEvents=2"
    }
    Write-Output "ROLLBACK solicitudId=$rollbackId persisted=false kafkaPublished=false rabbitPublishedBeforeRollback=true"
    Write-Output "METRICS uniqueRequests=$uniqueRequestCount eventCount=$metricEventCount persistenceAfterRestart=PASS"
    Write-Output "AUTH localSignedJwt=RS256 issuerValidation=ACTIVE audienceValidation=ACTIVE roleAndScopeAuthorization=ACTIVE"
}
catch {
    foreach ($logPath in (Get-ChildItem $temporaryDirectory -Filter "*.log" -ErrorAction SilentlyContinue)) {
        Write-Output "===== $($logPath.Name) (last 80 lines) ====="
        Get-Content $logPath.FullName -Tail 80
    }
    throw
}
finally {
    if ($triggerCreated) {
        try {
            Invoke-Psql "DROP TRIGGER IF EXISTS $triggerName ON solicitudes; DROP FUNCTION IF EXISTS $functionName();" | Out-Null
        }
        catch {
            Write-Warning "Could not remove the temporary rollback trigger; remove the exact object named $triggerName and function $functionName after inspection."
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
                    throw "Test application process $($process.Id) did not stop."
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

        foreach ($name in $managedEnvironmentVariables) {
            [Environment]::SetEnvironmentVariable($name, $previousEnvironment[$name], "Process")
        }

        if (Test-Path $temporaryDirectory) {
            Remove-Item -LiteralPath $temporaryDirectory -Recurse -Force
        }
    }
}
