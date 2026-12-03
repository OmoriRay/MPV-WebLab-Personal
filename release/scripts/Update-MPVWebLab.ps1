[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $PackageRoot = '',
    [string] $InstallRoot = '',
    [AllowEmptyString()]
    [string] $ProxyUrl = '__PRESERVE__',
    [string] $TimeshiftCacheRoot = '',
    [switch] $SkipRegistration
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'MPVWebLab.Common.ps1')

if ([string]::IsNullOrWhiteSpace($PackageRoot)) {
    $PackageRoot = Split-Path -Parent $PSScriptRoot
}
$PackageRoot = Resolve-MPVWebLabPath -Path $PackageRoot
if ([string]::IsNullOrWhiteSpace($InstallRoot)) {
    $InstallRoot = Get-MPVWebLabDefaultInstallRoot
}
$InstallRoot = Resolve-MPVWebLabPath -Path $InstallRoot
Assert-MPVWebLabSeparateDirectories -PackageRoot $PackageRoot -InstallRoot $InstallRoot
$payloadRoot = Join-Path $PackageRoot 'payload'
if (-not (Test-Path -LiteralPath (Join-Path $InstallRoot 'install-state.json') -PathType Leaf)) {
    throw "Existing installation state is missing. Run Install-MPVWebLab.ps1 first: $InstallRoot"
}
if (-not (Test-Path -LiteralPath (Join-Path $payloadRoot 'mpvnet.exe') -PathType Leaf)) {
    throw "Update package payload is missing: $payloadRoot"
}
$existingState = [System.IO.File]::ReadAllText((Join-Path $InstallRoot 'install-state.json')) | ConvertFrom-Json
if ([string]::IsNullOrWhiteSpace($TimeshiftCacheRoot) -and $existingState.timeshiftCacheRoot) {
    $TimeshiftCacheRoot = [string] $existingState.timeshiftCacheRoot
}

