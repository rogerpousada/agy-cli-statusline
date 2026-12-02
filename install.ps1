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

$LocalPy        = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'statusline.py' } else { '' }
$LocalPs1       = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'statusline.ps1' } else { '' }
$LocalUninstall = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'uninstall.ps1' } else { '' }

$DestPy        = Join-Path $InstallDir 'statusline.py'
$DestPs1       = Join-Path $InstallDir 'statusline.ps1'
$DestUninstall = Join-Path $InstallDir 'uninstall.ps1'

if ($LocalPy -and (Test-Path -LiteralPath $LocalPy) -and (Test-Path -LiteralPath $LocalPs1) -and (Test-Path -LiteralPath $LocalUninstall)) {
    Copy-Item -LiteralPath $LocalPy        -Destination $DestPy        -Force
    Copy-Item -LiteralPath $LocalPs1       -Destination $DestPs1       -Force
    Copy-Item -LiteralPath $LocalUninstall -Destination $DestUninstall -Force
} else {
    $BaseUrl = 'https://raw.githubusercontent.com/rogerpousada/agy-cli-statusline/main'
    Invoke-WebRequest -Uri "$BaseUrl/statusline.py"  -OutFile $DestPy        -UseBasicParsing
    Invoke-WebRequest -Uri "$BaseUrl/statusline.ps1" -OutFile $DestPs1       -UseBasicParsing
    Invoke-WebRequest -Uri "$BaseUrl/uninstall.ps1" -OutFile $DestUninstall -UseBasicParsing
}

function Find-Python3 {
    foreach ($name in @('python3', 'python')) {
        $cmds = Get-Command $name -CommandType Application -All -ErrorAction SilentlyContinue
        foreach ($c in $cmds) {
            if (-not $c.Source -or $c.Source -like '*\WindowsApps\*') { continue }
            if ($c.Source -match '\s') { continue }
            try {
                $ver = & $c.Source -c "import sys; print(sys.version_info[0])" 2>$null
                if ($LASTEXITCODE -eq 0 -and $ver.Trim() -eq '3') {
                    return $c.Source
                }
            } catch {
            }
        }
    }
    return $null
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

$pyExe = Find-Python3
if ($pyExe -and ($DestPy -notmatch '\s')) {
    $StatuslineCmd = "$pyExe $DestPy"
} elseif ($DestPs1 -match '\s') {
    $expr = "'" + ($DestPs1 -replace "'", "''" -replace ' ', "'+[char]32+'") + "'"
    $StatuslineCmd = "powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command &($expr)"
} else {
    $StatuslineCmd = "powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $DestPs1"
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

Write-Host "Installation successful! ($StatuslineCmd)"
