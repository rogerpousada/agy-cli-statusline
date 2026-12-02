# Uninstaller for Agy CLI Statusline on Windows PowerShell
$ErrorActionPreference = 'Stop'

$TargetDir = if ($env:LOCALAPPDATA) {
    Join-Path $env:LOCALAPPDATA 'agy-statusline'
} else {
    Join-Path $env:USERPROFILE '.local\share\agy-statusline'
}

Write-Host 'Removing scripts...'
foreach ($file in @('statusline.py', 'statusline.ps1', 'uninstall.ps1')) {
    $p = Join-Path $TargetDir $file
    if (Test-Path -LiteralPath $p) {
        Remove-Item -LiteralPath $p -Force
    }
}

if (Test-Path -LiteralPath $TargetDir) {
    $remaining = Get-ChildItem -LiteralPath $TargetDir -Force
    if ($null -eq $remaining -or $remaining.Count -eq 0) {
        Remove-Item -LiteralPath $TargetDir -Force
    }
}

$SettingsDir  = Join-Path $env:USERPROFILE '.gemini\antigravity-cli'
$SettingsFile = Join-Path $SettingsDir 'settings.json'
$SettingsBak  = Join-Path $SettingsDir 'settings.json.bak'

Write-Host 'Reverting settings changes...'
if (Test-Path -LiteralPath $SettingsBak) {
    Copy-Item -LiteralPath $SettingsBak -Destination $SettingsFile -Force
    Remove-Item -LiteralPath $SettingsBak -Force
} elseif (Test-Path -LiteralPath $SettingsFile) {
    $raw = Get-Content -LiteralPath $SettingsFile -Raw -Encoding UTF8
    if (-not [string]::IsNullOrWhiteSpace($raw)) {
        $parsed = $raw | ConvertFrom-Json
        if ($null -ne $parsed -and $null -ne $parsed.PSObject.Properties['statusLine']) {
            $parsed.statusLine.enabled = $false
            $jsonOut = ($parsed | ConvertTo-Json -Depth 10) + "`n"
            $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
            [System.IO.File]::WriteAllText($SettingsFile, $jsonOut, $utf8NoBom)
        }
    }
}

Write-Host 'Uninstall successful!'
