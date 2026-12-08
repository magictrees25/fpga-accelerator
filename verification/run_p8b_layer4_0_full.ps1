param(
    [string]$VivadoBin = 'D:/Xilinx/Vivado/2023.2/bin',
    [switch]$Compare
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$simTop = 'tb_fpga_system_top_p8b_layer4_0_full'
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
if ($Compare) {
    $sourceFiles[-1] = 'tb/tb_fpga_system_top_p8_layer4_0_perf.sv'
}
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
$runPrefix = if ($Compare) { 'P8AB' } else { 'P8B' }
$runDir = Join-Path $repoRoot "reports/${runPrefix}_layer4_full_${stamp}_$PID"
$runFixtureDir = Join-Path $runDir 'reference/p7g_layer4_0'
New-Item -ItemType Directory -Path $runFixtureDir | Out-Null
foreach ($fixture in $fixtureFiles) {
    Copy-Item -LiteralPath (Join-Path $fixtureRoot $fixture) -Destination $runFixtureDir
}
[System.IO.File]::WriteAllLines((Join-Path $runDir 'sources.prj'), [string[]]($projectLines + 'nosort'))
Write-Host "$runPrefix full-block reports: $runDir"

function Invoke-FullBlockSimulation {
    param([string]$Top, [string]$Snapshot, [string]$Suffix, [string]$Marker)

    $elabLog = "elaborate$Suffix.log"
    $simLog = "simulate$Suffix.log"
    & $xelab -relax "xil_defaultlib.$Top" -s $Snapshot -log $elabLog
    if ($LASTEXITCODE -ne 0) { throw "xelab failed. See $runDir/$elabLog" }

    & $xsim $Snapshot -runall -log $simLog
    if ($LASTEXITCODE -ne 0) { throw "xsim failed. See $runDir/$simLog" }

    $passMessage = 'PASS: P7-G layer4.0 full block, 768 Tiles, 25088/25088 final INT8 outputs correct'
    if (-not (Select-String -LiteralPath $simLog -SimpleMatch -Quiet -Pattern $Marker) -or
        -not (Select-String -LiteralPath $simLog -SimpleMatch -Quiet -Pattern $passMessage)) {
        throw "Full-block PASS or expected variant was not recorded. See $runDir/$simLog"
    }
}

function Get-RecordedTiles {
    param([string]$CsvPath)

    $tiles = @(Import-Csv -LiteralPath $CsvPath)
    if ($tiles.Count -ne 768) { throw "Expected 768 Tiles in $CsvPath, got $($tiles.Count)" }

    $previousReadback = -1
    for ($index = 0; $index -lt $tiles.Count; $index++) {
        $tile = $tiles[$index]
        $start = [long]$tile.start_cycle
        $done = [long]$tile.done_cycle
        $readback = [long]$tile.last_readback_cycle
        if ([int]$tile.tile -ne $index -or [int]$tile.mode -ne [Math]::Floor($index / 256) -or
            ($index -eq 0 -and $start -ne 0) -or $start -le $previousReadback -or
            $done -le $start -or $readback -le $done -or [long]$tile.tile_cycles -ne ($done - $start)) {
            throw "Invalid cycle record for Tile $index in $CsvPath"
        }
        $previousReadback = $readback
    }
    return $tiles
}

function Compare-FullBlockCycles {
    $baselineTiles = @(Get-RecordedTiles -CsvPath 'tiles_a.csv')
    $pipelineTiles = @(Get-RecordedTiles -CsvPath 'tiles_b.csv')
    $expectedTileDelta = 16 * 3
    $tileComparison = for ($index = 0; $index -lt $baselineTiles.Count; $index++) {
        $baseline = $baselineTiles[$index]
        $pipeline = $pipelineTiles[$index]
        if ($baseline.mode -ne $pipeline.mode -or $baseline.origin_y -ne $pipeline.origin_y -or
            $baseline.origin_x -ne $pipeline.origin_x -or $baseline.channel_base -ne $pipeline.channel_base) {
            throw "P8-A and P8-B used different coordinates for Tile $index"
        }
        $delta = [long]$pipeline.tile_cycles - [long]$baseline.tile_cycles
        if ($delta -ne $expectedTileDelta) {
            throw "Tile $index changed by $delta cycles, expected $expectedTileDelta"
        }
        [PSCustomObject]@{
            tile = $index
            mode = $baseline.mode
            origin_y = $baseline.origin_y
            origin_x = $baseline.origin_x
            channel_base = $baseline.channel_base
            p8_a_cycles = [long]$baseline.tile_cycles
            p8_b_cycles = [long]$pipeline.tile_cycles
            delta_cycles = $delta
        }
    }

    $baselineBlock = [long]$baselineTiles[-1].last_readback_cycle
    $pipelineBlock = [long]$pipelineTiles[-1].last_readback_cycle
    $expectedBlockDelta = $baselineTiles.Count * $expectedTileDelta
    if (($pipelineBlock - $baselineBlock) -ne $expectedBlockDelta) {
        throw "Full-block elapsed cycles changed by $($pipelineBlock-$baselineBlock), expected $expectedBlockDelta"
    }

    $modeNames = @('projection', 'conv1', 'conv2')
    $summary = for ($mode = 0; $mode -lt $modeNames.Count; $mode++) {
        $modeTiles = $tileComparison | Where-Object { [int]$_.mode -eq $mode }
        [PSCustomObject]@{
            metric = "$($modeNames[$mode])_tile_cycles_sum"
            p8_a_cycles = [long]($modeTiles | Measure-Object -Property p8_a_cycles -Sum).Sum
            p8_b_cycles = [long]($modeTiles | Measure-Object -Property p8_b_cycles -Sum).Sum
            delta_cycles = [long]($modeTiles | Measure-Object -Property delta_cycles -Sum).Sum
        }
    }
    $summary += [PSCustomObject]@{
        metric = 'all_tile_cycles_sum'
        p8_a_cycles = [long]($tileComparison | Measure-Object -Property p8_a_cycles -Sum).Sum
        p8_b_cycles = [long]($tileComparison | Measure-Object -Property p8_b_cycles -Sum).Sum
        delta_cycles = $expectedBlockDelta
    }
    $summary += [PSCustomObject]@{
        metric = 'block_elapsed_cycles'
        p8_a_cycles = $baselineBlock
        p8_b_cycles = $pipelineBlock
        delta_cycles = $pipelineBlock - $baselineBlock
    }

    $tileComparison | Export-Csv -LiteralPath 'tile_cycle_comparison.csv' -Encoding UTF8 -NoTypeInformation
    $summary | Export-Csv -LiteralPath 'cycle_summary.csv' -Encoding UTF8 -NoTypeInformation
    $summary | Format-Table -AutoSize | Out-Host
    Write-Host "PASS: P8-A and P8-B 25088/25088 outputs each, 768/768 Tiles +48 cycles, block +36864 cycles"
    Write-Host "P8-A/B comparison saved in $runDir/cycle_summary.csv"
}

Push-Location -LiteralPath $runDir
try {
    & $xvlog -relax -prj sources.prj -log xvlog.log
    if ($LASTEXITCODE -ne 0) { throw "xvlog failed. See $runDir/xvlog.log" }

    if ($Compare) {
        Invoke-FullBlockSimulation -Top 'tb_fpga_system_top_p8_layer4_0_perf_a' -Snapshot 'p8_layer4_perf_a' -Suffix '_a' `
            -Marker 'P8-A PERF captured 768 Tiles'
        Invoke-FullBlockSimulation -Top 'tb_fpga_system_top_p8_layer4_0_perf_b' -Snapshot 'p8_layer4_perf_b' -Suffix '_b' `
            -Marker 'P8-B PERF captured 768 Tiles'
        Compare-FullBlockCycles
    } else {
        Invoke-FullBlockSimulation -Top $simTop -Snapshot 'p8b_layer4_full' -Suffix '' `
            -Marker 'INFO: P8-B layer4.0 full block uses the 5-stage requant pipeline'
        Write-Host "Confirmed P8-B full-block PASS in $runDir/simulate.log"
    }
}
finally {
    Pop-Location
}
