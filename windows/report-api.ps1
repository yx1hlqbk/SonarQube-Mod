param(
    [Parameter(Mandatory=$true, HelpMessage="SonarQube User Token (squ_...)")]
    [string]$Token,
    [string]$ProjectKey = "",
    [string]$ProjectName = "",
    [string]$HostUrl = "http://localhost:9000",
    [string]$SonarHome = "D:\SonarQube"
)

# 透過 SonarQube REST API 取資料，自組 HTML 報告，再用 LibreOffice 容器轉 PDF。
# 不依賴任何 SonarQube plugin（cnes-report），故不受 plugin 與 SonarQube 版本相容性限制。

$ErrorActionPreference = "Stop"

# 未指定時，從當前目錄的 sonar-project.properties 自動讀取 projectKey / projectName
$propFile = Join-Path $PWD "sonar-project.properties"
if (Test-Path $propFile) {
    foreach ($line in Get-Content $propFile) {
        if ($line -match '^\s*sonar\.projectKey\s*=\s*(.+?)\s*$'  -and -not $ProjectKey)  { $ProjectKey  = $matches[1] }
        if ($line -match '^\s*sonar\.projectName\s*=\s*(.+?)\s*$' -and -not $ProjectName) { $ProjectName = $matches[1] }
    }
}
if (-not $ProjectKey) { Write-Host "找不到 projectKey：請用 -ProjectKey 指定，或在 sonar-project.properties 設定 sonar.projectKey" -ForegroundColor Red; exit 1 }
if (-not $ProjectName) { $ProjectName = $ProjectKey }

$ImageName  = "fe-libreoffice:local"
$HtmlPath   = Join-Path $PWD "report.html"
$FinalPdf   = Join-Path $PWD "report.pdf"

$basicAuth = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${Token}:"))
$H = @{ Authorization = "Basic $basicAuth" }
function Api($path) { Invoke-RestMethod -Uri "$HostUrl/$path" -Headers $H -TimeoutSec 30 }
function Enc($s) { if ($null -eq $s) { return "" } [System.Net.WebUtility]::HtmlEncode([string]$s) }

Write-Host "[1/5] 檢查 SonarQube..." -ForegroundColor Cyan
$st = Api "api/system/status"
if ($st.status -ne "UP") { Write-Host "SonarQube 非 UP：$($st.status)" -ForegroundColor Red; exit 1 }

Write-Host "[2/5] 抓取度量 / Quality Gate / 問題 / Hotspots..." -ForegroundColor Cyan

# --- 度量 ---
$metricKeys = "alert_status,bugs,vulnerabilities,code_smells,security_hotspots,ncloc,files,sqale_index,sqale_rating,reliability_rating,security_rating,security_review_rating,duplicated_lines_density,coverage,complexity,cognitive_complexity,comment_lines_density,ncloc_language_distribution"
$mc = Api "api/measures/component?component=$ProjectKey&metricKeys=$metricKeys"
$Measures = @{}
foreach ($m in $mc.component.measures) { $Measures[$m.metric] = $m.value }
function Metric($k, $d="—") { if ($Measures.ContainsKey($k)) { $Measures[$k] } else { $d } }
function Rating($k) { $v=[int][double](Metric $k 0); switch($v){1{"A"}2{"B"}3{"C"}4{"D"}5{"E"}default{"—"}} }
function Debt($min) { $min=[int][double]$min; if($min -le 0){return "0 min"}; $d=[math]::Floor($min/480); $h=[math]::Floor(($min%480)/60); $mm=$min%60; (@("${d}d"|?{$d -gt 0}),@("${h}h"|?{$h -gt 0}),@("${mm}min"|?{$mm -gt 0}) | %{$_}) -join " " }

# --- Quality Gate ---
$qg = Api "api/qualitygates/project_status?projectKey=$ProjectKey"
$qgStatus = $qg.projectStatus.status

