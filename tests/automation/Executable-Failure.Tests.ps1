$repo = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$script = Join-Path $repo "terraform\scripts\Publish-Images.ps1"

Describe "Barreras reales de ejecutables externos" {
    BeforeEach {
        $bin = Join-Path $env:TEMP "eft-mock-bin"
        if (Test-Path $bin) { Remove-Item $bin -Recurse -Force }
        New-Item -ItemType Directory -Path $bin | Out-Null
        $oldPath = $env:PATH
        $env:PATH = "$bin;$env:PATH"
        '@echo off
echo commit
exit /b 0' | Set-Content "$bin\git.cmd"
        '@echo off
exit /b 0' | Set-Content "$bin\mvn.cmd"
        '@echo off
exit /b 0' | Set-Content "$bin\docker.cmd"
        '@echo off
echo {"Account":"370935937254"}
exit /b 0' | Set-Content "$bin\aws.cmd"
        '@echo off
set DEST=
for %%A in (%*) do (
  if "%%A"=="-C" (set NEXT=1) else if defined NEXT (set DEST=%%A&set NEXT=)
)
mkdir "%DEST%\backend" 2>nul
echo ^<project/^>>"%DEST%\backend\pom.xml"
exit /b 0' | Set-Content "$bin\tar.cmd"
    }
    AfterEach {
        $env:PATH = $oldPath
        if (Test-Path $bin) { Remove-Item $bin -Recurse -Force }
    }

    It "Fallo Maven impide Docker build y push" {
        '@echo off
echo commit
exit /b 0' | Set-Content "$bin\git.cmd"
        '@echo off
echo {"Account":"370935937254"}
exit /b 0' | Set-Content "$bin\aws.cmd"
        '@echo off
set DEST=
for %%A in (%*) do (
  if "%%A"=="-C" (set NEXT=1) else if defined NEXT (set DEST=%%A&set NEXT=)
)
if not defined DEST exit /b 1
mkdir "%DEST%\backend" 2>nul
echo ^<project/^>>"%DEST%\backend\pom.xml"
exit /b 0' | Set-Content "$bin\tar.cmd"
        '@echo off
exit /b 7' | Set-Content "$bin\mvn.cmd"
        '@echo off
echo docker-call>>"%TEMP%\eft-docker-marker.txt"
exit /b 0' | Set-Content "$bin\docker.cmd"
        Remove-Item "$env:TEMP\eft-docker-marker.txt" -Force -ErrorAction SilentlyContinue

        { & $script -Modules backend -AuthorizePublish -ManifestPath "$env:TEMP\manifest.json" } | Should Throw
        Test-Path "$env:TEMP\eft-docker-marker.txt" | Should Be $false
        Remove-Item "$env:TEMP\eft-docker-marker.txt" -Force -ErrorAction SilentlyContinue
    }

    It "Operacion sin autorizacion no llama Maven ni Docker" {
        '@echo off
echo docker-call>>"%TEMP%\eft-docker-marker.txt"
exit /b 0' | Set-Content "$bin\docker.cmd"
        '@echo off
echo mvn-call>>"%TEMP%\eft-mvn-marker.txt"
exit /b 0' | Set-Content "$bin\mvn.cmd"
        Remove-Item "$env:TEMP\eft-docker-marker.txt","$env:TEMP\eft-mvn-marker.txt" -Force -ErrorAction SilentlyContinue

        & $script -Modules backend -TestMode
        Test-Path "$env:TEMP\eft-docker-marker.txt" | Should Be $false
        Test-Path "$env:TEMP\eft-mvn-marker.txt" | Should Be $false
    }

    It "Fallo Docker build impide Docker push" {
        '@echo off
echo commit
exit /b 0' | Set-Content "$bin\git.cmd"
        '@echo off
echo {"Account":"370935937254"}
exit /b 0' | Set-Content "$bin\aws.cmd"
        '@echo off
exit /b 0' | Set-Content "$bin\mvn.cmd"
        '@echo off
for %%A in (%*) do (
 if "%%A"=="build" exit /b 9
)
exit /b 0' | Set-Content "$bin\docker.cmd"
        { & $script -Modules backend -AuthorizePublish -ManifestPath "$env:TEMP\manifest.json" } | Should Throw
    }

    It "Fallo Docker push impide generar manifiesto" {
        '@echo off
echo commit
exit /b 0' | Set-Content "$bin\git.cmd"
        '@echo off
echo {"Account":"370935937254"}
exit /b 0' | Set-Content "$bin\aws.cmd"
        '@echo off
exit /b 0' | Set-Content "$bin\mvn.cmd"
        '@echo off
for %%A in (%*) do (
 if "%%A"=="push" exit /b 10
)
exit /b 0' | Set-Content "$bin\docker.cmd"
        Remove-Item "$env:TEMP\manifest.json" -Force -ErrorAction SilentlyContinue
        { & $script -Modules backend -AuthorizePublish -ManifestPath "$env:TEMP\manifest.json" } | Should Throw
        Test-Path "$env:TEMP\manifest.json" | Should Be $false
    }
}
