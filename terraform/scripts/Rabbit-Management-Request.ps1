function New-RabbitManagementPublishRequest(
    [Parameter(Mandatory = $true)][string]$BaseUrl,
    [Parameter(Mandatory = $true)][string]$Exchange,
    [Parameter(Mandatory = $true)][string]$RoutingKey,
    [Parameter(Mandatory = $true)][string]$Payload
) {
    $base = $BaseUrl.TrimEnd("/")
    $vhost = [Uri]::EscapeDataString("/")
    $encodedExchange = [Uri]::EscapeDataString($Exchange)
    $body = @{
        properties       = @{}
        routing_key      = $RoutingKey
        payload          = $Payload
        payload_encoding = "string"
    } | ConvertTo-Json -Depth 5 -Compress

    return [pscustomobject]@{
        Method      = "Post"
        Uri         = "$base/api/exchanges/$vhost/$encodedExchange/publish"
        ContentType = "application/json"
        Body        = $body
    }
}
