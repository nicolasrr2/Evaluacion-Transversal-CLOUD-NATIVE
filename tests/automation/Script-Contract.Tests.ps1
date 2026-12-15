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
    It "CloudAdmin entra en TestMode" {
        { & (Join-Path $scripts "Test-CloudAdmin.ps1") -TestMode } | Should Not Throw
    }
    It "OpenCloudConsole entra en TestMode" {
        { & (Join-Path $scripts "Open-CloudConsole.ps1") -Target rabbitmq -TestMode } | Should Not Throw
    }
    It "Demo Rabbit no inicia contenedores en TestMode" {
        { & (Join-Path $scripts "Test-RabbitTwoNodesDemo.ps1") -TestMode } | Should Not Throw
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
