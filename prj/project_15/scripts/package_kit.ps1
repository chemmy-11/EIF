# =============================================================================
# package_kit.ps1 — 打 prj15 v2.0 中继板 B 交付套件（含 SHA256SUMS.txt）
# -----------------------------------------------------------------------------
# 用法（构建完成后）：
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\package_kit.ps1
# 产物：
#   out\kit\prj15_relay_v2_kit_<日期>\        套件目录
#   out\kit\prj15_relay_v2_kit_<日期>.zip     交付 zip
# 内容：
#   bit\         relay3_top.bit + relay3_top.ltx（同次构建成对）
#   docs\        操作说明 / VIO 口径 / 端口版本清单 / 构建记录 / issue 回报草稿
#   reports\     post-route 时序/DRC/CDC/check_timing/资源/时钟 报告（原始文件）
#   logs\        建工程、综合、实现、仿真的原始日志
#   scripts\     verify_kit.ps1
#   SHA256SUMS.txt
# =============================================================================
param(
    [string]$Date = (Get-Date -Format 'yyyyMMdd')
)
$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$Out  = Join-Path $Root 'out'
$Kit  = Join-Path $Out ("kit\prj15_relay_v2_kit_" + $Date)

$bit = Join-Path $Out 'relay3_top.bit'
$ltx = Join-Path $Out 'relay3_top.ltx'
if (-not (Test-Path $bit)) { Write-Host "MISSING $bit"; exit 2 }
if (-not (Test-Path $ltx)) { Write-Host "MISSING $ltx"; exit 2 }

if (Test-Path $Kit) { Remove-Item $Kit -Recurse -Force }
foreach ($d in @('bit','docs','reports','logs','scripts')) {
    New-Item -ItemType Directory -Force -Path (Join-Path $Kit $d) | Out-Null
}

Copy-Item $bit (Join-Path $Kit 'bit\relay3_top.bit') -Force
Copy-Item $ltx (Join-Path $Kit 'bit\relay3_top.ltx') -Force
Copy-Item (Join-Path $Root 'docs\*.md') (Join-Path $Kit 'docs') -Force
Copy-Item (Join-Path $Root 'README.md') (Join-Path $Kit 'docs\README_project_15.md') -Force
Copy-Item (Join-Path $Root 'scripts\verify_kit.ps1') (Join-Path $Kit 'scripts') -Force

# ---- 报告（原始 post-route 文件）----
$reports = @(
    'rpt_impl_timing_summary.rpt','rpt_impl_setup_worst.rpt','rpt_impl_hold_worst.rpt',
    'rpt_impl_drc.rpt','rpt_impl_cdc.rpt','rpt_impl_check_timing.rpt',
    'rpt_impl_util.rpt','rpt_impl_clock_util.rpt','rpt_impl_clock_interaction.rpt',
    'rpt_impl_methodology.rpt'
)
foreach ($r in $reports) {
    $p = Join-Path $Out $r
    if (Test-Path $p) { Copy-Item $p (Join-Path $Kit 'reports') -Force }
    else { Write-Host "WARN report missing: $r" }
}

# ---- 日志（建工程 / 综合 / 实现 / 仿真）----
$logs = @(
    @{src = (Join-Path $Out 'create_project.vivado.log');   dst = 'create_project.vivado.log'},
    @{src = (Join-Path $Out 'build_all.vivado.log');        dst = 'build_all.vivado.log'},
    @{src = (Join-Path $Out 'run_sim.vivado.log');          dst = 'run_sim.vivado.log'},
    @{src = (Join-Path $Root 'vivado\prj15.runs\synth_1\runme.log'); dst = 'runme_synth_1.log'},
    @{src = (Join-Path $Root 'vivado\prj15.runs\impl_1\runme.log');  dst = 'runme_impl_1.log'}
)
foreach ($l in $logs) {
    if (Test-Path $l.src) { Copy-Item $l.src (Join-Path $Kit ("logs\" + $l.dst)) -Force }
    else { Write-Host ("WARN log missing: " + $l.src) }
}

# ---- SHA256SUMS.txt（格式：<sha256>  <相对路径>）----
$sums = Join-Path $Kit 'SHA256SUMS.txt'
$lines = @('# prj15 v2.0 relay kit — SHA-256 (lowercase hex, two spaces)')
Get-ChildItem $Kit -Recurse -File | Where-Object { $_.Name -ne 'SHA256SUMS.txt' } | Sort-Object FullName | ForEach-Object {
    $rel = $_.FullName.Substring($Kit.Length + 1).Replace('\','/')
    $h = (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower()
    $lines += ("{0}  {1}" -f $h, $rel)
}
Set-Content -Path $sums -Value $lines -Encoding UTF8

$zip = Join-Path $Out ("kit\prj15_relay_v2_kit_" + $Date + ".zip")
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path (Join-Path $Kit '*') -DestinationPath $zip -CompressionLevel Optimal

Write-Host ("KIT_DIR  {0}" -f $Kit)
Write-Host ("KIT_ZIP  {0}" -f $zip)
Write-Host ("ZIP_SIZE {0}" -f (Get-Item $zip).Length)
Get-ChildItem $Kit -Recurse -File | ForEach-Object {
    Write-Host ("FILE {0,12} {1}" -f $_.Length, $_.FullName.Substring($Kit.Length + 1))
}
Write-Host 'PACKAGE_OK'
