#!/usr/bin/env bash
# SonarQube REST API -> HTML -> PDF（Linux / macOS）。Windows 請用 report-api.ps1。
# 不依賴任何 SonarQube plugin。需要：curl、jq、docker。
# 用法：./report-api.sh --token <squ_...> [--project-key KEY] [--host URL] [--sonar-home DIR]
set -euo pipefail

TOKEN=""; PROJECT_KEY=""; PROJECT_NAME=""
HOST_URL="http://localhost:9000"
SONAR_HOME="${SONAR_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    -t|--token)      TOKEN="$2"; shift 2;;
    --project-key)   PROJECT_KEY="$2"; shift 2;;
    --project-name)  PROJECT_NAME="$2"; shift 2;;
    --host)          HOST_URL="$2"; shift 2;;
    --sonar-home)    SONAR_HOME="$2"; shift 2;;
    *) echo "未知參數: $1"; exit 1;;
  esac
done
[[ -z "$TOKEN" ]] && { echo "用法: ./report-api.sh --token <squ_...> [--project-key KEY]"; exit 1; }

# 未指定時，從當前目錄 sonar-project.properties 自動讀 projectKey / projectName
if [[ -f sonar-project.properties ]]; then
  [[ -z "$PROJECT_KEY"  ]] && PROJECT_KEY=$(sed -nE 's/^[[:space:]]*sonar\.projectKey[[:space:]]*=[[:space:]]*(.+)/\1/p' sonar-project.properties | tr -d '\r' | tail -1)
  [[ -z "$PROJECT_NAME" ]] && PROJECT_NAME=$(sed -nE 's/^[[:space:]]*sonar\.projectName[[:space:]]*=[[:space:]]*(.+)/\1/p' sonar-project.properties | tr -d '\r' | tail -1)
fi
[[ -z "$PROJECT_KEY" ]] && { echo "找不到 projectKey：用 --project-key 指定，或在 sonar-project.properties 設定 sonar.projectKey"; exit 1; }
[[ -z "$PROJECT_NAME" ]] && PROJECT_NAME="$PROJECT_KEY"

IMAGE="fe-libreoffice:local"
HTML="$PWD/report.html"
PDF="$PWD/report.pdf"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

api()    { curl -s -u "${TOKEN}:" "$HOST_URL/$1"; }
urlenc() { jq -rn --arg s "$1" '$s|@uri'; }
esc()    { jq -rn --arg s "${1:-}" '$s|@html'; }

echo "[1/5] 檢查 SonarQube..."
api "api/system/status" > "$TMP/status.json"
[[ "$(jq -r '.status' "$TMP/status.json")" == "UP" ]] || { echo "SonarQube 非 UP，請先 docker compose up -d"; exit 1; }
SQ_VER=$(jq -r '.version' "$TMP/status.json")

echo "[2/5] 抓取度量 / Quality Gate / 問題 / Hotspots..."
api "api/measures/component?component=$PROJECT_KEY&metricKeys=alert_status,bugs,vulnerabilities,code_smells,security_hotspots,ncloc,files,sqale_index,sqale_rating,reliability_rating,security_rating,security_review_rating,duplicated_lines_density,coverage,complexity,cognitive_complexity,comment_lines_density,ncloc_language_distribution" > "$TMP/measures.json"
jq '[.component.measures[]|{(.metric): .value}]|add // {}' "$TMP/measures.json" > "$TMP/m.json"
api "api/qualitygates/project_status?projectKey=$PROJECT_KEY" > "$TMP/qg.json"
api "api/issues/search?componentKeys=$PROJECT_KEY&resolved=false&ps=1&facets=severities,types,rules" > "$TMP/facets.json"

# 全部問題（分頁累積）
echo '[]' > "$TMP/issues.json"
p=1
while :; do
  api "api/issues/search?componentKeys=$PROJECT_KEY&resolved=false&ps=500&p=$p" > "$TMP/page.json"
  total=$(jq '.total' "$TMP/page.json")
  jq -s '.[0] + .[1].issues' "$TMP/issues.json" "$TMP/page.json" > "$TMP/issues2.json"
  mv "$TMP/issues2.json" "$TMP/issues.json"
  got=$(jq 'length' "$TMP/issues.json")
  if [[ "$got" -ge "$total" || "$p" -ge 20 ]]; then break; fi
  p=$((p+1))
done

# 規則 key -> 名稱
RK=$(jq -r '[.[].rule]|unique|join(",")' "$TMP/issues.json")
echo '{}' > "$TMP/rulemap.json"
if [[ -n "$RK" ]]; then
  api "api/rules/search?rule_keys=$(urlenc "$RK")&ps=500&f=name,langName" > "$TMP/rules.json"
  jq '[.rules[]?|{(.key): .name}]|add // {}' "$TMP/rules.json" > "$TMP/rulemap.json"
