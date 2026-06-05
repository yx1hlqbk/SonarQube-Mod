# SonarQube 原始碼掃描環境

自架 **SonarQube**（Docker）+ 用 **REST API 產 PDF 報告**的可攜掃描環境，提供 **Windows / Linux / macOS** 三平台腳本。

- SonarQube server 用 Docker Compose 一鍵啟動（官方 image `sonarqube:26.6.0.123539-community`）
- 可掃描任意專案的原始碼（JS / TS / Vue / CSS …）
- 產出 **PDF 報告** —— 不依賴已失效的 cnes-report plugin，改用純 REST API 自組（見 [`SONARQUBE.md` §7](./SONARQUBE.md)）

> 完整安裝流程、bootstrap、疑難排解請見 **[`SONARQUBE.md`](./SONARQUBE.md)**。本檔只放概覽與快速開始。

---

## 需求

| 平台 | 腳本 | 需要的工具 |
|------|------|-----------|
| Windows | `*.ps1` | PowerShell 5.1+、Docker Desktop |
| Linux / macOS | `*.sh` | bash、`curl`、`jq`、Docker |

共通：Docker 已啟動，建議給 SonarQube ≥ 4GB 記憶體。
Linux/macOS 裝 jq：`sudo apt install jq` 或 `brew install jq`。

---

## 目錄結構

| 檔案 | 說明 |
|------|------|
| `docker-compose.yml` | SonarQube server + PostgreSQL，從本目錄 `docker compose up -d` 啟動（已釘 `name: sonar`，搬資料夾不影響資料） |
| `Dockerfile.libreoffice` | PDF 轉檔用的 LibreOffice 容器（首次產 PDF 時 build，之後快取） |
| `scan.ps1` / `scan.sh` | 掃描腳本（Windows / Linux·macOS） |
| `report-api.ps1` / `report-api.sh` | 打 REST API → 組 HTML → 轉 PDF（Windows / Linux·macOS） |
| `sonar-project.properties` | 專案設定**範本**（複製到專案後改 `projectKey`） |
| `SONARQUBE.md` | 完整安裝流程與踩雷紀錄 |
| `.gitattributes` | 強制 `.sh` 用 LF、`.ps1` 用 CRLF 換行 |
| `.sonar-token` | 本機 token（`.gitignore` 排除，不進 repo） |

`scan` 與 `report-api`（兩平台皆同）會**自動從專案目錄的 `sonar-project.properties` 讀取 `projectKey`**，所以每個專案通常只需改那一個檔。
`scan.ps1`/`report-api.ps1` 與 `scan.sh`/`report-api.sh` 是同一套邏輯的兩平台版本，互為對應。

---

## 快速開始

### 1. 啟動 SonarQube server（任一平台，在本 repo 目錄）

```bash
cd <本 repo 目錄>          # 本機安裝位置：D:\SonarQube
docker compose up -d
# 等到 http://localhost:9000/api/system/status 回 UP（首次約 1–3 分鐘）
```

### 2. 首次設定（改密碼 + 取得 token）

預設帳密 `admin/admin`，首次強制改密碼（≥12 字元），再產生一組 User Token 存到 `.sonar-token`。
詳細指令見 [`SONARQUBE.md` §4.2](./SONARQUBE.md)。

### 3. 掃描專案並產 PDF

在**目標專案的根目錄**（已放好 `sonar-project.properties` + 對應平台的兩支腳本）執行：

**Windows（PowerShell）**
```powershell
$tok = (Get-Content <本 repo>\.sonar-token -Raw).Trim()
.\scan.ps1       -Token $tok
.\report-api.ps1 -Token $tok      # → report.pdf
```

**Linux / macOS（bash）**
```bash
tok=$(cat <本 repo>/.sonar-token)
./scan.sh       --token "$tok"
./report-api.sh --token "$tok"    # → report.pdf
```

成果：`report.pdf`（主交付）、`report.html`（中繼）、Dashboard `http://localhost:9000/dashboard?id=<projectKey>`。

---

## 在新專案使用

1. 把對應平台的兩支腳本 + `sonar-project.properties` 複製到新專案根目錄：
   - Windows：`scan.ps1`、`report-api.ps1`、`sonar-project.properties`
   - Linux/macOS：`scan.sh`、`report-api.sh`、`sonar-project.properties`（記得 `chmod +x *.sh`）
2. 改 `sonar-project.properties` 的 `sonar.projectKey` / `sonar.projectName` / `sonar.sources`。
3. 依上面「快速開始 3.」執行。

---

## 注意事項

- **平台對應**：`.sh` 給 Linux/macOS；Windows 請用 `.ps1`（git-bash 因 docker volume 路徑轉換問題不適合直接跑 `.sh`，必要時用 WSL）。
- **PowerShell 腳本編碼**：`report-api.ps1` 含中文，必須維持 **UTF-8 with BOM**，否則 PowerShell 5.1 會用系統 Big5 讀取造成亂碼解析失敗。
- **bash 腳本換行**：`.sh` 必須是 **LF**（`.gitattributes` 已強制）；勿在 Windows 編輯器存成 CRLF。
- **找 LibreOffice 用的 Dockerfile**：
  - `report-api.ps1` 用 `-SonarHome`（預設 `D:\SonarQube`）
  - `report-api.sh` 用 `--sonar-home` 或環境變數 `SONAR_HOME`
  - clone/搬到別的路徑時請對應調整，或先手動建一次 image：
    `docker build -f <home>/Dockerfile.libreoffice -t fe-libreoffice:local <home>`
- **不要 commit 機密/產物**：`.sonar-token`、`report.pdf`、`report.html`、`.scannerwork/` 已列入 `.gitignore`。
