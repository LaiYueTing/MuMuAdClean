#Requires -Version 5.1
<#
.SYNOPSIS
    MuMuAdClean.ps1 的互動式選單。

.DESCRIPTION
    以上下方向鍵選擇項目、Enter 鍵確認，也可以直接按數字快速鍵。
    主控台輸入或輸出被重新導向時（例如自動化測試），改為輸入選項代碼的文字模式。
#>

$ErrorActionPreference = 'Continue'
try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
} catch {
}

$MainScript = Join-Path $PSScriptRoot 'MuMuAdClean.ps1'
$LineWidth = 64
$Interactive = (-not [Console]::IsInputRedirected) -and (-not [Console]::IsOutputRedirected)

# ---------------------------------------------------------------- 顯示寬度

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

function Write-Cell {
    param(
        [string]$Text,
        [int]$Width,
        [string]$Color = 'Gray'
    )

    Write-Host (Format-Cell $Text $Width) -ForegroundColor $Color -NoNewline
}

function Write-Rule {
    param(
        [string]$Char = '-',
        [string]$Color = 'DarkGray'
    )

    Write-Host ('  ' + ($Char * ($script:LineWidth - 2))) -ForegroundColor $Color
}

# ---------------------------------------------------------------- MuMu 狀態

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

function Get-StoreState {
    param([string]$AdbPort)

    $serial = "127.0.0.1:$AdbPort"
    & $script:Adb connect $serial 2> $null | Out-Null
    # -n：不讀取標準輸入，避免吃掉使用者在選單輸入的按鍵
    $count = (& $script:Adb -s $serial shell -n "dumpsys package com.mumu.store | grep -c 'User 0:.*installed=true'" 2> $null | Out-String).Trim()
    if ($count -eq '0') {
        return 'removed'
    }
    if ($count -match '^\d+$') {
        return 'present'
    }
    return 'unknown'
}

function Get-PlayerStatus {
    $all = Invoke-MuMuManager @('info', '-v', 'all')
    if ($null -eq $all) {
        return @()
    }
    # 只有一個執行個體時，回傳值不會以編號分組
    if ($all.PSObject.Properties.Name -contains 'index') {
        $players = @($all)
    } else {
        $players = @($all.PSObject.Properties | ForEach-Object { $_.Value })
    }

    $rows = foreach ($player in $players) {
        $idx = [string]$player.index
        $running = ($player.is_process_started -eq $true)
        $rootResult = Invoke-MuMuManager @('setting', '-v', $idx, '-k', 'root_permission')
        $store = 'stopped'
        if ($running -and $player.adb_port) {
            $store = Get-StoreState ([string]$player.adb_port)
        }
        [pscustomobject]@{
            Index = [int]$idx
            Name = [string]$player.name
            Running = $running
            RootOn = ($null -ne $rootResult -and [string]$rootResult.root_permission -eq 'true')
            Store = $store
        }
    }
    return @($rows | Sort-Object Index)
}

function Get-StartupImageState {
    if (-not (Test-Path $script:StartupDir)) {
        return [pscustomobject]@{ Blocked = $false; Count = 0 }
    }
    $acl = (icacls $script:StartupDir | Out-String)
    return [pscustomobject]@{
        Blocked = ($acl -match '\(DENY\)')
        Count = @(Get-ChildItem -LiteralPath $script:StartupDir -Force).Count
    }
}

# ---------------------------------------------------------------- 畫面

function Show-Header {
    try {
        Clear-Host
    } catch {
    }
    Write-Host ''
    Write-Host '  MuMu 去廣告工具' -ForegroundColor Cyan -NoNewline
    Write-Host '    不修改程式檔，不影響官方更新' -ForegroundColor DarkGray
    Write-Rule '=' 'DarkCyan'
    Write-Host ''
}

