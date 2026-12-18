# 시험용 서버: 앱 화면과 AI 추천 요청을 한 주소(http://localhost:8000)에서 받습니다.
# AI 회사에 연결하지 않고, 받은 요청을 server\tests\queue 폴더에 파일로 내려놓은 뒤
# 누군가(하위 에이전트)가 답 파일을 써 주면 그것을 화면에 돌려줍니다.
#
#   요청:  server\tests\queue\req-<번호>.json   (앱이 보낸 { model, system, input })
#   답:    server\tests\queue\res-<번호>.json   ({ "picks": [ {id, reason, course} x3 ] })
#
# 앱의 config.js는 건드리지 않습니다. 이 서버가 /config.js 를 '연결됨' 설정으로 바꿔 내려줍니다.
# 실행:  powershell -ExecutionPolicy Bypass -File server\test-server.ps1

param([int]$Port = 8000, [int]$WaitSeconds = 150)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Web.Extensions
$json = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$json.MaxJsonLength = 5MB
$utf8 = New-Object System.Text.UTF8Encoding($false)
$root = Split-Path $PSScriptRoot -Parent
$queue = Join-Path $PSScriptRoot 'tests\queue'
New-Item -ItemType Directory -Force $queue | Out-Null
Get-ChildItem $queue -File -ErrorAction SilentlyContinue | Remove-Item -Force   # 지난번 찌꺼기 정리 (STOP 파일 포함)

# 이 서버가 내려주는 파일은 아래 목록만 (그 밖의 주소는 404)
$files = @{ '/' = 'index.html'; '/index.html' = 'index.html'; '/prompts/recommend-prompt.md' = 'prompts\recommend-prompt.md' }
$types = @{ '.html' = 'text/html; charset=utf-8'; '.md' = 'text/plain; charset=utf-8' }
$types['.png'] = 'image/png'
$chatPrompt = [IO.File]::ReadAllText((Join-Path $root 'prompts\system-prompt.md'), $utf8)           # 오름 도우미(챗봇)의 고정 지시
$oreumsData = $json.DeserializeObject([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'data\oreums.json'), $utf8))   # 서버에 저장된 oreums.json: 챗봇은 이것만 보고 답함
$testConfig = "window.AI_CONFIG = { enabled: true, endpoint: '/recommend', chatEndpoint: '/chat', model: '',timeoutMs: $(($WaitSeconds + 30) * 1000), systemPromptPath: 'prompts/recommend-prompt.md' };"

