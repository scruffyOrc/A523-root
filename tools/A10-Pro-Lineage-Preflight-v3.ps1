# A10-Pro-Lineage-Preflight-v3.ps1
# Windows PowerShell 5.1 / PowerShell 7. Reads partitions; writes only private temporary files on /data.
[CmdletBinding()]
param([switch]$Backup, [string]$OutputRoot = $PSScriptRoot)
$ErrorActionPreference = 'Stop'
$adb = Join-Path $PSScriptRoot 'adb.exe'
if (-not (Test-Path -LiteralPath $adb -PathType Leaf)) { $adb = Join-Path (Get-Location).Path 'adb.exe' }
if (-not (Test-Path -LiteralPath $adb -PathType Leaf)) { $adb = (Get-Command adb.exe -ErrorAction Stop).Source }
$adb = (Resolve-Path -LiteralPath $adb).Path
$folder = Join-Path $OutputRoot ('A10-Pro-Lineage-{0}' -f (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
New-Item -ItemType Directory -Path $folder | Out-Null
$report = Join-Path $folder 'preflight.txt'
function Log([string]$Message) {
    $Message | Add-Content -LiteralPath $report -Encoding UTF8
    Write-Host $Message
}
function Android([string]$Command, [switch]$Root) {
    if ($Root) { $remote = "su -c '$Command'" } else { $remote = $Command }
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $lines = @(& $adb shell $remote 2>&1 | ForEach-Object { $_.ToString() })
        $rc = $LASTEXITCODE
    } finally { $ErrorActionPreference = $old }
    [pscustomobject]@{ Text = ($lines -join [Environment]::NewLine).Trim(); ExitCode = $rc }
}
function Check([string]$Title, [string]$Command, [switch]$Root) {
    Log ''
    Log "=== $Title ==="
    $r = Android $Command -Root:$Root
    Log $r.Text
    if ($r.ExitCode -ne 0) { Log "ADB exit code: $($r.ExitCode)" }
    return $r
}
function Assert-IdleSnapshot($BootCtl, $Snapshot) {
    # Some vendor builds omit bootctl. Only accept that specific failure
    # together with a successful, explicit snapshotctl idle report.
    if ($BootCtl.ExitCode -eq 0) {
        if ($BootCtl.Text.Trim() -ne 'none') { throw 'Bootctl reports a non-idle merge state.' }
    } elseif ($BootCtl.ExitCode -ne 127 -or $BootCtl.Text -notmatch 'bootctl:.*(not found|inaccessible)') {
        throw 'Bootctl failed unexpectedly; snapshot state is unclear.'
    }
    if ($Snapshot.ExitCode -ne 0 -or
        $Snapshot.Text -notmatch '(?im)^Update state:\s*none\s*$' -or
        $Snapshot.Text -notmatch '(?im)^Using snapuserd:\s*0\s*$' -or
        $Snapshot.Text -notmatch '(?im)^Using userspace snapshots:\s*0\s*$') {
        throw 'Snapshotctl does not explicitly report idle, non-userspace snapshot state. Stop.'
    }
}
function Read-Partition([string]$Name) {
    if ($Name -notmatch '^[a-z0-9_]+$') { throw "Unexpected partition name: $Name" }
    $device = "/dev/block/by-name/$Name"
    $size = Android "blockdev --getsize64 $device" -Root
    if ($size.ExitCode -ne 0 -or $size.Text -notmatch '^\d+$') { throw "Cannot determine size for $Name" }
    $expectedSize = [long]$size.Text
    if ($expectedSize -le 0) { throw "Invalid size for $Name" }
    $before = Android "sha256sum $device" -Root
    if ($before.ExitCode -ne 0 -or $before.Text -notmatch '^([0-9a-fA-F]{64})\s') { throw "Cannot hash $Name" }
    $expectedHash = $Matches[1].ToLowerInvariant()
    $dest = Join-Path $folder ($Name + '_current.img')
    $partial = $dest + '.partial'
    Log "Reading $Name ($expectedSize bytes)..."
    # Stage a private file on /data first. No raw image ever traverses su stdout.
    $remoteDir = '/data/local/tmp/a10-backup-' + [Guid]::NewGuid().ToString('N')
    $remote = "$remoteDir/$Name.img"
    $space = Android 'df -k /data/local/tmp'
    if ($space.ExitCode -ne 0) { throw 'Cannot check free space on tablet.' }
    $spaceLines = @($space.Text -split '\r?\n')
    $dataLine = $spaceLines[-1].Trim()
    if ($dataLine -notmatch '^\S+\s+\d+\s+\d+\s+(\d+)\s+\d+%\s+\S+') {
        throw "Cannot parse tablet free space: $dataLine"
    }
    $availableBytes = [long]$Matches[1] * 1024
    if ($availableBytes -lt ($expectedSize + 512MB)) {
        throw "Insufficient temporary space on tablet for $Name."
    }
    $mk = Android "mkdir -m 700 $remoteDir"
    if ($mk.ExitCode -ne 0) { throw "Failed to create private staging directory: $($mk.Text)" }
    try {
        Log "Staging $Name on tablet..."
        $stage = Android "umask 077; cat $device > $remote && chown 2000:2000 $remote && chmod 600 $remote" -Root
        if ($stage.ExitCode -ne 0) { throw "Staging failed: $($stage.Text)" }
        $stagesize = Android "stat -c %s $remote"
        if ($stagesize.ExitCode -ne 0 -or $stagesize.Text -notmatch '^\d+$' -or [long]$stagesize.Text -ne $expectedSize) {
            throw "Staged image size mismatch: $($stagesize.Text)"
        }
        $stagehash = Android "sha256sum $remote"
        if ($stagehash.ExitCode -ne 0 -or $stagehash.Text -notmatch '^([0-9a-fA-F]{64})\s') {
            throw "Unable to verify staged file: $($stagehash.Text)"
        }
        if ($Matches[1].ToLowerInvariant() -ne $expectedHash) { throw 'Staged image hash mismatch.' }
        Log "Pulling verified $Name via ADB file transfer..."
        $oldPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $pullOutput = @(& $adb pull $remote $partial 2>&1 | ForEach-Object { $_.ToString() })
            $pullCode = $LASTEXITCODE
        } finally { $ErrorActionPreference = $oldPreference }
        Log ($pullOutput -join [Environment]::NewLine)
        if ($pullCode -ne 0 -or -not (Test-Path -LiteralPath $partial -PathType Leaf)) {
            throw "ADB pull failed for $Name"
        }
    } finally {
        # Remove only the unique temporary file/directory created by this run.
        $cleanup = Android "rm -f $remote; rmdir $remoteDir"
        if ($cleanup.ExitCode -ne 0) {
            Log "WARNING: temporary staging directory may remain: $remoteDir"
        }
    }
    if ((Get-Item -LiteralPath $partial).Length -ne $expectedSize) {
        throw "Size mismatch for $Name. Partial file retained; do not use."
    }
    $local = (Get-FileHash -LiteralPath $partial -Algorithm SHA256).Hash.ToLowerInvariant()
    $after = Android "sha256sum $device" -Root
    if ($after.ExitCode -ne 0 -or $after.Text -notmatch '^([0-9a-fA-F]{64})\s') { throw "Cannot re-hash $Name" }
    $afterHash = $Matches[1].ToLowerInvariant()
    if ($local -ne $expectedHash -or $local -ne $afterHash) {
        throw "Hash mismatch or partition changed during read: $Name. Partial file retained; stop."
    }
    Move-Item -LiteralPath $partial -Destination $dest
    "$local  $([IO.Path]::GetFileName($dest))" | Add-Content -LiteralPath (Join-Path $folder 'SHA256SUMS.txt') -Encoding ASCII
    Log "VERIFIED $Name SHA256 $local"
}
Log 'A10 Pro / LineageOS preflight (partition reads only; backup stages temporary data files)'
Log ('Collected: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz'))
try {
    $state = @(& $adb get-state)
    if ($LASTEXITCODE -ne 0 -or ($state -join '').Trim() -ne 'device') { throw 'Connect exactly one authorized tablet.' }
    $model = Check 'Model' 'getprop ro.product.model'
    $build = Check 'Firmware' 'getprop ro.build.display.id'
    $null = Check 'Build fingerprint' 'getprop ro.build.fingerprint'
    if ($model.Text -ne 'A10' -or $build.Text -ne '863C_V2.82_A10PRO_20260325') {
        throw 'Unexpected model or firmware. Stop.'
    }
    $root = Check 'Root identity (approve Magisk prompt if needed)' 'id' -Root
    if ($root.ExitCode -ne 0 -or $root.Text -notmatch 'uid=0\(root\)') { throw 'Magisk root unavailable.' }
    $slot = Check 'Current slot' 'getprop ro.boot.slot_suffix'
    if ($slot.Text -notmatch '^_[ab]$') { throw 'Unknown boot slot.' }
    foreach ($prop in @('ro.product.cpu.abilist','ro.board.platform','ro.hardware','ro.treble.enabled',
        'ro.vndk.version','ro.vendor.build.version.release','ro.boot.dynamic_partitions',
        'ro.virtual_ab.enabled','ro.boot.flash.locked','ro.boot.verifiedbootstate',
        'ro.boot.vbmeta.device_state','ro.boot.veritymode','ro.gsid.image_running')) {
        $null = Check $prop "getprop $prop"
    }
    $gsi = Check 'DSU state' 'gsi_tool status' -Root
    $merge = Check 'Snapshot merge status' 'bootctl get-snapshot-merge-status' -Root
    $snapshot = Check 'Snapshot metadata' 'snapshotctl dump' -Root
    $null = Check 'Physical partitions' 'ls -l /dev/block/by-name' -Root
    $null = Check 'Dynamic super layout (all slots)' 'lpdump --all /dev/block/by-name/super' -Root
    $null = Check 'Dynamic super layout (metadata slot 0)' 'lpdump --slot=0 /dev/block/by-name/super' -Root
    $null = Check 'Dynamic super layout (metadata slot 1)' 'lpdump --slot=1 /dev/block/by-name/super' -Root
    $null = Check 'Device-mapper names' 'dmctl list devices' -Root
    $null = Check 'System mapper (slot-specific)' ("dmctl table system" + $slot.Text) -Root
    $null = Check 'System verity mapper (if present)' ("dmctl table system" + $slot.Text + "-verity") -Root
    $null = Check 'System mapper (unsuffixed, if present)' 'dmctl table system' -Root
    $null = Check 'System verity mapper (unsuffixed)' 'dmctl table system-verity' -Root
    $null = Check 'Mounted filesystems' 'cat /proc/mounts' -Root
    $null = Check 'Vendor/ODM fstab files (not first-stage ramdisk)' 'cat /vendor/etc/fstab.* /odm/etc/fstab.*' -Root
    $null = Check 'Disabled packages' 'pm list packages -d'
    $null = Check 'TECHO5 Panel package' 'pm path app.techo5.panel'
    if (-not $Backup) {
        Log 'Preflight complete; no images copied. Review report before running with -Backup.'
        return
    }
    # Conservative gate: unknown status means stop, not force-cancel.
    if ($gsi.ExitCode -ne 0 -or $gsi.Text.Trim() -notin @('normal', 'not installed')) {
        throw 'DSU installed or unclear. Discard DSU in Android, reboot and recheck before backup.'
    }
    Assert-IdleSnapshot $merge $snapshot
    Log 'DSU and snapshot preflight checks passed.'
    $running = Android 'getprop ro.gsid.image_running'
    if ($running.ExitCode -ne 0 -or $running.Text -notin @('', '0', 'false')) { throw 'A GSI may be running.' }
    $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot((Resolve-Path -LiteralPath $folder).Path))
    if ($drive.AvailableFreeSpace -lt 5GB) { throw 'At least 5 GiB free required.' }
    Log 'Starting verified partition reads via temporary files. Keep tablet and cable connected.'
    foreach ($partition in @('vendor_boot_a','vendor_boot_b','boot_a','boot_b','init_boot_a','init_boot_b',
        'dtbo_a','dtbo_b','vbmeta_a','vbmeta_b','vbmeta_system_a','vbmeta_system_b',
        'vbmeta_vendor_a','vbmeta_vendor_b','bootloader_a','bootloader_b','env_a','env_b','super')) {
        Read-Partition $partition
    }
    $finalMerge = Check 'Final snapshot merge status' 'bootctl get-snapshot-merge-status' -Root
    $finalSnapshot = Check 'Final snapshot metadata' 'snapshotctl dump' -Root
    Assert-IdleSnapshot $finalMerge $finalSnapshot
    $finalGsi = Check 'Final DSU state' 'gsi_tool status' -Root
    if ($finalGsi.ExitCode -ne 0 -or $finalGsi.Text.Trim() -notin @('normal', 'not installed')) {
        throw 'DSU state changed during backup. Review before using images.'
    }
    Log 'BACKUP COMPLETE: selected partitions verified by size and device/PC SHA256.'
    Log 'Keep the images private. This is current rooted firmware, NOT full eMMC or userdata.'
} catch {
    Log ('STOPPED: ' + $_.Exception.Message)
    throw
} finally {
    Write-Host "Preflight report: $report"
}