fi

# Hotspots（分頁累積）
echo '[]' > "$TMP/hotspots.json"
p=1
while :; do
  api "api/hotspots/search?projectKey=$PROJECT_KEY&ps=500&p=$p" > "$TMP/hpage.json"
  htotal=$(jq '.paging.total' "$TMP/hpage.json")
  jq -s '.[0] + .[1].hotspots' "$TMP/hotspots.json" "$TMP/hpage.json" > "$TMP/hotspots2.json"
  mv "$TMP/hotspots2.json" "$TMP/hotspots.json"
  hgot=$(jq 'length' "$TMP/hotspots.json")
  if [[ "$hgot" -ge "$htotal" || "$p" -ge 20 ]]; then break; fi
  p=$((p+1))
done

ICOUNT=$(jq 'length' "$TMP/issues.json")
HCOUNT=$(jq 'length' "$TMP/hotspots.json")
echo "[3/5] 組裝 HTML（問題 $ICOUNT 筆 / Hotspots $HCOUNT 筆）..."

# 小工具
metric() { jq -r --arg k "$1" --arg d "${2:-—}" '.[$k] // $d' "$TMP/m.json"; }
rating() {
  local v; v=$(jq -r --arg k "$1" '.[$k] // empty' "$TMP/m.json")
  case "${v%%.*}" in 1) echo A;; 2) echo B;; 3) echo C;; 4) echo D;; 5) echo E;; *) echo "—";; esac
}
debt() {
  local min=${1:-0}; min=${min%%.*}; [[ -z "$min" || "$min" -le 0 ]] && { echo "0 min"; return; }
  local d=$((min/480)) h=$(((min%480)/60)) mm=$((min%60)) out=""
  [[ $d -gt 0 ]] && out="${out}${d}d "
  [[ $h -gt 0 ]] && out="${out}${h}h "
  [[ $mm -gt 0 ]] && out="${out}${mm}min"
  echo "${out:-0 min}"
}

NOW=$(date '+%Y-%m-%d %H:%M')

# ---- HTML 開頭 + CSS ----
cat > "$HTML" <<'HEAD'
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
HEAD

