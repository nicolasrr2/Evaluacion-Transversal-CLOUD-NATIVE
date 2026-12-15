[CmdletBinding()]
param(
    [string]$ApiUrl="https://rg1s7zzjuc.execute-api.us-east-1.amazonaws.com",
    [securestring]$SolicitanteToken,
    [securestring]$AprobadorToken,
    [switch]$AuthorizeCleanup,
    [switch]$TestMode
)
$ErrorActionPreference="Stop"
$results=@()

function Record([string]$Name,[string]$Status,[string]$Detail="") {
    $script:results += [pscustomobject]@{Name=$Name;Status=$Status;Detail=$Detail}
    Write-Host "$Status - $Name - $Detail"
}
function ToPlain([securestring]$Value) {
    if (-not $Value) { return $null }
    $ptr=[Runtime.InteropServices.Marshal]::SecureStringToBSTR($Value)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
}
function Invoke-Http([string]$Method,[string]$Path,[securestring]$Token=$null,[object]$Body=$null) {
    $headers=@{}
    $plain=$null
    if ($Token) {
        $plain=ToPlain $Token
        $headers["Authorization"]="Bearer $plain"
    }
    $params=@{Uri="$ApiUrl$Path";Method=$Method;Headers=$headers;UseBasicParsing=$true}
    if ($null -ne $Body) { $params.Body=($Body|ConvertTo-Json -Depth 5); $params.ContentType="application/json" }
    try {
        $response=Invoke-WebRequest @params
        $object=$null
        try { $object=$response.Content|ConvertFrom-Json } catch {}
        return [pscustomobject]@{Status=[int]$response.StatusCode;Body=$object;Text=$response.Content}
    } catch {
        $status=0
        if ($_.Exception.Response) {
            try { $status=[int]$_.Exception.Response.StatusCode } catch {
                try { $status=[int]$_.Exception.Response.StatusCode.value__ } catch {}
            }
        }
        return [pscustomobject]@{Status=$status;Body=$null;Text=$_.Exception.Message}
    } finally {
        if ($plain) { $plain=[string]::Empty }
    }
}
function JwtClaims([securestring]$Token) {
    $plain=ToPlain $Token
    try {
        $parts=$plain.Split('.')
        if ($parts.Count -lt 2) { return $null }
        $payload=$parts[1].Replace('-','+').Replace('_','/')
        switch ($payload.Length % 4) { 2 {$payload+="=="}; 3 {$payload+="="} }
        return [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload))|ConvertFrom-Json
    } catch { return $null }
    finally { if ($plain) { $plain=[string]::Empty } }
}

function New-BusinessRequestData([string]$Suffix,[DateTime]$ReferenceDate) {
    if ($ReferenceDate -eq [DateTime]::MinValue) { $ReferenceDate = [DateTime]::UtcNow }
    $startDate = $ReferenceDate.ToUniversalTime().Date
    return @{
        tipo = "EFT-VALIDACION-BIZ-$Suffix"
        fechaInicio = $startDate.ToString("yyyy-MM-dd",[Globalization.CultureInfo]::InvariantCulture)
        fechaFin = $startDate.AddDays(1).ToString("yyyy-MM-dd",[Globalization.CultureInfo]::InvariantCulture)
        motivo = "Prueba cloud controlada $Suffix"
    }
}
function Test-UpdatedSolicitud([object]$Detail,[long]$ExpectedId,[string]$ExpectedType) {
    return ($null -ne $Detail -and [long]$Detail.id -eq $ExpectedId -and
        [string]$Detail.tipo -eq $ExpectedType)
}
function Test-DeletedSolicitud([object]$Response) {
    return ($null -ne $Response -and [int]$Response.Status -eq 404)
}
function Test-SolicitudDecision([object]$Detail,[long]$ExpectedId,[string]$ExpectedState) {
    return ($null -ne $Detail -and [long]$Detail.id -eq $ExpectedId -and
        [string]$Detail.estado -eq $ExpectedState)
}
function Test-BusinessFlowContracts {
    $today = [DateTime]::UtcNow.Date
    $request = New-BusinessRequestData -Suffix "test" -ReferenceDate $today
    $expectedStart = $today.ToString("yyyy-MM-dd",[Globalization.CultureInfo]::InvariantCulture)
    $expectedEnd = $today.AddDays(1).ToString("yyyy-MM-dd",[Globalization.CultureInfo]::InvariantCulture)
    $edit = [pscustomobject]@{ id=42; tipo="EFT-VALIDACION-BIZ-EDIT-test" }
    $approved = [pscustomobject]@{ id=43; estado="APROBADA" }
    $rejected = [pscustomobject]@{ id=44; estado="RECHAZADA" }
    if ($request.fechaInicio -ne $expectedStart -or $request.fechaFin -ne $expectedEnd -or
        -not (Test-UpdatedSolicitud $edit 42 "EFT-VALIDACION-BIZ-EDIT-test") -or
        -not (Test-DeletedSolicitud ([pscustomobject]@{Status=404})) -or
        -not (Test-SolicitudDecision $approved 43 "APROBADA") -or
        -not (Test-SolicitudDecision $rejected 44 "RECHAZADA")) {
        throw "Business flow regression contract failed."
    }
    if ((Test-DeletedSolicitud ([pscustomobject]@{Status=200})) -or
        (Test-SolicitudDecision $approved 43 "RECHAZADA")) {
        throw "Business flow accepted an incorrect post-write state."
    }
    return [pscustomobject]@{
        RelativeDates = $true
        UpdatedReadBack = $true
        DeletedReadBack = $true
        DecisionReadBack = $true
    }
}

