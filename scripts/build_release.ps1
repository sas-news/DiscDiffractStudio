# Build the Japanese release of Disc Diffraction Studio, the same steps as README.md's "Build from source":
#   the packaged Python engine (PyInstaller, --no-models: the window downloads the models when first needed),
#   the self-contained win-x64 window (desktop/build.ps1 publish), the three user guides (--write-help),
#   the licenses folder, the one-file portable program (desktop/build.ps1 portable) and the zipped folder.
#
#   powershell -ExecutionPolicy Bypass -File scripts/build_release.ps1 [-Version v1.0.1-ja.1] [-Out out]
#
# Needs Windows x64, Python 3.13 with requirements.txt built (PyInstaller, numpy, scipy, pillow, imageio-ffmpeg,
# onnxruntime) and the .NET 10 SDK. The release is written to <Out>:
#   DiscDiffractStudio-<Version>-portable.exe      one program, unpacked into %TEMP% on the first start
#   DiscDiffractStudio-<Version>-win-x64.zip       the same folder as is, with the engine next to the program
param([string]$Version = "v1.0.1-ja.1", [string]$Out = "out")
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
Set-Location $root
$python = if ($env:PYTHON) { $env:PYTHON } else { 'python' }
$ps = if (Get-Command pwsh -ErrorAction SilentlyContinue) { (Get-Command pwsh).Source } else { (Get-Command powershell).Source }
$dotnet = if ($env:HOLO_DOTNET) { $env:HOLO_DOTNET } else { 'dotnet' }
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
$env:PYTHONUTF8 = '1'                       # the engine prints the texts it answers with (Chinese by default)
$env:PYTHONIOENCODING = 'utf-8'             # even when stdout is a pipe with a cp1252 locale
$env:DOTNET_NOLOGO = '1'
$env:HOLO_DOTNET = $dotnet

Write-Host "== 0/6 Japanese guide from README.ja.md =="
if (Test-Path README.ja.md) {
    & $python scripts/make_guide.py --lang ja
    if ($LASTEXITCODE) { throw "make_guide.py failed ($LASTEXITCODE)" }
} else {
    Write-Host "no README.ja.md: data/guide_ja.html is used as it is"
}

Write-Host "== 1/6 engine: PyInstaller, one folder, no models =="
& $python scripts/build_engine.py --check --no-models
if ($LASTEXITCODE) { throw "build_engine.py failed ($LASTEXITCODE)" }

Write-Host "== 2/6 window: self-contained win-x64 folder =="
& $ps -NoProfile -ExecutionPolicy Bypass -File desktop/build.ps1 publish
if ($LASTEXITCODE) { throw "publish failed ($LASTEXITCODE)" }

$dist = Join-Path $root 'dist/DiscDiffractStudio'
if (-not (Test-Path (Join-Path $dist 'DiscDiffractStudio.exe'))) { throw "no window in $dist" }
if (-not (Test-Path (Join-Path $dist 'engine/DiscDiffractStudioEngine.exe'))) { throw "no engine in $dist" }

Write-Host "== 3/6 guides: --write-help (使用说明.html, UserGuide.html, ユーザーガイド.html) =="
# the window is a GUI program (WinExe): PowerShell does not wait for it, so start it and wait
$window = Join-Path $dist 'DiscDiffractStudio.exe'
$proc = Start-Process -FilePath $window -ArgumentList ('--write-help "' + $dist + '"') -Wait -PassThru
if ($proc.ExitCode) { throw "write-help failed ($($proc.ExitCode))" }
Get-ChildItem $dist -Filter *.html | ForEach-Object { Write-Host ("  {0} {1} bytes" -f $_.Name, $_.Length) }

Write-Host "== 4/6 licenses and the notices next to the program =="
& $python scripts/collect_licenses.py $dist
if ($LASTEXITCODE) { throw "collect_licenses.py failed ($LASTEXITCODE)" }
# the portable program bundles these from its folder (DiscDiffractStudio.csproj, PortableFrom): publish does not copy them
foreach ($f in @('LICENSE', 'THIRD-PARTY-NOTICES.md')) {
    if (-not (Test-Path $f)) { throw "no $f in the repository root" }
    Copy-Item $f (Join-Path $dist $f) -Force
}
foreach ($f in @('使用说明.html', 'UserGuide.html', 'ユーザーガイド.html')) {
    if (-not (Test-Path (Join-Path $dist $f))) { throw "no $f in $dist (--write-help failed?)" }
}

Write-Host "== 5/6 portable one-file program =="
& $ps -NoProfile -ExecutionPolicy Bypass -File desktop/build.ps1 portable
if ($LASTEXITCODE) { throw "portable failed ($LASTEXITCODE)" }

$portable = Join-Path $root 'dist/DiscDiffractStudio-portable/DiscDiffractStudio.exe'
if (-not (Test-Path $portable)) { throw "no portable program" }

Write-Host "== 6/6 zip and copy to $Out =="
$outDir = Join-Path $root $Out
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$name = "DiscDiffractStudio-$Version-win-x64"
$stage = Join-Path $outDir $name
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
Copy-Item $dist $stage -Recurse -Force
$zip = Join-Path $outDir "$name.zip"
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path $stage -DestinationPath $zip -CompressionLevel Optimal
Copy-Item $portable (Join-Path $outDir "DiscDiffractStudio-$Version-portable.exe") -Force   # as upstream names it
Get-ChildItem $outDir | Format-Table Name, @{N = 'MB'; E = { [math]::Round($_.Length / 1MB, 1) } }
Write-Host "done: $outDir"