$runningFromInstall = @(Get-Process -Name 'mpvnet' -ErrorAction SilentlyContinue | Where-Object {
    try { $_.Path -and $_.Path.StartsWith($InstallRoot.TrimEnd('\') + '\', [System.StringComparison]::OrdinalIgnoreCase) } catch { $false }
})
if ($runningFromInstall.Count -gt 0) {
    throw 'MPV.NET is still running from this installation. Close it before updating.'
}

$version = (Get-Content -LiteralPath (Join-Path $PackageRoot 'VERSION') -Raw).Trim()
$backupRoot = "$InstallRoot.update-backup-$([Guid]::NewGuid().ToString('N'))"
$preservedPaths = @(
    'install-state.json',
    'maintenance\VERSION',
    'url-scheme-handler-lab\config.json',
    'credentials',
    'portable_config\watch_later',
    'portable_config\persistent_config.json',
    'portable_config\script-opts\firequalizer15.conf',
    'portable_config\script-opts\bilibili_danmaku_state.json',
    'portable_config\script-opts\weblab-download-folder.conf'
)

function Copy-PreservedData([string] $SourceRoot, [string] $DestinationRoot) {
    foreach ($relative in $preservedPaths) {
        $source = Join-Path $SourceRoot $relative
        $destination = Join-Path $DestinationRoot $relative
        if (Test-Path -LiteralPath $source -PathType Container) {
            Invoke-MPVWebLabRobocopy -Source $source -Destination $destination
        } elseif (Test-Path -LiteralPath $source -PathType Leaf) {
            New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
            Copy-Item -LiteralPath $source -Destination $destination -Force
        }
    }
}

function Save-RetiredPayloadFiles($CurrentFiles, [string] $RetiredRoot) {
    if (-not $existingState.PSObject.Properties['managedFiles']) { return }

    $currentPaths = @{}
    foreach ($entry in $CurrentFiles) {
        $currentPaths[$entry.path] = $true
    }
    foreach ($entry in $existingState.managedFiles) {
        $relative = [string] $entry.path
        if ($currentPaths.ContainsKey($relative) -or $preservedPaths -contains $relative.Replace('/', '\')) {
            continue
        }
        try {
            $target = Resolve-MPVWebLabPayloadFile -InstallRoot $InstallRoot -RelativePath $relative
        } catch {
            Write-Warning "Retaining a retired path that could not be verified: $relative"
            continue
        }
        if (-not (Test-Path -LiteralPath $target -PathType Leaf) -or
            (Get-MPVWebLabFileHash -Path $target) -ne $entry.sha256) {
            continue
        }
        $destination = Assert-MPVWebLabSafeChildPath -Parent $RetiredRoot -Child (Join-Path $RetiredRoot $relative)
        New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
        Move-Item -LiteralPath $target -Destination $destination
    }
}

if ($PSCmdlet.ShouldProcess($InstallRoot, "update MPV WebLab to $version")) {
    $manifest = & (Join-Path $PSScriptRoot 'Verify-Release.ps1') -PackageRoot $PackageRoot -PassThru
    $TimeshiftCacheRoot = Resolve-MPVWebLabTimeshiftCacheRoot -InstallRoot $InstallRoot -TimeshiftCacheRoot $TimeshiftCacheRoot
    $backupRoot = Assert-MPVWebLabSafeChildPath -Parent (Split-Path -Parent $InstallRoot) -Child $backupRoot
    $retiredRoot = Join-Path $backupRoot 'retired-payload'
    New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
    $replacementStarted = $false
    $updateSucceeded = $false
    try {
        Copy-PreservedData -SourceRoot $InstallRoot -DestinationRoot $backupRoot

        $replacementStarted = $true
        $managedFiles = @(Install-MPVWebLabPayload -PayloadRoot $payloadRoot -InstallRoot $InstallRoot `
            -TimeshiftCacheRoot $TimeshiftCacheRoot -Manifest $manifest)
        Copy-PreservedData -SourceRoot $backupRoot -DestinationRoot $InstallRoot

        Set-MPVWebLabRuntimeConfiguration `
            -InstallRoot $InstallRoot `
            -Version $version `
            -ProxyUrl $ProxyUrl `
            -TimeshiftCacheRoot $TimeshiftCacheRoot `
            -RuntimeMarkerFiles $manifest.runtimeMarkerFiles -ManagedFiles $managedFiles
        if (-not $SkipRegistration) {
            Register-MPVWebLab -InstallRoot $InstallRoot
        }

        $maintenanceRoot = Join-Path $InstallRoot 'maintenance'
        Invoke-MPVWebLabRobocopy -Source $PSScriptRoot -Destination (Join-Path $maintenanceRoot 'installer')
        Invoke-MPVWebLabRobocopy -Source (Join-Path $PackageRoot 'docs') -Destination (Join-Path $maintenanceRoot 'docs')
        Invoke-MPVWebLabRobocopy -Source (Join-Path $PackageRoot 'LICENSES') -Destination (Join-Path $maintenanceRoot 'LICENSES')
        Copy-Item -LiteralPath (Join-Path $PackageRoot 'VERSION') -Destination (Join-Path $maintenanceRoot 'VERSION') -Force

        Test-MPVWebLabInstall -InstallRoot $InstallRoot -SkipRegistry:$SkipRegistration | Out-Null
        Save-RetiredPayloadFiles -CurrentFiles $managedFiles -RetiredRoot $retiredRoot
        $updateSucceeded = $true
    } catch {
        if ($replacementStarted) {
            try {
                Copy-PreservedData -SourceRoot $backupRoot -DestinationRoot $InstallRoot
                if (Test-Path -LiteralPath $retiredRoot -PathType Container) {
                    Invoke-MPVWebLabRobocopy -Source $retiredRoot -Destination $InstallRoot
                }
            } catch {
                Write-Warning 'Automatic user-data restoration failed. Use the retained backup before retrying.'
            }
        }
        Write-Warning "Update failed; installation may be incomplete. Recovery data retained at: $backupRoot"
        throw
    } finally {
        if ($updateSucceeded -and (Test-Path -LiteralPath $backupRoot)) {
            Remove-MPVWebLabSafeDirectory -Parent (Split-Path -Parent $InstallRoot) -Child $backupRoot
        }
    }
    Write-Host "MPV WebLab was updated to $version at: $InstallRoot" -ForegroundColor Green
}
