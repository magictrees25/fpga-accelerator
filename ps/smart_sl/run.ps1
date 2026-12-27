param(
    [ValidateSet('normal', 'timeout', 'both')][string]$Case = 'both',
    [string]$VivadoBin = 'D:/Xilinx/Vivado/2023.2/bin'
)
$ErrorActionPreference = 'Stop'
$cases = if ($Case -eq 'both') { 'normal', 'timeout' } else { $Case.ToLowerInvariant() }
Push-Location -LiteralPath $PSScriptRoot
try {
    foreach ($test in $cases) {
        $log = 'jtag_{0}_{1:yyyyMMdd_HHmmss_fff}.log' -f $test, (Get-Date)
        & "$VivadoBin/xsdb.bat" run_jtag.tcl $test 2>&1 | Tee-Object -FilePath $log
        if ($LASTEXITCODE -ne 0 -or !(Select-String -LiteralPath $log -SimpleMatch "P9B $test PASS" -Quiet)) {
            throw "P9B $test failed. See $log"
        }
    }
} finally {
    Pop-Location
}
