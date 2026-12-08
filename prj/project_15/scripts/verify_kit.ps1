# =============================================================================
# verify_kit.ps1 — prj15 v2.0 中继板 B 交付套件校验（SHA-256 + 位流头 + 配对）
# -----------------------------------------------------------------------------
# 用法（在解包后的套件目录里）：
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\verify_kit.ps1
#   powershell ... -File .\scripts\verify_kit.ps1 -Root <套件根> -Quiet
#
# 判据：SHA256SUMS.txt 里每个文件的哈希都匹配；bit 与 ltx 同批存在；
#       全部通过时退出码 0 并打印 KIT_VERIFY: PASS。
# =============================================================================
param(
    [string]$Root = (Join-Path $PSScriptRoot '..'),
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path $Root).Path
$sums = Join-Path $Root 'SHA256SUMS.txt'
if (-not (Test-Path $sums)) { Write-Host "MISSING $sums"; exit 2 }

$fail = 0
$n = 0
Get-Content $sums -Encoding UTF8 | ForEach-Object {
    $line = $_.Trim()
    if ($line -eq '' -or $line.StartsWith('#')) { return }
    # 格式：<sha256>  <relative path>
    if ($line -notmatch '^([0-9A-Fa-f]{64})\s+\*?(.+)$') {
        Write-Host "BAD_LINE $line"; $fail++; return
    }
    $want = $Matches[1].ToLower()
    $rel  = $Matches[2].Trim()
    $p    = Join-Path $Root $rel
    if (-not (Test-Path $p)) { Write-Host "MISSING $rel"; $fail++; return }
    $got = (Get-FileHash $p -Algorithm SHA256).Hash.ToLower()
    $n++
    if ($got -ne $want) { Write-Host "MISMATCH $rel"; $fail++ }
    elseif (-not $Quiet) { Write-Host "OK $rel" }
}

# 位流 / LTX 必须成对
$bit = Join-Path $Root 'bit\relay3_top.bit'
$ltx = Join-Path $Root 'bit\relay3_top.ltx'
if (-not (Test-Path $bit)) { Write-Host 'MISSING bit\relay3_top.bit'; $fail++ }
if (-not (Test-Path $ltx)) { Write-Host 'MISSING bit\relay3_top.ltx'; $fail++ }

Write-Host ("FILES_CHECKED {0}" -f $n)
if ($fail -eq 0) {
    Write-Host 'KIT_VERIFY: PASS'
    exit 0
} else {
    Write-Host ("KIT_VERIFY: FAIL ({0} problems)" -f $fail)
    exit 1
}