{
  echo "<h1>SonarQube 原始碼掃描報告</h1>"
  echo "<p class='small'>專案：$(esc "$PROJECT_NAME") (projectKey=$(esc "$PROJECT_KEY")) | 產出時間：$NOW | SonarQube $SQ_VER</p>"

  # Quality Gate
  QG=$(jq -r '.projectStatus.status' "$TMP/qg.json")
  case "$QG" in OK) qc=ok; qt="通過 PASSED";; ERROR) qc=err; qt="未通過 FAILED";; *) qc=warn; qt="$QG";; esac
  echo "<h2>Quality Gate</h2><p>狀態：<span class='badge $qc'>$qt</span></p>"
  echo "<table><tr><th>條件</th><th>狀態</th><th>實際值</th><th>門檻</th></tr>"
  jq -r '.projectStatus.conditions[]? | "<tr><td>"+(.metricKey|@html)+"</td><td>"+(.status)+"</td><td>"+((.actualValue//"")|@html)+"</td><td>"+((.comparator//"")|@html)+" "+((.errorThreshold//"")|@html)+"</td></tr>"' "$TMP/qg.json"
  echo "</table>"

  # 核心度量
  echo "<h2>核心度量</h2><table class='kv'>"
  echo "<tr><td>程式碼行數 (ncloc)</td><td>$(metric ncloc)（檔案數 $(metric files)）</td></tr>"
  echo "<tr><td>Bugs</td><td>$(metric bugs)　可靠性評等 $(rating reliability_rating)</td></tr>"
  echo "<tr><td>Vulnerabilities</td><td>$(metric vulnerabilities)　安全性評等 $(rating security_rating)</td></tr>"
  echo "<tr><td>Security Hotspots</td><td>$(metric security_hotspots)　安全複核評等 $(rating security_review_rating)</td></tr>"
  echo "<tr><td>Code Smells</td><td>$(metric code_smells)　可維護性評等 $(rating sqale_rating)</td></tr>"
  echo "<tr><td>技術債 (sqale_index)</td><td>$(debt "$(metric sqale_index 0)")</td></tr>"
  echo "<tr><td>重複行比例</td><td>$(metric duplicated_lines_density 0)%</td></tr>"
  echo "<tr><td>測試覆蓋率</td><td>$(metric coverage 無資料)%</td></tr>"
  echo "<tr><td>圈複雜度 / 認知複雜度</td><td>$(metric complexity) / $(metric cognitive_complexity)</td></tr>"
  echo "<tr><td>註解密度</td><td>$(metric comment_lines_density 0)%</td></tr>"
  echo "<tr><td>語言分布</td><td>$(esc "$(metric ncloc_language_distribution)")</td></tr>"
  echo "</table>"

  # 問題統計
  echo "<h2>問題統計</h2><h3>依類型</h3><table><tr><th>類型</th><th>數量</th></tr>"
  jq -r '(.facets[]|select(.property=="types").values[])|"<tr><td>"+(.val|@html)+"</td><td>"+(.count|tostring)+"</td></tr>"' "$TMP/facets.json"
  echo "</table><h3>依嚴重度</h3><table><tr><th>嚴重度</th><th>數量</th></tr>"
  jq -r '(.facets[]|select(.property=="severities").values[])|"<tr><td class=\"sev-"+.val+"\">"+(.val|@html)+"</td><td>"+(.count|tostring)+"</td></tr>"' "$TMP/facets.json"
  echo "</table><h3>規則排行（依出現次數）</h3><table><tr><th>次數</th><th>規則</th><th>規則代碼</th></tr>"
  jq -r --slurpfile rm "$TMP/rulemap.json" '(.facets[]|select(.property=="rules").values[])|"<tr><td>"+(.count|tostring)+"</td><td>"+(($rm[0][.val])//.val|@html)+"</td><td class=\"loc\">"+(.val|@html)+"</td></tr>"' "$TMP/facets.json"
  echo "</table>"

  # 問題明細（依規則分組）
  echo "<h2 class='pb'>問題明細（依規則分組）</h2>"
  jq -r --slurpfile rm "$TMP/rulemap.json" --arg pk "$PROJECT_KEY" '
    group_by(.rule) | sort_by(-length) | .[] |
    ( .[0] as $s |
      ("<h3>" + ((($rm[0][$s.rule])//$s.rule)|@html) + " <span class=\"small\">[" + ($s.rule|@html) + "] × " + (length|tostring) + " · <span class=\"sev-" + ($s.severity//"") + "\">" + ($s.severity//"") + "</span> · " + ($s.type//"") + "</span></h3>"),
      "<table><tr><th style=\"width:42%\">位置</th><th>訊息</th></tr>",
      ( sort_by(.component, (.line//0)) | .[] |
        "<tr><td class=\"loc\">" + (((.component|ltrimstr($pk+":")) + ":" + ((.line//"")|tostring))|@html) + "</td><td>" + ((.message//"")|@html) + "</td></tr>" ),
      "</table>"
    )' "$TMP/issues.json"

  # Hotspots
  echo "<h2 class='pb'>Security Hotspots（待人工複核）</h2>"
  if [[ "$HCOUNT" -eq 0 ]]; then
    echo "<p>無。</p>"
  else
    jq -r --arg pk "$PROJECT_KEY" '
      group_by(.securityCategory) | sort_by(-length) | .[] |
      ( .[0] as $s |
        ("<h3>" + (($s.securityCategory//"")|@html) + " <span class=\"small\">× " + (length|tostring) + "</span></h3>"),
        "<table><tr><th style=\"width:42%\">位置</th><th>風險機率</th><th>訊息</th></tr>",
        ( sort_by(.component, (.line//0)) | .[] |
          "<tr><td class=\"loc\">" + (((.component|ltrimstr($pk+":")) + ":" + ((.line//"")|tostring))|@html) + "</td><td>" + ((.vulnerabilityProbability//"")|@html) + "</td><td>" + ((.message//"")|@html) + "</td></tr>" ),
        "</table>"
      )' "$TMP/hotspots.json"
  fi

  echo "</body></html>"
} >> "$HTML"

echo "[4/5] 確認 LibreOffice image..."
if ! docker images -q "$IMAGE" | grep -q .; then
  if [[ ! -f "$SONAR_HOME/Dockerfile.libreoffice" ]]; then
    echo "找不到 $SONAR_HOME/Dockerfile.libreoffice —— 請用 --sonar-home 指定，或先手動建置："
    echo "  docker build -f <SonarQube home>/Dockerfile.libreoffice -t $IMAGE <SonarQube home>"
    exit 1
  fi
  echo "  首次建置 $IMAGE（約 5 分鐘 / 700MB）..."
  docker build -f "$SONAR_HOME/Dockerfile.libreoffice" -t "$IMAGE" "$SONAR_HOME"
fi

echo "[5/5] HTML -> PDF (LibreOffice)..."
rm -f "$PDF"
docker run --rm -v "$PWD:/data" "$IMAGE" soffice --headless --convert-to pdf --outdir /data report.html >/dev/null
[[ -f "$PDF" ]] || { echo "PDF 轉檔失敗"; exit 1; }

echo ""
echo "✅ PDF 已產生：$PDF ($(( $(wc -c < "$PDF") / 1024 )) KB)"
echo "   HTML 原稿：$HTML"
