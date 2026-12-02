# MuMuAdClean

MuMuAdClean 用來清除 MuMuPlayer Global 的桌面廣告與啟動畫面廣告。

本工具不會修改任何 exe 或 dll 檔案，因此 MuMuPlayer 的數位簽章維持有效，官方更新也不受影響。

## 功能

1. **封鎖啟動畫面廣告：** 清空 `startupImage` 快取資料夾，並禁止 MuMuPlayer 再寫入廣告圖片。這是全域設定，所有執行個體共用同一個資料夾。
2. **移除桌面廣告：** 對 user 0 解除安裝 `com.mumu.store`。解除安裝後，桌面上的搜尋列、輪播廣告、精選遊戲、MuMu 商店圖示與 2 個廣告小工具都會消失。
3. **清理桌面資料庫（需要 Root）：**
    * 刪除「小工具」資料夾中推廣用的預留位置圖示（`mumu_item_type=1000`）。
    * 重新排列資料夾內圖示的順序，並把桌面第一頁的圖示往前移動，補齊刪除後留下的空位。
4. **還原：** 重新啟用 `com.mumu.store`，並解除啟動畫面快取資料夾的寫入限制。
5. **互動式選單：** 執行 `MuMuAdClean-Menu.cmd` 後，選單會顯示每個執行個體的狀態，並可以用方向鍵選擇要執行的項目。

## 運作原理

```mermaid
flowchart TD
    A["讀取執行個體狀態"] --> B{"Root 是否開啟？"}
    B -->|是| E["啟動執行個體並等待開機完成"]
    B -->|否| C{"執行個體是否正在執行？"}
    C -->|否| D["暫時開啟 Root"]
    C -->|"是，且指定了 -AllowRestart"| D2["關閉執行個體，再暫時開啟 Root"]
    C -->|"是，但沒有指定 -AllowRestart"| S["不清理桌面資料庫"]
    D --> E
    D2 --> E
    S --> E
    E --> F{"是否為首次開機？"}
    F -->|是| G["重新啟動一次"]
    F -->|否| H["推送裝置端腳本並執行"]
    G --> H
    H --> I["恢復原本的 Root 設定與執行狀態"]
```

1. 本工具使用 MuMuPlayer 內附的兩個程式：
    * `nx_main\MuMuManager.exe` 負責啟動與關閉執行個體，以及讀取和修改 Root 設定。
    * `nx_main\adb.exe` 負責在 Android 系統內執行處理腳本。
2. `com.mumu.store` 安裝在系統分割區（`/system/priv-app`）：
    * `pm uninstall --user 0` 只會對使用者解除安裝，不會修改系統分割區。
    * 還原時使用 `cmd package install-existing` 重新啟用，不需要重新下載。
3. 桌面資料庫是啟動器 Lawnchair 的 `launcher_<列數>_<欄數>_*.db`：
    * 本工具以 Android 內建的 `/system/bin/sqlite3` 修改資料庫，因此需要 Root 權限。
    * 所有 SQL 陳述式都在同一個交易中執行，並開啟 `.bail on`。任何一個陳述式失敗時，sqlite3 會立即中止並回復整個交易，執行結果會顯示「SQL 執行失敗」。
    * 欄數從資料庫檔名取得，因此直向與橫向的執行個體都適用。
    * 如果第一頁有佔用多個格子的小工具，本工具不會重新排列第一頁，以免版面錯亂。
4. 新執行個體在首次開機（`boot_count=1`）時所做的修改，會在第二次開機時被重設。因此本工具偵測到首次開機時，會先重新啟動一次再進行處理。
5. 裝置端腳本只有在桌面原本就位於前景時，才會重新回到桌面，因此不會把正在執行的遊戲切換到背景。
6. 啟動畫面的快取資料夾位於 `%APPDATA%\Netease\MuMuPlayerGlobal\data\startupImage`：
    * 本工具以 `icacls` 對目前的使用者帳戶設定拒絕寫入（`WD,AD,WEA,WA`），讓 MuMuPlayer 無法再寫入廣告圖片。
    * 拒絕寫入的設定不會限制刪除，因此可以重複清空這個資料夾。

## 系統需求

