#Requires -Version 5.1
<#
.SYNOPSIS
    MuMuPlayer Global 去廣告自動化（不修改任何 exe / dll，不影響官方更新）。

.DESCRIPTION
    處理三類廣告：
      1. 啟動畫面廣告：清空 startupImage 快取並禁止寫入（全域設定，所有執行個體共用）。
      2. 桌面搜尋列、輪播廣告、精選遊戲與 MuMu 商店圖示：對 user 0 解除安裝 com.mumu.store。
      3. 「小工具」資料夾中推廣用的預留位置圖示（mumu_item_type=1000）與第一頁的空位：
         清理 Lawnchair 桌面資料庫，並把圖示往前移動補齊空位（需要 Root）。

    正在執行且 Root 關閉的執行個體，預設不處理第 3 項；加上 -AllowRestart 才會重新啟動並暫時開啟 Root。
    已停止的執行個體會被暫時啟動，處理完畢後關閉，Root 設定也會恢復原本的值。

.PARAMETER Index
    目標執行個體：running（預設，所有執行中的執行個體）、all（全部執行個體，包含已停止的執行個體）、
    none（只處理啟動畫面廣告），或以逗號分隔的編號，例如 1,2,3。

.PARAMETER Revert
    還原：解除 startupImage 寫入限制，並對目標執行個體重新啟用 com.mumu.store。

.PARAMETER SkipDesktop
    不處理桌面資料庫（第 3 項）。

.PARAMETER SkipStartupImage
    不處理啟動畫面廣告（第 1 項）。

.PARAMETER AllowRestart
    允許重新啟動正在執行且 Root 關閉的執行個體，以便暫時開啟 Root 並處理第 3 項。

.EXAMPLE
    .\MuMuAdClean.ps1
    .\MuMuAdClean.ps1 -Index 4
    .\MuMuAdClean.ps1 -Index all -AllowRestart
    .\MuMuAdClean.ps1 -Revert -Index 1,2
#>
param(
    [string]$Index = 'running',
    [switch]$Revert,
    [switch]$SkipDesktop,
    [switch]$SkipStartupImage,
    [switch]$AllowRestart
)

$ErrorActionPreference = 'Continue'
try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
} catch {
}

$StorePackage = 'com.mumu.store'
$RemoteScript = '/data/local/tmp/mumu_adclean.sh'

# 裝置端腳本：$1 = clean | revert，$2 = 1（處理桌面資料庫）| 0
$DeviceScript = @'
#!/system/bin/sh
MODE="$1"
DESKTOP="$2"
PKG="com.mumu.store"
HOME_PKG="app.lawnchair"
DB_DIR="/data/user/0/${HOME_PKG}/databases"
# 記錄原本的前景視窗，避免把執行中的遊戲切到背景
FOCUS=$(dumpsys window | grep mCurrentFocus)

restart_home() {
    am force-stop "$HOME_PKG"
    case "$FOCUS" in
        *"$HOME_PKG"*)
            am start -a android.intent.action.MAIN -c android.intent.category.HOME > /dev/null 2>&1
            ;;
    esac
}

is_installed() {
    dumpsys package "$PKG" | grep -q "User 0:.*installed=true"
}

if [ "$MODE" = "revert" ]; then
    cmd package install-existing "$PKG" > /dev/null 2>&1
    restart_home
    if is_installed; then
        echo "STORE=installed"
    else
        echo "STORE=missing"
    fi
    exit 0
fi

# 1. 對 user 0 解除安裝 MuMu 商店（不修改系統分割區，可以用 install-existing 還原）
if is_installed; then
    pm uninstall --user 0 "$PKG" > /dev/null 2>&1
    if is_installed; then
        echo "STORE=failed"
    else
        echo "STORE=removed"
    fi
else
    echo "STORE=absent"
fi

