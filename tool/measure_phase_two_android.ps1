param(
    [Parameter(Mandatory)][ValidatePattern('^emulator-[0-9]+$')][string]$Serial,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Avd,
    [string]$GradleCache,
    [ValidateRange(1, 100)][int]$ColdStarts = 20,
    [ValidateRange(0, 1800)][int]$PhaseSeconds = 600,
    [ValidatePattern('^[a-f0-9]{10}$')][string]$ResumeRun,
    [string]$PrebuiltApk,
    [ValidatePattern('^[a-f0-9]{64}$')][string]$ExpectedApkSha256
)

$ErrorActionPreference = 'Stop'
if (!$GradleCache -and !$PrebuiltApk -and !$ResumeRun) { throw 'Specify the Gradle cache or a prebuilt measurement APK.' }
if ($ExpectedApkSha256 -and !$PrebuiltApk) { throw 'ExpectedApkSha256 requires PrebuiltApk.' }
$project = (Resolve-Path -LiteralPath (Split-Path $PSScriptRoot -Parent)).Path
$gradle = if ($GradleCache) { (Resolve-Path -LiteralPath $GradleCache).Path }
$prebuilt = if ($PrebuiltApk) { (Resolve-Path -LiteralPath $PrebuiltApk).Path }
if ($ExpectedApkSha256 -and (Get-FileHash -LiteralPath $prebuilt).Hash -ne $ExpectedApkSha256) {
    throw 'The supplied measurement APK digest differs.'
}
$adb = (Resolve-Path -LiteralPath (Join-Path $env:ANDROID_HOME 'platform-tools/adb.exe')).Path
$package = 'dev.zeroplayer.zero_player.devtest'
$component = "$package/dev.zeroplayer.zero_player.MainActivity"
$runId = if ($ResumeRun) { $ResumeRun } else { [guid]::NewGuid().ToString('N').Substring(0, 10) }
$evidence = Join-Path $project "build/phase-two-android-startup/$runId"
$null = New-Item -ItemType Directory -Path $evidence -Force
$deviceRun = "files/phase-two-startup/$runId"

function Invoke-Device([string[]]$Arguments) {
    $result = & $adb -s $Serial @Arguments
    if ($LASTEXITCODE -ne 0) { throw "ADB command failed (exit $LASTEXITCODE)" }
    return $result
}

function Assert-IsolatedEmulator {
    $reported = Invoke-Device -Arguments @('emu', 'avd', 'name')
    $wifi = Invoke-Device -Arguments @('shell', 'settings', 'get', 'global', 'wifi_on')
    $mobile = Invoke-Device -Arguments @('shell', 'settings', 'get', 'global', 'mobile_data')
    if ($reported[0].Trim() -ne $Avd -or $wifi.Trim() -ne '0' -or $mobile.Trim() -ne '0') {
        throw 'Choose the isolated emulator with Wi-Fi and mobile data off'
    }
    $boot = Invoke-Device -Arguments @('shell', 'getprop', 'sys.boot_completed')
    $abi = Invoke-Device -Arguments @('shell', 'getprop', 'ro.product.cpu.abi')
    if ($boot.Trim() -ne '1' -or $abi.Trim() -ne 'x86_64') {
        throw 'The emulator must be booted and running x86_64'
    }
}

function Invoke-BuildStep([string]$Name, [scriptblock]$Build) {
    $log = Join-Path $evidence "$Name.log"
    & $Build *> $log
    $status = $LASTEXITCODE
    if ($status -ne 0) {
        Get-Content -LiteralPath $log -Tail 20
        throw "${Name} failed (exit $status)"
    }
}

