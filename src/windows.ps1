# Demon Tempo for Windows: makes copies of your tracks at the tempo you want. https://github.com/florianfreyd/demon-tempo
# This one file is the installer, the launcher and the repair kit: running it again always fixes the install.
# It writes to two places only: the "Demon Tempo" folder and %LOCALAPPDATA%\DemonTempo.
# To remove it, delete both.
param([string]$Folder = "")

$ErrorActionPreference = "Continue"
$ProgressPreference = "SilentlyContinue"
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
# Started from PowerShell 7, this older PowerShell would inherit module paths it cannot use.
$env:PSModulePath = (Join-Path $PSHOME "Modules") + ";" + (Join-Path $env:ProgramFiles "WindowsPowerShell\Modules")
$App = Join-Path $env:LOCALAPPDATA "DemonTempo"
$Rt = Join-Path $App "runtime"
$Py = Join-Path $Rt "venv\Scripts\python.exe"
$Log = Join-Path $App "log.txt"

function Stop-Here($Text) {
  Write-Host "`n$Text`n"
  if (-not [Console]::IsInputRedirected) { Read-Host "Press Enter to close" | Out-Null }
  exit 1
}
function Write-Log($Lines) { $Lines | Out-String | Add-Content -LiteralPath $Log -Encoding UTF8 }

function Test-Folder($Path) {
  try {
    foreach ($Name in "Drop tracks here", "Finished") { [IO.Directory]::CreateDirectory((Join-Path $Path $Name)) | Out-Null }
    $Probe = Join-Path $Path "Finished\.ok"
    [IO.File]::WriteAllText($Probe, "")
    [IO.File]::Delete($Probe)
    return $true
  } catch { return $false }
}

function Test-Install {
  if (-not (Test-Path -LiteralPath $Py)) { return $false }
  Write-Log (& $Py -I -c "import numpy, mutagen, pedalboard.io" 2>&1)
  return $LASTEXITCODE -eq 0
}

function Install-Runtime {
  $env:UV_CACHE_DIR = Join-Path $Rt "cache"
  $env:UV_PYTHON_INSTALL_DIR = Join-Path $Rt "python"
  $env:UV_UNMANAGED_INSTALL = Join-Path $Rt "bin"
  $env:UV_NO_CONFIG = "1"
  $Uv = Join-Path $Rt "bin\uv.exe"
  try {
    [IO.Directory]::CreateDirectory($Rt) | Out-Null
    Invoke-WebRequest -UseBasicParsing "https://astral.sh/uv/@UV@/install.ps1" -OutFile (Join-Path $Rt "uv.ps1") -ErrorAction Stop
  } catch { Write-Log $_; return }
  Write-Log (& (Join-Path $PSHOME "powershell.exe") -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Rt "uv.ps1") 2>&1)
  if (-not (Test-Path -LiteralPath $Uv)) { return }
  # The Intel build on every PC: Windows on Arm runs it too, and the audio library has no Arm build.
  Write-Log (& $Uv venv --clear --managed-python --python cpython-3.12-windows-x86_64 (Join-Path $Rt "venv") 2>&1)
  if ($LASTEXITCODE -ne 0) { return }
  # msvc-runtime: the audio library needs a Microsoft file that a fresh Windows does not have.
  Write-Log (& $Uv pip install --python $Py --only-binary ":all:" @PACKAGES@ msvc-runtime==14.51.36231 2>&1)
  Remove-Item -LiteralPath (Join-Path $Rt "cache") -Recurse -Force -ErrorAction SilentlyContinue
}

function Get-Ready {
  if (Test-Install) { return $true }
  Write-Host "`nWaking the demon. This takes a minute or two, the first time only..."
  foreach ($Try in 1..3) {
    if (Test-Path -LiteralPath $Rt) { Remove-Item -LiteralPath $Rt -Recurse -Force -ErrorAction SilentlyContinue }
    Install-Runtime
    if (Test-Install) { Write-Host "Ready."; return $true }
    try {
      Invoke-WebRequest -UseBasicParsing "https://pypi.org/simple/pip/" -TimeoutSec 15 -ErrorAction Stop | Out-Null
      Write-Host "That did not work, trying again ($Try of 3)..."
      Start-Sleep 2
    } catch {
      Write-Host "I cannot reach the internet. Check your Wi-Fi."
      if (-not [Console]::IsInputRedirected) { Read-Host "Then press Enter to try again" | Out-Null }
    }
  }
  return $false
}

function Write-Program {
  $Utf8 = New-Object Text.UTF8Encoding $false
  [IO.File]::WriteAllText((Join-Path $App "bpm.py"), $BpmPy, $Utf8)
  [IO.File]::WriteAllText((Join-Path $App "screen.py"), $ScreenPy, $Utf8)
  [IO.File]::WriteAllText((Join-Path $App "demon.py"), $DemonPy, $Utf8)
}

$BpmPy = @'
@BPM@
'@
$ScreenPy = @'
@SCREEN@
'@
$DemonPy = @'
@DEMON@
'@

if (-not [Environment]::Is64BitOperatingSystem -or [Environment]::OSVersion.Version.Major -lt 10) { Stop-Here "Sorry, this needs 64-bit Windows 10 or 11." }
try { [IO.Directory]::CreateDirectory($App) | Out-Null; [IO.File]::WriteAllText($Log, "") } catch { Stop-Here "I could not create my folder. Restart your PC and try again." }

# The folder: where Start.bat sits, else the Desktop, else the user folder.
$Base = ""
if ($Folder) { $Base = [IO.Path]::GetFullPath($Folder); if (-not (Test-Folder $Base)) { $Base = "" } }
if (-not $Base) {
  $Base = Join-Path ([Environment]::GetFolderPath("Desktop")) "Demon Tempo"
  if (-not (Test-Folder $Base)) {
    $Base = Join-Path $env:USERPROFILE "Demon Tempo"
    if (-not (Test-Folder $Base)) { Stop-Here "I could not create the `"Demon Tempo`" folder." }
  }
}

$Kept = Join-Path $App "demon.ps1"
if ($PSCommandPath -ne $Kept) { Copy-Item -LiteralPath $PSCommandPath -Destination $Kept -Force }
$Bat = "@echo off`r`ntitle Demon Tempo`r`n`"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe`" -NoProfile -ExecutionPolicy Bypass -File `"%LOCALAPPDATA%\DemonTempo\demon.ps1`" -Folder `"%~dp0.`"`r`n"
[IO.File]::WriteAllText((Join-Path $Base "Start.bat"), $Bat, [Text.Encoding]::ASCII)

$env:DEMON_BASE = $Base
$env:DEMON_APP = $App
$env:PYTHONDONTWRITEBYTECODE = "1"
$env:PYTHONUTF8 = "1"
Remove-Item Env:PYTHONPATH, Env:PYTHONHOME, Env:VIRTUAL_ENV -ErrorAction SilentlyContinue
foreach ($Round in 1..5) {
  if (-not (Get-Ready)) { Stop-Here "The setup did not work. Please send this file to the person who gave you this: $Log" }
  Write-Program
  $env:DEMON_ROUND = "$Round"
  & $Py (Join-Path $App "demon.py")
  if ($LASTEXITCODE -eq 0) { exit 0 }
  Write-Host "`nSomething went wrong. Repairing and starting again..."
}
Stop-Here "It keeps stopping. Please send this file to the person who gave you this: $Log"
