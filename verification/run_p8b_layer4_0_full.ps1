param([string]$VivadoBin = 'D:/Xilinx/Vivado/2023.2/bin')

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$simTop = 'tb_fpga_system_top_p8b_layer4_0_full'
$snapshot = 'p8b_layer4_full'
$xvlog = (Get-Item -LiteralPath (Join-Path $VivadoBin 'xvlog.bat')).FullName
$xelab = (Get-Item -LiteralPath (Join-Path $VivadoBin 'xelab.bat')).FullName
$xsim = (Get-Item -LiteralPath (Join-Path $VivadoBin 'xsim.bat')).FullName

$sourceFiles = @(
    'rtl/pkg_accelerator.sv'
    'rtl/conv_activation_bram_shared_p5.sv'
    'rtl/conv_weight_bram_reader_p5_shared.sv'
    'rtl/fpga_system_top_p7g_layer4_0_tile.sv'
    'rtl/k_tile_controller_p2.sv'
    'rtl/mac_unit.sv'
    'rtl/output_bram.sv'
    'rtl/requant_branch_p7b.sv'
    'rtl/requant_branch_p8b.sv'
    'rtl/sync_fmap_bram.sv'
    'rtl/sync_weight_bram.sv'
    'rtl/systolic_array_p2.sv'
    'tb/tb_fpga_system_top_p7g_layer4_0_block.sv'
    "tb/$simTop.sv"
)
$projectLines = foreach ($sourceFile in $sourceFiles) {
    $sourcePath = (Get-Item -LiteralPath (Join-Path $repoRoot $sourceFile)).FullName
    'sv xil_defaultlib "{0}"' -f ($sourcePath.Replace('\', '/'))
}
$fixtureRoot = Join-Path $repoRoot 'reference/p7g_layer4_0'
$fixtureFiles = @(
    'input.mem', 'weight0.mem', 'weight1.mem', 'weight2.mem', 'biases.mem',
    'multipliers.mem', 'prefix.mem', 'acc.mem', 'output.mem', 'tail.mem'
)
foreach ($fixture in $fixtureFiles) {
    if (-not (Test-Path -LiteralPath (Join-Path $fixtureRoot $fixture) -PathType Leaf)) {
        throw "Missing simulation fixture $fixture under $fixtureRoot"
    }
}

$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$runDir = Join-Path $repoRoot "reports/P8B_layer4_full_${stamp}_$PID"
$runFixtureDir = Join-Path $runDir 'reference/p7g_layer4_0'
New-Item -ItemType Directory -Path $runFixtureDir | Out-Null
foreach ($fixture in $fixtureFiles) {
    Copy-Item -LiteralPath (Join-Path $fixtureRoot $fixture) -Destination $runFixtureDir
}
[System.IO.File]::WriteAllLines((Join-Path $runDir 'sources.prj'), [string[]]($projectLines + 'nosort'))
Write-Host "P8-B full-block reports: $runDir"

Push-Location -LiteralPath $runDir
try {
    & $xvlog -relax -prj sources.prj -log xvlog.log
    if ($LASTEXITCODE -ne 0) { throw "xvlog failed. See $runDir/xvlog.log" }

    & $xelab -relax "xil_defaultlib.$simTop" -s $snapshot -log elaborate.log
    if ($LASTEXITCODE -ne 0) { throw "xelab failed. See $runDir/elaborate.log" }

    & $xsim $snapshot -runall -log simulate.log
    if ($LASTEXITCODE -ne 0) { throw "xsim failed. See $runDir/simulate.log" }

    $pipelineMessage = 'INFO: P8-B layer4.0 full block uses the 5-stage requant pipeline'
    $passMessage = 'PASS: P7-G layer4.0 full block, 768 Tiles, 25088/25088 final INT8 outputs correct'
    if (-not (Select-String -LiteralPath 'simulate.log' -SimpleMatch -Quiet -Pattern $pipelineMessage) -or
        -not (Select-String -LiteralPath 'simulate.log' -SimpleMatch -Quiet -Pattern $passMessage)) {
        throw "P8-B full-block PASS was not recorded. See $runDir/simulate.log"
    }
    Write-Host "Confirmed P8-B full-block PASS in $runDir/simulate.log"
}
finally {
    Pop-Location
}
