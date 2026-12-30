param([Parameter(Mandatory)][string]$Archive)

$ErrorActionPreference = 'Stop'
$prefix = Join-Path $env:RUNNER_TEMP 'Strat tools'
$checksum = (Get-FileHash -LiteralPath $Archive -Algorithm SHA256).Hash
& "$PSScriptRoot/../../install.ps1" -Prefix $prefix -Archive $Archive -Sha256 $checksum
$compiler = Join-Path $prefix 'bin/strat.exe'
$env:STRAT_CC = 'nonexistent'
$env:STRAT_SOLVER = 'z3'
& $compiler check -C smoketest
if ($LASTEXITCODE) { throw 'Could not prove the smoketest.' }
& $compiler build -C smoketest
if ($LASTEXITCODE) { throw 'Could not compile the smoketest.' }
& .\smoketest\smoketest.exe
if ($LASTEXITCODE) { throw 'Could not run the smoketest.' }
& $compiler install -C smoketest --root $prefix
if ($LASTEXITCODE) { throw 'Could not install the smoketest.' }
& "$prefix/bin/smoketest.exe"
if ($LASTEXITCODE) { throw 'Could not run the installed smoketest.' }
& $compiler test -C smoketest
if ($LASTEXITCODE) { throw 'The smoketest failed.' }
& $compiler run -C smoketest
if ($LASTEXITCODE) { throw 'Could not execute strat run.' }
