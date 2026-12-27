param(
    [ValidateSet('p9b', 'p9c', 'p9d')][string]$Stage = 'p9b',
    [string]$BuildDir = '.',
    [string]$Vivado = 'D:/Xilinx/Vivado/2023.2'
)
$ErrorActionPreference = 'Stop'
$bin = Join-Path $Vivado 'tps/mingw/9.3.0/win64.o/nt/bin'
$src = $PSScriptRoot
$app = if ($Stage -eq 'p9b') { 'main.c' } else { "$Stage/main.c" }
Push-Location -LiteralPath $BuildDir
try {
    $flags = @('-target', 'arm-none-eabi', '-mcpu=cortex-a9', '-marm', '-mfloat-abi=soft',
        '-ffreestanding', '-fno-builtin', '-fno-stack-protector', '-O2', '-Wall', '-Wextra',
        '-Werror', '-I', "$src/..", '-I', '.')
    foreach ($file in @('../p9a_tile.c', $app, 'start.S')) {
        $object = [IO.Path]::GetFileNameWithoutExtension($file) + '.o'
        & "$bin/clang.exe" @flags -c "$src/$file" -o $object
        if ($LASTEXITCODE -ne 0) { throw "ARM compile failed for $file" }
    }
    & "$bin/ld.lld.exe" -T "$src/ocm.ld" "-Map=$Stage.map" -o "$Stage.elf" start.o main.o p9a_tile.o
    if ($LASTEXITCODE -ne 0) { throw 'ARM link failed' }

} finally {
    Pop-Location
}
