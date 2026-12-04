[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('PC1','PC2','Loopback')][string]$Side,
    [Parameter(Mandatory)][ValidateSet('Send','Receive')][string]$Mode,
    [Parameter(Mandatory)][guid]$RunId,
    [Parameter(Mandatory)][string]$OutputFile,
    [ValidateRange(24,1472)][int]$Size = 1200,
    [ValidateRange(0.01,100.0)][double]$WirePercent = 95,
    [ValidateRange(0.01,3600.0)][double]$Seconds = 15,
    [ValidateRange(0,200000000)][int]$Count = 0,
    [ValidateRange(1,7200)][int]$ReceiveTimeout = 45,
    [switch]$DirectNic,
    [DateTimeOffset]$StartUtc = [DateTimeOffset]::MinValue
)
$ErrorActionPreference = 'Stop'
if (-not ('Prj14.Udp' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'Prj14Udp.cs')
}
switch ($Side) {
    'PC1' { $Local = '10.10.0.1'; $Peer = '10.10.0.2'; $NicMac = '08-3C-03-A0-26-96'; $BoardMac = '02-00-00-00-0A-01'; $DirectPeerMac = 'A8-2B-DD-76-DF-A2' }
    'PC2' { $Local = '10.10.0.2'; $Peer = '10.10.0.1'; $NicMac = 'A8-2B-DD-76-DF-A2'; $BoardMac = '02-00-00-00-0B-01'; $DirectPeerMac = '08-3C-03-A0-26-96' }
    'Loopback' { $Local = '127.0.0.1'; $Peer = $Local }
}
if ($Side -ne 'Loopback') {
    $Address = @(Get-NetIPAddress -AddressFamily IPv4 -IPAddress $Local)
    if ($Address.Count -ne 1 -or $Address[0].PrefixLength -ne 24) { throw "Expected exactly one local $Local/24" }
    $Nic = Get-NetAdapter -InterfaceIndex $Address[0].InterfaceIndex
    if ($Nic.MacAddress -ne $NicMac -or $Nic.Status -ne 'Up' -or $Nic.LinkSpeed -ne '1 Gbps') {
        throw "Business NIC does not match MAC $NicMac, Up, 1 Gbps"
    }
    $Mtu = (Get-NetIPInterface -AddressFamily IPv4 -InterfaceIndex $Nic.InterfaceIndex).NlMtu
    if ($Mtu -ne 1500) { throw "Expected IPv4 MTU 1500 on $($Nic.Name)" }
    if ($Mode -eq 'Send') {
        $Neighbor = @(Get-NetNeighbor -InterfaceIndex $Nic.InterfaceIndex -AddressFamily IPv4 -IPAddress $Peer)
        if ($DirectNic) {
            if ($Neighbor.Count -ne 1 -or $Neighbor[0].LinkLayerAddress -ne $DirectPeerMac) {
                throw "Direct NIC pretest requires verified peer $Peer at $DirectPeerMac"
            }
        } elseif ($Neighbor.Count -ne 1 -or $Neighbor[0].State -ne 'Permanent' -or
                  $Neighbor[0].LinkLayerAddress -ne $BoardMac) {
            throw "Install and verify the permanent neighbor $Peer = $BoardMac before onboard tests"
        }
    }
}
$Pps = 1000000000.0 * ($WirePercent / 100.0) / (8.0 * ($Size + 66))
if ($Count -eq 0) { $Count = [int][Math]::Floor($Pps * $Seconds) }
if ($Count -lt 1) { throw 'Requested duration and rate yield zero packets' }
$OutputFile = [IO.Path]::GetFullPath($OutputFile)
if (Test-Path -LiteralPath $OutputFile) { throw "Output already exists: $OutputFile" }
$null = New-Item -ItemType Directory -Path ([IO.Path]::GetDirectoryName($OutputFile)) -Force
$LocalIp = [Net.IPAddress]::Parse($Local)
$PeerIp = [Net.IPAddress]::Parse($Peer)
if ($Mode -eq 'Send') {
    if ($StartUtc -ne [DateTimeOffset]::MinValue -and $StartUtc -le [DateTimeOffset]::UtcNow) {
        throw 'Requested common start has already passed'
    }
    $Result = [Prj14.Udp]::Send($LocalIp,$PeerIp,$RunId,$Count,$Size,$Pps,$StartUtc.UtcDateTime)
} else {
    $Result = [Prj14.Udp]::Receive($LocalIp,$PeerIp,$RunId,$Count,$Size,$Pps,
        [TimeSpan]::FromSeconds($ReceiveTimeout), "$OutputFile.anomaly.bin")
}
$Json = $Result | ConvertTo-Json
[IO.File]::WriteAllText($OutputFile, $Json)
$Json
if ($Mode -eq 'Receive' -and ($Result.Missing -or $Result.Corrupt -or $Result.Duplicates -or
    $Result.Reordered -or $Result.OutOfRange)) { exit 2 }