function Send($ctx, [int]$status, [byte[]]$bytes, [string]$type) {
  $res = $ctx.Response; $res.StatusCode = $status; $res.ContentType = $type; $res.ContentLength64 = $bytes.Length
  $res.Headers['Cache-Control'] = 'no-store'
  $res.OutputStream.Write($bytes, 0, $bytes.Length); $res.OutputStream.Close()
}
function Send-Json($ctx, [int]$status, $obj) { Send $ctx $status ($utf8.GetBytes($json.Serialize($obj))) 'application/json; charset=utf-8' }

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

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
$listener.Start()
Write-Host "시험 서버 시작: http://localhost:$Port/   (AI 요청 폴더: $queue)  끄려면 Ctrl+C"
try {
  while ($listener.IsListening) {
    $ctx = $listener.GetContext(); $started = Get-Date; $path = $ctx.Request.Url.AbsolutePath; $method = $ctx.Request.HttpMethod; $status = 0
    try {
      if ($method -eq 'GET' -and $path -eq '/config.js') { $status = 200; Send $ctx 200 ($utf8.GetBytes($testConfig)) 'application/javascript; charset=utf-8' }
      elseif ($method -eq 'GET' -and $files.ContainsKey($path)) {
        $full = Join-Path $root $files[$path]
        $status = 200; Send $ctx 200 ([IO.File]::ReadAllBytes($full)) $types[[IO.Path]::GetExtension($full)]
      }
      elseif ($method -eq 'GET' -and $path -match '^/(images/[a-z0-9-]+\.png|landing\.html)$') {
        $full = Join-Path $root $Matches[1].Replace('/', '\')
        if (Test-Path $full) { $status = 200; Send $ctx 200 ([IO.File]::ReadAllBytes($full)) $types[[IO.Path]::GetExtension($full)] } else { $status = 404; Send-Json $ctx 404 @{ error = '없는 파일이에요' } }
      }
      elseif ($method -eq 'POST' -and $path -eq '/chat') {
        # 오름 도우미: 화면은 질문(과 이전 대화 몇 줄)만 보내고, 지시문과 oreums.json은 서버가 붙여서 큐에 내려놓음
        if ($ctx.Request.ContentLength64 -gt 20KB) { $status = 413; Send-Json $ctx 413 @{ error = '요청이 너무 커요' } }
        else {
          $raw = (New-Object IO.StreamReader($ctx.Request.InputStream, $utf8)).ReadToEnd()
          try { $q = $json.DeserializeObject($raw) } catch { $q = $null }
          $question = if ($q -is [System.Collections.IDictionary] -and $q['question'] -is [string]) { $q['question'].Trim() } else { '' }
          if (-not $question -or $question.Length -gt 200) { $status = 400; Send-Json $ctx 400 @{ error = '질문은 1~200자여야 해요' } }
          else {
            $hist = @(); if ($q['history'] -is [System.Collections.IEnumerable] -and $q['history'] -isnot [string]) {
              $hist = @($q['history'] | Select-Object -Last 6 | ForEach-Object { if ($_ -is [System.Collections.IDictionary] -and $_['text'] -is [string]) { @{ role = [string]$_['role']; text = ([string]$_['text']).Substring(0, [Math]::Min(300, ([string]$_['text']).Length)) } } })
            }
            $id = [guid]::NewGuid().ToString('N').Substring(0, 8)
            $reqFile = Join-Path $queue "req-$id.json"; $resFile = Join-Path $queue "res-$id.json"
            [IO.File]::WriteAllText($reqFile, $json.Serialize(@{ kind = 'chat'; system = $chatPrompt; data = $oreumsData; history = $hist; question = $question }), $utf8)
            Write-Host "질문 $id 도착: $question"
            $deadline = (Get-Date).AddSeconds($WaitSeconds)
            while (-not (Test-Path $resFile) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500 }
            if (-not (Test-Path $resFile)) { $status = 504; Send-Json $ctx 504 @{ error = '답이 제때 오지 않았어요' } }
            else {
              Start-Sleep -Milliseconds 200
              try { $ans = $json.DeserializeObject([IO.File]::ReadAllText($resFile, $utf8)) } catch { $ans = $null }
              if ($ans -isnot [System.Collections.IDictionary] -or $ans['answer'] -isnot [string] -or -not $ans['answer'].Trim() -or $ans['answer'].Length -gt 400) { $status = 502; Send-Json $ctx 502 @{ error = '답 형식 오류' } }
              else {
                $out = @{ answer = $ans['answer'].Trim() }
                # 코스 카드: 오름 번호가 목록에 있고 모양이 맞을 때만 전달 (틀리면 글 답만 보냄)
                $c = $ans['course']
                if ($c -is [System.Collections.IDictionary] -and $c['summary'] -is [string] -and $c['summary'].Length -le 60 -and $c['stops'] -is [System.Collections.IEnumerable] -and $c['stops'] -isnot [string]) {
                  $okIds = @($oreumsData['oreums'] | ForEach-Object { [string]$_['id'] }); $stops = @(); $seen = @{}; $good = $true
                  foreach ($s in @($c['stops'])) {
                    if ($s -isnot [System.Collections.IDictionary] -or -not ($okIds -contains [string]$s['id']) -or $seen[[string]$s['id']] -or $s['reason'] -isnot [string] -or -not $s['reason'].Trim() -or $s['reason'].Length -gt 80) { $good = $false; break }
                    $seen[[string]$s['id']] = $true; $stops += @{ id = [int]$s['id']; reason = $s['reason'].Trim() }
                  }
                  if ($good -and $stops.Count -ge 1 -and $stops.Count -le 3) { $out['course'] = @{ summary = $c['summary'].Trim(); stops = $stops } }
                }
                $status = 200; Send-Json $ctx 200 $out
              }
            }
            Remove-Item $reqFile, $resFile -Force -ErrorAction SilentlyContinue
          }
        }
      }
      elseif ($method -eq 'GET' -and $path -eq '/health') { $status = 200; Send-Json $ctx 200 @{ ok = $true; mode = 'test-queue' } }
      elseif ($method -eq 'POST' -and $path -eq '/recommend') {
        if ($ctx.Request.ContentLength64 -gt 300KB) { $status = 413; Send-Json $ctx 413 @{ error = '요청이 너무 커요' } }
        else {
          $raw = (New-Object IO.StreamReader($ctx.Request.InputStream, $utf8)).ReadToEnd()
          try { $req = $json.DeserializeObject($raw) } catch { $req = $null }
          if ($req -isnot [System.Collections.IDictionary] -or $req['input'] -isnot [System.Collections.IDictionary] -or @($req['input']['oreums']).Count -lt 3) {
            $status = 400; Send-Json $ctx 400 @{ error = '요청 모양이 이상해요' }
          } else {
            $id = [guid]::NewGuid().ToString('N').Substring(0, 8)
            $reqFile = Join-Path $queue "req-$id.json"; $resFile = Join-Path $queue "res-$id.json"
            [IO.File]::WriteAllText($reqFile, $raw, $utf8)
            Write-Host "요청 $id 도착, 답을 기다리는 중 (최대 ${WaitSeconds}초)"
            $deadline = (Get-Date).AddSeconds($WaitSeconds)
            while (-not (Test-Path $resFile) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500 }
            if (-not (Test-Path $resFile)) { $status = 504; Send-Json $ctx 504 @{ error = '답이 제때 오지 않았어요' } }
            else {
              Start-Sleep -Milliseconds 200   # 파일 쓰기가 끝나길 잠깐 기다림
              try { $ans = $json.DeserializeObject([IO.File]::ReadAllText($resFile, $utf8)) } catch { $ans = $null }
              $ids = @($req['input']['oreums'] | ForEach-Object { [string]$_['id'] })
              $why = Check-Answer $ans $ids
              if ($why) { $status = 502; Send-Json $ctx 502 @{ error = "답 형식 오류: $why" } }
              else { $status = 200; Send-Json $ctx 200 @{ picks = $ans['picks'] } }
            }
            Remove-Item $reqFile, $resFile -Force -ErrorAction SilentlyContinue
          }
        }
      }
      else { $status = 404; Send-Json $ctx 404 @{ error = '없는 주소예요' } }
    } catch {
      $status = 500; try { Send-Json $ctx 500 @{ error = '서버 오류' } } catch {}
      Write-Host ('오류: ' + $_.Exception.Message)
    }
    Write-Host ('{0} {1} {2} {3}ms' -f $method, $path, $status, [int]((Get-Date) - $started).TotalMilliseconds)
  }
} finally { $listener.Stop() }
