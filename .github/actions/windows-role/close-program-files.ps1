# Keeps a container from reading Program Files, which Windows opens to every
# one, so a recipe that reads a tool there without declaring it fails. Only for
# a machine that is thrown away: installed applications rely on that access.
# Run it before the first contained command, because Collider writes no access
# of its own where every container already has it.
$ErrorActionPreference = 'Stop'

$roots = $env:ProgramFiles, ${env:ProgramFiles(x86)}
$roots | ForEach-Object -Parallel {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    # The installer service owns both. An owner may write the access list,
    # and Windows then writes it again for every file that inherits from it.
    takeown /f $_ /a | Out-Null
    if ($LASTEXITCODE) { throw "take $_ over: exit status $LASTEXITCODE" }
    # S-1-15-2-1 is every container, and S-1-15-2-2 every restricted one.
    icacls $_ /remove:g '*S-1-15-2-1' '*S-1-15-2-2' /q | Select-Object -Last 1
    if ($LASTEXITCODE) { throw "close $_`: exit status $LASTEXITCODE" }
    "closed $_ in $([int]$clock.Elapsed.TotalSeconds)s"
}
