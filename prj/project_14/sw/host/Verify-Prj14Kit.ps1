[CmdletBinding()]
param([string]$KitRoot = (Join-Path $PSScriptRoot '../..'))
$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path -LiteralPath $KitRoot).Path.TrimEnd([char[]]@('\','/'))
$Prefix = $Root + [IO.Path]::DirectorySeparatorChar
$Manifest = Join-Path $Root 'SHA256SUMS.txt'
$Seen = @{}
foreach ($Line in Get-Content -LiteralPath $Manifest) {
    if ($Line -notmatch '^([0-9a-f]{64})  (\S.*)$') { throw "Malformed SHA-256 row" }
    $Sha = $Matches[1]
    $Name = $Matches[2]
    $Path = [IO.Path]::GetFullPath((Join-Path $Root $Name))
    if (-not $Path.StartsWith($Prefix,[StringComparison]::OrdinalIgnoreCase) -or $Seen.ContainsKey($Name)) {
        throw "Invalid or duplicate manifest path: $Name"
    }
    if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ne $Sha) { throw "SHA-256 mismatch: $Name" }
    $Seen[$Name] = $true
}
$Revision = if ($Seen.ContainsKey('prj14_r2.bit')) { 'r2' } else { 'r1' }
foreach ($Required in @("prj14_$Revision.bit","prj14_$Revision.ltx",'SOURCE.txt','FILES.tsv')) {
    if (-not $Seen.ContainsKey($Required)) { throw "Required entry missing: $Required" }
}
$Rows = @(Import-Csv -Delimiter ([char]9) -LiteralPath (Join-Path $Root 'FILES.tsv'))
$Sizes = @{}
foreach ($Row in $Rows) {
    if (-not $Seen.ContainsKey($Row.path) -or $Sizes.ContainsKey($Row.path)) { throw "Invalid size row: $($Row.path)" }
    $Size = (Get-Item -LiteralPath (Join-Path $Root $Row.path)).Length
    if ($Size -ne [long]$Row.bytes) { throw "Byte count mismatch: $($Row.path)" }
    $Sizes[$Row.path] = $true
}
if ($Sizes.Count -ne $Seen.Count-1) { throw 'Size rows must cover the complete payload' }
Get-Content -LiteralPath (Join-Path $Root 'SOURCE.txt')
"KIT_OK checked_hashes=$($Seen.Count) checked_sizes=$($Sizes.Count)"
