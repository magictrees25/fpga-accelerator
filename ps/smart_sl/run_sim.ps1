param(
    [Parameter(Mandatory)][string]$BuildDir,
    [Parameter(Mandatory)][string]$RunDir,
    [string]$VivadoBin = 'D:/Xilinx/Vivado/2023.2/bin'
)
$ErrorActionPreference = 'Stop'
$src = $PSScriptRoot
$repo = (Resolve-Path "$src/../..").Path.Replace('\','/')
$run = New-Item -ItemType Directory -Path $RunDir
foreach ($name in @('fixture.h', 'p9a_activation.mem', 'p9a_weights.mem', 'p9a_skip.mem')) {
    Copy-Item -LiteralPath (Join-Path $BuildDir $name) -Destination $run.FullName
}
Copy-Item -LiteralPath "$src/../p9a_tile.c", "$src/../p9a_tile.h", "$src/main.c" -Destination $run.FullName
# Use the same RTL as the Vivado block design.
$files = @('pkg_accelerator', 'sync_fmap_bram', 'sync_weight_bram', 'conv_activation_bram_shared_p5',
    'conv_weight_bram_reader_p5_shared', 'mac_unit', 'systolic_array_p2', 'k_tile_controller_p2',
    'output_bram', 'requant_branch_p8b', 'fpga_system_top_p8c_layer4_0_block_tile', 'p9a_tile_regs')
$project = foreach ($name in $files) { "sv work `"$repo/rtl/$name.sv`"" }
$project += "sv work `"$repo/ps/smart_sl/p9a_fixture_loader.sv`""
$project += "sv work `"$repo/ps/smart_sl/p9a_axi_tile.sv`""
$project += "verilog work `"$repo/ps/smart_sl/p9a_axi_bridge.v`""
$project += "sv work `"$repo/ps/smart_sl/tb_smart_sl.sv`""
$project += 'nosort'

Push-Location -LiteralPath $run.FullName
try {
    Set-Content -LiteralPath sources.prj -Encoding ascii -Value $project
    & "$VivadoBin/xsc.bat" '--gcc_compile_options=-Wall' '--gcc_compile_options=-Wextra' '--gcc_compile_options=-DP9A_SIM' p9a_tile.c main.c
    if ($LASTEXITCODE -ne 0) { throw 'xsc failed' }
    & "$VivadoBin/xvlog.bat" -relax -prj sources.prj -log compile.log
    if ($LASTEXITCODE -ne 0) { throw 'xvlog failed' }
    & "$VivadoBin/xelab.bat" -relax work.tb_smart_sl -s p9a_board -sv_lib dpi -dpiheader p9a_dpi.h -log elaborate.log
    if ($LASTEXITCODE -ne 0) { throw 'xelab failed' }
    & "$VivadoBin/xsim.bat" p9a_board -runall -log simulate.log
    if ($LASTEXITCODE -ne 0 -or !(Select-String -LiteralPath simulate.log -SimpleMatch 'P9A AXI PASS' -Quiet)) {
        throw 'P9A AXI simulation failed'
    }
} finally {
    Pop-Location
}
