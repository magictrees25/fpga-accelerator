param(
    [string]$OutputDir = 'D:/resnetcnn/output/P9B_SmartSL',
    [string]$Vivado = 'D:/Xilinx/Vivado/2023.2',
    [string]$Python = 'python'
)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path.Replace('\', '/')
$vivadoBatch = (Get-Item -LiteralPath "$Vivado/bin/vivado.bat").FullName
$build = New-Item -ItemType Directory -Path $OutputDir
Push-Location -LiteralPath $build.FullName
try {
    & $Python "$PSScriptRoot/prepare.py" $build.FullName
    if ($LASTEXITCODE -ne 0) { throw 'Fixture preparation failed' }
    & "$PSScriptRoot/build_arm.ps1" -BuildDir $build.FullName -Vivado $Vivado
    & $vivadoBatch -mode batch -notrace -source "$PSScriptRoot/build.tcl" -tclargs $repo
    if ($LASTEXITCODE -ne 0) { throw 'Vivado build failed' }
    Copy-Item -LiteralPath "$PSScriptRoot/run.ps1", "$PSScriptRoot/run_jtag.tcl" -Destination $build.FullName
    Write-Host "P9B files: $($build.FullName)"
} finally {
    Pop-Location
}