# 2. 清理桌面資料庫，並把第一頁的圖示往前移動補齊空位（需要 root）
if [ "$DESKTOP" = "1" ]; then
    DB_NAME=$(ls "$DB_DIR" 2> /dev/null | grep -E '^launcher_[0-9_]+\.db$' | head -n 1)
    COLS=$(echo "$DB_NAME" | cut -d _ -f 3)
    if ! command -v sqlite3 > /dev/null 2>&1; then
        echo "DESKTOP=nosqlite"
    elif [ -z "$DB_NAME" ]; then
        echo "DESKTOP=nodb"
    else
        case "$COLS" in
            ''|*[!0-9]*|0) COLS=0 ;;
        esac
        DB="${DB_DIR}/${DB_NAME}"
        OWNER=$(stat -c '%u:%g' "$DB")
        am force-stop "$HOME_PKG"
        BEFORE=$(sqlite3 "$DB" "SELECT COUNT(*) FROM favorites;")
        # .bail on：任何一句失敗即中止，未 COMMIT 的交易整段回復
        sqlite3 "$DB" <<SQL
.timeout 5000
.bail on
BEGIN;
DELETE FROM favorites
WHERE appWidgetProvider LIKE 'com.mumu.store/%'
   OR intent LIKE '%com.mumu.store/%'
   OR intent LIKE '%mumu_item_type=1000%';
WITH r AS (
    SELECT _id, ROW_NUMBER() OVER (PARTITION BY container ORDER BY rank, cellY, cellX) - 1 AS n
    FROM favorites
    WHERE container IN (SELECT _id FROM favorites WHERE itemType = 2)
)
UPDATE favorites SET rank = (SELECT n FROM r WHERE r._id = favorites._id)
WHERE _id IN (SELECT _id FROM r);
WITH r AS (
    SELECT _id, ROW_NUMBER() OVER (ORDER BY cellY, cellX) - 1 AS n
    FROM favorites
    WHERE container = -100 AND screen = 0 AND ${COLS} > 0
      AND NOT EXISTS (
          SELECT 1 FROM favorites
          WHERE container = -100 AND screen = 0 AND (spanX > 1 OR spanY > 1)
      )
)
UPDATE favorites
SET cellX = (SELECT n FROM r WHERE r._id = favorites._id) % ${COLS},
    cellY = (SELECT n FROM r WHERE r._id = favorites._id) / ${COLS}
WHERE _id IN (SELECT _id FROM r);
COMMIT;
SQL
        SQL_RC=$?
        AFTER=$(sqlite3 "$DB" "SELECT COUNT(*) FROM favorites;")
        chown "$OWNER" "$DB" "${DB}-journal" 2> /dev/null
        restorecon "$DB" "${DB}-journal" 2> /dev/null
        if [ "$SQL_RC" -eq 0 ]; then
            echo "DESKTOP=ok removed=$((BEFORE - AFTER)) cols=${COLS} db=${DB_NAME}"
        else
            echo "DESKTOP=sqlerror"
        fi
    fi
fi

restart_home
sleep 2
echo "WIDGETS=$(dumpsys appwidget | grep -c "$PKG")"
'@

# ---------------------------------------------------------------- 共用函式

function Write-Step {
    param(
        [string]$Text,
        [string]$Color = 'Gray'
    )

    Write-Host $Text -ForegroundColor $Color
}

# 主控台中，中日韓文字與全形符號佔 2 格，其餘字元佔 1 格
function Get-DisplayWidth {
    param([string]$Text)

    $width = 0
    foreach ($ch in $Text.ToCharArray()) {
        $code = [int]$ch
        if (($code -ge 0x1100 -and $code -le 0x115F) -or
            ($code -ge 0x2E80 -and $code -le 0xA4CF) -or
            ($code -ge 0xAC00 -and $code -le 0xD7A3) -or
            ($code -ge 0xF900 -and $code -le 0xFAFF) -or
            ($code -ge 0xFE30 -and $code -le 0xFE4F) -or
            ($code -ge 0xFF00 -and $code -le 0xFF60) -or
            ($code -ge 0xFFE0 -and $code -le 0xFFE6)) {
            $width += 2
        } else {
            $width += 1
        }
    }
    return $width
}

