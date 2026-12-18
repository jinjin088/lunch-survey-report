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
$testConfig = "window.AI_CONFIG = { enabled: true, endpoint: '/recommend', chatEndpoint: '/chat', accountApi: '/api', model: '',timeoutMs: $(($WaitSeconds + 30) * 1000), systemPromptPath: 'prompts/recommend-prompt.md' };"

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

# ── 계정: 가입·로그인·기록 (아이디와 비밀번호 해시만 저장. 이름·전화번호·이메일은 받지 않음) ──
# 저장 위치: server\data\users.json  → .gitignore 로 GitHub에 올라가지 않음
$usersFile = Join-Path $PSScriptRoot 'data\users.json'
$users = @{}
if (Test-Path $usersFile) { try { $u0 = $json.DeserializeObject([IO.File]::ReadAllText($usersFile, $utf8)); foreach ($k in @($u0['users'].Keys)) { $users[$k] = $u0['users'][$k] } } catch { Write-Host '가입자 파일을 읽지 못했어요(새로 시작)' } }
$sessions = @{}        # 로그인 표 번호(메모리에만 있음, 서버를 끄면 로그아웃) -> 아이디
$fails = @{}           # 아이디 -> @{ n; until }  (비밀번호 5번 틀리면 60초 잠금)
$HashIter = 100000
$rng = [Security.Cryptography.RandomNumberGenerator]::Create()
function New-Bytes([int]$n) { $b = New-Object byte[] $n; $rng.GetBytes($b); $b }
function Get-Hash([string]$pw, [byte[]]$salt, [int]$iter) {   # 비밀번호 -> 되돌릴 수 없는 해시 (PBKDF2-SHA256 + 사람마다 다른 소금)
  $d = New-Object Security.Cryptography.Rfc2898DeriveBytes($pw, $salt, $iter, [Security.Cryptography.HashAlgorithmName]::SHA256)
  try { [Convert]::ToBase64String($d.GetBytes(32)) } finally { $d.Dispose() }
}
function Test-Same([string]$a, [string]$b) { $x = [Text.Encoding]::UTF8.GetBytes($a); $y = [Text.Encoding]::UTF8.GetBytes($b); if ($x.Length -ne $y.Length) { return $false }; $d = 0; for ($i = 0; $i -lt $x.Length; $i++) { $d = $d -bor ($x[$i] -bxor $y[$i]) }; return ($d -eq 0) }
function Save-Users {
  $tmp = "$usersFile.tmp"; [IO.File]::WriteAllText($tmp, $json.Serialize(@{ version = 1; users = $users }), $utf8)
  [IO.File]::Copy($tmp, $usersFile, $true); [IO.File]::Delete($tmp); $script:usersStamp = (Get-Item $usersFile).LastWriteTimeUtc   # 임시 파일에 먼저 쓰고 덮어써서, 쓰다가 끊겨도 기존 파일이 안 깨지게
}
function Read-Body($ctx, [int]$max) {
  if ($ctx.Request.ContentLength64 -gt $max) { return $null }
  $raw = (New-Object IO.StreamReader($ctx.Request.InputStream, $utf8)).ReadToEnd()
  try { $o = $json.DeserializeObject($raw) } catch { $o = $null }
  if ($o -is [System.Collections.IDictionary]) { $o } else { $null }
}
function Get-Role($u) { if ($u -and $u['role'] -eq 'admin') { 'admin' } else { 'user' } }   # 'role' 이 없는 옛 가입자는 일반
$usersStamp = if (Test-Path $usersFile) { (Get-Item $usersFile).LastWriteTimeUtc } else { $null }
function Sync-Users {   # 파일이 밖에서 바뀌었으면(관리자 만들기 등) 다시 읽음
  if (-not (Test-Path $usersFile)) { return }
  $st = (Get-Item $usersFile).LastWriteTimeUtc
  if ($st -eq $script:usersStamp) { return }
  try { $u0 = $json.DeserializeObject([IO.File]::ReadAllText($usersFile, $utf8)); $users.Clear(); foreach ($k in @($u0['users'].Keys)) { $users[$k] = $u0['users'][$k] }; $script:usersStamp = $st } catch {}
}
function Get-Session($ctx) { $c = $ctx.Request.Cookies['sid']; if ($c -and $sessions.ContainsKey($c.Value)) { $sessions[$c.Value] } else { $null } }
function Clean-Records($r) {   # 저장할 기록은 정해진 모양만 받음
  $out = @{ taste = $null; ratings = @{}; courses = @() }
  if ($r -isnot [System.Collections.IDictionary]) { return $out }
  $t = $r['taste']
  if ($t -is [System.Collections.IDictionary]) { $tt = @{}; foreach ($k in 'who', 'walk', 'time', 'view') { if ($t[$k] -is [string] -and $t[$k].Length -le 20) { $tt[$k] = $t[$k] } }; if ($tt.Count -eq 4) { $out['taste'] = $tt } }
  $ra = $r['ratings']
  if ($ra -is [System.Collections.IDictionary]) { foreach ($k in @($ra.Keys)) { if ($k -match '^\d{1,2}$' -and $ra[$k] -is [System.Collections.IDictionary]) { $st = $ra[$k]['stars']
    if ($st -is [int] -and $st -ge 1 -and $st -le 5) { $note = ''; if ($ra[$k]['note'] -is [string]) { $note = $ra[$k]['note']; if ($note.Length -gt 200) { $note = $note.Substring(0, 200) } }; $out['ratings'][$k] = @{ stars = $st; note = $note } } } } }
  $co = $r['courses']
  if ($co -is [System.Collections.IEnumerable] -and $co -isnot [string]) {
    $list = @(); foreach ($c in @($co | Select-Object -Last 30)) {
      if ($c -is [System.Collections.IDictionary] -and $c['at'] -is [string] -and $c['at'].Length -le 30 -and $c['summary'] -is [string] -and $c['summary'].Length -le 60 -and $c['stops'] -is [System.Collections.IEnumerable] -and $c['stops'] -isnot [string]) {
        $names = New-Object System.Collections.Generic.List[string]; foreach ($sn in @($c['stops'])) { if ($sn -is [string] -and $sn.Length -le 30 -and $names.Count -lt 3) { $names.Add([string]$sn) } }
        if ($names.Count -ge 1) { $list += , @{ at = [string]$c['at']; summary = [string]$c['summary']; stops = $names.ToArray() } } } }
    $out['courses'] = $list
  }
  return $out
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
      elseif ($path -like '/api/*') {
        Sync-Users
        # 같은 사이트에서 온 요청만 받음 (다른 사이트가 몰래 보내는 것 막기)
        $origin = $ctx.Request.Headers['Origin']
        if ($method -ne 'GET' -and $origin -and $origin -ne "http://localhost:$Port") { $status = 403; Send-Json $ctx 403 @{ error = '허용되지 않은 요청이에요' } }
        elseif ($method -eq 'GET' -and $path -eq '/api/me') {
          $uid = Get-Session $ctx
          if ($uid -and $users.ContainsKey($uid)) { $status = 200; Send-Json $ctx 200 @{ user = @{ id = $uid; role = (Get-Role $users[$uid]); records = (Clean-Records $users[$uid]['records']) } } } else { $status = 200; Send-Json $ctx 200 @{ user = $null } }
        }
        elseif ($method -eq 'POST' -and ($path -eq '/api/signup' -or $path -eq '/api/login')) {
          $b = Read-Body $ctx 2KB
          $id = if ($b -and $b['id'] -is [string]) { $b['id'].Trim() } else { '' }; $pw = if ($b -and $b['password'] -is [string]) { $b['password'] } else { '' }
          if ($path -eq '/api/signup') {
            if ($id -cnotmatch '^[a-z0-9_]{4,20}$') { $status = 400; Send-Json $ctx 400 @{ error = '아이디는 영어 소문자, 숫자, _ 로 4~20자여야 해' } }
            elseif ($pw.Length -lt 8 -or $pw.Length -gt 64) { $status = 400; Send-Json $ctx 400 @{ error = '비밀번호는 8~64자여야 해' } }
            elseif ($pw -eq $id) { $status = 400; Send-Json $ctx 400 @{ error = '비밀번호를 아이디와 다르게 해 줘' } }
            elseif ($users.ContainsKey($id)) { $status = 409; Send-Json $ctx 409 @{ error = '이미 있는 아이디야' } }
            elseif ($users.Count -ge 500) { $status = 503; Send-Json $ctx 503 @{ error = '지금은 가입할 수 없어' } }
            else {
              $salt = New-Bytes 16
              $users[$id] = @{ algo = 'PBKDF2-SHA256'; iterations = $HashIter; salt = [Convert]::ToBase64String($salt); hash = (Get-Hash $pw $salt $HashIter); role = 'user'; created = (Get-Date).ToString('s'); records = @{ taste = $null; ratings = @{}; courses = @() } }
              Save-Users
              $sid = [BitConverter]::ToString((New-Bytes 32)).Replace('-', '').ToLower(); $sessions[$sid] = $id
              $ctx.Response.Headers.Add('Set-Cookie', "sid=$sid; Path=/; HttpOnly; SameSite=Strict; Max-Age=86400")
              $status = 200; Send-Json $ctx 200 @{ user = @{ id = $id; role = 'user'; records = (Clean-Records $null) } }
            }
          } else {
            $now = Get-Date; $f = $fails[$id]
            if ($f -and $f['until'] -gt $now) { $status = 429; Send-Json $ctx 429 @{ error = '여러 번 틀렸어. 잠깐 뒤에 다시 해 줘' } }
            else {
              $u = if ($id -and $users.ContainsKey($id)) { $users[$id] } else { $null }
              if ($u) { $calc = Get-Hash $pw ([Convert]::FromBase64String($u['salt'])) ([int]$u['iterations']); $ok = (Test-Same $calc $u['hash']) }
              else { $null = Get-Hash $pw (New-Bytes 16) $HashIter; $ok = $false }   # 없는 아이디도 같은 시간이 걸리게
              if ($ok) {
                $fails.Remove($id)
                $sid = [BitConverter]::ToString((New-Bytes 32)).Replace('-', '').ToLower(); $sessions[$sid] = $id
                $ctx.Response.Headers.Add('Set-Cookie', "sid=$sid; Path=/; HttpOnly; SameSite=Strict; Max-Age=86400")
                $status = 200; Send-Json $ctx 200 @{ user = @{ id = $id; role = (Get-Role $u); records = (Clean-Records $u['records']) } }
              } else {
                if ($id) { $n = 1 + $(if ($f) { [int]$f['n'] } else { 0 }); $fails[$id] = @{ n = $n; until = $(if ($n -ge 5) { $now.AddSeconds(60) } else { $now }) } ; if ($n -ge 5) { $fails[$id]['n'] = 0 } }
                $status = 401; Send-Json $ctx 401 @{ error = '아이디나 비밀번호가 맞지 않아' }
              }
            }
          }
        }
        elseif ($method -eq 'POST' -and $path -eq '/api/logout') {
          $c = $ctx.Request.Cookies['sid']; if ($c) { $sessions.Remove($c.Value) }
          $ctx.Response.Headers.Add('Set-Cookie', 'sid=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0')
          $status = 200; Send-Json $ctx 200 @{ ok = $true }
        }
        elseif ($method -eq 'PUT' -and $path -eq '/api/records') {
          $uid = Get-Session $ctx
          if (-not $uid -or -not $users.ContainsKey($uid)) { $status = 401; Send-Json $ctx 401 @{ error = '로그인이 필요해' } }
          else {
            $b = Read-Body $ctx 100KB
            if (-not $b) { $status = 400; Send-Json $ctx 400 @{ error = '요청 모양이 이상해' } }
            else { $users[$uid]['records'] = Clean-Records $b['records']; Save-Users; $status = 200; Send-Json $ctx 200 @{ ok = $true } }
          }
        }
        elseif ($path -like '/api/admin/*') {
          # 관리자 요청은 매번 서버가 저장된 역할을 다시 확인함 (화면에서 보낸 값은 믿지 않음)
          $uid = Get-Session $ctx
          if (-not $uid -or -not $users.ContainsKey($uid)) { $status = 401; Send-Json $ctx 401 @{ error = '로그인이 필요해' } }
          elseif ((Get-Role $users[$uid]) -ne 'admin') { $status = 403; Send-Json $ctx 403 @{ error = '관리자만 쓸 수 있어' } }
          elseif ($method -eq 'GET' -and $path -eq '/api/admin/users') {
            $list = New-Object System.Collections.Generic.List[object]; foreach ($k in ($users.Keys | Sort-Object)) { $x = $users[$k]; $rc = $x['records']
              $list.Add(@{ id = [string]$k; role = [string](Get-Role $x); created = [string]$x['created']; ratings = [int]$(if ($rc -and $rc['ratings']) { @($rc['ratings'].Keys).Count } else { 0 }); courses = [int]$(if ($rc -and $rc['courses']) { @($rc['courses']).Count } else { 0 }) }) }
            $status = 200; Send-Json $ctx 200 @{ users = $list.ToArray() }
          }
          elseif ($method -eq 'DELETE' -and $path -match '^/api/admin/users/([a-z0-9_]{4,20})$') {
            $target = $Matches[1]
            if (-not $users.ContainsKey($target)) { $status = 404; Send-Json $ctx 404 @{ error = '없는 가입자야' } }
            elseif ((Get-Role $users[$target]) -eq 'admin') { $status = 400; Send-Json $ctx 400 @{ error = '관리자 계정은 지울 수 없어' } }
            else {
              $users.Remove($target); Save-Users
              foreach ($sk in @($sessions.Keys)) { if ($sessions[$sk] -eq $target) { $sessions.Remove($sk) } }
              $status = 200; Send-Json $ctx 200 @{ ok = $true }
            }
          }
          else { $status = 404; Send-Json $ctx 404 @{ error = '없는 주소예요' } }
        }
        else { $status = 404; Send-Json $ctx 404 @{ error = '없는 주소예요' } }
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
