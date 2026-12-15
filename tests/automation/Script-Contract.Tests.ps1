$repo = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$scripts = Join-Path $repo "terraform\scripts"

Describe "Contratos de seguridad de scripts EFT" {
    It "Los nueve scripts existen" {
        $names = @(
            "Deploy-Frontend.ps1","Publish-Images.ps1","Prepare-EcsDeployment.ps1",
            "Test-CloudInfrastructure.ps1","Test-CloudBusinessFlow.ps1","Test-CloudMessaging.ps1",
            "Test-CloudAdmin.ps1","Open-CloudConsole.ps1","Test-RabbitTwoNodesDemo.ps1"
        )
        foreach ($name in $names) {
            (Test-Path (Join-Path $scripts $name)) | Should Be $true
        }
    }

    It "Ningun script contiene Terraform destructivo" {
        $text = (Get-ChildItem $scripts -Filter "*.ps1" -File | Get-Content -Raw) -join "`n"
        ($text -match 'terraform\s+(apply|destroy)') | Should Be $false
        ($text -match 'force-new-deployment') | Should Be $false
    }

    It "El flujo de negocio protege el JWT" {
        $text = Get-Content (Join-Path $scripts "Test-CloudBusinessFlow.ps1") -Raw
        ($text -match 'SecureString') | Should Be $true
        ($text -match '\[string\]\$Token') | Should Be $false
    }

    It "API Gateway permite los encabezados reales del interceptor sin CORS comodin" {
        $interceptor = Get-Content (Join-Path $repo "frontend\src\app\core\auth.interceptor.ts") -Raw
        $terraform = Get-Content (Join-Path $repo "terraform\apigateway.tf") -Raw
        $setHeaders = [regex]::Match($interceptor, '(?s)setHeaders:\s*\{(.*?)\}').Groups[1].Value
        $angularHeaders = @([regex]::Matches($setHeaders, '(?m)^\s*[''"]?([A-Za-z][A-Za-z-]*)[''"]?\s*:') |
            ForEach-Object { $_.Groups[1].Value.ToLowerInvariant() })
        $cors = [regex]::Match($terraform, '(?ms)cors_configuration\s*\{(.*?)^\s*\}').Groups[1].Value
        $allowHeaders = [regex]::Match($cors, '(?s)allow_headers\s*=\s*\[(.*?)\]').Groups[1].Value
        $allowedHeaders = @([regex]::Matches($allowHeaders, '"([^"]+)"') |
            ForEach-Object { $_.Groups[1].Value.ToLowerInvariant() })
        foreach ($header in $angularHeaders) {
            ($allowedHeaders -contains $header) | Should Be $true
        }
        ($allowedHeaders -contains "*") | Should Be $false
        ($allowedHeaders -contains "cache-control") | Should Be $true
    }

    It "Las solicitudes cloud de prueba usan el prefijo EFT-VALIDACION" {
        $business = Get-Content (Join-Path $scripts "Test-CloudBusinessFlow.ps1") -Raw
        $messaging = Get-Content (Join-Path $scripts "Test-CloudMessaging.ps1") -Raw
        ($business -match 'EFT-VALIDACION-BIZ-') | Should Be $true
        ($messaging -match 'EFT-VALIDACION-MESSAGE-') | Should Be $true
    }

    It "Los tuneles SSM de administracion usan reglas de origen restringidas" {
        $ecs = Get-Content (Join-Path $repo "terraform\ecs.tf") -Raw
        $kafka = Get-Content (Join-Path $repo "terraform\kafka.tf") -Raw
        $rabbitRule = [regex]::Match($ecs, '(?ms)resource "aws_vpc_security_group_ingress_rule" "rabbit_admin_from_rabbitmq_ec2"\s*\{(.*?)^\}').Groups[1].Value
        $kafkaRule = [regex]::Match($kafka, '(?ms)resource "aws_vpc_security_group_ingress_rule" "kafka_admin_from_kafka_ec2"\s*\{(.*?)^\}').Groups[1].Value
        ($rabbitRule -match 'security_group_id\s*=\s*aws_security_group\.microservices\.id') | Should Be $true
        ($rabbitRule -match 'referenced_security_group_id\s*=\s*aws_security_group\.rabbitmq\.id') | Should Be $true
        ($rabbitRule -match 'from_port\s*=\s*8084\s+to_port\s*=\s*8084\s+ip_protocol\s*=\s*"tcp"') | Should Be $true
        ($rabbitRule -match 'cidr_ipv4|cidr_ipv6|prefix_list_id') | Should Be $false
        ($kafkaRule -match 'security_group_id\s*=\s*aws_security_group\.microservices\.id') | Should Be $true
        ($kafkaRule -match 'referenced_security_group_id\s*=\s*aws_security_group\.kafka\.id') | Should Be $true
        ($kafkaRule -match 'from_port\s*=\s*8086\s+to_port\s*=\s*8086\s+ip_protocol\s*=\s*"tcp"') | Should Be $true
        ($kafkaRule -match 'cidr_ipv4|cidr_ipv6|prefix_list_id') | Should Be $false
    }

    It "Mensajeria y administracion exigen autorizacion" {
        $messaging = Get-Content (Join-Path $scripts "Test-CloudMessaging.ps1") -Raw
        $admin = Get-Content (Join-Path $scripts "Test-CloudAdmin.ps1") -Raw
        ($messaging -match 'AuthorizePublish') | Should Be $true
        ($admin -match 'Authorize') | Should Be $true
        ($admin -match 'ev3-admin-test-') | Should Be $true
    }

    It "Todo el codigo PowerShell parsea" {
        foreach ($file in Get-ChildItem $scripts -Filter "*.ps1" -File) {
            { [scriptblock]::Create((Get-Content $file.FullName -Raw)) } | Should Not Throw
        }
    }
}

