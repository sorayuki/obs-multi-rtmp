[CmdletBinding()]
param(
    [ValidateSet('x64')]
    [string] $Target = 'x64',
    [ValidateSet('Debug', 'RelWithDebInfo', 'Release', 'MinSizeRel')]
    [string] $Configuration = 'RelWithDebInfo'
)

$ErrorActionPreference = 'Stop'

if ( $DebugPreference -eq 'Continue' ) {
    $VerbosePreference = 'Continue'
    $InformationPreference = 'Continue'
}

if ( $env:CI -eq $null ) {
    throw "Package-Windows.ps1 requires CI environment"
}

if ( ! ( [System.Environment]::Is64BitOperatingSystem ) ) {
    throw "Packaging script requires a 64-bit system to build and run."
}

if ( $PSVersionTable.PSVersion -lt '7.2.0' ) {
    Write-Warning 'The packaging script requires PowerShell Core 7. Install or upgrade your PowerShell version: https://aka.ms/pscore6'
    exit 2
}

function Package {
    trap {
        Write-Error $_
        exit 2
    }

    $ScriptHome = $PSScriptRoot
    $ProjectRoot = Resolve-Path -Path "$PSScriptRoot/../.."
    $BuildSpecFile = "${ProjectRoot}/buildspec.json"

    $UtilityFunctions = Get-ChildItem -Path $PSScriptRoot/utils.pwsh/*.ps1 -Recurse

    foreach( $Utility in $UtilityFunctions ) {
        Write-Debug "Loading $($Utility.FullName)"
        . $Utility.FullName
    }

    $BuildSpec = Get-Content -Path ${BuildSpecFile} -Raw | ConvertFrom-Json
    $ProductName = $BuildSpec.name
    $ProductVersion = $BuildSpec.version

    $OutputName = "${ProductName}-${ProductVersion}-windows-${Target}"

    $RemoveArgs = @{
        ErrorAction = 'SilentlyContinue'
        Path = @(
            "${ProjectRoot}/release/${ProductName}-*-windows-*.zip"
			"${ProjectRoot}/release/${ProductName}-*-windows-*.exe"
        )
    }

    Remove-Item @RemoveArgs

    $PluginRoot = Join-Path -Path $ProjectRoot -ChildPath "release/${Configuration}/${ProductName}"

    if ( ! ( Test-Path -LiteralPath $PluginRoot -PathType Container ) ) {
        throw "Plugin source directory does not exist: ${PluginRoot}"
    }

    $PluginRoot = (Resolve-Path -LiteralPath $PluginRoot).ProviderPath
    $PluginBinDir = Join-Path -Path $PluginRoot -ChildPath 'bin/64bit'
    $PluginDataDir = Join-Path -Path $PluginRoot -ChildPath 'data'

    Log-Group "Archiving ${ProductName}..."

    if (-not ([AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { $_.GetType('System.IO.Compression.ZipFile', $false) })) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
    }

    function Add-ZipDirectory {
        param(
            [Parameter(Mandatory = $true)]
            [System.IO.Compression.ZipArchive] $Archive,
            [Parameter(Mandatory = $true)]
            [string] $DestDir,
            [Parameter(Mandatory = $true)]
            [string] $SourceDir
        )
        $ResolvedSourceDir = (Resolve-Path -LiteralPath $SourceDir).ProviderPath
        Log-Information "Adding directory: ${ResolvedSourceDir} to ${DestDir}"
        $Entries = Get-ChildItem -LiteralPath $ResolvedSourceDir -Recurse -File
        foreach ( $Entry in $Entries ) {
            $RelativePath = $Entry.FullName.Substring($ResolvedSourceDir.Length).TrimStart('\') -replace '\\', '/'
            $ZipEntryPath = "${DestDir}/${RelativePath}"
            Log-Information "Adding file entry: ${ZipEntryPath}"
            $entryItem = $Archive.CreateEntry($ZipEntryPath, [System.IO.Compression.CompressionLevel]::Optimal)
            $fileStream = [System.IO.File]::OpenRead($Entry.FullName)
            $entryStream = $entryItem.Open()
            try {
                $fileStream.CopyTo($entryStream)
            }
            finally {
                $entryStream.Close()
                $fileStream.Close()
            }
        }
    }

    function New-PortableZip {
        param(
            [Parameter(Mandatory = $true)]
            [string] $ZipPath,
            [Parameter(Mandatory = $true)]
            [string] $BinDestDir,
            [Parameter(Mandatory = $true)]
            [string] $DataDestDir
        )
        Log-Information "Creating archive: ${ZipPath}"
        $zipStream = [System.IO.File]::Create($ZipPath)
        $zipf = New-Object System.IO.Compression.ZipArchive -ArgumentList ($zipStream, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            Add-ZipDirectory -Archive $zipf -DestDir $BinDestDir -SourceDir $PluginBinDir
            Add-ZipDirectory -Archive $zipf -DestDir $DataDestDir -SourceDir $PluginDataDir
        }
        finally {
            $zipf.Dispose()
            $zipStream.Dispose()
        }
    }

    New-PortableZip -ZipPath "${ProjectRoot}/release/${OutputName}-obs32.zip" -BinDestDir "obs-plugins/64bit" -DataDestDir "data/obs-plugins/${ProductName}"
    New-PortableZip -ZipPath "${ProjectRoot}/release/${OutputName}-obs33.zip" -BinDestDir "plugins/${ProductName}" -DataDestDir "plugins/${ProductName}/data"
    Log-Group

    $NsiFile = "${ProjectRoot}/installer.nsi"
    $InstallerSource = $PluginRoot

    Log-Information 'Creating NSIS installer...'

    Push-Location -Stack BuildTemp
    Ensure-Location -Path "${ProjectRoot}/release"
    Invoke-External "makensis.exe" "/DPLUGIN_SOURCE_DIR=${InstallerSource}" ${NsiFile}
    Copy-Item -Path "${ProjectRoot}/obs-multi-rtmp-setup.exe" -Destination "${OutputName}-Installer.exe"
    Pop-Location -Stack BuildTemp

    Log-Group
}

Package
