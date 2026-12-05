[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('PC1','PC2')][string]$Side,
    [Parameter(Mandatory)][ValidateSet('Program','Role','Status','Snapshot')][string]$Action,
    [Parameter(Mandatory)][ValidatePattern('^[0-9]{12}$')][string]$CableSerial,
    [Parameter(Mandatory)][string]$LogFile,
    [string]$HwServer = 'localhost:3121',
    [string]$Vivado = 'D:/Xilinx/Vivado/2023.1/bin/vivado.bat',
    [string]$KitRoot
)
$ErrorActionPreference = 'Stop'
if (-not $KitRoot) { $KitRoot = Join-Path $PSScriptRoot '../..' }
$KitRoot = (Resolve-Path -LiteralPath $KitRoot).Path
$LogFile = [IO.Path]::GetFullPath($LogFile)
if (Test-Path -LiteralPath $LogFile) { throw "Log already exists: $LogFile" }
$null = New-Item -ItemType Directory -Path ([IO.Path]::GetDirectoryName($LogFile)) -Force
$Manifest = Get-Content -LiteralPath (Join-Path $KitRoot 'SHA256SUMS.txt')
foreach ($Name in @('prj14_r1.bit', 'prj14_r1.ltx', "sw/host/Role-$Side.json", 'scripts/board_r1.tcl')) {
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
$Script = Join-Path $KitRoot 'scripts/board_r1.tcl'
$Bit = Join-Path $KitRoot 'prj14_r1.bit'
$Ltx = Join-Path $KitRoot 'prj14_r1.ltx'
$Command = $Action.ToLowerInvariant()
$VivadoArgs = @('-mode','batch','-notrace','-source',$Script,'-log',$LogFile,'-journal',"$Prefix.jou",
                '-tclargs',$Command,$HwServer,$CableSerial,$Ltx,$Bit,$Config.vio_select)
Write-Host "SIDE=$Side PHYSICAL_BOARD=$($Config.physical_board) ROLE=$($Config.role) TARGET=$CableSerial ACTION=$Command"
Push-Location -LiteralPath $KitRoot
try {
    & $Vivado @VivadoArgs
    if ($LASTEXITCODE -ne 0) { throw "Vivado $Command failed, see $LogFile" }
    $Marker = @{ Program='^PROGRAM_OK '; Role='^ROLE_OK '; Status='^LINK '; Snapshot='^SNAPSHOT ' }[$Action]
    if (-not (Select-String -LiteralPath $LogFile -Pattern $Marker -Quiet)) {
        throw "Vivado $Command finished without the expected marker, see $LogFile"
    }
} finally { Pop-Location }