1. 作業系統必須是 Windows 10 或 Windows 11，並使用 Windows PowerShell 5.1。
2. MuMuPlayer Global 必須以官方安裝程式安裝。本工具從登錄檔的 Uninstall 機碼讀取安裝目錄，因此不支援以手動複製方式建立的安裝目錄。
3. 執行本工具不需要系統管理員權限。
4. 清理桌面資料庫需要執行個體的 Root 權限。如果 Root 處於關閉狀態，本工具會暫時開啟，並在處理完畢後恢復原本的設定。

### 已測試的環境

| 項目 | 已測試 | 未測試 |
|---|---|---|
| MuMuPlayer | Global 6.8.15 | 其他版本與中國大陸版 |
| Android | Android 12 執行個體 | Android 9 執行個體 |
| 桌面方向 | 直向（4 欄）與橫向（7 欄） | 無 |
| Windows | Windows 11 | Windows 10 |

## 使用方式

### 使用選單

1. 下載本專案，可以使用 `git clone` 或 Download ZIP。
2. 按兩下 `MuMuAdClean-Menu.cmd` 開啟選單。
3. 選單上方會列出每個執行個體的編號、名稱、執行狀態、Root 設定與 MuMu 商店狀態，以及啟動畫面廣告是否已經封鎖。
4. 選擇要執行的項目。

| 按鍵 | 項目 | 說明 |
|---|---|---|
| 1 | 清理執行中的執行個體 | 處理所有正在執行的執行個體。Root 關閉的執行個體不會清理桌面資料庫。 |
| 2 | 清理指定的執行個體 | 勾選要處理的執行個體。如果選取的執行個體正在執行且 Root 關閉，選單會詢問是否要重新啟動。 |
| 3 | 清理全部執行個體 | 處理範圍包含已停止的執行個體，Root 關閉的執行個體會重新啟動以暫時開啟 Root。 |
| 4 | 封鎖啟動畫面廣告 | 只處理啟動畫面廣告，不處理任何執行個體。 |
| 5 | 還原指定的執行個體 | 重新啟用 MuMu 商店，並解除啟動畫面廣告的封鎖。 |
| R | 重新整理狀態 | 重新讀取所有執行個體的狀態。 |
| 0 | 離開 | 關閉選單。 |

操作方式如下：

1. 在主選單中，使用上下鍵選擇項目，按 Enter 鍵確認，也可以直接按數字鍵快速選擇，按 Esc 鍵離開。
2. 在選擇執行個體的畫面中，使用上下鍵移動游標，按空白鍵勾選，按 A 鍵全選，按 Enter 鍵確認，按 Esc 鍵取消。如果沒有勾選任何項目，本工具會處理游標所在的執行個體。

### 使用指令

```powershell
# 清理所有正在執行的執行個體
powershell -ExecutionPolicy Bypass -File .\MuMuAdClean.ps1

# 清理 4 號執行個體；如果它正在執行且 Root 關閉，允許重新啟動
powershell -ExecutionPolicy Bypass -File .\MuMuAdClean.ps1 -Index 4 -AllowRestart

# 清理全部執行個體，包含已停止的執行個體
powershell -ExecutionPolicy Bypass -File .\MuMuAdClean.ps1 -Index all -AllowRestart

# 還原 1 號與 2 號執行個體
powershell -ExecutionPolicy Bypass -File .\MuMuAdClean.ps1 -Revert -Index 1,2
```

執行完畢後，本工具會列出每個執行個體的處理結果。如果「廣告小工具」欄位顯示 0，表示桌面廣告已經清除。

## 參數

| 參數 | 預設值 | 說明 |
|---|---|---|
| `-Index` | `running` | 指定要處理的執行個體。`running` 代表所有正在執行的執行個體；`all` 代表全部執行個體，包含已停止的執行個體；`none` 代表只處理啟動畫面廣告；也可以輸入以逗號分隔的編號，例如 `1,2,3`。 |
| `-AllowRestart` | 關閉 | 允許重新啟動正在執行且 Root 關閉的執行個體，以便暫時開啟 Root 並清理桌面資料庫。 |
| `-Revert` | 關閉 | 執行還原：重新啟用 `com.mumu.store`，並解除啟動畫面快取資料夾的寫入限制。 |
| `-SkipDesktop` | 關閉 | 不清理桌面資料庫。 |
| `-SkipStartupImage` | 關閉 | 不處理啟動畫面廣告。 |

