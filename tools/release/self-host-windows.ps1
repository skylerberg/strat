param([Parameter(Mandatory)][string]$Compiler)

$ErrorActionPreference = 'Stop'
$Compiler = (Get-Item -LiteralPath $Compiler).FullName
$id = [Guid]::NewGuid().ToString('N')
$work = Join-Path ([IO.Path]::GetTempPath()) "strat-$id"
$rebuilt = Join-Path (Split-Path -Parent $Compiler) "strat-$id.exe"
$previousCC = $env:STRAT_CC
$previousCFlags = $env:STRAT_CFLAGS
$previousDatabase = $env:STRAT_DATABASE
New-Item -ItemType Directory -Path $work | Out-Null
try {
    $env:STRAT_CC = 'nonexistent'
    $env:STRAT_CFLAGS = $null
    $env:STRAT_DATABASE = Join-Path $work 'database'
    & $Compiler build --release --skip-proofs -C "$PSScriptRoot/../../strat/driver" -o $rebuilt
    if ($LASTEXITCODE) { throw 'The installed compiler could not build the Windows compiler.' }
    $source = Join-Path $work 'arguments.strat'
    Copy-Item -LiteralPath "$PSScriptRoot/../../integration-tests/codegen/wasi/arguments.strat" -Destination $source
    $program = Join-Path $work 'arguments.exe'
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