function Show-Status {
    param(
        [object[]]$Status,
        $Startup
    )

    Write-Host '  ' -NoNewline
    Write-Cell '編號' 6 'DarkGray'
    Write-Cell '名稱' 22 'DarkGray'
    Write-Cell '狀態' 10 'DarkGray'
    Write-Cell 'Root' 8 'DarkGray'
    Write-Host 'MuMu 商店' -ForegroundColor DarkGray
    Write-Rule

    if ($Status.Count -eq 0) {
        Write-Host '  找不到任何執行個體。' -ForegroundColor Yellow
    }
    foreach ($p in $Status) {
        Write-Host '  ' -NoNewline
        Write-Cell ('#' + $p.Index) 6 'White'
        Write-Cell (Limit-Text $p.Name 20) 22 'White'
        if ($p.Running) {
            Write-Cell '執行中' 10 'Green'
        } else {
            Write-Cell '已停止' 10 'DarkGray'
        }
        if ($p.RootOn) {
            Write-Cell '開啟' 8 'Green'
        } else {
            Write-Cell '關閉' 8 'Yellow'
        }
        switch ($p.Store) {
            'removed' {
                Write-Host '已移除' -ForegroundColor Green
            }
            'present' {
                Write-Host '仍存在' -ForegroundColor Red
            }
            'unknown' {
                Write-Host '無法連線' -ForegroundColor Yellow
            }
            default {
                Write-Host '-' -ForegroundColor DarkGray
            }
        }
    }

    Write-Host ''
    Write-Host '  啟動畫面廣告：' -NoNewline
    if ($Startup.Blocked) {
        Write-Host '已封鎖' -ForegroundColor Green -NoNewline
    } else {
        Write-Host '未封鎖' -ForegroundColor Yellow -NoNewline
    }
    Write-Host ('（快取 {0} 個項目）' -f $Startup.Count) -ForegroundColor DarkGray
    Write-Host ''
    Write-Rule
}

# ---------------------------------------------------------------- 互動元件

# 單選清單：回傳選取項目的 Key；按 Esc 回傳 $null；文字模式輸入無效時回傳空字串
function Select-MenuItem {
    param(
        [object[]]$Items,
        [int]$Default = 0,
        [string]$Footer = '上下鍵：選擇  Enter：確認  數字鍵：快速選擇  Esc：離開'
    )

    if (-not $script:Interactive) {
        foreach ($item in $Items) {
            Write-Host ('  [{0}] {1}' -f $item.Key, $item.Label)
        }
        $text = Read-Host '  請輸入選項'
        if ($null -eq $text) {
            return $null
        }
        $text = $text.Trim().ToUpper()
        foreach ($item in $Items) {
            if ($item.Key -eq $text) {
                return $item.Key
            }
        }
        return ''
    }

    $index = [Math]::Max(0, [Math]::Min($Default, $Items.Count - 1))
    $top = [Console]::CursorTop
    $cursorVisible = [Console]::CursorVisible
    [Console]::CursorVisible = $false
    try {
        while ($true) {
            [Console]::SetCursorPosition(0, $top)
            for ($i = 0; $i -lt $Items.Count; $i++) {
                $text = '[{0}] {1}' -f $Items[$i].Key, $Items[$i].Label
                if ($i -eq $index) {
                    Write-Host '  ' -NoNewline
                    Write-Host (Format-Cell (' > ' + $text) ($script:LineWidth - 2)) -ForegroundColor Black -BackgroundColor Cyan
                } else {
                    Write-Host (Format-Cell ('     ' + $text) $script:LineWidth)
                }
            }
            Write-Host (Format-Cell '' $script:LineWidth)
            Write-Host (Format-Cell ('  ' + $Items[$index].Hint) $script:LineWidth) -ForegroundColor DarkGray
            Write-Host (Format-Cell '' $script:LineWidth)
            Write-Host (Format-Cell ('  ' + $Footer) $script:LineWidth) -ForegroundColor DarkGray

            $key = [Console]::ReadKey($true)
            switch ($key.Key) {
                'UpArrow' {
                    $index = ($index - 1 + $Items.Count) % $Items.Count
                }
                'DownArrow' {
                    $index = ($index + 1) % $Items.Count
                }
                'Home' {
                    $index = 0
                }
                'End' {
                    $index = $Items.Count - 1
                }
                'Enter' {
                    return $Items[$index].Key
                }
                'Escape' {
                    return $null
                }
                default {
                    $char = ([string]$key.KeyChar).ToUpper()
                    foreach ($item in $Items) {
                        if ($char -and $item.Key -eq $char) {
                            return $item.Key
                        }
                    }
                }
            }
        }
    } finally {
        [Console]::CursorVisible = $cursorVisible
    }
}