## 注意事項

1. 以下情況會重新啟動執行個體：
    * 已停止的執行個體會被暫時啟動，處理完畢後再關閉。
    * 指定 `-AllowRestart` 時，正在執行且 Root 關閉的執行個體會關閉兩次：第一次是為了開啟 Root，第二次是為了恢復 Root 設定。執行中的遊戲會因此被關閉，而且不會自動重新開啟。
    * 新執行個體在首次開機時，會多重新啟動一次。
2. MuMuPlayer 更新 Android 映像檔或建立新的執行個體之後，需要再執行一次本工具。
3. 本工具對每個執行個體最多等待 300 秒開機。超過時間的執行個體會標示為「ADB 連線逾時」，並略過該執行個體。

## 還原

1. 執行 `-Revert -Index <編號>`，或在選單中選擇「5 還原指定的執行個體」，會進行以下處理：
    * 對指定的執行個體重新啟用 `com.mumu.store`。
    * 解除啟動畫面快取資料夾的寫入限制。這個設定由所有執行個體共用。
2. 還原後的桌面會有以下變化：
    * 啟動器會自動加回 2 個廣告小工具與 MuMu 商店圖示，原本的圖示會被移到空白的格子，重新開機後仍然維持這個版面。
    * 推廣用的預留位置圖示不會恢復。
    * 以上行為已在橫向執行個體上驗證，尚未在直向執行個體上驗證。
3. 如果只要解除啟動畫面快取資料夾的寫入限制，請執行以下指令：

    ```powershell
    powershell -ExecutionPolicy Bypass -File .\MuMuAdClean.ps1 -Revert -Index none
    ```

4. 解除安裝 MuMuPlayer 之前，請先執行第 3 項的指令。否則 `startupImage` 資料夾仍有拒絕寫入的權限設定，解除安裝程式無法刪除這個資料夾。如果已經解除安裝，可以執行以下指令手動移除限制：

    ```powershell
    icacls "$env:APPDATA\Netease\MuMuPlayerGlobal\data\startupImage" /remove:d $env:USERNAME
    ```

## 疑難排解

1. **找不到 MuMuPlayer 安裝目錄：** 登錄檔的 Uninstall 機碼中，沒有任何項目的 `DisplayName` 包含 MuMu，且安裝目錄內有 `nx_main\MuMuManager.exe`。請以官方安裝程式重新安裝 MuMuPlayer。
2. **桌面欄位顯示「缺少 sqlite3」：** 執行個體的映像檔中沒有 `/system/bin/sqlite3`，因此無法清理桌面資料庫。移除 MuMu 商店的功能不受影響。
3. **桌面欄位顯示「SQL 執行失敗」：** 桌面資料庫的結構與本工具預期的不同，例如 MuMuPlayer 更新了啟動器。這種情況下清理會中止，資料庫維持原本的狀態。請提交 issue，並附上 MuMuPlayer 的版本。
4. **顯示「su 無法取得 Root 權限」：** Root 設定已經開啟，但 `su -c id` 沒有回傳 root。請確認執行個體的 Root 設定，並重新啟動執行個體。
5. **顯示「ADB 連線逾時」：** 執行個體沒有在 300 秒內完成開機，或 adb 連接埠拒絕連線。請先確認執行個體可以正常開機，再執行一次本工具。
6. **修改腳本後出現亂碼或語法錯誤：** `.ps1` 檔案必須以 UTF-8 BOM 編碼儲存。Windows PowerShell 5.1 讀取沒有 BOM 的 UTF-8 檔案時，會以系統字碼頁（例如 Big5）解讀內容，中文註解會因此破壞下一行程式碼。

## 免責聲明

1. 本專案與 NetEase（網易）及 MuMuPlayer 沒有任何關係，也沒有取得官方的授權或認可。MuMu 是其所有者的商標。
2. 使用本工具之前，請自行確認是否符合 MuMuPlayer 的使用條款。使用本工具所造成的任何問題，由使用者自行負責。

## 授權

本專案以 [MIT License](LICENSE) 授權。
