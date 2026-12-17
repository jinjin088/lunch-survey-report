# 오름 추천 중간 서버 (프록시)
# 브라우저가 보낸 요청을 받아 AI(Anthropic Messages API)에 전달하고, docs/AI연결구조.md의 답 형식으로 돌려줍니다.
# API 키는 이 서버의 환경 변수나 server/.env 에만 둡니다. 브라우저·config.js에는 넣지 않습니다.
#
# 실행:  powershell -ExecutionPolicy Bypass -File server\proxy.ps1
# 키 없이 모양만 시험:  $env:MOCK = '1'  (AI를 부르지 않고 미리 정한 답을 돌려줌)

param([int]$Port = 0)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Web.Extensions
$json = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$json.MaxJsonLength = 5MB
$utf8 = New-Object System.Text.UTF8Encoding($false)

# ── 설정: server/.env 의 KEY=값 줄을 읽고, 이미 있는 환경 변수가 우선 ──
$envFile = Join-Path $PSScriptRoot '.env'
if (Test-Path $envFile) {
  foreach ($line in [IO.File]::ReadAllLines($envFile, $utf8)) {
    if ($line -match '^\s*([A-Z_]+)\s*=\s*(.*?)\s*$' -and -not [Environment]::GetEnvironmentVariable($Matches[1])) {
      [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2].Trim('"'))
    }
  }
}
function Cfg($name, $default) { $v = [Environment]::GetEnvironmentVariable($name); if ($v) { $v } else { $default } }
if (-not $Port) { $Port = [int](Cfg 'PORT' '8787') }
$apiKey   = Cfg 'ANTHROPIC_API_KEY' ''
$baseUrl  = (Cfg 'ANTHROPIC_BASE_URL' 'https://api.anthropic.com').TrimEnd('/')
$model    = Cfg 'MODEL' 'claude-sonnet-5-5'
$allowedModels = (Cfg 'ALLOWED_MODELS' $model) -split ','
$allowedOrigins = (Cfg 'ALLOWED_ORIGINS' 'null,http://localhost:8000,http://127.0.0.1:8000,https://jinjin088.github.io') -split ','
$mock     = (Cfg 'MOCK' '') -eq '1'
$maxBody  = 300KB
$rateMax  = [int](Cfg 'RATE_MAX' '20'); $rateWindow = [TimeSpan]::FromMinutes(10)
if (-not $mock -and -not $apiKey) { Write-Host 'ANTHROPIC_API_KEY가 없어요. server\.env.example 을 server\.env 로 복사해 채우거나, MOCK=1 로 시험하세요.'; exit 1 }

$hits = @{}   # IP별 요청 시각 (메모리에만 저장)
function Rate-Limited($ip) {
  $now = Get-Date; $list = @()
  if ($hits.ContainsKey($ip)) { $list = @($hits[$ip] | Where-Object { $_ -and ($now - $_) -lt $rateWindow }) }
  if ($list.Count -ge $rateMax) { $hits[$ip] = $list; return $true }
  $hits[$ip] = $list + $now; return $false
}

function Send($ctx, [int]$status, $obj, $origin) {
  $res = $ctx.Response; $res.StatusCode = $status
  $res.ContentType = 'application/json; charset=utf-8'
  if ($origin -and ($allowedOrigins -contains $origin)) {
    $res.Headers['Access-Control-Allow-Origin'] = $origin; $res.Headers['Vary'] = 'Origin'
    $res.Headers['Access-Control-Allow-Methods'] = 'POST, OPTIONS'; $res.Headers['Access-Control-Allow-Headers'] = 'Content-Type'
  }
  $bytes = $utf8.GetBytes($json.Serialize($obj)); $res.ContentLength64 = $bytes.Length
  $res.OutputStream.Write($bytes, 0, $bytes.Length); $res.OutputStream.Close()
}

# 요청 검사: 모양이 다르면 AI를 부르지 않고 돌려보냄
function Check-Request($r) {
  if ($r -isnot [System.Collections.IDictionary]) { return '요청이 JSON 객체가 아니에요' }
  if ($r['system'] -isnot [string] -or -not $r['system'].Trim()) { return 'system이 비어 있어요' }
  $in = $r['input']; if ($in -isnot [System.Collections.IDictionary]) { return 'input이 없어요' }
  $t = $in['taste']; if ($t -isnot [System.Collections.IDictionary]) { return 'input.taste가 없어요' }
  foreach ($k in 'who', 'walk', 'time', 'view') { if ($t[$k] -isnot [string] -or $t[$k].Length -gt 20) { return "taste.$k 값이 이상해요" } }
  $o = $in['oreums']; if ($o -isnot [System.Collections.IEnumerable] -or @($o).Count -lt 3 -or @($o).Count -gt 200) { return 'input.oreums는 3~200개여야 해요' }
  return $null
}

# 답 검사: docs/AI연결구조.md 의 형식과 같은 기준
function Check-Answer($ans, $ids) {
  if ($ans -isnot [System.Collections.IDictionary] -or $ans['picks'] -isnot [System.Collections.IEnumerable]) { return 'picks가 없어요' }
  $p = @($ans['picks']); if ($p.Count -lt 1 -or $p.Count -gt 3) { return 'picks는 1~3개여야 해요' }
  $seen = @{}
  foreach ($x in $p) {
    if ($x -isnot [System.Collections.IDictionary]) { return 'pick 모양이 이상해요' }
    $id = [string]$x['id']; if (-not ($ids -contains $id)) { return '목록에 없는 오름이에요' }
    if ($seen[$id]) { return '같은 오름이 겹쳤어요' }; $seen[$id] = $true
    if ($x['reason'] -isnot [string] -or -not $x['reason'].Trim() -or $x['reason'].Length -gt 120) { return 'reason이 이상해요' }
    if ($x['course'] -isnot [string] -or -not $x['course'].Trim() -or $x['course'].Length -gt 400) { return 'course가 이상해요' }
  }
  return $null
}