# 複選清單：回傳勾選的執行個體編號；未勾選任何項目時，以游標所在項目為準；按 Esc 回傳空陣列
function Select-Players {
    param(
        [object[]]$Status,
        [string]$Title
    )

    if ($Status.Count -eq 0) {
        return @()
    }

    if (-not $script:Interactive) {
        $text = Read-Host ('  {0}，輸入編號（以逗號分隔）' -f $Title)
        if ($null -eq $text) {
            return @()
        }
        $text = $text.Trim()
        if ($text -notmatch '^\d+(\s*,\s*\d+)*$') {
            Write-Host '  格式錯誤：只能輸入數字與逗號。' -ForegroundColor Yellow
            return @()
        }
        return @($text -split ',' | ForEach-Object { $_.Trim() })
    }

    Write-Host ('  ' + $Title) -ForegroundColor White
    Write-Host ''
    $checked = New-Object bool[] $Status.Count
    $index = 0
    $top = [Console]::CursorTop
    $cursorVisible = [Console]::CursorVisible
    [Console]::CursorVisible = $false
    try {
        while ($true) {
            [Console]::SetCursorPosition(0, $top)
            for ($i = 0; $i -lt $Status.Count; $i++) {
                $p = $Status[$i]
                $mark = if ($checked[$i]) { '[x]' } else { '[ ]' }
                $state = if ($p.Running) { '執行中' } else { '已停止' }
                $text = '{0} {1}{2}{3}' -f $mark, (Format-Cell ('#' + $p.Index) 5), (Format-Cell (Limit-Text $p.Name 20) 22), $state
                if ($i -eq $index) {
                    Write-Host '  ' -NoNewline
                    Write-Host (Format-Cell (' > ' + $text) ($script:LineWidth - 2)) -ForegroundColor Black -BackgroundColor Cyan
                } elseif ($checked[$i]) {
                    Write-Host (Format-Cell ('     ' + $text) $script:LineWidth) -ForegroundColor Green
                } else {
                    Write-Host (Format-Cell ('     ' + $text) $script:LineWidth)
                }
            }
            Write-Host (Format-Cell '' $script:LineWidth)
            Write-Host (Format-Cell '  上下鍵：移動  空白鍵：勾選  A：全選  Enter：確認  Esc：取消' $script:LineWidth) -ForegroundColor DarkGray

            $key = [Console]::ReadKey($true)
            switch ($key.Key) {
                'UpArrow' {
                    $index = ($index - 1 + $Status.Count) % $Status.Count
                }
                'DownArrow' {
                    $index = ($index + 1) % $Status.Count
                }
                'Spacebar' {
                    $checked[$index] = -not $checked[$index]
                }
                'A' {
                    $allChecked = -not ($checked -contains $false)
                    for ($i = 0; $i -lt $checked.Count; $i++) {
                        $checked[$i] = -not $allChecked
                    }
                }
                'Enter' {
                    $selected = @()
                    for ($i = 0; $i -lt $Status.Count; $i++) {
                        if ($checked[$i]) {
                            $selected += [string]$Status[$i].Index
                        }
                    }
                    if ($selected.Count -eq 0) {
                        $selected = @([string]$Status[$index].Index)
                    }
                    return $selected
                }
                'Escape' {
                    return @()
                }
            }
        }
    } finally {
        [Console]::CursorVisible = $cursorVisible
    }
}

function Confirm-Action {
    param([string]$Question)

    Write-Host ''
    Write-Host ('  ' + $Question) -ForegroundColor Yellow
    Write-Host ''
    $items = @(
        [pscustomobject]@{ Key = 'Y'; Label = '確定執行'; Hint = '' },
        [pscustomobject]@{ Key = 'N'; Label = '取消'; Hint = '' }
    )
    $answer = Select-MenuItem -Items $items -Default 1 -Footer '上下鍵：選擇  Enter：確認  Y / N：快速選擇'
    return ($answer -eq 'Y')
}

function Wait-AnyKey {
    Write-Host ''
    if ($script:Interactive) {
        Write-Host '  按任意鍵返回選單 ...' -ForegroundColor DarkGray
        [Console]::ReadKey($true) | Out-Null
        return $true
    }
    $text = Read-Host '  按 Enter 鍵返回選單'
    return ($null -ne $text)
}

# 以同一個主控台執行主腳本，保留顏色並即時顯示進度
function Invoke-Main {
    param([string[]]$Arguments)

    try {
        Clear-Host
    } catch {
    }
    $argumentLine = '-NoProfile -ExecutionPolicy Bypass -File "{0}" {1}' -f $script:MainScript, ($Arguments -join ' ')
    Start-Process -FilePath 'powershell.exe' -ArgumentList $argumentLine -NoNewWindow -Wait
}