Describe "Modos TestMode sin AWS" {
    It "CloudInfrastructure entra en TestMode" {
        { & (Join-Path $scripts "Test-CloudInfrastructure.ps1") -TestMode } | Should Not Throw
    }
    It "CloudBusinessFlow entra en TestMode" {
        { & (Join-Path $scripts "Test-CloudBusinessFlow.ps1") -TestMode } | Should Not Throw
    }
    It "CloudMessaging entra en TestMode" {
        { & (Join-Path $scripts "Test-CloudMessaging.ps1") -TestMode } | Should Not Throw
    }
    It "CloudMessaging valida los mensajes reales, el ID exacto y el periodo de consulta" {
        $output = & (Join-Path $scripts "Test-CloudMessaging.ps1") -TestMode
        $result = (($output -join "`n") | ConvertFrom-Json)
        ($result | Where-Object { $_.Check -eq "CloudWatch event filters" }).Status | Should Be "PASS"
    }
    It "CloudAdmin entra en TestMode" {
        { & (Join-Path $scripts "Test-CloudAdmin.ps1") -TestMode } | Should Not Throw
    }
    It "CloudAdmin valida Rabbit publish, Kafka JSON y resultados fallidos sin AWS" {
        $result = & (Join-Path $scripts "Test-CloudAdmin.ps1") -TestMode
        $result.RabbitPublishContract | Should Be $true
        $result.KafkaDescriptionContract | Should Be $true
        $result.FailuresAreFatal | Should Be $true
    }
    It "CloudBusinessFlow valida fechas relativas y lecturas posteriores sin AWS" {
        $output = & (Join-Path $scripts "Test-CloudBusinessFlow.ps1") -TestMode
        $result = (($output -join "`n") | ConvertFrom-Json)
        ($result | Where-Object { $_.Name -eq "CRUD read-back contracts" }).Status | Should Be "PASS"
        $businessSource = Get-Content (Join-Path $scripts "Test-CloudBusinessFlow.ps1") -Raw
        ([regex]::Matches($businessSource, 'Invoke-Http POST "/solicitudes"')).Count | Should Be 3
    }
    It "OpenCloudConsole entra en TestMode" {
        { & (Join-Path $scripts "Open-CloudConsole.ps1") -Target rabbitmq -TestMode } | Should Not Throw
    }
    It "Demo Rabbit no inicia contenedores en TestMode" {
        { & (Join-Path $scripts "Test-RabbitTwoNodesDemo.ps1") -TestMode } | Should Not Throw
    }
    It "Demo Rabbit conserva el contrato REST y rechaza particiones en modo de prueba" {
        $result = & (Join-Path $scripts "Test-RabbitTwoNodesDemo.ps1") -TestMode
        $result.RestContract | Should Be $true
        $result.ClusterValidation | Should Be $true
        $result.HttpErrorBodyCapture | Should Be $true
    }
    It "DeployFrontend entra en TestMode" {
        { & (Join-Path $scripts "Deploy-Frontend.ps1") -TestMode } | Should Not Throw
    }
    It "PublishImages valida modulos conocidos" {
        { & (Join-Path $scripts "Publish-Images.ps1") -Modules backend -TestMode } | Should Not Throw
        { & (Join-Path $scripts "Publish-Images.ps1") -Modules desconocido -TestMode } | Should Throw
    }
    It "PrepareEcs rechaza digests invalidos" {
        $manifest = Join-Path $env:TEMP "eft-invalid-manifest.json"
        '{"commit":"abc","images":{"backend":{"digest":"sha256:invalid"}}}' | Set-Content $manifest
        try {
            { & (Join-Path $scripts "Prepare-EcsDeployment.ps1") -ManifestPath $manifest -TestMode } | Should Throw
        } finally {
            Remove-Item $manifest -Force -ErrorAction SilentlyContinue
        }
    }
}
