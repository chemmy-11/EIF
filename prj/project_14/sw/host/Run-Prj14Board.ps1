[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('PC1','PC2')][string]$Side,
    [Parameter(Mandatory)][ValidateSet('Program','Role','Status','Snapshot','CalStatus','CalRead','CalSet','CalRestore')][string]$Action,
    [Parameter(Mandatory)][ValidatePattern('^[0-9]{12}$')][string]$CableSerial,
    [Parameter(Mandatory)][string]$LogFile,
    [ValidateRange(-446,446)][int]$TapDelta = 0,
    [ValidatePattern('^\d{1,3}(,\d{1,3}){4}$')][string]$LaneTaps,
    [string]$HwServer = '127.0.0.1:3121',
    [string]$Vivado = 'D:/Xilinx/Vivado/2023.1/bin/vivado.bat',
    [string]$KitRoot = (Join-Path $PSScriptRoot '../..')
)
$ErrorActionPreference = 'Stop'
$KitRoot = (Resolve-Path -LiteralPath $KitRoot).Path
$LogFile = [IO.Path]::GetFullPath($LogFile)
if (Test-Path -LiteralPath $LogFile) { throw "Log already exists: $LogFile" }
$null = New-Item -ItemType Directory -Path ([IO.Path]::GetDirectoryName($LogFile)) -Force
$Manifest = Get-Content -LiteralPath (Join-Path $KitRoot 'SHA256SUMS.txt')
$Revision = if ($Manifest -match '  prj14_r2\.bit$') { 'r2' } else { 'r1' }
if ($Action -like 'Cal*' -and $Revision -ne 'r2') { throw 'Calibration requires the r2 kit' }
if ($PSBoundParameters.ContainsKey('LaneTaps') -and $PSBoundParameters.ContainsKey('TapDelta')) {
    throw 'Select TapDelta or LaneTaps'
}
$Files = @("prj14_$Revision.bit", "prj14_$Revision.ltx", "sw/host/Role-$Side.json", 'scripts/board_r1.tcl')
if ($Revision -eq 'r2') { $Files += 'scripts/board_r2.tcl' }
foreach ($Name in $Files) {
    $Entries = @($Manifest | Where-Object { $_ -match ('^[0-9a-f]{64}  ' + [regex]::Escape($Name) + '$') })
    if ($Entries.Count -ne 1) { throw "Expected one manifest hash for $Name" }
    $Actual = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $KitRoot $Name)).Hash
    if ($Actual -ne $Entries[0].Substring(0,64)) { throw "SHA-256 mismatch for $Name" }
}
$Config = Get-Content -Raw -LiteralPath (Join-Path $KitRoot "sw/host/Role-$Side.json") | ConvertFrom-Json
$ExpectedRole = @{ PC1=1; PC2=2 }[$Side]
if ($Config.side -ne $Side -or $Config.vio_select -ne $ExpectedRole) {
    throw "Role descriptor is inconsistent for $Side"
}
if ($KitRoot -match '[^\x20-\x7e]' -or $LogFile -match '[^\x20-\x7e]') {
    throw 'Use an ASCII directory for the kit and log'
}
$Prefix = [IO.Path]::Combine([IO.Path]::GetDirectoryName($LogFile), [IO.Path]::GetFileNameWithoutExtension($LogFile))
$Script = Join-Path $KitRoot "scripts/board_$Revision.tcl"
$Bit = Join-Path $KitRoot "prj14_$Revision.bit"
$Ltx = Join-Path $KitRoot "prj14_$Revision.ltx"
$Command = $Action.ToLowerInvariant()
$VivadoArgs = @('-mode','batch','-notrace','-source',$Script,'-log',$LogFile,'-journal',"$Prefix.jou",
                '-tclargs',$Command,$HwServer,$CableSerial,$Ltx,$Bit,$Config.vio_select)
if ($Revision -eq 'r2') {
    $TapsArg = if ($LaneTaps) { $LaneTaps } else { 'none' }
    $VivadoArgs += @($TapDelta, $TapsArg)
}
Write-Host "SIDE=$Side PHYSICAL_BOARD=$($Config.physical_board) ROLE=$($Config.role) TARGET=$CableSerial ACTION=$Command"
Push-Location -LiteralPath $KitRoot
try {
    & $Vivado @VivadoArgs
    if ($LASTEXITCODE -ne 0) { throw "Vivado $Command failed, see $LogFile" }
    $Marker = @{ Program='^PROGRAM_OK '; Role='^ROLE_OK '; Status='^LINK '; Snapshot='^SNAPSHOT '; CalStatus='^RXCAL_OK '; CalRead='^RXCAL_OK '; CalSet='^RXCAL_OK '; CalRestore='^RXCAL_OK ' }[$Action]
    if (-not (Select-String -LiteralPath $LogFile -Pattern $Marker -Quiet)) {
        throw "Vivado $Command finished without the expected marker, see $LogFile"
    }
} finally { Pop-Location }
