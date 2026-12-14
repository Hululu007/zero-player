param(
    [ValidateRange(0, 100)][int]$ColdStarts = 20,
    [ValidateRange(0, 1800)][int]$PhaseSeconds = 600,
    [ValidateSet('Profile', 'Release')][string]$BuildMode = 'Profile',
    [ValidateNotNullOrEmpty()][ValidateSet('all', 'novels', 'off')][string[]]$Modes = @('all', 'novels', 'off'),
    [ValidateSet('Both', 'Foreground', 'Background')][string]$ObservationState = 'Both',
    [switch]$UseExistingBuild,
    [switch]$IsolatedDesktop
)
$ErrorActionPreference = 'Stop'
if ($ColdStarts -eq 0 -and $PhaseSeconds -eq 0) { throw 'Specify cold starts or an observation duration.' }
$selectedModes = @($Modes | ForEach-Object { $_.ToLowerInvariant() } | Select-Object -Unique)
$project = (Resolve-Path -LiteralPath (Split-Path $PSScriptRoot -Parent)).Path
$measurements = Join-Path $project 'build/phase-two-windows-startup'
$run = [guid]::NewGuid().ToString('N').Substring(0, 10)
$evidence = Join-Path $measurements $run
New-Item -ItemType Directory -Path $evidence -Force | Out-Null
$buildReceipt = Join-Path $measurements ($BuildMode.ToLowerInvariant() + '-build.json')
$flutterRunner = Join-Path $project "build/windows/x64/runner/$BuildMode"

function Build-Sample {
    $protected = @(
        'pubspec.lock',
        'windows/flutter/generated_plugin_registrant.cc',
        'windows/flutter/generated_plugin_registrant.h',
        'windows/flutter/generated_plugins.cmake',
        'android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java'
    )
    $backup = Join-Path $evidence 'protected'
    New-Item -ItemType Directory -Path $backup | Out-Null
    $snapshots = foreach ($relative in $protected) {
        $file = (Resolve-Path -LiteralPath (Join-Path $project $relative)).Path
        $copy = Join-Path $backup (Split-Path $file -Leaf)
        $hash = (Get-FileHash -LiteralPath $file).Hash
        Copy-Item -LiteralPath $file -Destination $copy
        if ((Get-FileHash -LiteralPath $copy).Hash -ne $hash) { throw "Invalid snapshot: $relative" }
        [pscustomobject]@{ File = $file; Copy = $copy; Hash = $hash }
    }
    $previous = $env:FFMPEGKIT_LOCAL_DIR
    Push-Location $project
    try {
        $env:FFMPEGKIT_LOCAL_DIR = (Resolve-Path -LiteralPath '.tools/ffmpegkit/unpacked').Path
        $buildLog = Join-Path $evidence 'build.log'
        $flag = '--' + $BuildMode.ToLowerInvariant()
        & flutter build windows $flag --no-pub --target=test_support/phase_two_window_sample.dart --dart-define=ZERO_PLAYER_PERF_COUNTERS=true *> $buildLog
        $code = $LASTEXITCODE
        Get-Content -LiteralPath $buildLog -Tail 12
        if ($code -ne 0) { throw "$BuildMode measurement build failed (exit $code): $buildLog" }
        if ($BuildMode -eq 'Release') {
            $sampleRunner = Join-Path $evidence 'runner'
            Copy-Item -LiteralPath (Resolve-Path -LiteralPath $flutterRunner).Path -Destination $sampleRunner -Recurse
            foreach ($relative in @('zero_player.exe', 'data/app.so', 'pdfium.dll')) {
                $source = Get-FileHash -LiteralPath (Join-Path $flutterRunner $relative)
                $copy = Get-FileHash -LiteralPath (Join-Path $sampleRunner $relative)
                if ($source.Hash -ne $copy.Hash) { throw "Invalid sample copy: $relative" }
            }
            $restore = Join-Path $evidence 'ordinary-release.log'
            & flutter build windows --release --no-pub *> $restore
            if ($LASTEXITCODE -ne 0) { throw "Ordinary Release restore failed: $restore" }
        }
    } finally {
        $env:FFMPEGKIT_LOCAL_DIR = $previous
        foreach ($snapshot in $snapshots) {
            if (!(Test-Path -LiteralPath $snapshot.File) -or (Get-FileHash -LiteralPath $snapshot.File).Hash -ne $snapshot.Hash) {
                Copy-Item -LiteralPath $snapshot.Copy -Destination $snapshot.File -Force
            }
            if ((Get-FileHash -LiteralPath $snapshot.File).Hash -ne $snapshot.Hash) {
                throw "Generated file was not restored: $($snapshot.File)"
            }
        }
        Pop-Location
    }
}

