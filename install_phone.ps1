# Helper script to install the updated build to Samsung device (SM-G960U1)
$ErrorActionPreference = "Stop"

$deviceId = "4659424446553398"
$deviceIp = "172.16.125.134:5555"
$apkPath = Join-Path $PSScriptRoot "build\app\outputs\flutter-apk\app-debug.apk"
$adb = if (Test-Path "F:\dev\android-sdk\platform-tools\adb.exe") { "F:\dev\android-sdk\platform-tools\adb.exe" } else { "adb" }

if (-not (Test-Path $apkPath)) {
    Write-Error "APK not found at $apkPath."
    exit 1
}

Write-Host "Checking device connection using $adb..."
$target = $null
for ($i = 0; $i -lt 10; $i++) {
    if ($deviceIp) {
        & $adb connect $deviceIp | Out-Null
    }
    $devicesOut = (& $adb devices | Out-String)
    Write-Host $devicesOut
    if ($devicesOut -match "$deviceId\s+device") {
        $target = $deviceId
        break
    } elseif ($deviceIp -and $devicesOut -match "$deviceIp\s+device") {
        $target = $deviceIp
        break
    }
    Start-Sleep -Seconds 2
}

if (-not $target) {
    Write-Warning "Device $deviceId is not in 'device' state."
    exit 1
}

if ($target -notmatch ':') {
    Write-Host "Device ready on USB. Checking Wi-Fi ADB support..."
    try {
        & $adb -s $target tcpip 5555 | Out-Null
        $ipOutput = (& $adb -s $target shell ip addr show wlan0 2>$null | Out-String)
        if ($ipOutput -match 'inet\s+(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})') {
            $wifiTarget = "$($Matches[1]):5555"
            Write-Host "Detected phone on Wi-Fi at $wifiTarget. Connecting..."
            & $adb connect $wifiTarget | Out-Null
            Start-Sleep -Seconds 2
            $devicesOut = (& $adb devices | Out-String)
            if ($devicesOut -match "$([regex]::Escape($wifiTarget))\s+device") {
                Write-Host "Switching to Wi-Fi target $wifiTarget to avoid USB buffer drops!"
                $target = $wifiTarget
            }
        }
    } catch {
        Write-Host "Wi-Fi ADB setup skipped: $_"
    }
}

Write-Host "Keeping device awake..."
& $adb -s $target shell svc power stayon true

try {
    Write-Host "Checking storage on $target..."
    & $adb -s $target shell df -h /data

    $remotePath = "/data/local/tmp/app-debug.apk"
    Write-Host "Cleaning remote tmp location..."
    & $adb -s $target shell rm -f $remotePath

    Write-Host "Pushing APK to $remotePath..."
    & $adb -s $target push $apkPath $remotePath
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to push APK to device."
    }

    Write-Host "Installing APK on device..."
    & $adb -s $target shell pm install -r -d $remotePath
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to install APK via pm install."
    }

    Write-Host "Cleaning up remote temp APK..."
    & $adb -s $target shell rm -f $remotePath

    Write-Host "Launching UKO Movies..."
    & $adb -s $target shell monkey -p ke.co.uko.uko_movies -c android.intent.category.LAUNCHER 1
    Write-Host "App launched successfully!"
} finally {
    Write-Host "Restoring device sleep settings..."
    & $adb -s $target shell svc power stayon false
}