function Build-ProfileSample {
    $preservedPaths = @(
        'pubspec.lock',
        'windows/flutter/generated_plugin_registrant.cc',
        'windows/flutter/generated_plugin_registrant.h',
        'windows/flutter/generated_plugins.cmake',
        'android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java'
    )
    $backup = Join-Path $evidence 'protected'
    $null = New-Item -ItemType Directory -Path $backup
    $snapshot = foreach ($relative in $preservedPaths) {
        $path = (Resolve-Path -LiteralPath (Join-Path $project $relative)).Path
        $copy = Join-Path $backup (Split-Path $path -Leaf)
        Copy-Item -LiteralPath $path -Destination $copy
        $sha = (Get-FileHash -LiteralPath $path).Hash
        if ((Get-FileHash -LiteralPath $copy).Hash -ne $sha) { throw 'Protected input snapshot mismatch' }
        [pscustomobject]@{ Path = $path; Copy = $copy; Hash = $sha }
    }
    $previous = $env:GRADLE_USER_HOME
    Push-Location $project
    try {
        $env:GRADLE_USER_HOME = $gradle
        $target = 'test_support/phase_two_android_sample.dart'
        $targetPath = (Resolve-Path -LiteralPath $target).Path.Replace('\', '/')
        $counters = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('ZERO_PLAYER_PERF_COUNTERS=true'))
        Invoke-BuildStep 'configure' {
            & flutter build apk --profile --no-pub --config-only --target-platform android-x64 --target $target
        }
        Push-Location 'android'
        try {
            Invoke-BuildStep 'gradle' {
                & ./gradlew.bat :app:assembleProfile --offline '-PZERO_PLAYER_DEVICE_TEST=true' '-Ptarget-platform=android-x64' "-Ptarget=$targetPath" "-Pdart-defines=$counters"
            }
        } finally { Pop-Location }
        return (Resolve-Path -LiteralPath 'build/app/outputs/apk/profile/app-profile.apk').Path
    } finally {
        $env:GRADLE_USER_HOME = $previous
        Pop-Location
        foreach ($entry in $snapshot) {
            if (!(Test-Path -LiteralPath $entry.Path) -or (Get-FileHash -LiteralPath $entry.Path).Hash -ne $entry.Hash) {
                Copy-Item -LiteralPath $entry.Copy -Destination $entry.Path -Force
            }
            if ((Get-FileHash -LiteralPath $entry.Path).Hash -ne $entry.Hash) { throw 'Protected input restoration mismatch' }
        }
    }
}

function Test-SampleApk([string]$Apk) {
    $tools = (Resolve-Path -LiteralPath (Join-Path $env:ANDROID_HOME 'build-tools/36.0.0')).Path
    $metadata = & (Join-Path $tools 'aapt.exe') dump badging $Apk
    if ($LASTEXITCODE -ne 0 -or !($metadata -match "^package: name='dev\.zeroplayer\.zero_player\.devtest'") -or !($metadata -match "^native-code: 'x86_64'\s*$")) {
        throw 'The performance APK has an unexpected package or ABI'
    }
    $signature = & (Join-Path $tools 'apksigner.bat') verify --verbose $Apk
    if ($LASTEXITCODE -ne 0 -or !($signature -match 'Verified using v2 scheme.*: true')) { throw 'Invalid test APK signature' }
    $archive = [IO.Compression.ZipFile]::OpenRead($Apk)
    try {
        $pdfium = $archive.GetEntry('lib/x86_64/libpdfium.so')
        if (!$pdfium) { throw 'Missing x86_64 PDFium' }
        $stream = $pdfium.Open()
        try { $digest = (Get-FileHash -InputStream $stream).Hash.ToLowerInvariant() }
        finally { $stream.Dispose() }
    } finally { $archive.Dispose() }
    $expected = (Get-Content -Raw -LiteralPath (Join-Path $project 'tool/pdfium_checksums.json') | ConvertFrom-Json).'android-x64'.librarySha256
    if ($digest -ne $expected) { throw 'The test APK PDFium does not match the pinned dependency' }
    return $digest
}

function Start-Sample([string]$Mode, [string]$Sample, [int]$Seconds) {
    $null = Invoke-Device -Arguments @('shell', 'am', 'force-stop', $package)
    $control = @{ run = $runId; sample = $Sample; mode = $Mode; seconds = $Seconds } | ConvertTo-Json -Compress
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($control))
    $null = Invoke-Device -Arguments @('shell', "run-as $package sh -c 'echo $encoded | base64 -d > files/phase-two-startup-control.json'")
    $launch = (Invoke-Device -Arguments @('shell', 'am', 'start', '-W', '-n', $component)) -join "`n"
    if ($launch -notmatch '(?m)^Status: ok\s*$' -or $launch -notmatch '(?m)^TotalTime: (\d+)\s*$') {
        throw "Android did not report a cold launch for $Sample"
    }
    return [int]$Matches[1]
}

function Wait-Sample([string]$Sample, [string]$Field, [int]$TimeoutSeconds) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $path = "$deviceRun/$Sample.json"
    while ($clock.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        $bytes = & $adb -s $Serial shell "run-as $package cat $path" 2>$null
        if ($LASTEXITCODE -eq 0) {
            $report = ($bytes -join "`n") | ConvertFrom-Json -AsHashtable
            if ($report.Contains('error')) {
                Save-Record "$Sample-error" $report
                throw "Sample $Sample failed: $($report.error)"
            }
            if ($report.Contains($Field)) { return $report }
        }
        Start-Sleep -Milliseconds 500
    }
    throw "Timed out waiting for $Field in $Sample"
}

