# Install the exact Go toolchain from a checksummed distribution, and print
# the path of its go command. tools/install-go.sh does this on other hosts.
param([Parameter(Mandatory)][string]$Version)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

# Get-FileHash is missing from a Windows PowerShell that PowerShell 7 started
# through another program, whose module path it inherits.
function Get-Digest([string]$Path) {
    $file = [IO.File]::OpenRead($Path)
    $algorithm = [Security.Cryptography.SHA256]::Create()
    try {
        [BitConverter]::ToString($algorithm.ComputeHash($file)).Replace('-', '').ToLowerInvariant()
    } finally {
        $file.Dispose()
        $algorithm.Dispose()
    }
}

$checksums = @{ 'go1.27.5/AMD64' = 'd32fac0b088b92c35df5c230fd5e8a71f3b68c5196c5c53dd349cbcb989e1847' }
$checksum = $checksums["$Version/$env:PROCESSOR_ARCHITECTURE"]
if (-not $checksum) {
    throw "collider: no Go distribution pinned for $Version on this host"
}

$parent = Join-Path $env:LOCALAPPDATA 'bitmeadow\collider\toolchains'
$install = Join-Path $parent "$Version-windows-amd64"
$go = Join-Path $install 'bin\go.exe'
if (-not (Test-Path -LiteralPath $go)) {
    $staging = Join-Path $parent ('.go.' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force $staging | Out-Null
    try {
        $archive = Join-Path $staging 'go.zip'
        (New-Object Net.WebClient).DownloadFile("https://go.dev/dl/$Version.windows-amd64.zip", $archive)
        $held = Get-Digest $archive
        if ($held -ne $checksum) {
            throw "collider: the Go distribution's SHA-256 is $held, and $checksum is pinned"
        }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory($archive, $staging)
        try {
            [IO.Directory]::Move((Join-Path $staging 'go'), $install)
        } catch {
            # Another install finished first.
            if (-not (Test-Path -LiteralPath $go)) { throw }
        }
    } finally {
        Remove-Item -Recurse -Force -LiteralPath $staging
    }
}
$go
