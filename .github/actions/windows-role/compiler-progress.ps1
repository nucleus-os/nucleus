# Observe only Swift drivers and their children. Never print arguments,
# environment variables, file contents or process dumps.
$ErrorActionPreference = 'Stop'
$directory = Join-Path $PWD '.nucleus/runs'
New-Item -ItemType Directory -Force -Path $directory | Out-Null
$file = Join-Path $directory 'compiler-progress.jsonl'
$filter = "Name='swiftc.exe' OR Name='swift-driver.exe' OR Name='swift-frontend.exe' OR Name='swift.exe'"
while (!(Test-Path '.nucleus/compiler-finished')) {
    $now = [DateTime]::UtcNow.ToString('o')
    $processes = foreach ($item in Get-CimInstance Win32_Process -Filter $filter) {
        $process = Get-Process -Id $item.ProcessId -ErrorAction SilentlyContinue
        if (!$process) { continue }
        $states = foreach ($thread in $process.Threads) {
            try {
                if ($thread.ThreadState -eq 'Wait') { $thread.WaitReason.ToString() }
                else { $thread.ThreadState.ToString() }
            } catch { 'exited' }
        }
        $phase = switch -Regex ($item.CommandLine) {
            '-verify-emitted-module-interface' { 'verify'; break }
            '-emit-module(\s|$)' { 'module'; break }
            '-frontend' { 'frontend'; break }
            default { 'driver' }
        }
        [ordered]@{
            name = $item.Name
            id = $item.ProcessId
            parent = $item.ParentProcessId
            phase = $phase
            cpu = ([double]$item.UserModeTime + [double]$item.KernelModeTime) / 1e7
            read = $item.ReadTransferCount
            written = $item.WriteTransferCount
            rss = $item.WorkingSetSize
            threads = @($states)
        }
    }
    $outputs = foreach ($variant in 'sdk', 'release') {
        $root = ".nucleus/work/framework.NucleusUI.$variant.windows-x86_64"
        foreach ($part in 'objects', 'module', 'interface') {
            $path = Join-Path $root $part
            if (Test-Path $path) {
                foreach ($output in Get-ChildItem -Path $path -File -ErrorAction SilentlyContinue) {
                    [ordered]@{ variant = $variant; kind = $part; bytes = $output.Length }
                }
            }
        }
    }
    $row = [ordered]@{ at = $now; processes = @($processes); outputs = @($outputs) }
    ($row | ConvertTo-Json -Compress -Depth 5) | Add-Content -Path $file
    for ($i = 0; $i -lt 10 -and !(Test-Path '.nucleus/compiler-finished'); $i++) {
        Start-Sleep -Seconds 1
    }
}