if (-not $ApiUrl.StartsWith("https://")) { throw "API URL debe usar HTTPS" }
if ($TestMode) {
    $contract = Test-BusinessFlowContracts
    Record "Test mode" "PASS" "Sin solicitudes ni tokens"
    Record "CRUD read-back contracts" "PASS" "Fechas relativas, update, delete 404 y decisiones persistidas"
    $results|ConvertTo-Json -Depth 4
    return
}
if (-not $AuthorizeCleanup) { Record "Autorizacion" "NOT RUN" "Use -AuthorizeCleanup"; $results|ConvertTo-Json -Depth 4; return }
$confirmation=Read-Host "Escriba CLOUD-BUSINESS-EFT"
if ($confirmation-ne"CLOUD-BUSINESS-EFT") { throw "Autorizacion no confirmada" }
if (-not $SolicitanteToken) { $SolicitanteToken=Read-Host "Token solicitante Cognito" -AsSecureString }
if (-not $AprobadorToken) { $AprobadorToken=Read-Host "Token aprobador Cognito" -AsSecureString }

$solClaims=JwtClaims $SolicitanteToken
$aprClaims=JwtClaims $AprobadorToken
$solGroups=@($solClaims.'cognito:groups')
$aprGroups=@($aprClaims.'cognito:groups')
if (-not ($solGroups -contains "solicitantes")) { Record "Perfil solicitante" "FAIL" "El token no contiene el grupo solicitantes" }
else { Record "Perfil solicitante" "PASS" "Grupo verificable localmente" }
if (-not ($aprGroups -contains "aprobadores")) { Record "Perfil aprobador" "FAIL" "El token no contiene el grupo aprobadores" }
else { Record "Perfil aprobador" "PASS" "Grupo verificable localmente" }

$unauth=Invoke-Http GET "/solicitudes/mias"
if ($unauth.Status-ne401) { Record "Sin JWT" "FAIL" "Esperado 401, recibido $($unauth.Status)" } else { Record "Sin JWT" "PASS" "HTTP 401" }
$invalid=Invoke-Http GET "/solicitudes/mias" (ConvertTo-SecureString "invalid" -AsPlainText -Force)
if ($invalid.Status-ne401) { Record "JWT invalido" "FAIL" "Esperado 401, recibido $($invalid.Status)" } else { Record "JWT invalido" "PASS" "HTTP 401" }

