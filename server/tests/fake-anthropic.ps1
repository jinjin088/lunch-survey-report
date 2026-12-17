# 시험용 가짜 AI 서버: Anthropic 답과 같은 모양으로 돌려줍니다. (실제 AI 호출 없음)
# MODE: ok(코드 블록 붙은 정상 답) / badid(없는 오름 번호) / text(JSON이 아닌 글)
param([int]$Port = 8788, [string]$Mode = 'ok')
$utf8 = New-Object System.Text.UTF8Encoding($false)
$l = New-Object System.Net.HttpListener; $l.Prefixes.Add("http://127.0.0.1:$Port/"); $l.Start()
while ($l.IsListening) {
  $c = $l.GetContext(); $raw = (New-Object IO.StreamReader($c.Request.InputStream, $utf8)).ReadToEnd()
  $seen = "key=" + $c.Request.Headers['x-api-key'] + " ver=" + $c.Request.Headers['anthropic-version'] + " path=" + $c.Request.Url.AbsolutePath
  [IO.File]::WriteAllText("$PSScriptRoot\last-request.txt", $seen + "`n" + $raw, $utf8)
  $ids = if ($Mode -eq 'badid') { 999, 2, 3 } else { 4, 6, 7 }
  $picks = ($ids | ForEach-Object { '{"id":' + $_ + ',"reason":"가짜 AI의 이유야.","course":"가짜 AI의 코스야. 가볍게 걸어."}' }) -join ','
  $txt = switch ($Mode) { 'text' { '죄송하지만 JSON이 아니에요' } default { '```json' + "`n" + '{"picks":[' + $picks + ']}' + "`n" + '```' } }
  $body = @{ id = 'msg_x'; type = 'message'; role = 'assistant'; content = @(@{ type = 'text'; text = $txt }) } | ConvertTo-Json -Depth 5 -Compress
  $b = $utf8.GetBytes($body); $c.Response.ContentType = 'application/json'; $c.Response.ContentLength64 = $b.Length
  $c.Response.OutputStream.Write($b, 0, $b.Length); $c.Response.Close()
}
