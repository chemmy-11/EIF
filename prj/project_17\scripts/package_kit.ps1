# =============================================================================
# package_kit.ps1 -- prj17 交付套件打包（R5）
# -----------------------------------------------------------------------------
# 判据（任务书 R5）：bit/LTX 同一次构建、MicroBlaze 应用与 XSA/BSP 匹配、
# 套件解包后逐文件 SHA-256 全一致。
# 产出：out/kit/<kitname>/ 与 out/kit/<kitname>.zip，并打印 ZIP 字节数与完整 SHA-256。
# 用法：powershell -NoProfile -ExecutionPolicy Bypass -File package_kit.ps1
# =============================================================================
param(
    [string]$KitName = "",
    [switch]$NoZip
)
$ErrorActionPreference = 'Stop'

$root  = Split-Path -Parent $PSScriptRoot
$out   = Join-Path $root 'out'
$stamp = (Get-Date).ToString('yyyyMMdd')
if ([string]::IsNullOrEmpty($KitName)) { $KitName = "prj17_relay_g2_kit_$stamp" }
$kit   = Join-Path $out (Join-Path 'kit' $KitName)

$bit = Join-Path $out 'relay17_top.bit'
$ltx = Join-Path $out 'relay17_top.ltx'
$xsa = Join-Path $out 'prj17_mb_ctrl.xsa'
$elf = Join-Path $root 'fw\build\prj17_ctrl\Debug\prj17_ctrl.elf'

foreach ($f in @($bit, $ltx)) {
    if (-not (Test-Path $f)) {
        Write-Output "KIT_FAILED missing ${f}"
        exit 2
    }
}
if (-not (Test-Path $elf)) { Write-Output "KIT_WARN missing elf $elf (bit 未预置固件时需单独加载)" }

if (Test-Path $kit) { Remove-Item -Recurse -Force $kit }
foreach ($d in @('bit','fw','docs','reports','scripts')) {
    New-Item -ItemType Directory -Force -Path (Join-Path $kit $d) | Out-Null
}

Copy-Item $bit (Join-Path $kit 'bit\relay17_top.bit') -Force
Copy-Item $ltx (Join-Path $kit 'bit\relay17_top.ltx') -Force
if (Test-Path $xsa) { Copy-Item $xsa (Join-Path $kit 'bit\prj17_mb_ctrl.xsa') -Force }
if (Test-Path $elf) { Copy-Item $elf (Join-Path $kit 'fw\prj17_ctrl.elf') -Force }

# 文档
Get-ChildItem (Join-Path $root 'docs') -Filter *.md -File -ErrorAction SilentlyContinue |
    ForEach-Object { Copy-Item $_.FullName (Join-Path $kit 'docs') -Force }
# 控制脚本
foreach ($s in @('build_sw.tcl','export_xsa.tcl','package_kit.ps1','verify_kit.ps1')) {
    $p = Join-Path $root (Join-Path 'scripts' $s)
    if (Test-Path $p) { Copy-Item $p (Join-Path $kit 'scripts') -Force }
}

# 报告白名单（缺一份只 WARN）
$reports = @(
    'impl_timing_summary_routed.rpt','impl_timing_summary_hold.rpt','impl_pulse_width.rpt',
    'impl_cdc.rpt','impl_drc.rpt','impl_utilization_placed.rpt','impl_io.rpt',
    'impl_clock_interaction.rpt','impl_clocks.rpt','impl_check_timing.rpt','impl_methodology.rpt',
    'synth_utilization.rpt','synth_timing_max.rpt','synth_cdc.rpt','synth_drc.rpt'
)
foreach ($r in $reports) {
    $p = Join-Path $out $r
    if (Test-Path $p) { Copy-Item $p (Join-Path $kit 'reports') -Force }
    else { Write-Output "KIT_WARN report missing: $r" }
}

# SHA256SUMS.txt（小写 hex + 两空格 + 相对路径，与 prj15 约定一致）
$sums = Join-Path $kit 'SHA256SUMS.txt'
$lines = New-Object System.Collections.Generic.List[string]
$lines.Add("# prj17 relay kit $KitName -- generated $((Get-Date).ToString('o'))")
Get-ChildItem $kit -Recurse -File | Sort-Object FullName | ForEach-Object {
    if ($_.Name -eq 'SHA256SUMS.txt') { return }
    $rel = $_.FullName.Substring($kit.Length + 1).Replace('\','/')
    $h = (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower()
    $lines.Add("$h  $rel")
}
[System.IO.File]::WriteAllLines($sums, $lines, (New-Object System.Text.UTF8Encoding($false)))
Write-Output ("KIT_FILES " + ($lines.Count - 1))

if (-not $NoZip) {
    $zip = "$kit.zip"
    if (Test-Path $zip) { Remove-Item $zip -Force }
    Compress-Archive -Path (Join-Path $kit '*') -DestinationPath $zip -CompressionLevel Optimal
    $zi = Get-Item $zip
    $zh = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
    Write-Output ("ZIP_PATH " + $zi.FullName)
    Write-Output ("ZIP_SIZE " + $zi.Length)
    Write-Output ("ZIP_SHA256 " + $zh)
}
Write-Output ("KIT_DIR " + $kit)
Write-Output "PACKAGE_OK"
