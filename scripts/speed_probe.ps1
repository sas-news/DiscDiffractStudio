<#
.SYNOPSIS
Which write speeds the loaded disc and drive actually accept, asked of IMAPI2 without writing anything.

.DESCRIPTION
Lists the speeds the drive offers for the loaded disc, then asks for 1x..8x in turn (CAV and ZCLV) and reports
the speed the drive says it settled on (CurrentWriteSpeed). A speed that is not offered may still be accepted by
some drives; this tells whether forcing it is possible at all.

.EXAMPLE
powershell -ExecutionPolicy Bypass -File engine\_internal\scripts\speed_probe.ps1 -LogDir out\probe
#>
param(
    [string]$LogDir
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [Text.Encoding]::UTF8

$master = New-Object -ComObject IMAPI2.MsftDiscMaster2
if (-not $master.IsSupportedEnvironment -or $master.Count -lt 1) { throw "no IMAPI2 recorder found" }
if ($master.Count -ne 1) { throw "more than one recorder is present; connect one drive" }
$recorderId = $master.Item(0)

$recorder = New-Object -ComObject IMAPI2.MsftDiscRecorder2
$recorder.InitializeDiscRecorder($recorderId)
$format = New-Object -ComObject IMAPI2.MsftDiscFormat2Data
$format.Recorder = $recorder
$format.ClientName = "dvd-hologram speed probe"

$device = [pscustomobject]@{
    Id = $recorderId; Vendor = $recorder.VendorId.Trim(); Product = $recorder.ProductId.Trim()
    Revision = $recorder.ProductRevision.Trim()
}

$supported = @()
foreach ($sp in $format.GetSupportedWriteSpeeds()) {
    $sps = [int]$sp.SectorsPerSecond
    $supported += [pscustomobject]@{ SectorsPerSecond = $sps; x = [math]::Round($sps / 676.37, 2) }
}
$offered = @($supported | ForEach-Object { $_.x })

$rows = @()
foreach ($x in 1..8) {
    $sps = [int][math]::Round($x * 676.37)
    $row = [pscustomobject]@{ requested = $x; sectorsPerSecond = $sps; offered = ($offered -contains $x)
                              accepted = $false; actualSectorsPerSecond = $null; actualX = $null; pureCav = $null; error = $null }
    foreach ($pure in @($false, $true)) {
        try {
            $format.SetWriteSpeed($sps, $pure)
            $row.accepted = $true
            $row.actualSectorsPerSecond = [int]$format.CurrentWriteSpeed
            $row.actualX = [math]::Round($format.CurrentWriteSpeed / 676.37, 2)
            $row.pureCav = [bool]$format.CurrentRotationTypeIsPureCAV
            break
        } catch {
            $row.error = $_.Exception.Message
        }
    }
    $rows += $row
}

$out = [pscustomobject]@{
    time = (Get-Date).ToString("o"); device = $device
    mediaType = [int]$format.CurrentPhysicalMediaType; mediaStatus = [int]$format.CurrentMediaStatus
    supported = $supported; probed = $rows
    note = "accepted=true and actualX equal to requested means the drive took that speed even if it did not offer it"
}
if ($LogDir) {
    New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
    $out | ConvertTo-Json -Depth 6 | Out-File -FilePath (Join-Path $LogDir "speedprobe.json") -Encoding utf8
}
$out | ConvertTo-Json -Depth 6
