# SonarQube 原始碼掃描 + PDF 報告（安裝流程）

把這份範本（Docker SonarQube + REST API 產 PDF）搬到任何專案，**約 10 分鐘**可產出第一份 PDF 報告。

> **這版的關鍵差異**：PDF **不再依賴 cnes-report plugin**（它在現代 SonarQube 上已無法使用，見[第 7 節](#7-為什麼不用-cnes-report踩雷紀錄)）。
> 改用 `report-api.ps1` 純打 SonarQube REST API 組報告，再用 LibreOffice 容器轉 PDF —— 不綁任何 plugin，**任何 SonarQube 版本都能用**。

> **本機安裝位置：`D:\sonar`**（SonarQube server 的 home）。
> - server 從這裡啟動：`cd D:\sonar; docker compose up -d`
> - admin 帳密 `admin` / `Sonar-Admin-2026!`，token 存於 `D:\sonar\.sonar-token`
> - `scan.ps1` / `report-api.ps1` / `sonar-project.properties` 是**主副本**，複製到各專案根目錄、在該專案目錄執行
> - `report-api.ps1` 的 `-SonarHome` 預設 `D:\sonar`（用來找 `Dockerfile.libreoffice` 建 PDF 轉檔 image）

---

## 0. 前置條件

- Windows + PowerShell 5.1+
- Docker Desktop 已啟動
- 專案目錄是 Git repo（非必要，但有 SCM 資訊報告更完整）
- 至少 4 GB 可用記憶體給 SonarQube（含內建 Elasticsearch）

---

## 1. 架構 / Docker 元件

| 元件 | 來源 | 角色 | 由誰管理 |
|---|---|---|---|
| `sonarqube` 容器 | 官方 image `sonarqube:26.6.0.123539-community` | SonarQube server（內含 JS/TS/CSS/Vue 分析器） | `docker compose`（持續執行） |
| `sonar-db` 容器 | `postgres:15-alpine` | SonarQube 的資料庫 | `docker compose`（持續執行） |
| `sonarsource/sonar-scanner-cli` 容器 | 官方 image | 掃描原始碼並上傳 | `scan.ps1` 內 `docker run --rm`（一次性） |
| `fe-libreoffice:local` 容器 | `Dockerfile.libreoffice`（ubuntu + libreoffice + noto-cjk 字型） | 把 HTML 報告轉成 PDF | `report-api.ps1` 第一次跑會 build（~700MB），之後快取（一次性） |

```
┌──────────── docker compose up -d ────────────┐
│  sonar-db (postgres) ◄── jdbc ── sonarqube    │
│                                  :9000        │
└──────────────────────────────────┼───────────┘
                                    │ sonarnet（容器網路）
   scan.ps1  ─► sonar-scanner-cli ──┘  掃描上傳
                                    │
   report-api.ps1 ─► REST API ──────┘  撈 measures/issues/hotspots
                  ─► 組 HTML ─► fe-libreoffice（HTML → PDF）
```

> 不需要 cnes-report，也不需要自訂 `Dockerfile.sonarqube` 或 `sonar-plugins/`。

---

## 2. 要複製到新專案的檔案

從本範本根目錄複製到新專案根目錄：

```
docker-compose.yml
Dockerfile.libreoffice
scan.ps1
report-api.ps1            ← 產 PDF 用這支
sonar-project.properties  ← 唯一需要改的檔
.gitignore                ← 參考裡面跟 sonar 有關那幾行
```

不要複製本機產物：`.sonar-token`、`report.pdf`、`report.html`、`report-extracted/`、`.scannerwork/`。

> `report-api.ps1` 內含中文，**必須是 UTF-8 with BOM**。用 `Copy-Item` 複製會原樣保留 bytes（含 BOM），沒問題。若用其他方式重建檔案，務必存成「UTF-8 with BOM」，否則 PowerShell 5.1 會用系統 Big5 codepage 讀取造成中文亂碼、腳本解析失敗（見[第 8 節](#8-常見錯誤)）。

---

## 3. 唯一要改的地方：`sonar-project.properties`

`scan.ps1` 與 `report-api.ps1` 都會**自動從這個檔讀 `sonar.projectKey` / `sonar.projectName`**，所以一般只需改這一個檔：

```properties
sonar.projectKey=<新專案 key，建議小寫、用 dash>
sonar.projectName=<顯示名稱>
sonar.projectVersion=1.0

# Vue / 前端專案：掃 src 與 tests
sonar.sources=src
sonar.tests=tests
sonar.sourceEncoding=UTF-8

sonar.exclusions=\
  node_modules/**,\
  dist/**,\
  coverage/**,\
  doc/**,\
  public/**,\
  **/*.min.js,\
  **/*.min.css,\
  package-lock.json,\
  .scannerwork/**

# 留容器網路內名稱，不要改成 localhost
sonar.host.url=http://sonarqube:9000
```

> **同機要同時跑多個專案**才需要改 `docker-compose.yml` 的 `container_name` / `ports`（如 `9001:9000`）/ `networks.name`，並把 `scan.ps1`、`report-api.ps1` 的 `localhost:9000` 一起改。單一專案不用動。

---

## 4. 首次 bootstrap

### 4.1 起容器

```powershell
docker compose up -d
```

第一次會拉官方 image（~900MB）。等到 SonarQube 完全起來（首次約 1–3 分鐘）：

```powershell
while ($true) {
  try {
    $r = Invoke-RestMethod http://localhost:9000/api/system/status -TimeoutSec 3
    Write-Host $r.status
    if ($r.status -eq 'UP') { break }
  } catch { Write-Host "not ready" }
  Start-Sleep 6
}
```

### 4.2 改 admin 密碼 + 拿 token

預設帳密 `admin/admin`，第一次會強制改密碼，**至少 12 字元**。

```powershell
$newPwd = "Sonar-Admin-2026!"   # 自己挑 >=12 字元

# 改密碼
$auth = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("admin:admin"))
Invoke-RestMethod -Method Post -Uri "http://localhost:9000/api/users/change_password" `
  -Headers @{ Authorization = "Basic $auth" } `
  -Body @{ login = "admin"; previousPassword = "admin"; password = $newPwd }

# 產 user token（squ_ 開頭）
$auth2 = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("admin:${newPwd}"))
$tok = Invoke-RestMethod -Method Post -Uri "http://localhost:9000/api/user_tokens/generate" `
  -Headers @{ Authorization = "Basic $auth2" } -Body @{ name = "scan-report" }

$tok.token | Out-File -Encoding ascii -NoNewline .sonar-token
Write-Host "Token: $($tok.token)"
```

> 也可以瀏覽器到 `http://localhost:9000` → admin/admin 登入 → 改密碼 → My Account → Security → Generate Token。

### 4.3 掃描 + 產 PDF

```powershell
$tok = (Get-Content .sonar-token -Raw).Trim()
.\scan.ps1       -Token $tok      # 掃描並上傳（前端專案約 2 分鐘）
.\report-api.ps1 -Token $tok      # 撈 API → HTML → PDF
```

成果：
- `report.pdf`（主交付）
- `report.html`（中繼原稿，可直接瀏覽器開）
- Dashboard：`http://localhost:9000/dashboard?id=<projectKey>`

> `scan.ps1` 上傳後，SonarQube 背景 Compute Engine 還要幾秒處理。若剛掃完馬上跑 `report-api.ps1` 數字像是舊的，稍等幾秒再跑一次即可。

---

## 5. 日常使用（已 bootstrap 過）

```powershell
docker compose up -d
$tok = (Get-Content .sonar-token -Raw).Trim()
.\scan.ps1       -Token $tok
.\report-api.ps1 -Token $tok
```

不用了就：

```powershell
docker compose stop      # 保留資料、下次秒起
docker compose down      # 移除容器、保留 volume
docker compose down -v   # 全部清掉（含資料庫，要重新 bootstrap）
```

---

## 6. `report-api.ps1` 產出的內容

純用 REST API 取得並組成 PDF：

- 專案資訊、SonarQube 版本、Quality Gate 狀態與各條件
- 核心度量：ncloc、Bugs、Vulnerabilities、Security Hotspots、Code Smells、技術債、重複率、覆蓋率、複雜度、各評等 A–E、語言分布
- 問題統計：依類型、依嚴重度、規則排行
- 問題明細：依規則分組，逐筆 `檔案:行號` + 訊息
- Security Hotspots：依分類，逐筆位置 + 風險機率 + 訊息

參數：`-Token`（必填）、`-ProjectKey` / `-ProjectName`（未填時自動讀 `sonar-project.properties`）、`-HostUrl`（預設 `http://localhost:9000`）。

---

## 7. 為什麼不用 cnes-report（踩雷紀錄）

舊版本範本用 cnes-report plugin 產 PDF。**它在現代 SonarQube 已是死路**（2026-06 實測）：

| SonarQube | 執行的 Java | cnes-report 5.0.4 結果 |
|---|---|---|
| 9.9（舊 LTS） | Java 11/17 | ✅ 搭配 cnes 4.3.0 可用，但 9.9 的舊分析器會把 Vue `:deep()` 誤報成 bug |
| 25.1（Community） | Java 17 | ❌ plugin 用 Java 21 編譯 → `UnsupportedClassVersionError`，SonarQube 直接 crash |
| 26.6（Community） | Java 21 | ❌ plugin 載入 OK，但呼叫產報告 API → protobuf `NoSuchMethodError: parseUnknownField` |

→ **沒有任何現代 SonarQube 版本能讓 cnes-report 同時「載入」又「產報告」**。官方相容矩陣也只標到 SonarQube 25.1.x，且 25.5+ 連 plugin manifest 都讀不了。

結論：放棄 plugin，改用 REST API 自組報告（`report-api.ps1`）。好處是**徹底擺脫版本相容地獄**，SonarQube 可永遠用最新版（最新分析器、最佳 Vue/現代語法支援）。

---

## 8. 常見錯誤

### 中文變亂碼 / 腳本解析失敗（`Missing ')'`、`string is missing the terminator`）
`.ps1` 不是 UTF-8 with BOM。PowerShell 5.1 沒看到 BOM 會用系統 Big5 讀取，中文（含 `—`、引號）全毀。**存成 UTF-8 with BOM**。補 BOM：
```powershell
$p="report-api.ps1"; $b=[IO.File]::ReadAllBytes($p)
if (-not ($b[0]-eq0xEF -and $b[1]-eq0xBB -and $b[2]-eq0xBF)) { [IO.File]::WriteAllBytes($p, ([byte[]](0xEF,0xBB,0xBF))+$b) }
```

### `Unable to index into an object of type PSObject`
PowerShell 變數**不分大小寫**：hashtable 別取名 `$M` 又用 `$m` 當迴圈變數（會互蓋）。本範本已改用 `$Measures`。

### `Cannot remove item report.pdf ... being used by another process`
你開著 PDF 檢視器鎖住了檔案。關掉再重跑。

### Report API / 查詢回 401
token type 要對：用 **User Token（`squ_`）**。瀏覽器 My Account → Security 產生。

### `Password must be at least 12 characters long`
新版 SonarQube 強制 12 字元密碼。

### `Cannot reach http://localhost:9000`
SonarQube 還沒起完（首次 1–3 分鐘）。看 log：`docker logs sonarqube --tail 50`。

### 容器一直 restart / Elasticsearch 起不來
通常是 `vm.max_map_count` 太低。Docker Desktop (WSL2) 預設已是 262144，多半沒事；若有問題在 WSL 設 `sysctl -w vm.max_map_count=262144`。

---

## 9. 之後可做的延伸

- **CI 整合**：GitHub Actions / GitLab CI 跑同樣的 compose + `scan.ps1`，把 `report.pdf` 當 artifact。
- **Quality Gate 卡關**：在 SonarQube UI 設門檻，scanner 回非零退出碼讓 CI 失敗。
- **無障礙規則**：26.x 內建大量 a11y 規則（如表單 label 綁定 `Web:S6853`），數量可能很多，視需求調整 Quality Profile。

---

### 附錄：從舊 cnes 範本升級時可刪除的檔案

若你是從舊版範本沿用過來，下列檔案/目錄已不再需要，可刪除：
`Dockerfile.sonarqube`、`sonar-plugins/`、`report.ps1`（舊 cnes 版，已被 `report-api.ps1` 取代）。