# ================================================================ 主流程

$root = Find-MuMuRoot
if (-not $root) {
    Write-Host '找不到 MuMuPlayer 安裝目錄（需包含 nx_main\MuMuManager.exe）。' -ForegroundColor Red
    exit 2
}
if (-not (Test-Path $MainScript)) {
    Write-Host ('找不到主腳本：{0}' -f $MainScript) -ForegroundColor Red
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
$script:StartupDir = Join-Path $env:APPDATA "Netease\$productName\data\startupImage"

$menuItems = @(
    [pscustomobject]@{ Key = '1'; Label = '清理執行中的執行個體'; Hint = '處理所有執行中的執行個體；Root 關閉的執行個體不會清理桌面。' },
    [pscustomobject]@{ Key = '2'; Label = '清理指定的執行個體'; Hint = '勾選要處理的執行個體；已停止的執行個體會暫時啟動，完成後關閉。' },
    [pscustomobject]@{ Key = '3'; Label = '清理全部執行個體'; Hint = '包含已停止的執行個體；Root 關閉的執行個體會重新啟動。' },
    [pscustomobject]@{ Key = '4'; Label = '封鎖啟動畫面廣告'; Hint = '清空快取並禁止寫入；所有執行個體共用此設定。' },
    [pscustomobject]@{ Key = '5'; Label = '還原指定的執行個體'; Hint = '重新啟用 MuMu 商店，並解除啟動畫面廣告封鎖。' },
    [pscustomobject]@{ Key = 'R'; Label = '重新整理狀態'; Hint = '重新讀取所有執行個體的狀態。' },
    [pscustomobject]@{ Key = '0'; Label = '離開'; Hint = '關閉此選單。' }
)
$lastIndex = 0
$status = $null
$startup = $null

while ($true) {
    if ($null -eq $status) {
        Show-Header
        Write-Host '  讀取執行個體狀態中 ...' -ForegroundColor DarkGray
        $status = @(Get-PlayerStatus)
        $startup = Get-StartupImageState
    }
    Show-Header
    Show-Status -Status $status -Startup $startup

    $choice = Select-MenuItem -Items $menuItems -Default $lastIndex
    if ($null -eq $choice -or $choice -eq '0') {
        break
    }
    if ($choice -eq '') {
        Write-Host '  無效的選項。' -ForegroundColor Yellow
        continue
    }
    for ($i = 0; $i -lt $menuItems.Count; $i++) {
        if ($menuItems[$i].Key -eq $choice) {
            $lastIndex = $i
        }
    }

    $ran = $false
    switch ($choice) {
        '1' {
            Invoke-Main @('-Index', 'running')
            $ran = $true
        }
        '2' {
            Show-Header
            $ids = @(Select-Players -Status $status -Title '選擇要清理的執行個體')
            if ($ids.Count -gt 0) {
                $arguments = @('-Index', ($ids -join ','))
                $needRestart = @($status | Where-Object { ($ids -contains [string]$_.Index) -and $_.Running -and (-not $_.RootOn) })
                if ($needRestart.Count -gt 0) {
                    $names = ($needRestart | ForEach-Object { '#' + $_.Index }) -join '、'
                    if (Confirm-Action ('{0} 執行中且 Root 關閉，要重新啟動以清理桌面嗎？' -f $names)) {
                        $arguments += '-AllowRestart'
                    }
                }
                Invoke-Main $arguments
                $ran = $true
            }
        }
        '3' {
            Show-Header
            if (Confirm-Action '已停止的執行個體會暫時啟動，Root 關閉的執行個體會重新啟動，確定要執行嗎？') {
                Invoke-Main @('-Index', 'all', '-AllowRestart')
                $ran = $true
            }
        }
        '4' {
            Invoke-Main @('-Index', 'none')
            $ran = $true
        }
        '5' {
            Show-Header
            $ids = @(Select-Players -Status $status -Title '選擇要還原的執行個體')
            if ($ids.Count -gt 0) {
                if (Confirm-Action '還原會一併解除啟動畫面廣告封鎖（所有執行個體共用），確定嗎？') {
                    Invoke-Main @('-Revert', '-Index', ($ids -join ','))
                    $ran = $true
                }
            }
        }
        'R' {
            $status = $null
        }
    }

    if ($ran) {
        $status = $null
        if (-not (Wait-AnyKey)) {
            break
        }
    }
}
