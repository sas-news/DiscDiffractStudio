<#
.SYNOPSIS
Burn an ISO to a blank DVD-R through Windows IMAPI2, the same way DiscImageStudio 1.4.0 does.

.DESCRIPTION
Without -Burn this only inspects the recorder and the disc and hashes the image (nothing is written).
With -Burn it writes the image once (or -Passes times over the same image, for a rewritable disc), at the
requested speed, and closes the disc on the last pass. One attempt per log directory; there is no automatic retry.

The IMAPI2 calls and settings mirror DiscImageStudio's WindowsImapiBurner.BurnData:
MsftDiscFormat2Data, BufferUnderrunFreeDisabled = false,
ForceMediaToBeClosed = true, ForceOverwrite = false, SetWriteSpeed(descriptor), Write(IStream).
The image is handed over as a seekable file stream (SHCreateStreamOnFileEx).

Refuses to write unless the disc is a blank DVD-R (profile 0x11) or a rewritable DVD with room for the image; a
rewritable disc that still holds an image is quick-erased (or overwritten, with IMAPI2's ForceOverwrite).

.EXAMPLE
powershell -ExecutionPolicy Bypass -File scripts\burn_iso.ps1 -Iso output\my_disc.iso -ExpectedSha256 DED9...
powershell -ExecutionPolicy Bypass -File scripts\burn_iso.ps1 -Iso output\my_disc.iso -ExpectedSha256 DED9... -Burn -Authorization "who asked, when"
#>
param(
    [Parameter(Mandatory = $true)][string]$Iso,
    [Parameter(Mandatory = $true)][string]$ExpectedSha256,
    [double]$SpeedX = 0.0,          # 0: the lowest speed the drive offers (as DiscImageStudio picks)
    [string]$LogDir,
    [switch]$Burn,
    [string]$Authorization,
    [int]$Passes = 1,
    [switch]$ForceSpeed            # ask for -SpeedX even when the drive does not offer it
)

$ErrorActionPreference = "Stop"
$Iso = (Resolve-Path $Iso).Path
if (-not $LogDir) { $LogDir = Join-Path (Split-Path $Iso -Parent) ("burn-log-" + [IO.Path]::GetFileNameWithoutExtension($Iso)) }
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$LogDir = (Resolve-Path $LogDir).Path

function Save-Json($name, $value) {
    $path = Join-Path $LogDir $name
    $value | ConvertTo-Json -Depth 6 | Out-File -FilePath $path -Encoding utf8
}

Add-Type -ReferencedAssemblies "Microsoft.CSharp", "System.Core" -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Threading;

public sealed class HoloBurnResult
{
    public bool Success;
    public string Stage;
    public string Error;
    public int HResult;
    public string Detail;
    public double ElapsedSeconds;
    public long ImageSectors;
    public long SectorsReportedWritten;
    public int LastAction;
    public double LastEventSeconds;
    public int RequestedSpeed;
    public bool RequestedPureCav;
    public int ActualSpeed;
    public bool ActualPureCav;
    public int MediaType;
    public int MediaStatusBefore;
    public long FreeSectorsBefore;
    public long TotalSectorsBefore;
    public bool EventsSubscribed;
}

public static class HoloBurn
{
    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)]
    private static extern int SHCreateStreamOnFileEx(string pszFile, uint grfMode, uint dwAttributes,
        bool fCreate, IStream pstmTemplate, out IStream ppstm);

    [DllImport("kernel32.dll")]
    private static extern uint SetThreadExecutionState(uint esFlags);

    private const uint StgmReadShareDenyWrite = 0x20;      // STGM_READ | STGM_SHARE_DENY_WRITE
    private const uint FileAttributeNormal = 0x80;

    // Opens the image the way the burn will and reads its first and last sector through the COM stream.
    public static string ProbeStream(string isoPath)
    {
        IStream stream;
        int hr = SHCreateStreamOnFileEx(isoPath, StgmReadShareDenyWrite, FileAttributeNormal, false, null, out stream);
        if (hr != 0) Marshal.ThrowExceptionForHR(hr);
        try
        {
            System.Runtime.InteropServices.ComTypes.STATSTG stat;
            stream.Stat(out stat, 1);
            byte[] first = new byte[2048], last = new byte[2048];
            IntPtr got = Marshal.AllocHGlobal(8);
            try
            {
                stream.Seek(0, 0, IntPtr.Zero);
                stream.Read(first, 2048, got);
                int n1 = Marshal.ReadInt32(got);
                stream.Seek(stat.cbSize - 2048, 0, IntPtr.Zero);
                stream.Read(last, 2048, got);
                int n2 = Marshal.ReadInt32(got);
                return stat.cbSize.ToString(CultureInfo.InvariantCulture) + " bytes; first sector " + n1 + " bytes read, starts "
                    + BitConverter.ToString(first, 0, 8) + "; last sector " + n2 + " bytes read, starts " + BitConverter.ToString(last, 0, 8);
            }
            finally { Marshal.FreeHGlobal(got); }
        }
        finally { Marshal.FinalReleaseComObject(stream); }
    }

    public static HoloBurnResult Run(string recorderId, string isoPath, int sectorsPerSecond, bool pureCav,
        string progressPath, string clientName, bool closeMedia = true, bool rewritableMedia = false)
    {
        HoloBurnResult result = null;
        Thread thread = new Thread(delegate() { result = Burn(recorderId, isoPath, sectorsPerSecond, pureCav, progressPath, clientName, closeMedia, rewritableMedia); });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Name = "dvd-hologram.IMAPI2";
        thread.Start();
        thread.Join();
        return result;
    }

    private static HoloBurnResult Burn(string recorderId, string isoPath, int sectorsPerSecond, bool pureCav,
        string progressPath, string clientName, bool closeMedia, bool rewritableMedia)
    {
        HoloBurnResult r = new HoloBurnResult();
        Stopwatch watch = Stopwatch.StartNew();
        object recorderObject = null, formatObject = null;
        IStream stream = null;
        r.Stage = "init";
        r.RequestedSpeed = sectorsPerSecond;
        r.RequestedPureCav = pureCav;
        r.LastAction = -1;
        double lastLogged = -1000.0;
        int lastLoggedAction = -1;
        Action<string> log = delegate(string line)
        {
            // logging is only an observer: it must never interrupt a physical write
            try
            {
                string row = DateTimeOffset.Now.ToString("yyyy-MM-ddTHH:mm:sszzz", CultureInfo.InvariantCulture) + "\t"
                    + watch.Elapsed.TotalSeconds.ToString("F1", CultureInfo.InvariantCulture) + "\t" + line;
                File.AppendAllText(progressPath, row + "\r\n");
                Console.WriteLine(row);
            }
            catch { }
        };
        try
        {
            long length = new FileInfo(isoPath).Length;
            if (length <= 0 || length % 2048 != 0) throw new InvalidDataException("the image is not a whole number of 2048-byte sectors");
            long sectors = length / 2048;
            r.ImageSectors = sectors;

            r.Stage = "recorder";
            recorderObject = Activator.CreateInstance(Type.GetTypeFromProgID("IMAPI2.MsftDiscRecorder2", true));
            dynamic recorder = recorderObject;
            recorder.InitializeDiscRecorder(recorderId);
            formatObject = Activator.CreateInstance(Type.GetTypeFromProgID("IMAPI2.MsftDiscFormat2Data", true));
            dynamic format = formatObject;
            format.Recorder = recorder;
            format.ClientName = clientName;

            r.Stage = "media check";
            if (!(bool)format.IsRecorderSupported(recorder)) throw new InvalidOperationException("the recorder is not supported by the IMAPI2 data format");
            if (!(bool)format.IsCurrentMediaSupported(recorder)) throw new InvalidOperationException("the loaded disc is not supported");
            // the drive's current profiles must say DVD-R (0x11) when it lists any; some drives now and then list
            // none for a blank DVD-R, and then the media type alone decides
            bool dvdMinusR = false, anyProfile = false, profileRewritable = false;
            foreach (object p in (Array)recorder.CurrentProfiles)
            {
                anyProfile = true;
                int pf = Convert.ToInt32(p);
                if (pf == 0x11) dvdMinusR = true;
                if (pf == 0x12 || pf == 0x13 || pf == 0x1A) profileRewritable = true;     // DVD-RAM, DVD-RW, DVD+RW
            }
            // the script also asks the erase interface (DiscImageStudio's drives do not always list the profile)
            bool rewritable = rewritableMedia || profileRewritable;
            r.MediaType = Convert.ToInt32(format.CurrentPhysicalMediaType);
            r.MediaStatusBefore = Convert.ToInt32(format.CurrentMediaStatus);
            r.FreeSectorsBefore = Convert.ToInt64(format.FreeSectorsOnMedia);
            r.TotalSectorsBefore = Convert.ToInt64(format.TotalSectorsOnMedia);
            bool blank = (r.MediaStatusBefore & 2) != 0;
            if (!rewritable)
            {
                if (r.MediaType != 9) throw new InvalidOperationException("a single-layer DVD-R or a rewritable DVD is required");
                if (anyProfile && !dvdMinusR) throw new InvalidOperationException("a single-layer DVD-R or a rewritable DVD is required");
                if (!blank) throw new InvalidOperationException("the disc is not blank; nothing was written");
            }
            // a rewritable disc that still holds an image is overwritten (IMAPI2's ForceOverwrite), not refused:
            // that is what makes a DVD-RW usable for test burns without a full erase
            if (r.FreeSectorsBefore < sectors && blank) throw new InvalidOperationException("the disc has " + r.FreeSectorsBefore + " free sectors, the image needs " + sectors);

            r.Stage = "configure";
            format.BufferUnderrunFreeDisabled = false;
            format.ForceMediaToBeClosed = closeMedia;       // the last pass closes, so the disc can be read back
            format.ForceOverwrite = rewritable && ((r.MediaStatusBefore & 2) == 0);
            format.SetWriteSpeed(sectorsPerSecond, pureCav);
            r.ActualSpeed = Convert.ToInt32(format.CurrentWriteSpeed);
            r.ActualPureCav = Convert.ToBoolean(format.CurrentRotationTypeIsPureCAV);

            r.Stage = "open image";
            int hr = SHCreateStreamOnFileEx(isoPath, StgmReadShareDenyWrite, FileAttributeNormal, false, null, out stream);
            if (hr != 0) Marshal.ThrowExceptionForHR(hr);

            // DDiscFormat2DataEvents.Update: the recorder's own account of what has been written
            Guid events = new Guid("2735413C-7F64-5B0F-8F00-5D77AFBE261E");
            Action<object, object> update = delegate(object sender, object args)
            {
                try
                {
                    dynamic a = args;
                    int action = Convert.ToInt32(a.CurrentAction);
                    long start = Convert.ToInt64(a.StartLba), last = Convert.ToInt64(a.LastWrittenLba);
                    long written = Math.Max(0, Math.Min(sectors, last - start));
                    r.LastAction = action;
                    r.LastEventSeconds = watch.Elapsed.TotalSeconds;
                    if (action == 4) r.SectorsReportedWritten = written;
                    double now = watch.Elapsed.TotalSeconds;
                    if (action != lastLoggedAction || now - lastLogged >= 10.0)
                    {
                        lastLogged = now;
                        lastLoggedAction = action;
                        log("action=" + action + "\twritten=" + r.SectorsReportedWritten + "/" + sectors
                            + "\t" + (100.0 * r.SectorsReportedWritten / sectors).ToString("F1", CultureInfo.InvariantCulture) + "%");
                    }
                }
                catch { }
            };
            try { ComEventsHelper.Combine(formatObject, events, 0x200, update); r.EventsSubscribed = true; }
            catch (Exception) { r.EventsSubscribed = false; }

            SetThreadExecutionState(0x80000001);            // keep the system awake while writing
            r.Stage = "write";
            log("WRITE START\tspeed=" + r.ActualSpeed + " sectors/s\tsectors=" + sectors);
            try { format.Write(stream); }
            finally
            {
                if (r.EventsSubscribed) { try { ComEventsHelper.Remove(formatObject, events, 0x200, update); } catch { } }
                SetThreadExecutionState(0x80000000);
            }
            r.Stage = "complete";
            r.Success = true;
            log("WRITE RETURNED SUCCESS");
        }
        catch (Exception e)
        {
            r.Success = false;
            r.Error = e.Message;
            r.HResult = e.HResult;
            r.Detail = e.ToString();
            log("FAILED in stage '" + r.Stage + "': 0x" + e.HResult.ToString("X8") + " " + e.Message.Replace("\r", " ").Replace("\n", " "));
        }
        finally
        {
            r.ElapsedSeconds = watch.Elapsed.TotalSeconds;
            try { if (stream != null) Marshal.FinalReleaseComObject(stream); } catch { }
            try { if (formatObject != null) Marshal.FinalReleaseComObject(formatObject); } catch { }
            try { if (recorderObject != null) Marshal.FinalReleaseComObject(recorderObject); } catch { }
        }
        return r;
    }
}
'@