# 依顯示寬度補足空白，讓中英混合的欄位對齊
function Format-Cell {
    param(
        [string]$Text,
        [int]$Width
    )

    $pad = $Width - (Get-DisplayWidth $Text)
    if ($pad -lt 0) {
        $pad = 0
    }
    return ($Text + (' ' * $pad))
}

# 超過指定寬度時截斷，並以「 ...」結尾
function Limit-Text {
    param(
        [string]$Text,
        [int]$MaxWidth
    )

    if ((Get-DisplayWidth $Text) -le $MaxWidth) {
        return $Text
    }
    $result = ''
    foreach ($ch in $Text.ToCharArray()) {
        if ((Get-DisplayWidth ($result + $ch)) -gt ($MaxWidth - 4)) {
            break
        }
        $result += $ch
    }
    return ($result + ' ...')
}

function Convert-StoreText {
    param([string]$Code)

    switch ($Code) {
        'removed' {
            return '已移除'
        }
        'absent' {
            return '先前已移除'
        }
        'failed' {
            return '移除失敗'
        }
        'installed' {
            return '已還原'
        }
        'missing' {
            return '還原失敗'
        }
    }
    return '-'
}

function Convert-DesktopText {
    param([string]$Code)

    if ($Code -match '^ok removed=(\d+)') {
        if ($Matches[1] -eq '0') {
            return '無需清理'
        }
        return ('清除 {0} 項' -f $Matches[1])
    }
    switch ($Code) {
        'nosqlite' {
            return '缺少 sqlite3'
        }
        'nodb' {
            return '找不到資料庫'
        }
        'sqlerror' {
            return 'SQL 執行失敗'
        }
    }
    return '未處理'
}

function Get-ResultColor {
    param([string]$Text)

    if ($Text -match '失敗|找不到|缺少|逾時') {
        return 'Red'
    }
    if ($Text -match '^(-|未處理)$') {
        return 'DarkGray'
    }
    return 'Green'
}

function Find-MuMuRoot {
    $keys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    $entries = Get-ItemProperty $keys -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -match 'MuMu' -and $_.InstallLocation }
    foreach ($entry in $entries) {
        $dir = $entry.InstallLocation.TrimEnd('\')
        if (Test-Path (Join-Path $dir 'nx_main\MuMuManager.exe')) {
            return $dir
        }
    }
    return $null
}

function Invoke-MuMuManager {
    param([string[]]$Arguments)

    $raw = & $script:Manager @Arguments 2> $null
    $text = ($raw | Out-String).Trim()
    if (-not $text) {
        return $null
    }
    try {
        return ($text | ConvertFrom-Json)
    } catch {
        return $null
    }
}

function Get-PlayerInfo {
    param([string]$Idx)

    return (Invoke-MuMuManager @('info', '-v', $Idx))
}

function Get-AllPlayers {
    $all = Invoke-MuMuManager @('info', '-v', 'all')
    if ($null -eq $all) {
        return @()
    }
    # 只有一個執行個體時，回傳值不會以編號分組
    if ($all.PSObject.Properties.Name -contains 'index') {
        return @($all)
    }
    return @($all.PSObject.Properties | ForEach-Object { $_.Value })
}

function Test-PlayerRunning {
    param($Info)

    return ($null -ne $Info -and $Info.is_process_started -eq $true)
}

function Get-RootSetting {
    param([string]$Idx)

    $result = Invoke-MuMuManager @('setting', '-v', $Idx, '-k', 'root_permission')
    if ($null -eq $result) {
        return 'false'
    }
    return [string]$result.root_permission
}

