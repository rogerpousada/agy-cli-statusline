# Agy CLI Statusline for Windows PowerShell (5.1+ and 7+)
$ErrorActionPreference = 'SilentlyContinue'

try {
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [Console]::InputEncoding = $utf8NoBom
    [Console]::OutputEncoding = $utf8NoBom
} catch {
}

# --- 1. Read JSON payload from stdin ---
$jsonPayload = ''
try {
    $jsonPayload = [Console]::In.ReadToEnd()
} catch {
    exit 0
}

if ([string]::IsNullOrWhiteSpace($jsonPayload)) {
    exit 0
}

try {
    $data = $jsonPayload | ConvertFrom-Json
} catch {
    exit 0
}

if ($null -eq $data) {
    exit 0
}

function Get-Prop {
    param($Obj, [string]$Name, $Default = $null)
    if ($null -eq $Obj) { return $Default }
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -eq $prop -or $null -eq $prop.Value) { return $Default }
    return $prop.Value
}

function Write-Utf8NoBom {
    param([string]$Path, [string]$Content, [switch]$Append)
    $enc = New-Object System.Text.UTF8Encoding($false)
    if ($Append) {
        [System.IO.File]::AppendAllText($Path, $Content, $enc)
    } else {
        [System.IO.File]::WriteAllText($Path, $Content, $enc)
    }
}

# --- 2. Paths & Optional Payload Capture ---
$defaultHome = if ($env:USERPROFILE) { $env:USERPROFILE } elseif ($env:HOME) { $env:HOME } else { $HOME }
$defaultLocalApp = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { Join-Path $defaultHome '.cache' }

$AgyCacheDir = if ($env:AGY_CACHE_DIR) { $env:AGY_CACHE_DIR } else { Join-Path $defaultLocalApp 'agy-statusline\cache' }
$AgyDebugFile = if ($env:AGY_STATUSLINE_DEBUG_FILE) { $env:AGY_STATUSLINE_DEBUG_FILE } else { Join-Path $AgyCacheDir 'payloads.jsonl' }
$AgyDebugFlag = if ($env:AGY_STATUSLINE_DEBUG_FLAG) { $env:AGY_STATUSLINE_DEBUG_FLAG } else { Join-Path (Split-Path -Parent $AgyDebugFile) 'debug.on' }
$AgySettingsFile = if ($env:AGY_SETTINGS_FILE) { $env:AGY_SETTINGS_FILE } else { Join-Path $defaultHome '.gemini\antigravity-cli\settings.json' }
$ClassicMode = ($env:AGY_CLASSIC_MODE -eq '1')

if ($env:AGY_STATUSLINE_DEBUG -eq '1' -or (Test-Path -LiteralPath $AgyDebugFlag)) {
    try {
        $debugDir = Split-Path -Parent $AgyDebugFile
        if ($debugDir -and -not (Test-Path -LiteralPath $debugDir)) {
            $null = New-Item -ItemType Directory -Path $debugDir -Force
        }
        $ts = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
        $entry = [ordered]@{ ts = $ts; payload = $data } | ConvertTo-Json -Compress -Depth 15
        Write-Utf8NoBom -Path $AgyDebugFile -Content ($entry + "`n") -Append
    } catch {
    }
}

# --- 3. Extract JSON Fields ---
$agentState = [string](Get-Prop $data 'agent_state' 'idle')
if ([string]::IsNullOrWhiteSpace($agentState)) { $agentState = 'idle' }

$modelObj = Get-Prop $data 'model' $null
$model = [string](Get-Prop $modelObj 'display_name' 'unknown')
if ([string]::IsNullOrWhiteSpace($model)) { $model = 'unknown' }

$permissionMode = [string](Get-Prop $data 'permission_mode' '')
if ([string]::IsNullOrWhiteSpace($permissionMode)) {
    $permissionMode = [string](Get-Prop $data 'cycle_mode' '')
}

$ctxObj = Get-Prop $data 'context_window' $null
$ctxRaw = Get-Prop $ctxObj 'used_percentage' 0
$ctxPct = [int][Math]::Floor([double]$ctxRaw)

$vcsObj = Get-Prop $data 'vcs' $null
$gitBranch = [string](Get-Prop $vcsObj 'branch' '')
$gitDirtyVal = Get-Prop $vcsObj 'dirty' $false
$gitDirty = ($gitDirtyVal -eq $true -or [string]$gitDirtyVal -eq 'true')

