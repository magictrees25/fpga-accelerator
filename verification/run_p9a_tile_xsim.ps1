param(
    [string]$VivadoBin = 'D:/Xilinx/Vivado/2023.2/bin',
    [string]$OutputRoot = [System.IO.Path]::GetTempPath(),
    [switch]$EightTiles
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$xsc = (Get-Item -LiteralPath (Join-Path $VivadoBin 'xsc.bat')).FullName
$xvlog = (Get-Item -LiteralPath (Join-Path $VivadoBin 'xvlog.bat')).FullName
$xelab = (Get-Item -LiteralPath (Join-Path $VivadoBin 'xelab.bat')).FullName
$xsim = (Get-Item -LiteralPath (Join-Path $VivadoBin 'xsim.bat')).FullName
$top = 'tb_p9a_tile_scheduler'
$snapshot = 'p9a_tile_scheduler'
$sources = @(
    'rtl/pkg_accelerator.sv'
    'rtl/sync_fmap_bram.sv'
    'rtl/sync_weight_bram.sv'
    'rtl/conv_activation_bram_shared_p5.sv'
    'rtl/conv_weight_bram_reader_p5_shared.sv'
    'rtl/mac_unit.sv'
    'rtl/systolic_array_p2.sv'
    'rtl/k_tile_controller_p2.sv'
    'rtl/output_bram.sv'
    'rtl/requant_branch_p8b.sv'
    'rtl/fpga_system_top_p8c_layer4_0_block_tile.sv'
    'rtl/p9a_tile_regs.sv'
    "tb/$top.sv"
)
$project = foreach ($source in $sources) {
    $file = (Get-Item -LiteralPath (Join-Path $repo $source)).FullName
    'sv work "{0}"' -f $file.Replace('\', '/')
}
$fixtures = Join-Path $repo 'reference/p7g_layer4_0'
$fixtureFiles = @('weight2.mem', 'biases.mem', 'multipliers.mem', 'output.mem')
$stage = 'P9A'
$simArgs = @()
$stallArg = 'P9A_STALL_LOAD'
$normalPass = 'PASS: P9A C scheduler started 1 Tile; 128/128 INT8 outputs match'
$timeoutPass = 'PASS: P9A C scheduler timed out after 32 status polls; 0 result reads'
if ($EightTiles) {
    $stage = 'P9B'
    $fixtureFiles += 'tail.mem'
    $simArgs = @('-testplusarg', 'P9B_8_TILES')
    $stallArg = 'P9B_STALL_SECOND'
    $normalPass = 'PASS: P9B starts=8 dones=8 reads=1024 valid_INT8=784 tail_INT8=240'
    $timeoutPass = 'PASS: P9B Tile 2 timed out after 32 status polls; 128 result reads from Tile 1 only'
}
$scheduler = Join-Path $repo 'ps/p9a_tile.c'
$bridge = Join-Path $repo 'verification/p9a_xsim_bridge.c'
$stamp = Get-Date -Format 'yyyyMMdd_HHmmss_fff'
$run = New-Item -ItemType Directory -Path (Join-Path $OutputRoot ("{0}_tile_{1}_{2}" -f $stage.ToLowerInvariant(), $stamp, $PID))
Write-Host "$stage run directory: $($run.FullName)"
Push-Location -LiteralPath $run.FullName
try {
    $localFixtures = New-Item -ItemType Directory -Path 'reference/p7g_layer4_0'
    foreach ($file in $fixtureFiles) {
        Copy-Item -LiteralPath (Join-Path $fixtures $file) -Destination $localFixtures.FullName
    }
    [System.IO.File]::WriteAllLines((Join-Path $run.FullName 'sources.prj'), [string[]]($project + 'nosort'))
    & $xsc '--gcc_compile_options=-Wall' '--gcc_compile_options=-Wextra' $scheduler $bridge
    if ($LASTEXITCODE -ne 0) { throw 'xsc failed to compile the C scheduler and DPI bridge' }

    & $xvlog -relax -prj sources.prj -log compile.log
    if ($LASTEXITCODE -ne 0) { throw 'xvlog failed. See compile.log' }

    & $xelab -relax "work.$top" -s $snapshot -sv_lib dpi -dpiheader p9a_dpi.h -log elaborate.log
    if ($LASTEXITCODE -ne 0) { throw 'xelab failed. See elaborate.log' }

    & $xsim $snapshot -runall @simArgs -log simulate.log
    if ($LASTEXITCODE -ne 0 -or
        -not (Select-String -LiteralPath 'simulate.log' -SimpleMatch -Quiet -Pattern $normalPass)) {
        throw "$stage output comparison failed. See simulate.log"
    }

    & $xsim $snapshot -runall @simArgs -testplusarg $stallArg -log timeout.log
    if ($LASTEXITCODE -ne 0 -or
        -not (Select-String -LiteralPath 'timeout.log' -SimpleMatch -Quiet -Pattern $timeoutPass)) {
        throw "$stage timeout verification failed. See timeout.log"
    }
} finally {
    Pop-Location
}