function Set-RootSetting {
    param(
        [string]$Idx,
        [string]$Value
    )

    Invoke-MuMuManager @('setting', '-v', $Idx, '-k', 'root_permission', '-val', $Value) | Out-Null
}

function Start-Player {
    param([string]$Idx)

    Invoke-MuMuManager @('control', '-v', $Idx, 'launch') | Out-Null
}

function Stop-Player {
    param(
        [string]$Idx,
        [int]$TimeoutSec = 90
    )

    Invoke-MuMuManager @('control', '-v', $Idx, 'shutdown') | Out-Null
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 2
        if (-not (Test-PlayerRunning (Get-PlayerInfo $Idx))) {
            return $true
        }
    }
    return $false
}

function Wait-PlayerReady {
    param(
        [string]$Idx,
        [int]$TimeoutSec = 300
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        $info = Get-PlayerInfo $Idx
        if ($info -and $info.player_state -eq 'start_finished' -and $info.adb_port) {
            $serial = "127.0.0.1:$($info.adb_port)"
            & $script:Adb connect $serial 2> $null | Out-Null
            $booted = (& $script:Adb -s $serial shell -n getprop sys.boot_completed 2> $null | Out-String).Trim()
            $launcherPid = (& $script:Adb -s $serial shell -n pidof app.lawnchair 2> $null | Out-String).Trim()
            # 遊戲在前景時啟動器可能未執行，因此改以前景視窗判斷
            $focus = (& $script:Adb -s $serial shell -n "dumpsys window | grep mCurrentFocus" 2> $null | Out-String)
            if ($booted -eq '1' -and ($launcherPid -or $focus -match 'u0 \S+/')) {
                return $serial
            }
        }
        Start-Sleep -Seconds 3
    }
    return $null
}

function Test-AdbRoot {
    param([string]$Serial)

    $id = (& $script:Adb -s $Serial shell -n "su -c id" 2> $null | Out-String)
    return ($id -match 'uid=0\(root\)')
}

function Invoke-DeviceScript {
    param(
        [string]$Serial,
        [string]$Mode,
        [bool]$Desktop,
        [bool]$UseRoot
    )

    $local = Join-Path $env:TEMP 'mumu_adclean.sh'
    $content = $script:DeviceScript -replace "`r`n", "`n"
    [System.IO.File]::WriteAllText($local, $content, (New-Object System.Text.UTF8Encoding($false)))
    & $script:Adb -s $Serial push $local $script:RemoteScript 2> $null | Out-Null
    Remove-Item -LiteralPath $local -Force -ErrorAction SilentlyContinue

    $flag = if ($Desktop) { '1' } else { '0' }
    $command = "sh $($script:RemoteScript) $Mode $flag"
    if ($UseRoot) {
        $command = "su -c '$command'"
    }
    $output = (& $script:Adb -s $Serial shell -n $command 2> $null | Out-String)
    & $script:Adb -s $Serial shell -n "rm -f $($script:RemoteScript)" 2> $null | Out-Null

    $result = @{}
    foreach ($line in ($output -split "`n")) {
        if ($line -match '^(STORE|DESKTOP|WIDGETS)=(.*)$') {
            $result[$Matches[1]] = $Matches[2].Trim()
        }
    }
    return $result
}

# ---------------------------------------------------------------- 啟動畫面廣告

function Set-StartupImageBlock {
    param(
        [string]$Dir,
        [switch]$Undo
    )

    $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    if ($Undo) {
        if (Test-Path $Dir) {
            icacls $Dir /remove:d "*$sid" | Out-Null
        }
        return '已移除寫入限制'
    }

    if (-not (Test-Path $Dir)) {
        New-Item -ItemType Directory -Force $Dir | Out-Null
    }
    # 拒絕寫入只限制新增檔案與資料夾，不限制刪除，因此可以直接清空
    $removed = @(Get-ChildItem -LiteralPath $Dir -Force).Count
    Get-ChildItem -LiteralPath $Dir -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

    $acl = (icacls $Dir | Out-String)
    if ($acl -notmatch '\(DENY\)') {
        icacls $Dir /deny "*${sid}:(OI)(CI)(WD,AD,WEA,WA)" | Out-Null
        return ('已清除 {0} 個快取項目，並設定禁止寫入' -f $removed)
    }
    return ('已清除 {0} 個快取項目，禁止寫入已存在' -f $removed)
}