$cwd = [string](Get-Prop $data 'cwd' '')
if ([string]::IsNullOrWhiteSpace($cwd)) {
    $wsObj = Get-Prop $data 'workspace' $null
    $cwd = [string](Get-Prop $wsObj 'current_dir' '')
}

if ([string]::IsNullOrWhiteSpace($gitBranch) -and -not [string]::IsNullOrWhiteSpace($cwd) -and $cwd -ne 'null') {
    try {
        $inTree = & git --no-optional-locks -C $cwd rev-parse --is-inside-work-tree 2>$null
        if ($LASTEXITCODE -eq 0 -and $inTree -eq 'true') {
            $gitBranch = (& git --no-optional-locks -C $cwd branch --show-current 2>$null)
            if ([string]::IsNullOrWhiteSpace($gitBranch)) {
                $gitBranch = (& git --no-optional-locks -C $cwd rev-parse --short HEAD 2>$null)
            }
            $porcelain = (& git --no-optional-locks -C $cwd status --porcelain -uno 2>$null)
            $gitDirty = -not [string]::IsNullOrWhiteSpace(($porcelain -join ''))
        }
    } catch {
    }
}

$termWidthRaw = Get-Prop $data 'terminal_width' 80
$termWidth = 80
try {
    $termWidth = [int]$termWidthRaw
    if ($termWidth -le 0) { $termWidth = 80 }
} catch {
    $termWidth = 80
}

$taskCount = [int](Get-Prop $data 'task_count' 0)
$subagentCount = 0
$subagents = Get-Prop $data 'subagents' $null
if ($null -ne $subagents) {
    foreach ($sa in $subagents) {
        $st = [string](Get-Prop $sa 'status' '')
        if ($st -eq 'running' -or $st -eq 'active') {
            $subagentCount++
        }
    }
}

# --- Orchestrator Role Resolution ---
function Shorten-OrchModel {
    param([string]$Name)
    $m = $Name
    if ($m -match '^(?i)(Gemini\s+4|Gemini|Claude)\s+(.+)$') {
        $m = $Matches[2]
    }
    if ($m -match '(?i)^(.*)\(Medium\)(.*)$') {
        $m = "$($Matches[1])(Med)$($Matches[2])"
    }
    return $m
}

