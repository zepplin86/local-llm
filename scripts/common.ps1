# 공통 함수 (다른 스크립트에서 dot-source 로 불러씀)

$Root = Split-Path -Parent $PSScriptRoot
$LiteLLM = 'http://127.0.0.1:4000'

function Read-DotEnv {
    $envFile = Join-Path $Root '.env'
    if (-not (Test-Path $envFile)) { throw ".env 가 없습니다. 먼저 scripts\setup.ps1 을 실행하세요." }
    $h = @{}
    foreach ($line in Get-Content $envFile) {
        if ($line -match '^\s*([A-Z0-9_]+)\s*=\s*(.*)\s*$') { $h[$Matches[1]] = $Matches[2] }
    }
    return $h
}

# Windows PowerShell 5.1 은 응답의 한글을 깨뜨리므로 UTF-8 로 직접 디코딩
function Invoke-Json {
    param([string]$Method = 'GET', [string]$Uri, $Body, [hashtable]$Headers = @{}, [int]$TimeoutSec = 600)
    $p = @{ Method = $Method; Uri = $Uri; UseBasicParsing = $true; Headers = $Headers; TimeoutSec = $TimeoutSec }
    if ($null -ne $Body) {
        $p.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 10 -Compress))
        $p.ContentType = 'application/json; charset=utf-8'
    }
    $r = Invoke-WebRequest @p
    $text = [Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray())
    $t = "$text".TrimStart()
    if ($t.StartsWith('{') -or $t.StartsWith('[')) { return $text | ConvertFrom-Json }
    return $text
}

function Invoke-Chat {
    param([string]$Model, [string]$Prompt, [string]$Key)
    $body = @{ model = $Model; messages = @(@{ role = 'user'; content = $Prompt }) }
    $res = Invoke-Json -Method POST -Uri "$LiteLLM/v1/chat/completions" -Body $body -Headers @{ Authorization = "Bearer $Key" }
    $text = [string]$res.choices[0].message.content
    return ($text -replace '(?s)<think>.*?</think>', '').Trim()
}

function Wait-Url {
    param([string]$Uri, [int]$TimeoutSec = 180, [hashtable]$Headers = @{})
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        try { Invoke-WebRequest -Uri $Uri -UseBasicParsing -TimeoutSec 5 -Headers $Headers | Out-Null; return $true } catch { Start-Sleep -Seconds 3 }
    }
    return $false
}

function Get-RoleModels {
    # litellm\config.yaml 에서 역할 -> 모델 목록 읽기
    $cfg = Get-Content (Join-Path $Root 'litellm\config.yaml') -Encoding UTF8
    $result = [ordered]@{}
    $role = $null
    foreach ($line in $cfg) {
        if ($line -match '^\s*-\s*model_name:\s*(\S+)') { $role = $Matches[1] }
        elseif ($role -and $line -match '^\s*model:\s*ollama(?:_chat)?/(\S+)') { $result[$role] = $Matches[1]; $role = $null }
    }
    return $result
}