# --- 問題彙整 facets ---
$facet = Api "api/issues/search?componentKeys=$ProjectKey&resolved=false&ps=1&facets=severities,types,rules"
function Facet($name) { ($facet.facets | Where-Object { $_.property -eq $name }).values }

# --- 所有問題（分頁）---
$issues = @()
$p = 1
do {
    $r = Api "api/issues/search?componentKeys=$ProjectKey&resolved=false&ps=500&p=$p&additionalFields=rules"
    $issues += $r.issues
    $total = $r.total; $p++
} while ($issues.Count -lt $total -and $p -le 20)

# 規則 key -> 名稱
$ruleNames = @{}
if ($facet) {
    $rk = (Facet "rules" | Select-Object -ExpandProperty val) -join ","
    if ($rk) {
        try { (Api "api/rules/search?rule_keys=$([uri]::EscapeDataString($rk))&ps=500&f=name,langName").rules | ForEach-Object { $ruleNames[$_.key] = $_.name } } catch {}
    }
}
function RuleName($k) { if ($ruleNames.ContainsKey($k)) { $ruleNames[$k] } else { $k } }

# --- Hotspots ---
$hotspots = @()
$p = 1
do {
    $r = Api "api/hotspots/search?projectKey=$ProjectKey&ps=500&p=$p"
    $hotspots += $r.hotspots
    $htotal = $r.paging.total; $p++
} while ($hotspots.Count -lt $htotal -and $p -le 20)

Write-Host "[3/5] 組裝 HTML（問題 $($issues.Count) 筆 / Hotspots $($hotspots.Count) 筆）..." -ForegroundColor Cyan