function Save-Record([string]$Name, $Data) {
    $Data | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath (Join-Path $evidence "$Name.json")
}

function Get-TimingSummary([double[]]$Times) {
    $ordered = @($Times | Sort-Object)
    $left = [int][Math]::Floor(($ordered.Count - 1) / 2)
    $right = [int][Math]::Floor($ordered.Count / 2)
    $p95 = [int][Math]::Ceiling(.95 * $ordered.Count) - 1
    return @{ medianMs = [Math]::Round(($ordered[$left] + $ordered[$right]) / 2, 2); p95Ms = $ordered[$p95] }
}

function Assert-Mode($Sample, [string]$Mode) {
    $modules = $Sample.modules
    if ($null -eq $modules -or $modules.Count -ne 10) { throw 'Missing runtime module states' }
    foreach ($module in $modules.Keys) {
        $expected = $Mode -eq 'all' -or ($Mode -eq 'novels' -and $module -eq 'novels')
        if ($modules[$module] -ne $expected) { throw "Unexpected $module state in $Mode" }
    }
}

function Read-BackgroundSample([int]$Uid, [int]$ProcessId, [Diagnostics.Stopwatch]$Clock) {
    $state = (Invoke-Device -Arguments @('shell', 'am', 'get-uid-state', [string]$Uid)) -join ' '
    if ($state.Trim() -notmatch '^(\d+) \(([^)]+)\)$') { throw 'Unknown Android UID state' }
    $stateName = $Matches[2]
    $process = (& $adb -s $Serial shell ps -p $ProcessId -o PID,RSS,STAT) -join "`n"
    if ($LASTEXITCODE -gt 1) { throw 'Unable to inspect the sample process' }
    $rssKiB = $null
    $status = $null
    if ($process -match "(?m)^\s*$ProcessId\s+(\d+)\s+(\S+)\s*$") {
        $rssKiB = [long]$Matches[1]
        $status = $Matches[2]
    }
    return [ordered]@{ elapsedMs=$Clock.Elapsed.TotalMilliseconds; uidState=$stateName; processState=$status; rssKiB=$rssKiB }
}

function Measure-Background([int]$ProcessId, [int]$Seconds) {
    $packages = (Invoke-Device -Arguments @('shell', 'pm', 'list', 'packages', '-U', $package)) -join "`n"
    if ($packages -notmatch "(?m)^package:$([regex]::Escape($package)) uid:(\d+)\s*$") { throw 'Missing test APK UID' }
    $uid = [int]$Matches[1]
    $null = Invoke-Device -Arguments @('shell', 'input', 'keyevent', 'KEYCODE_HOME')
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $background = $null
    for ($attempt = 0; $attempt -lt 30; $attempt++) {
        $background = Read-BackgroundSample $uid $ProcessId $clock
        if ($background.uidState -notmatch '^TOP(?:\b|_)') { break }
        Start-Sleep -Milliseconds 200
    }
    if ($background.uidState -match '^TOP(?:\b|_)') { throw 'The measured app stayed in the foreground' }
    $clock.Restart()
    $samples = @(Read-BackgroundSample $uid $ProcessId $clock
        while ($clock.Elapsed.TotalSeconds -lt $Seconds) {
            $wait = [Math]::Min(60.0, $Seconds - $clock.Elapsed.TotalSeconds)
            if ($wait -gt 0) { Start-Sleep -Seconds $wait }
            $sample = Read-BackgroundSample $uid $ProcessId $clock
            if ($sample.uidState -match '^TOP(?:\b|_)') { throw 'The app returned to the foreground during the observation' }
            $sample
        })
    $events = Invoke-Device -Arguments @('logcat', '-b', 'events', '-d', '-s', 'am_freeze', 'am_unfreeze', 'am_kill')
    $processEvents = @($events | Where-Object { $_ -match "\[(?:0,)?$ProcessId,$([regex]::Escape($package))(?:,|\])" })
    return [ordered]@{ durationMs=$clock.Elapsed.TotalMilliseconds; samples=$samples; processEvents=$processEvents }
}