# ================================================================ 主流程

$root = Find-MuMuRoot
if (-not $root) {
    Write-Step '找不到 MuMuPlayer 安裝目錄（需包含 nx_main\MuMuManager.exe）。' 'Red'
    exit 2
}
$script:Manager = Join-Path $root 'nx_main\MuMuManager.exe'
$script:Adb = Join-Path $root 'nx_main\adb.exe'

$productName = 'MuMuPlayerGlobal'
$installConfig = Join-Path $root 'configs\install_config.json'
if (Test-Path $installConfig) {
    $cfg = Get-Content -LiteralPath $installConfig -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($cfg.product.name) {
        $productName = $cfg.product.name
    }
}
$startupDir = Join-Path $env:APPDATA "Netease\$productName\data\startupImage"

Write-Step ''
Write-Step ('  MuMu 去廣告工具    模式：{0}' -f $(if ($Revert) { '還原' } else { '清理' })) 'Cyan'
Write-Step ('  安裝目錄：{0}' -f $root) 'DarkGray'
Write-Step ('  ' + ('=' * 62)) 'DarkCyan'

# 1. 啟動畫面廣告（全域）
if (-not $SkipStartupImage) {
    Write-Step ''
    Write-Step '  [啟動畫面廣告]' 'White'
    Write-Step ('    {0}' -f (Set-StartupImageBlock -Dir $startupDir -Undo:$Revert)) 'Green'
}

# 2. 決定目標執行個體
$players = Get-AllPlayers
switch ($Index) {
    'running' {
        $targets = @($players | Where-Object { Test-PlayerRunning $_ })
    }
    'all' {
        $targets = $players
    }
    'none' {
        # 只處理啟動畫面廣告，不處理任何執行個體
        exit 0
    }
    default {
        $wanted = $Index -split ',' | ForEach-Object { $_.Trim() }
        $targets = @($players | Where-Object { $wanted -contains [string]$_.index })
    }
}
if ($targets.Count -eq 0) {
    Write-Step ''
    Write-Step '  沒有符合條件的執行個體。' 'Yellow'
    exit 0
}

