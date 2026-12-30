[CmdletBinding(DefaultParameterSetName = 'Release')]
param(
    [Parameter(ParameterSetName = 'Release')]
    [ValidatePattern('^(latest|v[0-9]+(\.[0-9]+){2}(-[a-zA-Z0-9.-]+)?)$')]
    [string]$Version = 'latest',
    [string]$Prefix = $(if ($env:STRAT_HOME) { $env:STRAT_HOME } else { Join-Path $HOME '.strat' }),
    [Parameter(Mandatory, ParameterSetName = 'Archive')]
    [string]$Archive,
    [Parameter(Mandatory, ParameterSetName = 'Archive')]
    [ValidatePattern('^[0-9a-fA-F]{64}$')]
    [string]$Sha256
)

$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT' -or -not [Environment]::Is64BitOperatingSystem) {
    throw 'Strat requires 64-bit Windows.'
}
$target = switch ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()) {
    'X64' { 'windows-x86_64' }
    'Arm64' { 'windows-arm64' }
    default { throw 'Strat requires x86-64 or ARM64 Windows.' }
}
$Prefix = [IO.Path]::GetFullPath($Prefix)
$stage = Join-Path $Prefix ('.install.' + [Guid]::NewGuid().ToString('N'))
$bin = Join-Path $Prefix 'bin'
$share = Join-Path $Prefix 'share'
$library = Join-Path $share 'strat'
$compiler = Join-Path $bin 'strat.exe'
New-Item -ItemType Directory -Force -Path $stage, $bin, $share | Out-Null
try {
    if ($PSCmdlet.ParameterSetName -eq 'Release') {
        if ($Version -eq 'latest') {
            $Version = (Invoke-RestMethod 'https://api.github.com/repos/skylerberg/strat/releases/latest').tag_name
        }
        $name = "strat-$Version-$target.tar.gz"
        $url = "https://github.com/skylerberg/strat/releases/download/$Version"
        $checksums = (Invoke-WebRequest -UseBasicParsing "$url/SHA256SUMS").Content
        if ($checksums -is [byte[]]) { $checksums = [Text.Encoding]::UTF8.GetString($checksums) }
        if ($checksums -notmatch ("(?m)^([0-9a-f]{64}) +"+[regex]::Escape($name)+"\r?$")) {
            throw "No $target archive is available for $Version."
        }
        $Sha256 = $Matches[1]
        $Archive = Join-Path $stage $name
        Invoke-WebRequest -UseBasicParsing "$url/$name" -OutFile $Archive
    }
    if ((Get-FileHash -LiteralPath $Archive -Algorithm SHA256).Hash -ne $Sha256) {
        throw 'The Strat archive failed SHA-256 verification.'
    }
    & "$env:SystemRoot/System32/tar.exe" -xzf $Archive --strip-components=1 -C $stage
    if ($LASTEXITCODE -ne 0) { throw 'Could not extract Strat.' }
    foreach ($file in 'bin/strat.exe', 'share/strat/standard/core.strat', 'share/strat/standard.db', "share/strat/standard.$target.native") {
        if (-not (Test-Path -LiteralPath (Join-Path $stage $file) -PathType Leaf)) { throw "Missing $file" }
    }
    $backup = Join-Path $stage 'previous'
    if (Test-Path -LiteralPath $library) { Move-Item -LiteralPath $library -Destination $backup }
    try {
        Move-Item -LiteralPath (Join-Path $stage 'share/strat') -Destination $library
        $new = Join-Path $stage 'bin/strat.exe'
        if (Test-Path -LiteralPath $compiler) {
            [IO.File]::Replace($new, $compiler, (Join-Path $stage 'previous.exe'))
        } else {
            [IO.File]::Move($new, $compiler)
        }
    } catch {
        if (Test-Path -LiteralPath $library) { Remove-Item -LiteralPath $library -Recurse -Force }
        if (Test-Path -LiteralPath $backup) { Move-Item -LiteralPath $backup -Destination $library }
        throw
    }
    Write-Output "Installed $compiler"
    if ($env:Path.Split(';') -notcontains $bin) { Write-Output "Add $bin to PATH." }
    if (-not $env:STRAT_Z3 -and -not (Get-Command z3.exe -ErrorAction SilentlyContinue)) {
        Write-Output 'For proofs, install Z3 5.3.3 on PATH or set STRAT_Z3 to z3.exe.'
    }
} finally {
    if ((Test-Path -LiteralPath (Join-Path $stage 'previous')) -and -not (Test-Path -LiteralPath $library)) {
        Write-Warning "The previous library is in $stage."
    } else {
        Remove-Item -LiteralPath $stage -Recurse -Force
    }
}