$suffix=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$base=New-BusinessRequestData -Suffix "$suffix" -ReferenceDate ([DateTime]::UtcNow)
$created=Invoke-Http POST "/solicitudes" $SolicitanteToken $base
if ($created.Status-ne201 -or -not $created.Body.id) { Record "Creacion" "FAIL" "HTTP $($created.Status) sin ID"; $results|ConvertTo-Json -Depth 5; return }
$deleteId=[long]$created.Body.id
$mine=Invoke-Http GET "/solicitudes/mias" $SolicitanteToken
if ($mine.Status-ne200 -or -not ($mine.Body.id -contains $deleteId)) { Record "Solicitudes propias" "FAIL" "No se encontro la solicitud creada" } else { Record "Solicitudes propias" "PASS" "Solicitud $deleteId visible" }
$detail=Invoke-Http GET "/solicitudes/$deleteId" $SolicitanteToken
if ($detail.Status-ne200 -or [long]$detail.Body.id-ne$deleteId) { Record "Detalle" "FAIL" "HTTP $($detail.Status)" } else { Record "Detalle" "PASS" "Solicitud $deleteId" }
$edit=$base.Clone();$edit.tipo="EFT-VALIDACION-BIZ-EDIT-$suffix"
$updated=Invoke-Http PUT "/solicitudes/$deleteId" $SolicitanteToken $edit
$updatedDetail=Invoke-Http GET "/solicitudes/$deleteId" $SolicitanteToken
if ($updated.Status-ne200 -or $updatedDetail.Status-ne200 -or
    -not (Test-UpdatedSolicitud $updatedDetail.Body $deleteId $edit.tipo)) {
    Record "Edicion" "FAIL" "La consulta posterior no confirmo los datos actualizados"
} else { Record "Edicion" "PASS" "Solicitud $deleteId actualizada y consultada nuevamente" }
$deleted=Invoke-Http DELETE "/solicitudes/$deleteId" $SolicitanteToken
$deletedDetail=Invoke-Http GET "/solicitudes/$deleteId" $SolicitanteToken
if ($deleted.Status-ne204 -or -not (Test-DeletedSolicitud $deletedDetail)) {
    Record "Eliminacion" "FAIL" "DELETE HTTP $($deleted.Status); consulta posterior HTTP $($deletedDetail.Status)"
} else { Record "Eliminacion" "PASS" "Solicitud temporal $deleteId eliminada y GET devolvio 404" }

$approve=Invoke-Http POST "/solicitudes" $SolicitanteToken $base
$reject=Invoke-Http POST "/solicitudes" $SolicitanteToken $base
if ($approve.Status-ne201 -or $reject.Status-ne201) { Record "Solicitudes de decision" "FAIL" "No se crearon ambas solicitudes"; $results|ConvertTo-Json -Depth 5; return }
$approveId=[long]$approve.Body.id;$rejectId=[long]$reject.Body.id
$pending=Invoke-Http GET "/solicitudes/pendientes" $AprobadorToken
if ($pending.Status-ne200) { Record "Pendientes aprobador" "FAIL" "HTTP $($pending.Status)" } else { Record "Pendientes aprobador" "PASS" "HTTP 200" }
$approved=Invoke-Http PATCH "/solicitudes/$approveId/decision" $AprobadorToken @{decision="APROBADA";comentario="Aprobada EFT $suffix"}
$rejected=Invoke-Http PATCH "/solicitudes/$rejectId/decision" $AprobadorToken @{decision="RECHAZADA";comentario="Rechazada EFT $suffix"}
$approvedDetail=Invoke-Http GET "/solicitudes/$approveId" $AprobadorToken
$rejectedDetail=Invoke-Http GET "/solicitudes/$rejectId" $AprobadorToken
if ($approved.Status-ne200 -or $approvedDetail.Status-ne200 -or
    -not (Test-SolicitudDecision $approvedDetail.Body $approveId "APROBADA")) {
    Record "Aprobacion" "FAIL" "La consulta posterior no confirmo APROBADA"
} else { Record "Aprobacion" "PASS" "Solicitud $approveId consultada como APROBADA" }
if ($rejected.Status-ne200 -or $rejectedDetail.Status-ne200 -or
    -not (Test-SolicitudDecision $rejectedDetail.Body $rejectId "RECHAZADA")) {
    Record "Rechazo" "FAIL" "La consulta posterior no confirmo RECHAZADA"
} else { Record "Rechazo" "PASS" "Solicitud $rejectId consultada como RECHAZADA" }

$wrongRole=Invoke-Http PATCH "/solicitudes/$approveId/decision" $SolicitanteToken @{decision="RECHAZADA";comentario="operacion incompatible"}
if ($wrongRole.Status-ne403) { Record "Rol incompatible" "FAIL" "Esperado 403" } else { Record "Rol incompatible" "PASS" "HTTP 403" }

$results|ConvertTo-Json -Depth 5
Write-Host "RESULT_IDS approve=$approveId reject=$rejectId deleted=$deleteId"
