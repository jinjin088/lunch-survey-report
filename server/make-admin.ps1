# 관리자 계정 만들기 (한 번만, 직접 실행)
#   실행:  powershell -ExecutionPolicy Bypass -File server\make-admin.ps1
# 아이디와 비밀번호는 실행하면 물어봅니다. 비밀번호는 화면에 보이지 않고, 해시로만 저장됩니다.
# 관리자는 딱 1명만 만들 수 있습니다. 이미 있으면 아무것도 바꾸지 않고 끝납니다.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Web.Extensions
$json = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$utf8 = New-Object System.Text.UTF8Encoding($false)
$file = Join-Path $PSScriptRoot 'data\users.json'
$users = @{}
if (Test-Path $file) { $d = $json.DeserializeObject([IO.File]::ReadAllText($file, $utf8)); foreach ($k in @($d['users'].Keys)) { $users[$k] = $d['users'][$k] } }
foreach ($k in $users.Keys) { if ($users[$k]['role'] -eq 'admin') { Write-Host "관리자가 이미 있어요 ($k). 새로 만들지 않았어요."; exit 0 } }

$id = (Read-Host '관리자 아이디 (영어 소문자, 숫자, _ 로 4~20자)').Trim()
if ($id -cnotmatch '^[a-z0-9_]{4,20}$') { Write-Host '아이디 형식이 맞지 않아요.'; exit 1 }
if ($users.ContainsKey($id)) { Write-Host '이미 쓰는 아이디예요. 다른 아이디로 해 주세요.'; exit 1 }
function ConvertTo-Plain($s) { $p = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s); try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($p) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($p) } }
$pw = ConvertTo-Plain (Read-Host '관리자 비밀번호 (8~64자)' -AsSecureString)
$pw2 = ConvertTo-Plain (Read-Host '비밀번호 한 번 더' -AsSecureString)
if ($pw -ne $pw2) { Write-Host '두 비밀번호가 달라요.'; exit 1 }
if ($pw.Length -lt 8 -or $pw.Length -gt 64 -or $pw -eq $id) { Write-Host '비밀번호는 8~64자이고 아이디와 달라야 해요.'; exit 1 }

$salt = New-Object byte[] 16; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($salt)
$iter = 100000
$dk = New-Object Security.Cryptography.Rfc2898DeriveBytes($pw, $salt, $iter, [Security.Cryptography.HashAlgorithmName]::SHA256)
$hash = [Convert]::ToBase64String($dk.GetBytes(32)); $dk.Dispose()
$users[$id] = @{ algo = 'PBKDF2-SHA256'; iterations = $iter; salt = [Convert]::ToBase64String($salt); hash = $hash; role = 'admin'; created = (Get-Date).ToString('s'); records = @{ taste = $null; ratings = @{}; courses = @() } }
$dir = Split-Path $file; if (-not (Test-Path $dir)) { New-Item -ItemType Directory $dir | Out-Null }
$tmp = "$file.tmp"; [IO.File]::WriteAllText($tmp, $json.Serialize(@{ version = 1; users = $users }), $utf8); [IO.File]::Copy($tmp, $file, $true); [IO.File]::Delete($tmp)
Write-Host "관리자 '$id' 를 만들었어요. 서버가 켜져 있어도 바로 적용돼요."