# 3. 逐一處理執行個體
$summary = New-Object System.Collections.Generic.List[object]
foreach ($player in $targets) {
    $idx = [string]$player.index
    Write-Step ''
    Write-Step ('  [執行個體 #{0}] {1}' -f $idx, $player.name) 'White'

    $wasRunning = Test-PlayerRunning (Get-PlayerInfo $idx)
    $originalRoot = Get-RootSetting $idx
    $doDesktop = (-not $Revert) -and (-not $SkipDesktop)
    $tempRoot = $false

    if ($doDesktop -and $originalRoot -ne 'true') {
        if ($wasRunning -and -not $AllowRestart) {
            Write-Step '    執行個體正在執行且 Root 關閉，因此不清理桌面。加上 -AllowRestart 即可重新啟動並清理桌面。' 'Yellow'
            $doDesktop = $false
        } else {
            if ($wasRunning) {
                Write-Step '    關閉執行個體以暫時開啟 Root ...' 'DarkGray'
                Stop-Player $idx | Out-Null
            }
            Set-RootSetting $idx 'true'
            $tempRoot = $true
        }
    }

    if (-not (Test-PlayerRunning (Get-PlayerInfo $idx))) {
        Write-Step '    啟動執行個體 ...' 'DarkGray'
        Start-Player $idx
    }
    $serial = Wait-PlayerReady $idx

    # 新執行個體首次開機時處理的結果，會在第二次開機被重設，因此先重新啟動一次
    if ($serial) {
        $bootCount = (& $script:Adb -s $serial shell -n settings get global boot_count 2> $null | Out-String).Trim()
        if ($bootCount -eq '1') {
            Write-Step '    首次開機：重新啟動一次，讓初始化完成 ...' 'DarkGray'
            Stop-Player $idx | Out-Null
            Start-Player $idx
            $serial = Wait-PlayerReady $idx
        }
    }

    $row = [pscustomobject]@{
        Index = $idx
        Name = $player.name
        Store = '-'
        Desktop = '-'
        Widgets = '-'
        Note = ''
    }

    if (-not $serial) {
        $row.Note = 'ADB 連線逾時'
        Write-Step '    [失敗] 等待開機或 ADB 連線逾時' 'Red'
    } else {
        $useRoot = Test-AdbRoot $serial
        if ($doDesktop -and -not $useRoot) {
            Write-Step '    su 無法取得 Root 權限，因此不清理桌面。' 'Yellow'
            $doDesktop = $false
        }
        $mode = if ($Revert) { 'revert' } else { 'clean' }
        $result = Invoke-DeviceScript -Serial $serial -Mode $mode -Desktop $doDesktop -UseRoot $useRoot
        $row.Store = $result['STORE']
        $row.Widgets = $result['WIDGETS']
        if ($result['DESKTOP']) {
            $row.Desktop = $result['DESKTOP']
        }
        $widgetText = if ($row.Widgets) { $row.Widgets } else { '-' }
        Write-Step ('    MuMu 商店：{0}    桌面：{1}    廣告小工具：{2}' -f (Convert-StoreText $row.Store), (Convert-DesktopText $row.Desktop), $widgetText) 'Green'
    }

    # 恢復執行個體原本的狀態
    if ($tempRoot) {
        Write-Step '    恢復 Root 設定 ...' 'DarkGray'
        Stop-Player $idx | Out-Null
        Set-RootSetting $idx $originalRoot
        if ($wasRunning) {
            Start-Player $idx
        }
    } elseif (-not $wasRunning) {
        Stop-Player $idx | Out-Null
    }
    $summary.Add($row)
}

Write-Step ''
Write-Step ('  ' + ('=' * 62)) 'DarkCyan'
Write-Host '  ' -NoNewline
Write-Host ((Format-Cell '編號' 6) + (Format-Cell '名稱' 22) + (Format-Cell 'MuMu 商店' 12) + (Format-Cell '桌面' 14) + '廣告小工具') -ForegroundColor DarkGray
Write-Step ('  ' + ('-' * 62)) 'DarkGray'
foreach ($row in $summary) {
    $store = Convert-StoreText $row.Store
    $desktop = Convert-DesktopText $row.Desktop
    $widgets = if ($row.Widgets) { $row.Widgets } else { '-' }
    Write-Host '  ' -NoNewline
    Write-Host (Format-Cell ('#' + $row.Index) 6) -ForegroundColor White -NoNewline
    Write-Host (Format-Cell (Limit-Text $row.Name 20) 22) -ForegroundColor White -NoNewline
    Write-Host (Format-Cell $store 12) -ForegroundColor (Get-ResultColor $store) -NoNewline
    Write-Host (Format-Cell $desktop 14) -ForegroundColor (Get-ResultColor $desktop) -NoNewline
    Write-Host $widgets -ForegroundColor $(if ($widgets -eq '0') { 'Green' } else { 'DarkGray' })
}
foreach ($row in $summary) {
    if ($row.Note) {
        Write-Step ('  #{0} {1}' -f $row.Index, $row.Note) 'Red'
    }
}
if (-not $Revert) {
    Write-Step ''
    Write-Step '  廣告小工具為 0，表示桌面廣告已清除。' 'DarkGray'
}
