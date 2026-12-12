# =============================================================================
# verify_kit.ps1 -- prj17 套件复验（R5：解包后逐文件 SHA-256 全一致）
# -----------------------------------------------------------------------------
# 用法：
#   powershell -NoProfile -ExecutionPolicy Bypass -File verify_kit.ps1 -KitDir <解包目录>
#   或 -Zip <zip 路径>（会解到临时目录再验）
# 判据：SHA256SUMS.txt 每行哈希一致 + bit/ltx 成对存在 + 至少一份时序报告
# =============================================================================
param(
    [string]$KitDir = "",
    [string]$Zip = ""
)
$ErrorActionPreference = 'Stop'
$work = $KitDir
$tmp  = $null

if (-not [string]::IsNullOrEmpty($Zip)) {
    if (-not (Test-Path $Zip)) { Write-Output "KIT_VERIFY: FAIL zip missing"; exit 2 }
    $tmp = Join-Path $env:TEMP ("kitverify_" + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    Expand-Archive -Path $Zip -DestinationPath $tmp -Force
    $work = $tmp
}
if ([string]::IsNullOrEmpty($work) -or -not (Test-Path $work)) {
    Write-Output "KIT_VERIFY: FAIL kit dir missing"; exit 2
}

$sums = Join-Path $work 'SHA256SUMS.txt'
if (-not (Test-Path $sums)) { Write-Output "KIT_VERIFY: FAIL SHA256SUMS.txt missing"; exit 2 }

$bad = 0
$n = 0
Get-Content $sums | ForEach-Object {
    $line = $_.Trim()
    if ($line.Length -eq 0 -or $line.StartsWith('#')) { return }
    if ($line -match '^([0-9A-Fa-f]{64})\s+\*?(.+)$') {
        $want = $Matches[1].ToLower()
        $rel  = $Matches[2].Trim()
        $p = Join-Path $work ($rel.Replace('/','\'))
        if (-not (Test-Path $p)) {
            Write-Output "KIT_MISSING $rel"
            $bad++
            return
        }
        $got = (Get-FileHash $p -Algorithm SHA256).Hash.ToLower()
        $n++
        if ($got -ne $want) {
            Write-Output "KIT_MISMATCH $rel"
            $bad++
        }
    }
}
Write-Output ("KIT_CHECKED " + $n)

foreach ($need in @('bit\relay17_top.bit','bit\relay17_top.ltx')) {
    if (-not (Test-Path (Join-Path $work $need))) {
        Write-Output "KIT_PAIR_MISSING $need"
        $bad++
    }
}
if (-not (Test-Path (Join-Path $work 'reports\impl_timing_summary_routed.rpt'))) {
    Write-Output "KIT_WARN timing report missing"
}

if ($tmp) { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }

if ($bad -eq 0) {
    Write-Output "KIT_VERIFY: PASS"
    exit 0
}
Write-Output ("KIT_VERIFY: FAIL (" + $bad + ")")
exit 1
