[CmdletBinding()]
param(
    [string] $Version = '',
    [string] $SourceRoot = 'D:\Apps\MPV-WebLab',
    [string] $OutputRoot = '',
    [switch] $SkipArchive,
    [switch] $KeepStaging
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$commonPath = Join-Path $PSScriptRoot 'MPVWebLab.Common.ps1'
. $commonPath

$repositoryRoot = Resolve-MPVWebLabPath -Path '..\..' -BasePath $PSScriptRoot
if ($Version -eq '') {
    $Version = [IO.File]::ReadAllText((Join-Path $repositoryRoot 'VERSION')).Trim()
}
if ($Version -notmatch '^\d+\.\d+\.\d+([-.][0-9A-Za-z.-]+)?$') {
    throw "Invalid WebLab package version: $Version"
}

$userscriptSource = Join-Path $repositoryRoot 'weblab-launcher.user.js'
if (-not (Test-Path -LiteralPath $userscriptSource -PathType Leaf)) {
    $userscriptSource = Join-Path $repositoryRoot 'userscript\external-player-weblab-safe.user.js'
}
$userscriptText = [IO.File]::ReadAllText($userscriptSource)
$userscriptVersions = [regex]::Matches($userscriptText, '(?m)^//[ \t]+@version\b[^\r\n]*')
if ($userscriptVersions.Count -ne 1 -or
    $userscriptVersions[0].Value -notmatch '^//[ \t]+@version[ \t]+(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)[ \t]*$') {
    throw "Expected one valid version in the WebLab userscript: $userscriptSource"
}
$userscriptVersion = $Matches[1]

if ([string]::IsNullOrWhiteSpace($OutputRoot)) {
    $OutputRoot = Resolve-MPVWebLabPath -Path '..\..\..\release-output' -BasePath $PSScriptRoot
} else {
    $OutputRoot = Resolve-MPVWebLabPath -Path $OutputRoot
}
$SourceRoot = Resolve-MPVWebLabPath -Path $SourceRoot
if (-not (Test-Path -LiteralPath (Join-Path $SourceRoot 'mpvnet.exe') -PathType Leaf)) {
    throw "The source deployment is not a valid MPV WebLab installation: $SourceRoot"
}
if (-not (Test-Path -LiteralPath (Join-Path $SourceRoot 'portable_config') -PathType Container)) {
    throw "The source deployment is missing portable_config: $SourceRoot"
}

$packageName = "MPV-WebLab-personal-$Version-win-x64"
$stagingParent = Join-Path $OutputRoot 'staging'
$packageRoot = Join-Path $stagingParent $packageName
New-Item -ItemType Directory -Path $stagingParent -Force | Out-Null
Remove-MPVWebLabSafeDirectory -Parent $stagingParent -Child $packageRoot
New-Item -ItemType Directory -Path $packageRoot -Force | Out-Null
$payloadRoot = Join-Path $packageRoot 'payload'
New-Item -ItemType Directory -Path $payloadRoot -Force | Out-Null

$runtimeDirectories = @(
    'ffmpeg',
    'Locale',
    'modes',
    'portable_config',
    'url-scheme-handler-lab',
    'vapoursynth64',
    'youtube-cookie-native-host',
    'yt-dlp-weblab-wrapper'
)
$excludedDirectoryNames = @(
    'cache', 'credentials', 'temp', 'watch_later', 'bin', 'obj', 'publish', 'disabled-scripts'
)
$excludedFileNames = @(
    '*.bak', '*.log', '*.pdb', '*.tmp', '*.lock', '*-cookies.txt', 'bilibili-cookies.txt',
    'youtube-cookies.txt', 'argv-recorder.exe', 'native-host-manifest-firefox.json',
    'autoload.lua', 'playlistmanager.lua', 'implay.conf'
)
foreach ($directory in $runtimeDirectories) {
    $source = Join-Path $SourceRoot $directory
    if (-not (Test-Path -LiteralPath $source -PathType Container)) {
        throw "Required runtime directory is missing: $source"
    }
    Invoke-MPVWebLabRobocopy `
        -Source $source `
        -Destination (Join-Path $payloadRoot $directory) `
        -ExcludeDirectories $excludedDirectoryNames `
        -ExcludeFiles $excludedFileNames
}

$playerConfig = Join-Path $repositoryRoot 'mpv\weblab'
if (Test-Path -LiteralPath $playerConfig -PathType Container) {
    $payloadConfig = Join-Path $payloadRoot 'portable_config'
    foreach ($cfgName in @('mpv.conf', 'profiles.conf', 'input.conf')) {
        Copy-Item -LiteralPath (Join-Path $playerConfig $cfgName) -Destination $payloadConfig -Force
    }
    $payloadScripts = Join-Path $payloadConfig 'scripts'
    Copy-Item -LiteralPath (Join-Path $playerConfig 'modernz-weblab.lua') -Destination (Join-Path $payloadScripts 'modernz.lua') -Force
    foreach ($scriptName in @(
        'persist-properties.lua', 'firequalizer15.lua', 'weblab-network-recovery.lua', 'weblab-playlist-resume.lua',
        'weblab-audio-menu.lua', 'weblab-subtitle-menu.lua', 'weblab-playlist-menu.lua',
        'weblab-quality-menu.lua', 'weblab-download-menu.lua', 'weblab-chapter-menu.lua'
    )) {
        Copy-Item -LiteralPath (Join-Path $playerConfig $scriptName) -Destination $payloadScripts -Force
    }
    foreach ($biliScript in @('bilibili-vod-quality.lua', 'bilibili-danmaku.lua')) {
        Copy-Item -LiteralPath (Join-Path $repositoryRoot "mpv\$biliScript") -Destination $payloadScripts -Force
    }
    Copy-Item -LiteralPath (Join-Path $playerConfig 'weblab-persist-properties.py') -Destination (Join-Path $payloadConfig 'weblab-tools') -Force
    $presetDirectory = New-Item -ItemType Directory -Path (Join-Path $payloadConfig 'vs') -Force
    Copy-Item -Path (Join-Path $playerConfig 'vs\*.vpy') -Destination $presetDirectory.FullName -Force
}

$extensionSource = Join-Path $repositoryRoot 'tools\weblab-youtube-cookie-extension'
$extensionRoot = Join-Path $payloadRoot 'weblab-cookie-extension'
$firefoxRoot = Join-Path $payloadRoot 'weblab-cookie-extension-firefox'
foreach ($destination in @($extensionRoot, $firefoxRoot)) {
    Invoke-MPVWebLabRobocopy -Source $extensionSource -Destination $destination `
        -ExcludeDirectories $excludedDirectoryNames -ExcludeFiles $excludedFileNames
}
$firefoxManifestPath = Join-Path $firefoxRoot 'manifest.json'
$firefoxManifest = [IO.File]::ReadAllText($firefoxManifestPath) | ConvertFrom-Json
$firefoxOverrides = [IO.File]::ReadAllText((Join-Path $repositoryRoot 'tools\weblab-cookie-firefox.json')) | ConvertFrom-Json
$firefoxManifest.PSObject.Properties.Remove('key')
$firefoxManifest.background = $firefoxOverrides.background
$firefoxManifest | Add-Member -NotePropertyName browser_specific_settings -NotePropertyValue $firefoxOverrides.browser_specific_settings
Write-MPVWebLabJson -Path $firefoxManifestPath -Value $firefoxManifest

$allowedRootExtensions = @(
    '.ax', '.cat', '.com', '.config', '.dll', '.exe', '.in', '.ini', '.manifest',
    '.md', '.py', '.pyd', '.pth', '._pth', '.txt', '.vs', '.zip'
)
$allowedRootNames = @('COPYING', 'LICENSE', 'LICENSE.txt')
$excludedRootNames = @(
    'register-native-host.ps1',
    'opengl32.dll', 'ReShade.ini', '着色器reshade.md', 'DefaultPreset.ini', 'Configuration 1.ini',
    'ReShade.log', 'ReShade2.log', 'ReShade3.log', 'ReShade4.log', 'ReShade5.log',
    'mpvlegacy.dll', 'mpv-1.dll', 'mpvold-2.dll', 'ImPlay.exe',
    'LAVSplitter.ax', 'LAVVideo.ax', 'LAVAudio.ax', 'LAVFilters.Dependencies.manifest',
    'avcodec-lav-61.dll', 'avformat-lav-61.dll', 'avfilter-lav-10.dll', 'avutil-lav-59.dll',
    'swscale-lav-8.dll', 'swresample-lav-5.dll', 'IntelQuickSyncDecoder.dll'
)
foreach ($file in Get-ChildItem -LiteralPath $SourceRoot -File) {
    if ($allowedRootExtensions -notcontains $file.Extension.ToLowerInvariant() -and
        $allowedRootNames -notcontains $file.Name) {
        continue
    }
    if ($excludedRootNames -contains $file.Name -or $file.Name -match '\.(log|pdb|tmp|bak|lock)$|cookies\.txt$') {
        continue
    }
    Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $payloadRoot $file.Name) -Force
}

$iconSource = Join-Path $SourceRoot 'weblab.ico'
if (-not (Test-Path -LiteralPath $iconSource -PathType Leaf)) {
    $iconSource = Join-Path $repositoryRoot 'branding\weblab.ico'
}
Copy-Item -LiteralPath $iconSource -Destination (Join-Path $payloadRoot 'weblab.ico') -Force

Copy-Item -LiteralPath $userscriptSource -Destination (Join-Path $payloadRoot 'external-player-weblab-safe.user.js') -Force
$extensionManifestValue = [IO.File]::ReadAllText((Join-Path $extensionRoot 'manifest.json')) | ConvertFrom-Json
$extensionVersion = [string] $extensionManifestValue.version

$settingsPath = Join-Path $payloadRoot 'portable_config\settings.xml'
if (Test-Path -LiteralPath $settingsPath -PathType Leaf) {
    $settingsText = [System.IO.File]::ReadAllText($settingsPath)
    $settingsText = [regex]::Replace(
        $settingsText,
        '(?s)<RecentFiles>.*?</RecentFiles>',
        '<RecentFiles />'
    )
    Write-MPVWebLabUtf8Text -Path $settingsPath -Content $settingsText
}

$desktop = Get-MPVWebLabDesktopPath
$userProfile = [Environment]::GetFolderPath('UserProfile')
$timeshift = 'E:\.mpv-bilibili-timeshift'
$tokenMap = [ordered]@{
    $SourceRoot.Replace('\', '\\') = '__MPV_WEBLAB_ROOT_ESCAPED__'
    $SourceRoot.Replace('\', '/') = '__MPV_WEBLAB_ROOT_FORWARD__'
    $SourceRoot = '__MPV_WEBLAB_ROOT__'
    $desktop.Replace('\', '\\') = '__MPV_WEBLAB_DESKTOP_ESCAPED__'
    $desktop.Replace('\', '/') = '__MPV_WEBLAB_DESKTOP_FORWARD__'
    $desktop = '__MPV_WEBLAB_DESKTOP__'
    $userProfile.Replace('\', '\\') = '__MPV_WEBLAB_USERPROFILE_ESCAPED__'
    $userProfile.Replace('\', '/') = '__MPV_WEBLAB_USERPROFILE_FORWARD__'
    $userProfile = '__MPV_WEBLAB_USERPROFILE__'
    $timeshift.Replace('\', '\\') = '__MPV_WEBLAB_TIMESHIFT_ESCAPED__'
    $timeshift.Replace('\', '/') = '__MPV_WEBLAB_TIMESHIFT_FORWARD__'
    $timeshift = '__MPV_WEBLAB_TIMESHIFT__'
}
$runtimeMarkerFiles = @(foreach ($file in Get-ChildItem -LiteralPath $payloadRoot -Recurse -File -Force) {
    if ($script:RuntimeTextExtensions -notcontains $file.Extension) {
        continue
    }
    $content = [System.IO.File]::ReadAllText($file.FullName)
    $updated = $content
    foreach ($entry in $tokenMap.GetEnumerator()) {
        $updated = $updated.Replace([string] $entry.Key, [string] $entry.Value)
    }
    if ($updated -ne $content) {
        Write-MPVWebLabUtf8Text -Path $file.FullName -Content $updated
    }
    if ($updated -cmatch $script:RuntimeMarkerPattern) {
        (Get-MPVWebLabRelativePath -BasePath $payloadRoot -TargetPath $file.FullName).Replace('\', '/')
    }
})

foreach ($directory in @('scripts', 'docs', 'LICENSES', 'package-root')) {
    $source = Join-Path (Split-Path -Parent $PSScriptRoot) $directory
    if (Test-Path -LiteralPath $source -PathType Container) {
        $destinationName = if ($directory -eq 'scripts') { 'installer' } else { $directory }
        if ($directory -eq 'package-root') {
            Get-ChildItem -LiteralPath $source -File | ForEach-Object {
                Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $packageRoot $_.Name) -Force
            }
        } else {
            Invoke-MPVWebLabRobocopy -Source $source -Destination (Join-Path $packageRoot $destinationName)
        }
    }
}
Copy-Item -LiteralPath (Join-Path $repositoryRoot 'LICENSE') -Destination (Join-Path $packageRoot 'LICENSES\External-Player-MIT-LICENSE.txt') -Force
Write-MPVWebLabUtf8Text -Path (Join-Path $packageRoot 'VERSION') -Content ($Version + [Environment]::NewLine)

$componentFiles = [ordered]@{
    mpvnet = 'payload\mpvnet.exe'
    libmpv = 'payload\libmpv-2.dll'
    ytDlp = 'payload\yt-dlp.exe'
    ffmpeg = 'payload\ffmpeg\ffmpeg.exe'
    userscript = 'payload\external-player-weblab-safe.user.js'
    extension = 'payload\weblab-cookie-extension\manifest.json'
    extensionFirefox = 'payload\weblab-cookie-extension-firefox\manifest.json'
}
$components = [ordered]@{}
foreach ($entry in $componentFiles.GetEnumerator()) {
    $path = Join-Path $packageRoot $entry.Value
    $item = Get-Item -LiteralPath $path
    $components[$entry.Key] = [ordered]@{
        path = $entry.Value.Replace('\', '/')
        fileVersion = [string] $item.VersionInfo.FileVersion
        productVersion = [string] $item.VersionInfo.ProductVersion
        sha256 = Get-MPVWebLabFileHash -Path $path
    }
}
$components.userscript.declaredVersion = $userscriptVersion
$components.extension.declaredVersion = $extensionVersion
$components.extensionFirefox.declaredVersion = $extensionVersion
$components.extensionFirefox.firefoxId = $firefoxManifest.browser_specific_settings.gecko.id

$manifestPath = Join-Path $packageRoot 'release-manifest.json'
$manifestFiles = @(
    Get-ChildItem -LiteralPath $packageRoot -Recurse -File -Force |
        Where-Object { $_.FullName -ne $manifestPath } |
        Sort-Object FullName |
        ForEach-Object {
            [ordered]@{
                path = (Get-MPVWebLabRelativePath -BasePath $packageRoot -TargetPath $_.FullName).Replace('\', '/')
                size = $_.Length
                sha256 = Get-MPVWebLabFileHash -Path $_.FullName
            }
        }
)
Write-MPVWebLabJson -Path $manifestPath -Value ([ordered]@{
    schemaVersion = 1
    package = 'MPV-WebLab-personal'
    version = $Version
    platform = 'windows-x64'
    createdAt = [DateTimeOffset]::UtcNow.ToString('o')
    sourceRootIncluded = $false
    components = $components
    runtimeMarkerFiles = @($runtimeMarkerFiles | Sort-Object)
    files = $manifestFiles
}) -Depth 12

& (Join-Path $PSScriptRoot 'Verify-Release.ps1') -PackageRoot $packageRoot -ManifestPath $manifestPath

New-Item -ItemType Directory -Path $OutputRoot -Force | Out-Null
$assetPaths = New-Object System.Collections.Generic.List[string]
$externalManifest = Join-Path $OutputRoot "$packageName.manifest.json"
Copy-Item -LiteralPath $manifestPath -Destination $externalManifest -Force
$assetPaths.Add($externalManifest)

$userscriptAsset = Join-Path $OutputRoot "external-player-weblab-safe-$userscriptVersion.user.js"
Copy-Item -LiteralPath (Join-Path $payloadRoot 'external-player-weblab-safe.user.js') -Destination $userscriptAsset -Force
$assetPaths.Add($userscriptAsset)

if (-not $SkipArchive) {
    $sevenZip = Join-Path $SourceRoot '7z.exe'
    if (-not (Test-Path -LiteralPath $sevenZip -PathType Leaf)) {
        throw "7z.exe is missing from the source deployment: $sevenZip"
    }
    $archivePath = Join-Path $OutputRoot "$packageName.7z"
    if (Test-Path -LiteralPath $archivePath) {
        Remove-Item -LiteralPath $archivePath -Force
    }
    $workingDirectory = Join-Path $OutputRoot '7z-work'
    New-Item -ItemType Directory -Path $workingDirectory -Force | Out-Null
    Push-Location $stagingParent
    try {
        & $sevenZip a -t7z -mx=5 -mmt=on "-w$workingDirectory" $archivePath $packageName
        if ($LASTEXITCODE -ne 0) {
            throw "7-Zip failed with exit code $LASTEXITCODE."
        }
        & $sevenZip t $archivePath
        if ($LASTEXITCODE -ne 0) {
            throw "7-Zip archive test failed with exit code $LASTEXITCODE."
        }
    } finally {
        Pop-Location
        Remove-MPVWebLabSafeDirectory -Parent $OutputRoot -Child $workingDirectory
    }
    $assetPaths.Add($archivePath)

    $extensionArchives = [ordered]@{
        "weblab-cookie-extension-$extensionVersion.zip" = $extensionRoot
        "weblab-cookie-extension-$extensionVersion-firefox-unsigned.xpi" = $firefoxRoot
    }
    foreach ($entry in $extensionArchives.GetEnumerator()) {
        $extensionArchive = Join-Path $OutputRoot $entry.Key
        if (Test-Path -LiteralPath $extensionArchive -PathType Leaf) {
            Remove-Item -LiteralPath $extensionArchive -Force
        }
        Push-Location $entry.Value
        try {
            & $sevenZip a -tzip -mx=9 $extensionArchive '*'
            if ($LASTEXITCODE -ne 0) {
                throw "Extension archive creation failed with exit code ${LASTEXITCODE}: $extensionArchive"
            }
        } finally {
            Pop-Location
        }
        $assetPaths.Add($extensionArchive)
    }
}

$checksumLines = foreach ($asset in $assetPaths | Sort-Object) {
    $hash = Get-MPVWebLabFileHash -Path $asset
    "$hash  $([System.IO.Path]::GetFileName($asset))"
}
$checksumPath = Join-Path $OutputRoot 'SHA256SUMS.txt'
Write-MPVWebLabUtf8Text -Path $checksumPath -Content (($checksumLines -join [Environment]::NewLine) + [Environment]::NewLine)

if (-not $KeepStaging -and -not $SkipArchive) {
    Remove-MPVWebLabSafeDirectory -Parent $stagingParent -Child $packageRoot
}

Write-Host "Release assets are ready in: $OutputRoot" -ForegroundColor Green
$assetPaths | ForEach-Object { Get-Item -LiteralPath $_ } | Select-Object Name, Length, FullName
Get-Item -LiteralPath $checksumPath | Select-Object Name, Length, FullName
