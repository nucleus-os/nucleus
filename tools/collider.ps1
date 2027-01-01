# The Collider launcher on Windows, as tools/collider is elsewhere: it builds
# Collider from this checkout through Go's build cache and runs it. --go-tool
# runs the pinned Go toolchain in the module instead. It runs in the Windows
# PowerShell every Windows has.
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

$root = Split-Path $PSScriptRoot
$module = Join-Path $root 'collider'
$declared = Select-String -LiteralPath (Join-Path $module 'go.mod') -Pattern '^toolchain (go\d+\.\d+\.\d+)$'
if (-not $declared) {
    throw "collider: expected an exact Go toolchain in $module\go.mod"
}
$toolchain = $declared.Matches[0].Groups[1].Value

$env:GOTOOLCHAIN = $toolchain
$env:GOWORK = 'off'
$go = Get-Command go -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if ($go) { $go = $go.Path } else { $go = & (Join-Path $PSScriptRoot 'install-go.ps1') $toolchain }

# Before 7.3, PowerShell leaves a quote inside a program's argument bare.
$arguments = @($args)
if ($PSVersionTable.PSVersion -lt [Version]'7.3') {
    $arguments = @($arguments | ForEach-Object { $_ -replace '(\\*)"', '$1$1\"' })
}

if ($arguments.Count -gt 0 -and $arguments[0] -eq '--go-tool') {
    $arguments = @($arguments | Select-Object -Skip 1)
    & $go -C $module @arguments
    exit $LASTEXITCODE
}

# Windows does not replace a program while it runs, so each build runs from a
# copy named by its content, and Go writes a file nothing starts. One launcher
# of the checkout builds at a time.
$binaries = Join-Path $root '.bitmeadow\bin'
New-Item -ItemType Directory -Force $binaries | Out-Null
$link = Join-Path $binaries 'collider.link.exe'
$building = New-Object Threading.Mutex($false, ('bitmeadow-collider-' + $root.ToLowerInvariant().Replace('\', '/')))
try { [void]$building.WaitOne() } catch [Threading.AbandonedMutexException] { }
$cgo, $processors = $env:CGO_ENABLED, $env:GOMAXPROCS
try {
    $env:CGO_ENABLED = '0'
    if (-not $processors) { $env:GOMAXPROCS = '8' }
    & $go -C $module build -mod=readonly -buildvcs=false -p 8 -o $link ./cmd/collider
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
    $program = Join-Path $binaries ('collider-' + (Get-Digest $link).Substring(0, 16) + '.exe')
    if (-not (Test-Path -LiteralPath $program)) {
        Copy-Item -LiteralPath $link "$program.next"
        Move-Item -LiteralPath "$program.next" $program
    }
    # A copy that still runs refuses, and a later launch removes it.
    Get-ChildItem $binaries -Filter 'collider-*.exe' |
        Where-Object { $_.FullName -ne $program -and $_.LastWriteTime -lt (Get-Date).AddDays(-1) } |
        Remove-Item -Force -ErrorAction SilentlyContinue
} finally {
    $env:CGO_ENABLED, $env:GOMAXPROCS = $cgo, $processors
    $building.ReleaseMutex()
}

$env:BITMEADOW_WORKSPACE_ROOT = $root
& $program @arguments
exit $LASTEXITCODE