function Invoke-Sample([string]$mode, [string]$action, [string]$state, [string]$name, [int]$timeout) {
    $report = Join-Path $evidence "$name.json"
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $binary
    $start.WorkingDirectory = Split-Path $binary -Parent
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    foreach ($value in @($mode, $action, $state, $report)) { $start.ArgumentList.Add($value) }
    $start.Environment['TEMP'] = Join-Path $state 'temp'
    $start.Environment['TMP'] = Join-Path $state 'temp'
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $startedAt = [DateTime]::UtcNow
    $process = if ($measurementDesktop) {
        $previousTemp = $env:TEMP
        $previousTmp = $env:TMP
        try {
            $env:TEMP = $start.Environment['TEMP']
            $env:TMP = $start.Environment['TMP']
            $measurementDesktop.Start($start.FileName, $start.WorkingDirectory, [string[]]$start.ArgumentList)
        } finally {
            $env:TEMP = $previousTemp
            $env:TMP = $previousTmp
        }
    } else {
        [Diagnostics.Process]::Start($start)
    }
    try {
        $ready = $null
        while (!$process.HasExited -and $clock.Elapsed.TotalSeconds -lt $timeout) {
            if ($null -eq $ready -and (Test-Path -LiteralPath $report)) {
                $ready = [Math]::Round($clock.Elapsed.TotalMilliseconds, 2)
            }
            [void]$process.WaitForExit(40)
        }
        if (!$process.HasExited) {
            $process.Kill()
            throw "Sample timed out: $name ($report)"
        }
        if ($process.ExitCode -ne 0 -or !(Test-Path -LiteralPath $report)) {
            throw "Sample failed: $name (exit $($process.ExitCode), $report)"
        }
        $result = Get-Content -Raw -LiteralPath $report | ConvertFrom-Json -AsHashtable
        if ($result.mode -cne $mode) { throw "Unexpected measurement mode: $name" }
        $result['processId'] = $process.Id
        $result['hostStartedAtUtc'] = $startedAt.ToString('o')
        $result['hostReportObservedMs'] = $ready ?? [Math]::Round($clock.Elapsed.TotalMilliseconds, 2)
        $result['hostExitMs'] = [Math]::Round($clock.Elapsed.TotalMilliseconds, 2)
        $result | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $report
        return $result
    } finally { $process.Dispose() }
}

$receipt = $null
if ($UseExistingBuild) {
    $receipt = Get-Content -Raw -LiteralPath $buildReceipt | ConvertFrom-Json
} else {
    Build-Sample
}
$sampleRun = if ($UseExistingBuild) { $receipt.Run } else { $run }
$runner = $flutterRunner
if ($BuildMode -eq 'Release') {
    if ($sampleRun -cnotmatch '^[0-9a-f]{10}$') { throw 'Invalid Release measurement run' }
    $runner = Join-Path (Join-Path $measurements $sampleRun) 'runner'
}
$binary = (Resolve-Path -LiteralPath (Join-Path $runner 'zero_player.exe')).Path
$runner = Split-Path $binary -Parent
$runnerHash = (Get-FileHash -LiteralPath $binary).Hash.ToLowerInvariant()
$aotHash = (Get-FileHash -LiteralPath (Join-Path $runner 'data/app.so')).Hash.ToLowerInvariant()
if ($UseExistingBuild) {
    if ($receipt.Runner -ne $runnerHash -or $receipt.Aot -ne $aotHash) {
        throw "The $BuildMode executable no longer matches the startup measurement build"
    }
} else {
    [ordered]@{ Run = $run; Runner = $runnerHash; Aot = $aotHash } | ConvertTo-Json | Set-Content -LiteralPath $buildReceipt
}
$checksums = Get-Content -Raw -LiteralPath (Join-Path $project 'tool/pdfium_checksums.json') | ConvertFrom-Json
$pdfium = Get-FileHash -LiteralPath (Join-Path $runner 'pdfium.dll')
if ($pdfium.Hash -ne $checksums.'win-x64'.librarySha256) { throw 'Windows PDFium digest mismatch' }

