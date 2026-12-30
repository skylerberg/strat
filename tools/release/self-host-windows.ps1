param([Parameter(Mandatory)][string]$Compiler)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$version = '20261215'
if ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -eq 'Arm64') {
    $cpu = 'aarch64'
    $digest = '229e7ee3a76c1a8a1814691508bbd1671976262f7b63b9c260aeac3bad047bc6'
} else {
    $cpu = 'x86_64'
    $digest = '3a8a99a53ba23f48e8f9c41214e3170a97aeb1b0b7d9dd2eb4e2c514669a2797'
}
$name = "llvm-mingw-$version-ucrt-$cpu"
$Compiler = (Get-Item -LiteralPath $Compiler).FullName
$id = [Guid]::NewGuid().ToString('N')
$work = Join-Path ([IO.Path]::GetTempPath()) "strat-$id"
$rebuilt = Join-Path (Split-Path -Parent $Compiler) "strat-$id.exe"
$archive = Join-Path $work "$name.zip"
$previousCC = $env:STRAT_CC
$previousCFlags = $env:STRAT_CFLAGS
$previousDatabase = $env:STRAT_DATABASE
New-Item -ItemType Directory -Path $work | Out-Null
try {
    Invoke-WebRequest -Uri "https://github.com/mstorsjo/llvm-mingw/releases/download/$version/$name.zip" -OutFile $archive
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $digest) {
        throw 'LLVM-MinGW failed SHA-256 verification.'
    }
    & "$env:SystemRoot/System32/tar.exe" -xf $archive -C $work
    if ($LASTEXITCODE) { throw 'Could not extract LLVM-MinGW.' }
    $env:STRAT_CC = Join-Path $work "$name/bin/$cpu-w64-mingw32-clang.exe"
    $env:STRAT_CFLAGS = $null
    $env:STRAT_DATABASE = Join-Path $work 'database'
    & $Compiler build --release --skip-proofs -C "$PSScriptRoot/../../strat/driver" -o $rebuilt
    if ($LASTEXITCODE) { throw 'The installed compiler could not build the Windows compiler.' }
    $source = Join-Path $work 'arguments.strat'
    Copy-Item -LiteralPath "$PSScriptRoot/../../integration-tests/codegen/wasi/arguments.strat" -Destination $source
    $program = Join-Path $work 'arguments.exe'
    $env:STRAT_CC = 'nonexistent'
    & $rebuilt build --release --skip-proofs $source -o $program
    if ($LASTEXITCODE) { throw 'The rebuilt compiler could not build the sample.' }
    $output = & $program 'two words'
    if ($LASTEXITCODE -or $output.Count -ne 2 -or $output[1] -cne 'two words') {
        throw "Unexpected sample output from the rebuilt compiler: $output"
    }
} finally {
    $env:STRAT_CC = $previousCC
    $env:STRAT_CFLAGS = $previousCFlags
    $env:STRAT_DATABASE = $previousDatabase
    if (Test-Path -LiteralPath $rebuilt) { Remove-Item -LiteralPath $rebuilt }
    Remove-Item -LiteralPath $work -Recurse -Force
}
