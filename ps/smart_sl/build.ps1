param(
    [ValidateSet('p9b', 'p9c', 'p9d')][string]$Stage = 'p9b',
    [string]$OutputDir,
    [string]$Vivado = 'D:/Xilinx/Vivado/2023.2',
    [string]$Python = 'python'
)
$ErrorActionPreference = 'Stop'
$Stage = $Stage.ToLowerInvariant()
if (!$OutputDir) { $OutputDir = "D:/resnetcnn/output/$($Stage.ToUpperInvariant())_SmartSL" }
$app = if ($Stage -eq 'p9b') { $PSScriptRoot } else { "$PSScriptRoot/$Stage" }
$repo = (Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path.Replace('\', '/')
$vivadoBatch = (Get-Item -LiteralPath "$Vivado/bin/vivado.bat").FullName
$build = New-Item -ItemType Directory -Path $OutputDir
Push-Location -LiteralPath $build.FullName
try {
    & $Python "$app/prepare.py" $build.FullName
    if ($LASTEXITCODE -ne 0) { throw 'Fixture preparation failed' }
    & "$PSScriptRoot/build_arm.ps1" -BuildDir $build.FullName -Vivado $Vivado -Stage $Stage
    # Vivado's Windows launcher can write diagnostics to stderr even on success.
    $ErrorActionPreference = 'Continue'
    & $vivadoBatch -mode batch -notrace -source "$PSScriptRoot/build.tcl" -tclargs $repo $Stage
    $status = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    if ($status -ne 0 -or !(Test-Path -LiteralPath "$Stage.bit") -or !(Test-Path -LiteralPath 'ps7_init.tcl')) {
        throw 'Vivado build failed'
    }
    Copy-Item -LiteralPath "$app/run.ps1", "$app/run_jtag.tcl" -Destination $build.FullName
    Write-Host "$($Stage.ToUpperInvariant()) files: $($build.FullName)"
} finally {
    Pop-Location
}