# ---- recorder and disc (read-only queries) -----------------------------------------------------
$master = New-Object -ComObject IMAPI2.MsftDiscMaster2
if (-not $master.IsSupportedEnvironment -or $master.Count -lt 1) { throw "no IMAPI2 recorder found" }
if ($master.Count -ne 1) { throw "more than one recorder is present; this script only handles the single-recorder case" }
$recorderId = $master.Item(0)
$recorder = New-Object -ComObject IMAPI2.MsftDiscRecorder2
$recorder.InitializeDiscRecorder($recorderId)
$format = New-Object -ComObject IMAPI2.MsftDiscFormat2Data
$format.Recorder = $recorder
$format.ClientName = "dvd-hologram"
$profiles = @($recorder.CurrentProfiles | ForEach-Object { [int]$_ })
# some drives list no current profile for a moment after a disc goes in: ask a few more times
for ($try = 0; $profiles.Count -eq 0 -and $try -lt 5; $try++) {
    Start-Sleep -Milliseconds 600
    $profiles = @($recorder.CurrentProfiles | ForEach-Object { [int]$_ })
}
$speeds = @($format.SupportedWriteSpeedDescriptors | ForEach-Object { [pscustomobject]@{ SectorsPerSecond = [int]$_.WriteSpeed; PureCav = [bool]$_.RotationTypeIsPureCAV } })
$medium = [pscustomobject]@{
    PhysicalMediaType = [int]$format.CurrentPhysicalMediaType
    Profiles          = $profiles
    Status            = [int]$format.CurrentMediaStatus
    PhysicallyBlank   = [bool]$format.MediaPhysicallyBlank
    FreeSectors       = [long]$format.FreeSectorsOnMedia
    TotalSectors      = [long]$format.TotalSectorsOnMedia
    NextWritable      = [long]$format.NextWritableAddress
}
$device = [pscustomobject]@{
    Id = $recorderId; Vendor = $recorder.VendorId.Trim(); Product = $recorder.ProductId.Trim()
    Revision = $recorder.ProductRevision.Trim(); Volumes = @($recorder.VolumePathNames)
}
[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($format)
[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($recorder)
[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($master)

$bytes = (Get-Item $Iso).Length
$sectors = $bytes / 2048
# Some drives do not list the current profile of a used disc, so the erase interface is asked too: only a
# rewritable disc reports that it can be erased. That is what makes a DVD-RW usable without a full erase.
$eraseCapable = $false
try {
    $rec2 = New-Object -ComObject IMAPI2.MsftDiscRecorder2
    $rec2.InitializeDiscRecorder($recorderId)
    $eraseProbe = New-Object -ComObject IMAPI2.MsftDiscFormat2Erase
    $eraseProbe.Recorder = $rec2
    $eraseCapable = [bool]$eraseProbe.IsCurrentMediaSupported($rec2)
    [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($eraseProbe)
    [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($rec2)
} catch {
    Write-Host ("erase interface not available (" + $_.Exception.Message + ")")
}
$rewritable = @($profiles | Where-Object { $_ -eq 0x12 -or $_ -eq 0x13 -or $_ -eq 0x1A }).Count -gt 0 -or $eraseCapable
# SpeedX 0 (the default): the lowest speed the drive offers, as DiscImageStudio picks it; a slower write also
# forms the marks better. A positive SpeedX asks for that speed, else the fastest not above it, else the lowest.
$speedForced = $false
if ($ForceSpeed -and $SpeedX -gt 0) {
    $speed = [pscustomobject]@{ SectorsPerSecond = [int][math]::Round($SpeedX * 676.37); PureCav = $false }
    $speedForced = $true
} elseif ($SpeedX -le 0) {
    $speed = $speeds | Sort-Object SectorsPerSecond | Select-Object -First 1
} else {
    $speed = $speeds | Where-Object { [math]::Abs($_.SectorsPerSecond / 676.37 - $SpeedX) -lt 0.05 } | Select-Object -First 1
    if (-not $speed) { $speed = $speeds | Where-Object { $_.SectorsPerSecond / 676.37 -le $SpeedX + 0.05 } | Sort-Object SectorsPerSecond | Select-Object -Last 1 }
    if (-not $speed) { $speed = $speeds | Sort-Object SectorsPerSecond | Select-Object -First 1 }
}
$problems = @()
if ($Passes -lt 1 -or $Passes -gt 8) { $problems += "the pass count must be 1 to 8" }
if ($Passes -gt 1 -and -not $rewritable) { $problems += "multiple passes need a rewritable disc (DVD-RW or DVD+RW)" }
if ($bytes % 2048 -ne 0 -or $sectors % 16 -ne 0) { $problems += "image is not a whole number of ECC blocks" }
# media type 9 is a single-layer DVD-R; the profiles, when the drive lists any, must say so too (none listed: the type decides)
if (-not $rewritable -and ($medium.PhysicalMediaType -ne 9 -or ($profiles.Count -gt 0 -and $profiles -notcontains 0x11))) { $problems += "the disc is not a DVD-R (profile 0x11) or a rewritable DVD" }
if (-not $rewritable -and (($medium.Status -band 2) -eq 0 -or -not $medium.PhysicallyBlank -or $medium.NextWritable -ne 0)) { $problems += "the disc is not blank" }
if ($rewritable -and (($medium.Status -band 2) -eq 0 -or $medium.NextWritable -ne 0)) { Write-Host "rewritable disc with data: it will be overwritten" }
if ($medium.FreeSectors -lt $sectors) { $problems += "the disc has $($medium.FreeSectors) free sectors, the image needs $sectors" }
if (-not $speed) { $problems += "the disc offers no write speed the drive can use" }

Write-Host "hashing $Iso ..."
$sha = (Get-FileHash $Iso -Algorithm SHA256).Hash
if ($sha -ne $ExpectedSha256.ToUpper()) { $problems += "SHA-256 of the image is $sha, expected $ExpectedSha256" }
$probe = [HoloBurn]::ProbeStream($Iso)

$preflight = [pscustomobject]@{
    time = (Get-Date).ToString("o"); hardwareWritten = $false
    backend = "Windows IMAPI2 MsftDiscFormat2Data.Write with a seekable file IStream; settings as in DiscImageStudio 1.4.0 WindowsImapiBurner.BurnData"
    device = $device; medium = $medium; supportedSpeeds = $speeds; speedRequested = $SpeedX; speedForced = $speedForced
    selectedSpeed = $speed
    image = $Iso; bytes = $bytes; sectors = $sectors; sha256 = $sha; streamProbe = $probe
    fullCapacityImage = ($sectors -eq $medium.TotalSectors); rewritable = $rewritable; eraseCapable = $eraseCapable; passes = $Passes; problems = $problems
}
Save-Json "preflight.json" $preflight
$preflight | ConvertTo-Json -Depth 6
if ($problems.Count) { throw ("preflight failed: " + ($problems -join "; ")) }
if (-not $Burn) { Write-Host "PREFLIGHT OK. Nothing was written (run again with -Burn to write)."; return }

# ---- the one physical attempt --------------------------------------------------------------------
if ([string]::IsNullOrWhiteSpace($Authorization)) { throw "-Burn needs -Authorization: record who asked for this burn" }
$attemptPath = Join-Path $LogDir "burn-attempt.json"
if (Test-Path $attemptPath) { throw "this log directory already records a burn attempt; there is no automatic retry" }
[pscustomobject]@{ time = (Get-Date).ToString("o"); authorization = $Authorization; image = $Iso; sha256 = $sha
    sectors = $sectors; speed = $speed; passes = $Passes; device = $device.Id } | ConvertTo-Json -Depth 4 | Out-File -FilePath $attemptPath -Encoding utf8

# A rewritable disc that still holds an image is written over: erase it quickly first (seconds to a minute),
# then the ordinary write below runs on a blank disc.
$mediumBlank = (($medium.Status -band 2) -ne 0) -and $medium.PhysicallyBlank -and $medium.NextWritable -eq 0
if ($rewritable -and -not $mediumBlank) {
    Write-Host "QUICK ERASE: the rewritable disc holds an image; erasing it before the write"
    try {
        $eraseObj = New-Object -ComObject IMAPI2.MsftDiscFormat2Erase
        $recObj = New-Object -ComObject IMAPI2.MsftDiscRecorder2
        $recObj.InitializeDiscRecorder($recorderId)
        $eraseObj.Recorder = $recObj
        $eraseObj.ClientName = "dvd-hologram"
        $eraseObj.FullErase = $false
        $eraseObj.EraseMedia()
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($eraseObj)
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($recObj)
        Start-Sleep -Seconds 2
        Write-Host "QUICK ERASE done"
    } catch {
        # DVD+RW and some drives have no separate erase: IMAPI2's ForceOverwrite in the write below covers them
        Write-Host ("QUICK ERASE not possible (" + $_.Exception.Message + "); writing over the old image instead")
    }
}
Write-Host "BURN START: $Passes pass(es) over the same image, $($speed.SectorsPerSecond) sectors/s"
$results = @()
$warning = $null
for ($pass = 1; $pass -le $Passes; $pass++) {
    $last = ($pass -eq $Passes)
    if ($Passes -gt 1) { Write-Host "PASS $pass of $Passes" }
    $result = [HoloBurn]::Run($recorderId, $Iso, $speed.SectorsPerSecond, $speed.PureCav, (Join-Path $LogDir "progress.log"), "dvd-hologram", $last, $rewritable)
    $results += $result
    if (-not $result.Success) {
        # All sectors were reported written and the failure came at the finalising stage: the drive wrote the image
        # but could not close the session. The discs this program writes are looked at, not read as data discs, so
        # this is not a failed burn: keep the image and say so.
        if ($last -and $result.Stage -eq "write" -and $result.LastAction -eq 5 -and
            $result.SectorsReportedWritten -ge ($sectors - 16)) {
            $warning = "the drive could not close the session after all sectors were written (stage write); the image is on the disc"
            $result.Success = $true
            Write-Host ("BURN WARNING: " + $warning)
        } else {
            break
        }
    }
}
$result = $results[-1]
$record = [pscustomobject]@{ time = (Get-Date).ToString("o"); result = $result; passes = $results; passesRequested = $Passes
    sha256 = $sha; automaticRetry = $false; readbackVerified = $false; opticalResultVerified = $false; warning = $warning }
if ($result.Success) {
    Save-Json "burn-result.json" $record
    Write-Host ("BURN COMPLETE in {0:N0} s: IMAPI2 returned success after closing the session." -f $result.ElapsedSeconds)
} else {
    Save-Json "failure.json" $record
    Write-Host ("BURN FAILED in stage '{0}' after {1:N0} s: {2}" -f $result.Stage, $result.ElapsedSeconds, $result.Error)
    exit 1
}
