# SonarQube 原始碼掃描環境

自架 **SonarQube**（Docker）+ 用 **REST API 產 PDF 報告**的可攜掃描環境。

- SonarQube server 用 Docker Compose 一鍵啟動（官方 image `sonarqube:26.6.0.123539-community`）
- 可掃描任意專案的原始碼（JS / TS / Vue / CSS …）
- 產出 **PDF 報告** —— 不依賴已失效的 cnes-report plugin，改用純 REST API 自組（見 [`SONARQUBE.md` §7](./SONARQUBE.md)）

> 完整安裝流程、bootstrap、疑難排解請見 **[`SONARQUBE.md`](./SONARQUBE.md)**。本檔只放概覽與快速開始。

---

## 需求

- Windows + PowerShell 5.1+
- Docker Desktop（已啟動，建議給 SonarQube ≥ 4GB 記憶體）

---

## 目錄結構

| 檔案 | 說明 |
|------|------|
| `docker-compose.yml` | SonarQube server + PostgreSQL，從本目錄 `docker compose up -d` 啟動 |
| `Dockerfile.libreoffice` | PDF 轉檔用的 LibreOffice 容器（`report-api.ps1` 首次會用它 build image） |
| `scan.ps1` | 掃描腳本（**主副本**，複製到各專案根目錄使用） |
| `report-api.ps1` | 打 REST API → 組 HTML → 轉 PDF（**主副本**） |
| `sonar-project.properties` | 專案設定**範本**（複製到專案後改 `projectKey`） |
| `SONARQUBE.md` | 完整安裝流程與踩雷紀錄 |
| `.sonar-token` | 本機 token（已被 `.gitignore` 排除，不進 repo） |

`scan.ps1` 與 `report-api.ps1` 會**自動從專案目錄的 `sonar-project.properties` 讀取 `projectKey`**，所以每個專案通常只需改那一個檔。

---

## 快速開始

### 1. 啟動 SonarQube server

```powershell
cd <本 repo 目錄>          # 原始安裝位置為 D:\sonar
docker compose up -d
# 等到 http://localhost:9000/api/system/status 回 UP（首次約 1–3 分鐘）
```

### 2. 首次設定（改密碼 + 取得 token）

預設帳密 `admin/admin`，首次強制改密碼（≥12 字元），再產生一組 User Token 存到 `.sonar-token`。
詳細指令見 [`SONARQUBE.md` §4.2](./SONARQUBE.md)。

### 3. 掃描專案並產 PDF

在**目標專案的根目錄**（已放好 `sonar-project.properties` + 兩支 `.ps1`）執行：

```powershell
$tok = (Get-Content <本 repo>\.sonar-token -Raw).Trim()
.\scan.ps1       -Token $tok      # 掃描並上傳
.\report-api.ps1 -Token $tok      # → report.pdf
```

成果：`report.pdf`（主交付）、`report.html`（中繼）、Dashboard `http://localhost:9000/dashboard?id=<projectKey>`。

---

## 在新專案使用

1. 把 `scan.ps1`、`report-api.ps1`、`sonar-project.properties` 複製到新專案根目錄。
2. 改 `sonar-project.properties` 的 `sonar.projectKey` / `sonar.projectName` / `sonar.sources`。
3. 依上面「快速開始 3.」執行。

---

## 注意事項

- **腳本編碼**：`report-api.ps1` 含中文，必須維持 **UTF-8 with BOM**，否則 PowerShell 5.1 會用系統 Big5 讀取造成亂碼解析失敗。
- **`-SonarHome`**：`report-api.ps1` 用 `-SonarHome` 找 `Dockerfile.libreoffice`（預設 `D:\sonar`）。若你把此 repo clone 到別的路徑，掃描時請加 `-SonarHome <你的路徑>`，或改腳本內預設值。
- **不要 commit 機密/產物**：`.sonar-token`、`report.pdf`、`report.html`、`.scannerwork/` 已列入 `.gitignore`。