function Ask-Provider($req, $model) {
  $body = @{ model = $model; max_tokens = 1500; system = $req['system']
             messages = @(@{ role = 'user'; content = $json.Serialize($req['input']) }) }
  $headers = @{ 'x-api-key' = $apiKey; 'anthropic-version' = '2023-06-01' }
  $r = Invoke-WebRequest -Uri "$baseUrl/v1/messages" -Method Post -Headers $headers -TimeoutSec 60 -UseBasicParsing `
    -ContentType 'application/json; charset=utf-8' -Body ($utf8.GetBytes($json.Serialize($body)))
  # 글자 깨짐 방지: charset 표시가 없어도 UTF-8로 직접 읽음
  $resp = $json.DeserializeObject($utf8.GetString($r.RawContentStream.ToArray()))
  $text = $null
  foreach ($c in @($resp['content'])) { if ($c['type'] -eq 'text') { $text = $c['text']; break } }
  if (-not $text) { throw 'AI 답이 비어 있어요' }
  $text = ($text -replace '^\s*```(?:json)?\s*', '' -replace '\s*```\s*$', '').Trim()   # 코드 블록 표시가 붙어 와도 벗김
  return $json.DeserializeObject($text)
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
$listener.Start()
Write-Host "추천 서버 시작: http://localhost:$Port/recommend  (모드: $(if ($mock) { 'MOCK, AI 호출 안 함' } else { "AI 호출, 모델 $model" }))  끄려면 Ctrl+C"
try {
  while ($listener.IsListening) {
    $ctx = $listener.GetContext(); $started = Get-Date
    $origin = $ctx.Request.Headers['Origin']; $path = $ctx.Request.Url.AbsolutePath; $status = 0
    try {
      if ($ctx.Request.HttpMethod -eq 'OPTIONS') { $status = 204; $ctx.Response.StatusCode = 204
        if ($origin -and ($allowedOrigins -contains $origin)) { $h = $ctx.Response.Headers; $h['Access-Control-Allow-Origin'] = $origin; $h['Vary'] = 'Origin'
          $h['Access-Control-Allow-Methods'] = 'POST, OPTIONS'; $h['Access-Control-Allow-Headers'] = 'Content-Type' }
        $ctx.Response.Close() }
      elseif ($path -eq '/health' -and $ctx.Request.HttpMethod -eq 'GET') { $status = 200; Send $ctx 200 @{ ok = $true; mode = $(if ($mock) { 'mock' } else { 'ai' }) } $origin }
      elseif ($path -ne '/recommend') { $status = 404; Send $ctx 404 @{ error = '없는 주소예요' } $origin }
      elseif ($ctx.Request.HttpMethod -ne 'POST') { $status = 405; Send $ctx 405 @{ error = 'POST만 받아요' } $origin }
      elseif ($origin -and -not ($allowedOrigins -contains $origin)) { $status = 403; Send $ctx 403 @{ error = '허용되지 않은 출처예요' } $origin }
      elseif ($ctx.Request.ContentLength64 -gt $maxBody) { $status = 413; Send $ctx 413 @{ error = '요청이 너무 커요' } $origin }
      elseif (Rate-Limited $ctx.Request.RemoteEndPoint.Address.ToString()) { $status = 429; Send $ctx 429 @{ error = '잠시 후에 다시 해 주세요' } $origin }
      else {
        $reader = New-Object System.IO.StreamReader($ctx.Request.InputStream, $utf8); $raw = $reader.ReadToEnd()
        try { $req = $json.DeserializeObject($raw) } catch { $req = $null }
        $bad = Check-Request $req
        if ($bad) { $status = 400; Send $ctx 400 @{ error = $bad } $origin }
        else {
          $ids = @($req['input']['oreums'] | ForEach-Object { [string]$_['id'] })
          if ($mock) { $ans = @{ picks = @($ids[0..2] | ForEach-Object { @{ id = [int]$_; reason = '(MOCK) 시험용 답이야.'; course = '(MOCK) 시험용 코스 설명이야. 실제 AI는 호출하지 않았어.' } }) } }
          else {
            $m = if ($allowedModels -contains $req['model']) { $req['model'] } else { $model }   # 허용 목록에 없는 모델 이름은 무시
            $ans = Ask-Provider $req $m
          }
          $why = Check-Answer $ans $ids
          if ($why) { $status = 502; Send $ctx 502 @{ error = "AI 답 형식 오류: $why" } $origin }
          else { $status = 200; Send $ctx 200 @{ picks = $ans['picks'] } $origin }
        }
      }
    } catch {
      $status = 502
      try { Send $ctx 502 @{ error = 'AI에서 답을 받지 못했어요' } $origin } catch {}
      Write-Host ("오류: " + $_.Exception.Message)   # 요청 내용과 키는 기록하지 않음
    }
    Write-Host ("{0} {1} {2} {3}ms" -f $ctx.Request.HttpMethod, $path, $status, [int]((Get-Date) - $started).TotalMilliseconds)
  }
} finally { $listener.Stop() }
