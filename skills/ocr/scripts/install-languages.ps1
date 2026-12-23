# install-languages.ps1 - Install Windows OCR language packs.
#
# Adds the "Language.OCR" capability for the requested BCP-47 tags via
# Add-WindowsCapability (downloads from Windows Update). Re-launches
# itself elevated (a UAC prompt appears) when not running as admin.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File install-languages.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File install-languages.ps1 -Languages "en-US,ja-JP"
#
# This file is intentionally pure ASCII (Windows PowerShell 5.1 reads
# .ps1 without a BOM as the system ANSI codepage).
param(
    [string]$Languages = "en-US",
    [string]$LogFile = ""
)

$ErrorActionPreference = 'Stop'

if (-not $LogFile) {
    $LogFile = Join-Path $env:TEMP ("ocr-install-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + ".log")
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    $scriptPath = $MyInvocation.MyCommand.Path
    $argList = "-NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`" -Languages `"$Languages`" -LogFile `"$LogFile`""
    Write-Host "Requesting administrator privileges (a UAC prompt will appear)..."
    try {
        Start-Process powershell.exe -Verb RunAs -ArgumentList $argList -Wait -ErrorAction Stop | Out-Null
    } catch {
        Write-Error "Elevation declined or failed: $($_.Exception.Message)"
        exit 1
    }
    Write-Host "Install finished. Log: $LogFile"
    if (Test-Path $LogFile) { Get-Content $LogFile }
    exit 0
}

# ---- elevated from here ----

# A previous attempt may have hung on a stalled Windows Update download.
# Kill stale installers before retrying so a fresh DISM session starts
# clean (DISM is transactional and safe to abandon).
Write-Host "Cleaning up any stale installers from a previous attempt..."
taskkill /F /IM DismHost.exe 2>$null | Out-Null
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object {
    $_.CommandLine -like '*install-languages.ps1*' -and $_.ProcessId -ne $PID
} | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Seconds 2

foreach ($lang in ($Languages -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
    $cap = "Language.OCR~~~$($lang)~0.0.1.0"
    Add-Content -Path $LogFile -Value ("Installing $cap ...")
    Write-Host "Installing $cap ..."
    try {
        Add-WindowsCapability -Online -Name $cap | Out-Null
        Add-Content -Path $LogFile -Value ("OK: $lang OCR installed.")
        Write-Host "OK: $lang OCR installed."
    } catch {
        Add-Content -Path $LogFile -Value ("FAILED: " + $_.Exception.Message)
        Write-Host "FAILED: $($_.Exception.Message)"
    }
}
Add-Content -Path $LogFile -Value "DONE"
Write-Host "Done."
