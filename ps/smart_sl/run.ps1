param([string]$VivadoBin = 'D:/Xilinx/Vivado/2023.2/bin')
$ErrorActionPreference = 'Stop'
Push-Location -LiteralPath $PSScriptRoot
try {
    $log = 'jtag_{0:yyyyMMdd_HHmmss}.log' -f (Get-Date)
    & "$VivadoBin/xsdb.bat" run_jtag.tcl 2>&1 | Tee-Object -FilePath $log
    if ($LASTEXITCODE -ne 0 -or !(Select-String -LiteralPath $log -SimpleMatch 'P9A HARDWARE PASS' -Quiet)) {
        throw "Board test failed. See $log"
    }
} finally {
    Pop-Location
}