Assert-IsolatedEmulator
$summary = $null
if ($ResumeRun) {
    $summary = Get-Content -Raw -LiteralPath (Join-Path $evidence 'summary.json') | ConvertFrom-Json -AsHashtable
    if ($summary.device -ne $Serial -or $summary.avd -ne $Avd -or $summary.coldStarts -ne $ColdStarts -or $summary.phaseSeconds -ne $PhaseSeconds) {
        throw 'The resumed run must use the original device and observation parameters'
    }
    if (@($summary.modes.Values | Where-Object { $_.completed -eq $ColdStarts }).Count -ne 3) {
        throw 'Resume requires three complete cold-start groups'
    }
    $apk = $prebuilt ?? (Resolve-Path -LiteralPath (Join-Path $project 'build/app/outputs/apk/profile/app-profile.apk')).Path
    if ((Get-FileHash -LiteralPath $apk).Hash.ToLowerInvariant() -ne $summary.apkSha256) { throw 'The original measurement APK has changed' }
} else {
    $apk = if ($prebuilt) { $prebuilt } else { Build-ProfileSample }
}
$pdfium = Test-SampleApk $apk
Assert-IsolatedEmulator
$install = Invoke-Device -Arguments @('install', '-r', $apk)
if (!($install -match '^Success$')) { throw 'The test APK was not installed' }
$null = Invoke-Device -Arguments @('shell', "run-as $package mkdir -p files")
$summary ??= [ordered]@{
    device = $Serial
    avd = $Avd
    build = 'Android x86_64 Profile'
    apkSha256 = (Get-FileHash -LiteralPath $apk).Hash.ToLowerInvariant()
    pdfiumSha256 = $pdfium
    coldStarts = $ColdStarts
    phaseSeconds = $PhaseSeconds
    modes = [ordered]@{}
}
Save-Record 'summary' $summary
Write-Output "Measurement output: $evidence"

try {
    $pids = [Collections.Generic.HashSet[int]]::new()
    foreach ($mode in @('all', 'novels', 'off') | Where-Object { !$ResumeRun }) {
        $null = Start-Sample $mode "$mode-seed" 0
        Save-Record "$mode-seed" (Wait-Sample "$mode-seed" 'seeded' 45)
        $null = Start-Sample $mode "$mode-first-open" 0
        $firstOpen = Wait-Sample "$mode-first-open" 'startup' 45
        Assert-Mode $firstOpen.startup $mode
        Save-Record "$mode-first-open" $firstOpen
        $starts = @(for ($index = 1; $index -le $ColdStarts; $index++) {
            $id = "$mode-{0:D2}" -f $index
            $androidMs = Start-Sample $mode $id 0
            $sample = Wait-Sample $id 'startup' 45
            if (!$pids.Add([int]$sample.pid) -or $sample.startup.milliseconds -le 0) { throw "Invalid cold-start data: $id" }
            Assert-Mode $sample.startup $mode
            $sample.androidTotalMs = $androidMs
            Save-Record $id $sample
            $sample
        })
        $summary.modes[$mode] = [ordered]@{
            completed = $starts.Count
            flutter = Get-TimingSummary @($starts | ForEach-Object { $_.startup.milliseconds })
            android = Get-TimingSummary @($starts | ForEach-Object { $_.androidTotalMs })
        }
        Save-Record 'summary' $summary
        Write-Output "$mode $($starts.Count) cold processes"
    }
    if ($PhaseSeconds -gt 0) {
        foreach ($mode in @('all', 'novels', 'off')) {
            if ($summary.modes[$mode].observed) { continue }
            Assert-IsolatedEmulator
            $attempt = [guid]::NewGuid().ToString('N').Substring(0, 6)
            $name = "$mode-observation-$attempt"
            $null = Start-Sample $mode $name $PhaseSeconds
            $observed = Wait-Sample $name 'foreground' ($PhaseSeconds + 60)
            $samples = $observed.foreground
            if ($samples.Count -lt 2 -or $samples[-1].milliseconds - $samples[0].milliseconds -lt $PhaseSeconds * 1000) {
                throw "$mode foreground observation did not cover the requested interval"
            }
            foreach ($sample in $samples) { Assert-Mode $sample $mode }
            Save-Record $name $observed
            $observed['backgroundHost'] = Measure-Background ([int]$observed.pid) $PhaseSeconds
            Save-Record $name $observed
            $summary.modes[$mode]['observed'] = $true
            $summary.modes[$mode]['observation'] = $name
            Save-Record 'summary' $summary
            Write-Output "$mode $PhaseSeconds seconds foreground and background"
        }
    }
} finally {
    $null = Invoke-Device -Arguments @('shell', 'am', 'force-stop', $package)
}