$now = Get-Date -Format "yyyy-MM-dd HH:mm"
$sb = [System.Text.StringBuilder]::new()
[void]$sb.Append(@"
<!DOCTYPE html><html><head><meta charset="utf-8"><style>
body { font-family: 'Noto Sans CJK TC','Noto Sans CJK SC',sans-serif; font-size: 11pt; color:#222; }
h1 { font-size: 20pt; border-bottom: 3px solid #4b9fd5; padding-bottom:6px; }
h2 { font-size: 15pt; color:#1d4f73; border-bottom:1px solid #ccc; padding-bottom:3px; margin-top:22px; }
h3 { font-size: 12pt; color:#333; margin-top:16px; }
table { border-collapse: collapse; width: 100%; margin: 8px 0; }
th,td { border: 1px solid #bbb; padding: 4px 8px; text-align: left; vertical-align: top; }
th { background: #eef4f9; }
.kv td:first-child { background:#f7f9fb; font-weight:bold; width:34%; }
.badge { padding:1px 7px; border-radius:3px; color:#fff; font-weight:bold; font-size:10pt; }
.ok{background:#00aa00;} .err{background:#d4333f;} .warn{background:#ed7d20;}
.sev-BLOCKER{color:#d4333f;font-weight:bold;} .sev-CRITICAL{color:#d4333f;} .sev-HIGH{color:#d4333f;}
.sev-MAJOR{color:#ed7d20;} .sev-MEDIUM{color:#ed7d20;} .sev-MINOR{color:#b0843b;} .sev-LOW{color:#b0843b;} .sev-INFO{color:#888;}
.small{color:#666;font-size:9pt;} .loc{font-family:Consolas,monospace;font-size:9pt;color:#1d4f73;}
.pb{page-break-before:always;}
</style></head><body>
"@)
[void]$sb.Append("<h1>SonarQube 原始碼掃描報告</h1>")
[void]$sb.Append("<p class='small'>專案：$(Enc $ProjectName) (`$ProjectKey`=$(Enc $ProjectKey))　|　產出時間：$now　|　SonarQube $($st.version)</p>")

# Quality Gate
$qgClass = if ($qgStatus -eq "OK") {"ok"} elseif ($qgStatus -eq "ERROR") {"err"} else {"warn"}
$qgText  = if ($qgStatus -eq "OK") {"通過 PASSED"} elseif ($qgStatus -eq "ERROR") {"未通過 FAILED"} else {$qgStatus}
[void]$sb.Append("<h2>Quality Gate</h2><p>狀態：<span class='badge $qgClass'>$qgText</span></p>")
if ($qg.projectStatus.conditions) {
    [void]$sb.Append("<table><tr><th>條件</th><th>狀態</th><th>實際值</th><th>門檻</th></tr>")
    foreach ($c in $qg.projectStatus.conditions) {
        $cs = if($c.status -eq 'OK'){"<span class='badge ok'>OK</span>"}else{"<span class='badge err'>$($c.status)</span>"}
        [void]$sb.Append("<tr><td>$(Enc $c.metricKey)</td><td>$cs</td><td>$(Enc $c.actualValue)</td><td>$(Enc $c.comparator) $(Enc $c.errorThreshold)</td></tr>")
    }
    [void]$sb.Append("</table>")
}

# 核心度量
[void]$sb.Append("<h2>核心度量</h2><table class='kv'>")
[void]$sb.Append("<tr><td>程式碼行數 (ncloc)</td><td>$(Metric 'ncloc')　（檔案數 $(Metric 'files')）</td></tr>")
[void]$sb.Append("<tr><td>Bugs</td><td>$(Metric 'bugs')　可靠性評等 $(Rating 'reliability_rating')</td></tr>")
[void]$sb.Append("<tr><td>Vulnerabilities</td><td>$(Metric 'vulnerabilities')　安全性評等 $(Rating 'security_rating')</td></tr>")
[void]$sb.Append("<tr><td>Security Hotspots</td><td>$(Metric 'security_hotspots')　安全複核評等 $(Rating 'security_review_rating')</td></tr>")
[void]$sb.Append("<tr><td>Code Smells</td><td>$(Metric 'code_smells')　可維護性評等 $(Rating 'sqale_rating')</td></tr>")
[void]$sb.Append("<tr><td>技術債 (sqale_index)</td><td>$(Debt (Metric 'sqale_index' 0))</td></tr>")
[void]$sb.Append("<tr><td>重複行比例</td><td>$(Metric 'duplicated_lines_density' '0')%</td></tr>")
[void]$sb.Append("<tr><td>測試覆蓋率</td><td>$(Metric 'coverage' '無資料')%</td></tr>")
[void]$sb.Append("<tr><td>圈複雜度 / 認知複雜度</td><td>$(Metric 'complexity') / $(Metric 'cognitive_complexity')</td></tr>")
[void]$sb.Append("<tr><td>註解密度</td><td>$(Metric 'comment_lines_density' '0')%</td></tr>")
[void]$sb.Append("<tr><td>語言分布</td><td>$(Enc (Metric 'ncloc_language_distribution'))</td></tr>")
[void]$sb.Append("</table>")

# 問題統計
[void]$sb.Append("<h2>問題統計</h2>")
[void]$sb.Append("<h3>依類型</h3><table><tr><th>類型</th><th>數量</th></tr>")
foreach ($v in (Facet "types")) { [void]$sb.Append("<tr><td>$(Enc $v.val)</td><td>$($v.count)</td></tr>") }
[void]$sb.Append("</table>")
[void]$sb.Append("<h3>依嚴重度</h3><table><tr><th>嚴重度</th><th>數量</th></tr>")
foreach ($v in (Facet "severities")) { [void]$sb.Append("<tr><td class='sev-$($v.val)'>$(Enc $v.val)</td><td>$($v.count)</td></tr>") }
[void]$sb.Append("</table>")

# 規則排行
[void]$sb.Append("<h3>規則排行（依出現次數）</h3><table><tr><th>次數</th><th>規則</th><th>規則代碼</th></tr>")
foreach ($v in ((Facet "rules") | Sort-Object count -Descending)) {
    [void]$sb.Append("<tr><td>$($v.count)</td><td>$(Enc (RuleName $v.val))</td><td class='loc'>$(Enc $v.val)</td></tr>")
}
[void]$sb.Append("</table>")

# 問題明細（依規則分組）
[void]$sb.Append("<h2 class='pb'>問題明細（依規則分組）</h2>")
$grouped = $issues | Group-Object rule | Sort-Object Count -Descending
foreach ($g in $grouped) {
    $sample = $g.Group[0]
    [void]$sb.Append("<h3>$(Enc (RuleName $g.Name)) <span class='small'>[$($g.Name)] × $($g.Count) ・ <span class='sev-$($sample.severity)'>$($sample.severity)</span> ・ $($sample.type)</span></h3>")
    [void]$sb.Append("<table><tr><th style='width:42%'>位置</th><th>訊息</th></tr>")
    foreach ($i in ($g.Group | Sort-Object component,line)) {
        $loc = ($i.component -replace "^$([regex]::Escape($ProjectKey)):","") + ":" + $i.line
        [void]$sb.Append("<tr><td class='loc'>$(Enc $loc)</td><td>$(Enc $i.message)</td></tr>")
    }
    [void]$sb.Append("</table>")
}

# Hotspots
[void]$sb.Append("<h2 class='pb'>Security Hotspots（待人工複核）</h2>")
if ($hotspots.Count -eq 0) {
    [void]$sb.Append("<p>無。</p>")
} else {
    $hg = $hotspots | Group-Object securityCategory | Sort-Object Count -Descending
    foreach ($g in $hg) {
        [void]$sb.Append("<h3>$(Enc $g.Name) <span class='small'>× $($g.Count)</span></h3>")
        [void]$sb.Append("<table><tr><th style='width:42%'>位置</th><th>風險機率</th><th>訊息</th></tr>")
        foreach ($i in ($g.Group | Sort-Object component,line)) {
            $loc = ($i.component -replace "^$([regex]::Escape($ProjectKey)):","") + ":" + $i.line
            [void]$sb.Append("<tr><td class='loc'>$(Enc $loc)</td><td>$(Enc $i.vulnerabilityProbability)</td><td>$(Enc $i.message)</td></tr>")
        }
        [void]$sb.Append("</table>")
    }
}
[void]$sb.Append("</body></html>")

# 寫出 HTML（UTF-8 無 BOM）
[System.IO.File]::WriteAllText($HtmlPath, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))

Write-Host "[4/5] 確認 LibreOffice image..." -ForegroundColor Cyan
if (-not (docker images -q $ImageName)) {
    $loDockerfile = Join-Path $SonarHome "Dockerfile.libreoffice"
    if (-not (Test-Path $loDockerfile)) {
        Write-Host "找不到 $loDockerfile —— 請用 -SonarHome 指定放 Dockerfile.libreoffice 的目錄。" -ForegroundColor Red; exit 1
    }
    Write-Host "  首次建置 $ImageName（約 5 分鐘 / 700MB）..." -ForegroundColor Yellow
    docker build -f $loDockerfile -t $ImageName $SonarHome
    if ($LASTEXITCODE -ne 0) { Write-Host "LibreOffice image 建置失敗" -ForegroundColor Red; exit 1 }
}

Write-Host "[5/5] HTML -> PDF (LibreOffice)..." -ForegroundColor Cyan
if (Test-Path $FinalPdf) {
    try { Remove-Item $FinalPdf -Force -ErrorAction Stop }
    catch { Write-Host "無法覆寫 $FinalPdf —— 請先關閉正在開啟它的程式（PDF 檢視器）後重試。" -ForegroundColor Red; exit 1 }
}
docker run --rm -v "${PWD}:/data" $ImageName soffice --headless --convert-to pdf --outdir /data report.html | Out-Null
if (-not (Test-Path $FinalPdf)) { Write-Host "PDF 轉檔失敗" -ForegroundColor Red; exit 1 }

Write-Host "`n✅ PDF 已產生：$FinalPdf ($([math]::Round((Get-Item $FinalPdf).Length/1KB)) KB)" -ForegroundColor Green
Write-Host "   HTML 原稿：$HtmlPath" -ForegroundColor DarkGray
