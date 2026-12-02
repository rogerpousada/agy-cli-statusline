# Installer for Agy CLI Statusline on Windows PowerShell
$ErrorActionPreference = 'Stop'

$InstallDir = if ($env:LOCALAPPDATA) {
    Join-Path $env:LOCALAPPDATA 'agy-statusline'
} else {
    Join-Path $env:USERPROFILE '.local\share\agy-statusline'
}

if (-not (Test-Path -LiteralPath $InstallDir)) {
    $null = New-Item -ItemType Directory -Path $InstallDir -Force
}

$LocalStatusline = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'statusline.ps1' } else { '' }
$LocalUninstall  = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'uninstall.ps1' } else { '' }

$DestStatusline = Join-Path $InstallDir 'statusline.ps1'
$DestUninstall  = Join-Path $InstallDir 'uninstall.ps1'

if ($LocalStatusline -and (Test-Path -LiteralPath $LocalStatusline) -and (Test-Path -LiteralPath $LocalUninstall)) {
    Copy-Item -LiteralPath $LocalStatusline -Destination $DestStatusline -Force
    Copy-Item -LiteralPath $LocalUninstall  -Destination $DestUninstall  -Force
} else {
    $BaseUrl = 'https://raw.githubusercontent.com/rogerpousada/agy-cli-statusline/main'
    Invoke-WebRequest -Uri "$BaseUrl/statusline.ps1" -OutFile $DestStatusline -UseBasicParsing
    Invoke-WebRequest -Uri "$BaseUrl/uninstall.ps1" -OutFile $DestUninstall  -UseBasicParsing
}

$SettingsDir  = Join-Path $env:USERPROFILE '.gemini\antigravity-cli'
$SettingsFile = Join-Path $SettingsDir 'settings.json'
$SettingsBak  = Join-Path $SettingsDir 'settings.json.bak'

if (-not (Test-Path -LiteralPath $SettingsDir)) {
    $null = New-Item -ItemType Directory -Path $SettingsDir -Force
}

$settingsMap = [ordered]@{}
if (Test-Path -LiteralPath $SettingsFile) {
    Copy-Item -LiteralPath $SettingsFile -Destination $SettingsBak -Force
    $raw = Get-Content -LiteralPath $SettingsFile -Raw -Encoding UTF8
    if (-not [string]::IsNullOrWhiteSpace($raw)) {
        $parsed = $raw | ConvertFrom-Json
        if ($null -ne $parsed) {
            foreach ($prop in $parsed.PSObject.Properties) {
                $settingsMap[$prop.Name] = $prop.Value
            }
        }
    }
}

if ($DestStatusline -match '\s') {
    $expr = "'" + ($DestStatusline -replace "'", "''" -replace ' ', "'+[char]32+'") + "'"
    $StatuslineCmd = "powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command &($expr)"
} else {
    $StatuslineCmd = "powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $DestStatusline"
}
$settingsMap['altScreenMode'] = 'always'
$settingsMap['showThinking']  = $true
$settingsMap['statusLine']    = [ordered]@{
    type    = 'command'
    command = $StatuslineCmd
    enabled = $true
}

$jsonOut = ($settingsMap | ConvertTo-Json -Depth 10) + "`n"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($SettingsFile, $jsonOut, $utf8NoBom)

Write-Host 'Installation successful!'