$quotaModel = $model
if ($model -match '^[Oo]rchestrator') {
    $orchPlanner = ''
    $orchExecutor = ''

    $payloadOrch = Get-Prop $data 'orchestrator' $null
    if ($null -ne $payloadOrch) {
        $orchPlanner = [string](Get-Prop $payloadOrch 'planner' '')
        $orchExecutor = [string](Get-Prop $payloadOrch 'executor' '')
    }

    if (([string]::IsNullOrWhiteSpace($orchPlanner) -or [string]::IsNullOrWhiteSpace($orchExecutor)) -and (Test-Path -LiteralPath $AgySettingsFile)) {
        try {
            $settingsObj = (Get-Content -LiteralPath $AgySettingsFile -Raw -Encoding UTF8) | ConvertFrom-Json
            $settingsOrch = Get-Prop $settingsObj 'orchestrator' $null
            if ($null -ne $settingsOrch) {
                if ([string]::IsNullOrWhiteSpace($orchPlanner)) {
                    $orchPlanner = [string](Get-Prop $settingsOrch 'planner' '')
                }
                if ([string]::IsNullOrWhiteSpace($orchExecutor)) {
                    $orchExecutor = [string](Get-Prop $settingsOrch 'executor' '')
                }
            }
        } catch {
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($orchPlanner) -and -not [string]::IsNullOrWhiteSpace($orchExecutor)) {
        $orchArrow = if ($ClassicMode) { '->' } else { ([char]0x2192).ToString() }
        $model = "Orch: $(Shorten-OrchModel $orchPlanner) $orchArrow $(Shorten-OrchModel $orchExecutor)"
        if ($permissionMode.ToLowerInvariant() -eq 'plan') {
            $quotaModel = $orchPlanner
        } else {
            $quotaModel = $orchExecutor
        }
    }
}

# --- Dynamic Quota Bucket Resolution ---
$quotaObj = Get-Prop $data 'quota' $null
function Resolve-QuotaBucket {
    param([string]$WindowRegex, [string]$FamilyRegex, [string]$ExcludeRegex = '')
    if ($null -eq $quotaObj) { return $null }
    foreach ($prop in $quotaObj.PSObject.Properties) {
        $k = [string]$prop.Name
        $v = $prop.Value
        if ($null -eq $v) { continue }
        $remFrac = Get-Prop $v 'remaining_fraction' $null
        if ($null -eq $remFrac) { continue }
        if ($k -match "(?i)$WindowRegex" -and $k -match "(?i)$FamilyRegex") {
            if ($ExcludeRegex -ne '' -and $k -match "(?i)$ExcludeRegex") { continue }
            $remPct = [int][Math]::Floor([double]$remFrac * 100.0)
            $rstSec = Get-Prop $v 'reset_in_seconds' ''
            return [pscustomobject]@{
                Key = $k
                Raw = [string]$remFrac
                Rem = $remPct
                Rst = [string]$rstSec
            }
        }
    }
    return $null
}

$bucket5h = $null
$bucketWk = $null
if ($quotaModel -match '(?i)argon') {
    $bucket5h = Resolve-QuotaBucket '5h$' 'argon'
    $bucketWk = Resolve-QuotaBucket '(weekly|7d|wk)$' 'argon'
    if ($null -eq $bucket5h -and $null -eq $bucketWk) {
        $bucket5h = Resolve-QuotaBucket '5h$' '^gemini' 'argon'
        $bucketWk = Resolve-QuotaBucket '(weekly|7d|wk)$' '^gemini' 'argon'
    } elseif ($null -eq $bucketWk) {
        $bucketWk = Resolve-QuotaBucket '(weekly|7d|wk)$' '^gemini' 'argon'
    }
} elseif ($quotaModel -match '(?i)(gemini|carbon|hydrogen|neon)') {
    $bucket5h = Resolve-QuotaBucket '5h$' '^gemini' 'argon'
    $bucketWk = Resolve-QuotaBucket '(weekly|7d|wk)$' '^gemini' 'argon'
} else {
    $bucket5h = Resolve-QuotaBucket '5h$' '^3p' 'argon|gemini'
    $bucketWk = Resolve-QuotaBucket '(weekly|7d|wk)$' '^3p' 'argon|gemini'
}

# --- Quota Staleness & Burn-Rate Projection ---
$sessionId = [string](Get-Prop $data 'session_id' 'default')
if ([string]::IsNullOrWhiteSpace($sessionId)) { $sessionId = 'default' }

$totalIn = [double](Get-Prop $ctxObj 'total_input_tokens' 0)
$totalOut = [double](Get-Prop $ctxObj 'total_output_tokens' 0)
$currTokens = [int64][Math]::Floor($totalIn + $totalOut)

$nowTs = [int64][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
if ($env:AGY_STATUSLINE_NOW -and $env:AGY_STATUSLINE_NOW -match '^\d+$') {
    $nowTs = [int64]$env:AGY_STATUSLINE_NOW
}

$staleThreshold = 120
if ($env:AGY_QUOTA_STALE_SECONDS -and $env:AGY_QUOTA_STALE_SECONDS -match '^\d+$') {
    $staleThreshold = [int]$env:AGY_QUOTA_STALE_SECONDS
}

$quotaStateFile = if ($env:AGY_QUOTA_STATE_FILE) { $env:AGY_QUOTA_STATE_FILE } else { Join-Path $AgyCacheDir 'quota-state.json' }
$isActiveTurn = ($agentState -eq 'thinking' -or $agentState -eq 'working' -or $agentState -eq 'running')

function Update-AndProjectQuota {
    param($Bucket)
    if ($null -eq $Bucket) {
        return [pscustomobject]@{ Age = 0; Eff = $null; Proj = $false }
    }

    $skey = "${sessionId}:$($Bucket.Key)"
    $stateMap = @{}
    if (Test-Path -LiteralPath $quotaStateFile) {
        try {
            $parsed = (Get-Content -LiteralPath $quotaStateFile -Raw -Encoding UTF8) | ConvertFrom-Json
            if ($null -ne $parsed) {
                foreach ($p in $parsed.PSObject.Properties) {
                    $stateMap[$p.Name] = $p.Value
                }
            }
        } catch {
            $stateMap = @{}
        }
    }

    $existing = if ($stateMap.ContainsKey($skey)) { $stateMap[$skey] } else { $null }
    $snapRaw = if ($null -ne $existing) { [string](Get-Prop $existing 'raw' '') } else { '' }
    $snapRem = if ($null -ne $existing) { Get-Prop $existing 'rem' $null } else { $null }
    $snapTs = if ($null -ne $existing) { Get-Prop $existing 'ts' $null } else { $null }
    $snapTok = if ($null -ne $existing) { [int64](Get-Prop $existing 'tokens' 0) } else { [int64]0 }
    $prevRaw = if ($null -ne $existing) { Get-Prop $existing 'prev_raw' $null } else { $null }
    $prevRem = if ($null -ne $existing) { Get-Prop $existing 'prev_rem' $null } else { $null }
    $prevTs = if ($null -ne $existing) { Get-Prop $existing 'prev_ts' $null } else { $null }
    $prevTok = if ($null -ne $existing) { [int64](Get-Prop $existing 'prev_tokens' 0) } else { [int64]0 }
    $activeTs = if ($null -ne $existing) { Get-Prop $existing 'active_ts' $null } else { $null }

    $validSnapTs = ($null -ne $snapTs -and [string]$snapTs -match '^\d+$')
    $validActiveTs = ($null -ne $activeTs -and [string]$activeTs -match '^\d+$')
    $needWrite = $false

    if ([string]::IsNullOrEmpty($snapRaw) -or $snapRaw -ne $Bucket.Raw -or -not $validSnapTs) {
        $prevRaw = if ($null -ne $existing) { Get-Prop $existing 'raw' $null } else { $null }
        $prevRem = $snapRem
        $prevTs = $snapTs
        $prevTok = $snapTok
        $snapRaw = $Bucket.Raw
        $snapRem = $Bucket.Rem
        $snapTs = $nowTs
        $snapTok = $currTokens
        $activeTs = if ($isActiveTurn) { $nowTs } else { $null }
        $validActiveTs = $isActiveTurn
        $needWrite = $true
    } elseif ($isActiveTurn) {
        if (-not $validActiveTs) {
            $activeTs = $nowTs
            $validActiveTs = $true
            $needWrite = $true
        }
    } elseif ($null -ne $activeTs) {
        $activeTs = $null
        $validActiveTs = $false
        $needWrite = $true
    }

    if ($needWrite) {
        $stateMap[$skey] = [ordered]@{
            raw         = $snapRaw
            rem         = [int]$snapRem
            ts          = [int64]$snapTs
            tokens      = [int64]$snapTok
            prev_raw    = $prevRaw
            prev_rem    = $prevRem
            prev_ts     = $prevTs
            prev_tokens = [int64]$prevTok
            active_ts   = if ($validActiveTs) { [int64]$activeTs } else { $null }
        }

        try {
            $stDir = Split-Path -Parent $quotaStateFile
            if ($stDir -and -not (Test-Path -LiteralPath $stDir)) {
                $null = New-Item -ItemType Directory -Path $stDir -Force
            }
            $jsonOut = ($stateMap | ConvertTo-Json -Compress -Depth 6) + "`n"
            Write-Utf8NoBom -Path $quotaStateFile -Content $jsonOut
        } catch {
        }
    }

    $age = [int64]0
    if ($isActiveTurn -and $validActiveTs) {
        $age = [int64]($nowTs - [int64]$activeTs)
        if ($age -lt 0) { $age = 0 }
    }

    $effRem = [int]$Bucket.Rem
    $isProj = $false
    if ($isActiveTurn -and $age -ge $staleThreshold) {
        if ($null -ne $prevRem -and $null -ne $prevTs -and ([string]$prevRem -match '^\d+$') -and ([string]$prevTs -match '^\d+$')) {
            $pRem = [int]$prevRem
            $pTs = [int64]$prevTs
            $sTs = [int64]$snapTs
            if ($pRem -gt $Bucket.Rem -and $sTs -gt $pTs) {
                $deltaRem = $pRem - $Bucket.Rem
                $deltaTs = $sTs - $pTs
                $dropTime = [int][Math]::Floor(($deltaRem * $age) / $deltaTs)
                $dropTok = 0
                if ($snapTok -gt $prevTok -and $currTokens -gt $snapTok) {
                    $dropTok = [int][Math]::Floor(($deltaRem * ($currTokens - $snapTok)) / ($snapTok - $prevTok))
                }
                $drop = [Math]::Max($dropTime, $dropTok)
                if ($drop -gt 0) {
                    $effRem = [Math]::Max(0, $Bucket.Rem - $drop)
                    $isProj = $true
                }
            }
        }
    }

    return [pscustomobject]@{ Age = $age; Eff = $effRem; Proj = $isProj }
}

$q5hState = Update-AndProjectQuota $bucket5h
$qwkState = Update-AndProjectQuota $bucketWk

# --- 4. Theming & Colors (PS 5.1 compatible via [char]27) ---
$ESC = [char]27
$C_RESET       = "$ESC[0m"
$C_BLINK       = "$ESC[5m"
$C_FG_READY    = "$ESC[38;2;183;204;133m"
$C_FG_THINKING = "$ESC[38;2;229;192;123m"
$C_FG_WORKING  = "$ESC[38;2;97;175;239m"
$C_FG_AGY      = "$ESC[38;2;198;120;221m"
$C_FG_DIM      = "$ESC[38;5;238m"
$C_FG_GRAY     = "$ESC[38;5;245m"
$C_FG_WARN     = "$ESC[38;5;214m"
$C_FG_CRIT     = "$ESC[38;5;196m"
$DIV           = ' | '

function Draw-Bar {
    param([int]$Pct, [int]$Size)
    $filled = [int][Math]::Floor(($Pct * $Size) / 100.0)
    $fullChar = [char]0x2588   # █
    $emptyChar = [char]0x2591  # ░
    $bar = ''
    for ($i = 0; $i -lt $Size; $i++) {
        if ($i -lt $filled) { $bar += $fullChar } else { $bar += $emptyChar }
    }
    return $bar
}

function Format-Reset {
    param([string]$SecStr)
    if ([string]::IsNullOrWhiteSpace($SecStr) -or $SecStr -notmatch '^\d+$') { return '' }
    $sec = [int64]$SecStr
    if ($sec -le 0) { return '' }
    $d = [int][Math]::Floor($sec / 86400)
    $rem = $sec % 86400
    $h = [int][Math]::Floor($rem / 3600)
    $rem = $rem % 3600
    $m = [int][Math]::Floor($rem / 60)
    if ($d -gt 0) {
        if ($h -gt 0) { return "${d}d ${h}h" } else { return "${d}d" }
    } elseif ($h -gt 0) {
        if ($m -gt 0) { return "${h}h ${m}m" } else { return "${h}h" }
    } elseif ($m -gt 0) {
        return "${m}m"
    } else {
        return '<1m'
    }
}

function Format-Cwd {
    param([string]$PathStr)
    $ellipsis = if ($ClassicMode) { '...' } else { ([char]0x2026).ToString() }
    $p = $PathStr.Trim()
    $pNorm = $p -replace '\\', '/'
    while ($pNorm.Length -gt 1 -and $pNorm.EndsWith('/') -and $pNorm -notmatch '^[A-Za-z]:/$') {
        $pNorm = $pNorm.Substring(0, $pNorm.Length - 1)
    }

    $homeRaw = if ($env:USERPROFILE) { $env:USERPROFILE } elseif ($env:HOME) { $env:HOME } else { '' }
    $homeNorm = ($homeRaw -replace '\\', '/').TrimEnd('/')

    if (-not [string]::IsNullOrWhiteSpace($homeNorm) -and $homeNorm -ne '/') {
        if ($pNorm.Equals($homeNorm, [System.StringComparison]::OrdinalIgnoreCase)) {
            return '~'
        } elseif ($pNorm.StartsWith("$homeNorm/", [System.StringComparison]::OrdinalIgnoreCase)) {
            $pNorm = '~' + $pNorm.Substring($homeNorm.Length)
        }
    }

    if ($pNorm -eq '/' -or $pNorm -eq '~') {
        return $pNorm
    }

    $prefix = ''
    $rest = $pNorm
    if ($pNorm.StartsWith('~/')) {
        $prefix = '~/'
        $rest = $pNorm.Substring(2)
    } elseif ($pNorm -match '^([A-Za-z]:)/(.*)$') {
        $prefix = "$($Matches[1])/"
        $rest = $Matches[2]
    } elseif ($pNorm.StartsWith('/')) {
        $prefix = '/'
        $rest = $pNorm.Substring(1)
    }

    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($seg in ($rest -split '/')) {
        if (-not [string]::IsNullOrWhiteSpace($seg)) {
            $parts.Add($seg)
        }
    }

    $count = $parts.Count
    if ($count -eq 0) {
        if ($prefix -eq '/' -or $prefix -match '^[A-Za-z]:/$') { return $prefix }
        return $prefix.TrimEnd('/')
    } elseif ($count -eq 1) {
        return "$prefix$($parts[0])"
    } elseif ($count -eq 2) {
        return "$prefix$($parts[0])/$($parts[1])"
    } else {
        return "$ellipsis/$($parts[$count - 2])/$($parts[$count - 1])"
    }
}

# --- 5. Icon Definitions (Universal Font-Safe & Classic Mode Support) ---
if ($ClassicMode) {
    $ICON_STATUS_IDLE     = '[IDLE]'
    $ICON_STATUS_THINKING = '[THINK]'
    $ICON_STATUS_WORKING  = '[RUN]'
    $ICON_STATUS_BLOCKED  = '[BLOCK]'
    $ICON_MODEL           = '[MDL]'
    $ICON_CWD             = '[DIR]'
    $ICON_GIT_BRANCH      = '[GIT]'
    $ICON_GIT_DIRTY       = '*'
    $ICON_CTX             = '[CTX]'
    $ICON_SUBAGENTS       = '[SUB]'
    $ICON_TASKS           = '[TSK]'
    $ICON_QUOTA_RESET     = ' '
    $ICON_QUOTA_STALE     = '~'
} else {
    $dot = ([char]0x25CF).ToString()      # ●
    $diamond = ([char]0x25C6).ToString()  # ◆
    $square = ([char]0x25AA).ToString()   # ▪
    $middot = ([char]0x00B7).ToString()   # ·
    $ICON_STATUS_IDLE     = $dot
    $ICON_STATUS_THINKING = $dot
    $ICON_STATUS_WORKING  = $dot
    $ICON_STATUS_BLOCKED  = $dot
    $ICON_MODEL           = $diamond
    $ICON_CWD             = $square
    $ICON_GIT_BRANCH      = 'git:'
    $ICON_GIT_DIRTY       = '*'
    $ICON_CTX             = 'ctx'
    $ICON_SUBAGENTS       = 'sub:'
    $ICON_TASKS           = 'tsk:'
    $ICON_QUOTA_RESET     = $middot
    $ICON_QUOTA_STALE     = '~'
}

# --- 6. Segment Assembly & Line Packing ---
$segments = New-Object System.Collections.Generic.List[string]

# 1. Status Indicator
switch ($agentState) {
    { $_ -eq 'idle' -or $_ -eq 'ready' } {
        $segments.Add("${C_FG_DIM}${ICON_STATUS_IDLE}${C_RESET}")
    }
    'thinking' {
        $segments.Add("${C_BLINK}${C_FG_THINKING}${ICON_STATUS_THINKING}${C_RESET}")
    }
    { $_ -eq 'working' -or $_ -eq 'running' } {
        $segments.Add("${C_BLINK}${C_FG_WORKING}${ICON_STATUS_WORKING}${C_RESET}")
    }
    'blocked' {
        $segments.Add("${C_BLINK}${C_FG_CRIT}${ICON_STATUS_BLOCKED}${C_RESET}")
    }
    default {
        $segments.Add("${C_FG_DIM}${ICON_STATUS_IDLE}${C_RESET}")
    }
}

# 2. App Name
$segments.Add("${C_FG_AGY}Agy CLI${C_RESET}")

# 3. Model
$segments.Add("${C_FG_WORKING}${ICON_MODEL} ${model}${C_RESET}")

# 4. Working Directory
if (-not [string]::IsNullOrWhiteSpace($cwd) -and $cwd -ne 'null') {
    $cwdDisplay = Format-Cwd $cwd
    $segments.Add("${C_FG_GRAY}${ICON_CWD} ${cwdDisplay}${C_RESET}")
}

# 5. Git
if (-not [string]::IsNullOrWhiteSpace($gitBranch) -and $gitBranch -ne 'null') {
    if ($gitDirty) {
        $segments.Add("${C_FG_GRAY}${ICON_GIT_BRANCH} ${gitBranch} ${C_FG_WARN}${ICON_GIT_DIRTY}${C_RESET}")
    } else {
        $segments.Add("${C_FG_GRAY}${ICON_GIT_BRANCH} ${gitBranch}${C_RESET}")
    }
}

# 6. Context
$ctxColor = $C_FG_GRAY
if ($ctxPct -ge 90) { $ctxColor = $C_FG_CRIT }
elseif ($ctxPct -ge 75) { $ctxColor = $C_FG_WARN }
$ctxBar = Draw-Bar -Pct $ctxPct -Size 5
$segments.Add("${C_FG_GRAY}${ICON_CTX}: ${ctxColor}${ctxBar} ${ctxPct}%${C_RESET}")

# 7. Workers
if ($subagentCount -gt 0 -or $taskCount -gt 0) {
    $workers = ''
    if ($subagentCount -gt 0) { $workers += "${ICON_SUBAGENTS} ${subagentCount}" }
    if ($taskCount -gt 0) {
        if ($workers -ne '') { $workers += ' ' }
        $workers += "${ICON_TASKS} ${taskCount}"
    }
    $segments.Add("${C_FG_THINKING}${workers}${C_RESET}")
}

# 8. Quota 5H
if ($null -ne $bucket5h) {
    $q5hVal = if ($null -ne $q5hState.Eff) { [int]$q5hState.Eff } else { [int]$bucket5h.Rem }
    $q5hPrefix = if ($q5hState.Proj) { '~' } else { '' }
    $q5hColor = $C_FG_READY
    if ($q5hVal -le 15) { $q5hColor = $C_FG_CRIT }
    elseif ($q5hVal -le 40) { $q5hColor = $C_FG_WARN }
    $q5Content = "${C_FG_GRAY}5H: ${q5hColor}${q5hPrefix}${q5hVal}%${C_RESET}"
    if ($isActiveTurn -and $q5hState.Age -ge $staleThreshold) {
        $staleFmt = Format-Reset ([string]$q5hState.Age)
        if ($staleFmt -ne '') { $q5Content += "${C_FG_WARN} ${ICON_QUOTA_STALE}${staleFmt}${C_RESET}" }
    }
    $rstFmt = Format-Reset $bucket5h.Rst
    if ($rstFmt -ne '') { $q5Content += "${C_FG_GRAY} ${ICON_QUOTA_RESET} ${rstFmt}${C_RESET}" }
    $segments.Add($q5Content)
} elseif ($null -ne $bucketWk) {
    $segments.Add("${C_FG_GRAY}5H: N/A${C_RESET}")
}

# 9. Quota 7D
if ($null -ne $bucketWk) {
    $qwkVal = if ($null -ne $qwkState.Eff) { [int]$qwkState.Eff } else { [int]$bucketWk.Rem }
    $qwkPrefix = if ($qwkState.Proj) { '~' } else { '' }
    $qwkColor = $C_FG_READY
    if ($qwkVal -le 15) { $qwkColor = $C_FG_CRIT }
    elseif ($qwkVal -le 40) { $qwkColor = $C_FG_WARN }
    $qwkContent = "${C_FG_GRAY}7D: ${qwkColor}${qwkPrefix}${qwkVal}%${C_RESET}"
    if ($isActiveTurn -and $qwkState.Age -ge $staleThreshold) {
        $staleFmt = Format-Reset ([string]$qwkState.Age)
        if ($staleFmt -ne '') { $qwkContent += "${C_FG_WARN} ${ICON_QUOTA_STALE}${staleFmt}${C_RESET}" }
    }
    $rstFmt = Format-Reset $bucketWk.Rst
    if ($rstFmt -ne '') { $qwkContent += "${C_FG_GRAY} ${ICON_QUOTA_RESET} ${rstFmt}${C_RESET}" }
    $segments.Add($qwkContent)
}

# Fallback Quota N/A
if ($null -eq $bucket5h -and $null -eq $bucketWk) {
    $segments.Add("${C_FG_GRAY}N/A${C_RESET}")
}

# --- Dynamic Line Wrapping ---
function Get-VisibleLength {
    param([string]$Text)
    $clean = $Text -replace "\x1b\[[0-9;]*m", ''
    return $clean.Length
}

$out = ''
$currentLen = 0
$divLen = $DIV.Length

foreach ($seg in $segments) {
    $segLen = Get-VisibleLength $seg
    if ($currentLen -eq 0) {
        $out += $seg
        $currentLen = $segLen
    } else {
        if (($currentLen + $divLen + $segLen) -gt $termWidth) {
            $out += "`n$seg"
            $currentLen = $segLen
        } else {
            $out += "${C_FG_GRAY}${DIV}${C_RESET}${seg}"
            $currentLen = $currentLen + $divLen + $segLen
        }
    }
}

[Console]::Out.WriteLine($out)
exit 0