$summary = [ordered]@{
    Build = "Windows x64 $BuildMode"
    BinaryRun = $sampleRun
    BinarySha256 = $runnerHash
    AotSha256 = $aotHash
    PdfiumSha256 = $pdfium.Hash.ToLowerInvariant()
    ColdStarts = $ColdStarts
    PhaseSeconds = $PhaseSeconds
    ObservationState = $ObservationState
    IsolatedDesktop = $IsolatedDesktop.IsPresent
    Modes = [ordered]@{}
}
$measurementDesktop = $null
if ($IsolatedDesktop) {
    Add-Type -LiteralPath (Join-Path $PSScriptRoot 'windows_measurement_desktop.cs')
    $measurementDesktop = [ZeroPlayerMeasurementDesktop]::new()
}
try {
    Write-Output "Measurement output: $evidence"
    foreach ($mode in $selectedModes) {
        $state = Join-Path $evidence $mode
        New-Item -ItemType Directory -Path (Join-Path $state 'temp') -Force | Out-Null
        New-Item -ItemType File -Path (Join-Path $state 'test-workspace') | Out-Null
        $null = Invoke-Sample $mode 'seed' $state "$mode-seed" 40
        if ($ColdStarts -eq 0) {
            $summary.Modes[$mode] = [ordered]@{ Completed = 0 }
            continue
        }
        $starts = @(for ($index = 1; $index -le $ColdStarts; $index++) {
            $sample = Invoke-Sample $mode '0' $state ("$mode-{0:D2}" -f $index) 50
            if ($null -eq $sample.startup -or $sample.startup.milliseconds -le 0) { throw "Missing startup sample: $mode $index" }
            $sample
        })
        $ordered = @($starts | ForEach-Object { $_.startup.milliseconds } | Sort-Object)
        $hostTimes = @($starts | ForEach-Object { $_.hostReportObservedMs } | Sort-Object)
        $left = [int][Math]::Floor(($ordered.Count - 1) / 2)
        $right = [int][Math]::Floor($ordered.Count / 2)
        $p95 = [int][Math]::Ceiling(.95 * $ordered.Count) - 1
        $summary.Modes[$mode] = [ordered]@{
            Completed = $ordered.Count
            MedianMs = [Math]::Round(($ordered[$left] + $ordered[$right]) / 2, 2)
            P95Ms = $ordered[$p95]
            HostMedianMs = [Math]::Round(($hostTimes[$left] + $hostTimes[$right]) / 2, 2)
            HostP95Ms = $hostTimes[$p95]
        }
        $summary | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $evidence 'summary.json')
        Write-Output "$mode $($ordered.Count) process starts"
    }
    if ($PhaseSeconds -gt 0) {
        $states = @(if ($ObservationState -eq 'Both') { 'foreground', 'background' } else { $ObservationState.ToLowerInvariant() })
        $action = if ($states.Count -eq 2) { [string]$PhaseSeconds } else { "$($states[0]):$PhaseSeconds" }
        $timeout = $states.Count * $PhaseSeconds + 90
        foreach ($mode in $selectedModes) {
            $state = Join-Path $evidence $mode
            $observed = Invoke-Sample $mode $action $state "$mode-observation" $timeout
            $valid = $true
            foreach ($phase in $states) {
                if ($observed[$phase].Count -lt 2) { throw "Missing $phase observation: $mode" }
                $offSamples = @($observed[$phase] | Where-Object {
                    $_.foregroundMaintenance -ne ($phase -eq 'foreground')
                }).Count
                $label = $phase.Substring(0, 1).ToUpperInvariant() + $phase.Substring(1)
                $summary.Modes[$mode]["${label}OffStateSamples"] = $offSamples
                $valid = $valid -and ($offSamples -eq 0)
                Write-Output "$mode $PhaseSeconds seconds observed in $phase with $offSamples off-state samples"
            }
            $summary.Modes[$mode]['Observed'] = $valid
            $summary | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $evidence 'summary.json')
        }
    }
} finally {
    if ($measurementDesktop) { $measurementDesktop.Dispose() }
}
