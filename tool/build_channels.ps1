param(
    [ValidateSet('green','full')][string]$Profile = 'green',
    [ValidateSet('windows','apk','appbundle','bundle','test')][string]$Target = 'windows',
    [string[]]$Options = @()
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$assets = Join-Path $root 'assets/channels'
$staged = @()
Push-Location -LiteralPath $root
try {
    if ($Options -match 'ZERO_FULL_CHANNELS|--dart-define-from-file') {
        throw 'Use -Profile to select bundled channels.'
    }
    if (Get-ChildItem -LiteralPath $assets -Filter 'full.*') {
        throw 'Unexpected full channel files in assets/channels. Check for an interrupted or parallel build.'
    }
    if ($Target -eq 'bundle') {
        & python tool/verify_channel_profile.py $Profile --clean-cache
        if ($LASTEXITCODE -ne 0) { throw 'Bundle cleanup failed.' }
    }
    $flags = @()
    if ($Profile -eq 'full') {
        & flutter test --no-pub --reporter expanded --dart-define=CHECK=true --dart-define=STAGE_FULL=true tool/build_channel_resources.dart
        if ($LASTEXITCODE -ne 0) { throw 'Channel generation failed.' }
        foreach ($suffix in 'video.json','books.json','runtime.json','runtime.json.gz') {
            $path = Join-Path $assets "full.$suffix"
            [IO.File]::Copy((Join-Path $root "build/channel-profiles/full.$suffix"), $path, $false)
            $staged += $path
        }
        $flags += '--dart-define=ZERO_FULL_CHANNELS=true'
    }
    if ($Target -eq 'test') {
        & python tool/verify_channel_profile.py $Profile --clean-test-cache
        if ($LASTEXITCODE -ne 0) { throw 'Test asset cleanup failed.' }
        & flutter test --no-pub @flags @Options
    } else {
        & flutter build $Target --no-pub @flags @Options
    }
    if ($LASTEXITCODE -ne 0) { throw 'Flutter failed.' }
    if ($Target -eq 'bundle') {
        & python tool/verify_channel_profile.py $Profile build/flutter_assets
        if ($LASTEXITCODE -ne 0) { throw 'Bundle profile mismatch.' }
    } elseif ($Target -eq 'windows') {
        $mode = if ($Options -contains '--debug') { 'Debug' } elseif ($Options -contains '--profile') { 'Profile' } else { 'Release' }
        & python tool/verify_channel_profile.py $Profile "build/windows/x64/runner/$mode/data/flutter_assets"
        if ($LASTEXITCODE -ne 0) { throw 'Windows profile mismatch.' }
    } elseif ($Target -in 'apk','appbundle') {
        $mode = if ($Options -contains '--debug') { 'debug' } elseif ($Options -contains '--profile') { 'profile' } else { 'release' }
        $packages = if ($Target -eq 'appbundle') {
            @("build/app/outputs/bundle/$mode/app-$mode.aab")
        } elseif ($Options -contains '--split-per-abi') {
            @(Get-ChildItem -LiteralPath 'build/app/outputs/flutter-apk' -Filter "app-*-$mode.apk" | ForEach-Object FullName)
        } else {
            @("build/app/outputs/flutter-apk/app-$mode.apk")
        }
        & python tool/verify_channel_profile.py $Profile @packages
        if ($LASTEXITCODE -ne 0) { throw 'Android profile mismatch.' }
    }
} finally {
    foreach ($path in $staged) { Remove-Item -LiteralPath $path -Force }
    if ($staged.Count -and $Target -eq 'test') {
        & python tool/verify_channel_profile.py green --clean-test-cache
        if ($LASTEXITCODE -ne 0) { Write-Warning 'Check build/unit_test_assets before the next test.' }
    }
    Pop-Location
}
