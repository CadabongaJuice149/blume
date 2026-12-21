# =============================================================================
# Blume Windows Installer (.msi) Builder
# Builds a genuine 64-bit Per-User Windows Installer (.msi) with an embedded
# MSZIP Cabinet (.cab) using ONLY built-in Windows tools (makecab.exe +
# WindowsInstaller.Installer COM API). Zero WiX, zero C/C++ dependencies!
#
# Installs to: %LOCALAPPDATA%\Programs\Blume
# Adds to user PATH: %LOCALAPPDATA%\Programs\Blume\bin
# Sets user env:     BLUME_HOME=%LOCALAPPDATA%\Programs\Blume
# Registers cleanly in Windows Installed Apps (supports silent /qn, UI, /x uninstall).
# =============================================================================
param(
    [string]$Version = "1.0.0",
    [string]$OutputPath = ""
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$buildDir = Join-Path $root 'build'
if (-not $OutputPath) {
    $OutputPath = Join-Path $buildDir "Blume-$Version-x64.msi"
}

# Verify compiled artifacts exist
$blumeExe = Join-Path $buildDir 'blume.exe'
$blumeDll = Join-Path $buildDir 'BlumeCore.dll'
$middleJar = Join-Path $root 'middleend\build\blume-middleend.jar'
foreach ($req in @($blumeExe, $blumeDll, $middleJar)) {
    if (-not (Test-Path $req)) {
        throw "Required build artifact missing: $req. Run build.ps1 first."
    }
}

Write-Host "=== Building Blume $Version Windows MSI Installer ===" -ForegroundColor Cyan

# Prepare temporary staging directory for DDF & CAB
$tmpDir = Join-Path $env:TEMP ("blume_msi_" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null

# COM helper functions for WindowsInstaller.Installer (IDispatch in PowerShell 5.1)
function Invoke-ComMethod($obj, [string]$name, [object[]]$params = $null) {
    return $obj.GetType().InvokeMember($name, [System.Reflection.BindingFlags]::InvokeMethod, $null, $obj, $params)
}
function Get-ComProp($obj, [string]$name, [object[]]$params = $null) {
    return $obj.GetType().InvokeMember($name, [System.Reflection.BindingFlags]::GetProperty, $null, $obj, $params)
}
function Set-ComProp($obj, [string]$name, [object[]]$params) {
    $null = $obj.GetType().InvokeMember($name, [System.Reflection.BindingFlags]::SetProperty, $null, $obj, $params)
}
function Exec-MsiSql($db, [string]$sql, $record = $null) {
    try {
        $view = Invoke-ComMethod $db 'OpenView' ([object[]]@($sql))
        if ($null -ne $record) {
            $null = Invoke-ComMethod $view 'Execute' ([object[]]@($record))
        } else {
            $null = Invoke-ComMethod $view 'Execute' $null
        }
        $null = Invoke-ComMethod $view 'Close' $null
        [System.Runtime.InteropServices.Marshal]::ReleaseComObject($view) | Out-Null
    } catch {
        throw "MSI SQL failed: $sql -- $_"
    }
}

function New-ShortLongName([string]$fileName, [int]$seq) {
    $ext = [System.IO.Path]::GetExtension($fileName).TrimStart('.').ToUpper()
    if ($ext.Length -gt 3) { $ext = $ext.Substring(0, 3) }
    $ext = ($ext -replace '[^A-Z0-9]', '')
    if ([string]::IsNullOrEmpty($ext)) { $ext = 'DAT' }
    $short = ("F{0:D4}.{1}" -f $seq, $ext)
    return "$short|$fileName"
}

function New-UpperGuid {
    return "{" + [guid]::NewGuid().ToString().ToUpper() + "}"
}

try {
    # 1. Define directory hierarchy inside INSTALLDIR (%LOCALAPPDATA%\Programs\Blume)
    $directories = @(
        @{ Id = 'TARGETDIR';         Parent = $null;               Default = 'SourceDir' },
        @{ Id = 'LocalAppDataFolder';Parent = 'TARGETDIR';         Default = '.' },
        @{ Id = 'ProgramsDir';       Parent = 'LocalAppDataFolder';Default = 'Programs' },
        @{ Id = 'INSTALLDIR';        Parent = 'ProgramsDir';       Default = 'Blume' },
        @{ Id = 'BinDir';            Parent = 'INSTALLDIR';        Default = 'bin' },
        @{ Id = 'MiddleendDir';      Parent = 'INSTALLDIR';        Default = 'MIDDL~1|middleend' },
        @{ Id = 'MiddleendBuildDir'; Parent = 'MiddleendDir';      Default = 'build' },
        @{ Id = 'ToolingDir';        Parent = 'INSTALLDIR';        Default = 'tooling' },
        @{ Id = 'ToolingYaraDir';    Parent = 'ToolingDir';        Default = 'yara' },
        @{ Id = 'ToolingCiDir';      Parent = 'ToolingDir';        Default = 'ci' },
        @{ Id = 'StdlibDir';         Parent = 'INSTALLDIR';        Default = 'stdlib' },
        @{ Id = 'StdlibCoreDir';     Parent = 'StdlibDir';         Default = 'core' },
        @{ Id = 'StdlibStdDir';      Parent = 'StdlibDir';         Default = 'std' },
        @{ Id = 'RuntimeDir';        Parent = 'INSTALLDIR';        Default = 'runtime' },
        @{ Id = 'RtMemoryDir';       Parent = 'RuntimeDir';        Default = 'memory' },
        @{ Id = 'RtSchedDir';        Parent = 'RuntimeDir';        Default = 'SCHED~1|scheduler' },
        @{ Id = 'RtContractsDir';    Parent = 'RuntimeDir';        Default = 'CONTR~1|contracts' },
        @{ Id = 'RtPalDir';          Parent = 'RuntimeDir';        Default = 'pal' },
        @{ Id = 'BackendDir';        Parent = 'INSTALLDIR';        Default = 'backend' },
        @{ Id = 'BackendAsmDir';     Parent = 'BackendDir';        Default = 'asm' },
        @{ Id = 'BackendLlvmDir';    Parent = 'BackendDir';        Default = 'llvm' },
        @{ Id = 'ExamplesDir';       Parent = 'INSTALLDIR';        Default = 'examples' },
        @{ Id = 'SelfhostDir';       Parent = 'INSTALLDIR';        Default = 'selfhost' },
        @{ Id = 'SpecDir';           Parent = 'INSTALLDIR';        Default = 'spec' }
    )

    # 2. Collect all files to package into the MSI
    $fileSpecs = New-Object System.Collections.ArrayList
    function Add-FileSpec([string]$srcPath, [string]$dirId) {
        if (-not (Test-Path $srcPath)) { throw "Missing file for MSI: $srcPath" }
        $fi = Get-Item $srcPath
        [void]$fileSpecs.Add(@{
            SrcPath  = $fi.FullName
            FileName = $fi.Name
            FileSize = [int]$fi.Length
            DirId    = $dirId
        })
    }
    function Add-DirFiles([string]$relDir, [string]$dirId, [string]$filter = '*') {
        $fullDir = Join-Path $root $relDir
        if (Test-Path $fullDir) {
            Get-ChildItem $fullDir -File -Filter $filter | Sort-Object Name | ForEach-Object {
                Add-FileSpec $_.FullName $dirId
            }
        }
    }

    # Core binaries
    Add-FileSpec $blumeExe 'BinDir'
    Add-FileSpec $blumeDll 'BinDir'
    Add-FileSpec $middleJar 'MiddleendBuildDir'

    # Root docs & manifest
    Add-FileSpec (Join-Path $root 'README.md') 'INSTALLDIR'
    Add-FileSpec (Join-Path $root 'blume.toml') 'INSTALLDIR'

    # Tooling, Stdlib, Runtime, Backend ASM/LLVM, Examples, Self-hosted compiler, Spec
    Add-DirFiles 'tooling\yara' 'ToolingYaraDir' '*.yar'
    Add-DirFiles 'tooling\ci' 'ToolingCiDir' '*.ps1'
    Add-DirFiles 'stdlib\core' 'StdlibCoreDir' '*.blume'
    Add-DirFiles 'stdlib\std' 'StdlibStdDir' '*.blume'
    Add-DirFiles 'runtime\memory' 'RtMemoryDir' '*.blume'
    Add-DirFiles 'runtime\scheduler' 'RtSchedDir' '*.blume'
    Add-DirFiles 'runtime\contracts' 'RtContractsDir' '*.blume'
    Add-DirFiles 'runtime\pal' 'RtPalDir' '*.blume'
    Add-DirFiles 'backend\asm' 'BackendAsmDir' '*'
    Add-DirFiles 'backend\llvm' 'BackendLlvmDir' '*.ll'
    Add-DirFiles 'examples' 'ExamplesDir' '*.blume'
    Add-DirFiles 'selfhost' 'SelfhostDir' '*.blume'
    Add-DirFiles 'spec' 'SpecDir' '*'

    Write-Host "  Packaging $($fileSpecs.Count) files into embedded MSZIP cabinet..." -ForegroundColor Gray

    # 3. Generate DDF and run makecab.exe to create blume.cab
    $ddfPath = Join-Path $tmpDir 'blume.ddf'
    $cabPath = Join-Path $tmpDir 'blume.cab'
    $ddfLines = New-Object System.Collections.ArrayList
    [void]$ddfLines.Add('.OPTION EXPLICIT')
    [void]$ddfLines.Add('.Set CabinetNameTemplate=blume.cab')
    [void]$ddfLines.Add(".Set DiskDirectoryTemplate=$tmpDir")
    [void]$ddfLines.Add('.Set Cabinet=on')
    [void]$ddfLines.Add('.Set Compress=on')
    [void]$ddfLines.Add('.Set CompressionType=MSZIP')
    [void]$ddfLines.Add('.Set MaxDiskSize=0')
    [void]$ddfLines.Add('.Set RptFileName=nul')
    [void]$ddfLines.Add('.Set InfFileName=nul')

    $seq = 0
    foreach ($fs in $fileSpecs) {
        $seq++
        $fileKey = "File_{0:D4}" -f $seq
        $fs['FileKey'] = $fileKey
        $fs['Sequence'] = $seq
        $fs['CompId'] = "Comp_{0:D4}" -f $seq
        [void]$ddfLines.Add("`"$($fs.SrcPath)`" `"$fileKey`"")
    }

    # Write DDF as ASCII (makecab expects ANSI/ASCII)
    [System.IO.File]::WriteAllLines($ddfPath, $ddfLines, [System.Text.Encoding]::ASCII)

    $cabOut = & makecab.exe /F $ddfPath 2>&1
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $cabPath)) {
        throw "makecab.exe failed (exit $LASTEXITCODE): $cabOut"
    }
    $cabSizeKB = [math]::Round((Get-Item $cabPath).Length / 1KB, 1)
    Write-Host "  -> Created blume.cab ($cabSizeKB KB compressed)" -ForegroundColor Green

    # 4. Create genuine MSI database via WindowsInstaller.Installer COM API
    if (Test-Path $OutputPath) { Remove-Item $OutputPath -Force }
    New-Item -ItemType Directory -Force -Path (Split-Path $OutputPath) | Out-Null

    $installer = New-Object -ComObject WindowsInstaller.Installer
    # msiOpenDatabaseModeCreate = 3
    $db = Invoke-ComMethod $installer 'OpenDatabase' @($OutputPath, 3)

    # Create standard MSI tables (MSI SQL requires `NOT NULL LOCALIZABLE` order)
    Exec-MsiSql $db "CREATE TABLE ``Property`` (``Property`` CHAR(72) NOT NULL, ``Value`` LONGCHAR NOT NULL LOCALIZABLE PRIMARY KEY ``Property``)"
    Exec-MsiSql $db "CREATE TABLE ``Directory`` (``Directory`` CHAR(72) NOT NULL, ``Directory_Parent`` CHAR(72), ``DefaultDir`` CHAR(255) NOT NULL LOCALIZABLE PRIMARY KEY ``Directory``)"
    Exec-MsiSql $db "CREATE TABLE ``Feature`` (``Feature`` CHAR(38) NOT NULL, ``Feature_Parent`` CHAR(38), ``Title`` CHAR(64) LOCALIZABLE, ``Description`` CHAR(255) LOCALIZABLE, ``Display`` SHORT, ``Level`` SHORT NOT NULL, ``Directory_`` CHAR(72), ``Attributes`` SHORT NOT NULL PRIMARY KEY ``Feature``)"
    Exec-MsiSql $db "CREATE TABLE ``Component`` (``Component`` CHAR(72) NOT NULL, ``ComponentId`` CHAR(38), ``Directory_`` CHAR(72) NOT NULL, ``Attributes`` SHORT NOT NULL, ``Condition`` CHAR(255), ``KeyPath`` CHAR(72) PRIMARY KEY ``Component``)"
    Exec-MsiSql $db "CREATE TABLE ``FeatureComponents`` (``Feature_`` CHAR(38) NOT NULL, ``Component_`` CHAR(72) NOT NULL PRIMARY KEY ``Feature_``, ``Component_``)"
    Exec-MsiSql $db "CREATE TABLE ``File`` (``File`` CHAR(72) NOT NULL, ``Component_`` CHAR(72) NOT NULL, ``FileName`` CHAR(255) NOT NULL LOCALIZABLE, ``FileSize`` LONG NOT NULL, ``Version`` CHAR(72), ``Language`` CHAR(20), ``Attributes`` SHORT, ``Sequence`` SHORT NOT NULL PRIMARY KEY ``File``)"
    Exec-MsiSql $db "CREATE TABLE ``Media`` (``DiskId`` SHORT NOT NULL, ``LastSequence`` SHORT NOT NULL, ``DiskPrompt`` CHAR(64) LOCALIZABLE, ``Cabinet`` CHAR(255), ``VolumeLabel`` CHAR(32), ``Source`` CHAR(72) PRIMARY KEY ``DiskId``)"
    Exec-MsiSql $db "CREATE TABLE ``Registry`` (``Registry`` CHAR(72) NOT NULL, ``Root`` SHORT NOT NULL, ``Key`` CHAR(255) NOT NULL LOCALIZABLE, ``Name`` CHAR(255) LOCALIZABLE, ``Value`` LONGCHAR LOCALIZABLE, ``Component_`` CHAR(72) NOT NULL PRIMARY KEY ``Registry``)"
    Exec-MsiSql $db "CREATE TABLE ``Environment`` (``Environment`` CHAR(72) NOT NULL, ``Name`` CHAR(255) NOT NULL LOCALIZABLE, ``Value`` LONGCHAR LOCALIZABLE, ``Component_`` CHAR(72) NOT NULL PRIMARY KEY ``Environment``)"
    Exec-MsiSql $db "CREATE TABLE ``RemoveFile`` (``FileKey`` CHAR(72) NOT NULL, ``Component_`` CHAR(72) NOT NULL, ``FileName`` CHAR(255) LOCALIZABLE, ``DirProperty`` CHAR(72) NOT NULL, ``InstallMode`` SHORT NOT NULL PRIMARY KEY ``FileKey``)"
    Exec-MsiSql $db "CREATE TABLE ``InstallExecuteSequence`` (``Action`` CHAR(72) NOT NULL, ``Condition`` CHAR(255), ``Sequence`` SHORT PRIMARY KEY ``Action``)"
    Exec-MsiSql $db "CREATE TABLE ``InstallUISequence`` (``Action`` CHAR(72) NOT NULL, ``Condition`` CHAR(255), ``Sequence`` SHORT PRIMARY KEY ``Action``)"
    Exec-MsiSql $db "CREATE TABLE ``AdminExecuteSequence`` (``Action`` CHAR(72) NOT NULL, ``Condition`` CHAR(255), ``Sequence`` SHORT PRIMARY KEY ``Action``)"
    Exec-MsiSql $db "CREATE TABLE ``AdminUISequence`` (``Action`` CHAR(72) NOT NULL, ``Condition`` CHAR(255), ``Sequence`` SHORT PRIMARY KEY ``Action``)"
    Exec-MsiSql $db "CREATE TABLE ``AdvtExecuteSequence`` (``Action`` CHAR(72) NOT NULL, ``Condition`` CHAR(255), ``Sequence`` SHORT PRIMARY KEY ``Action``)"

    # Populate Property table (Per-User 64-bit install, no UAC elevation needed)
    $productCode = "{7B4E8A12-3D5F-4E91-B2C4-6A8D0F1E2B34}"
    $upgradeCode = "{9C2F1E40-8A7B-4D13-9E65-1B2C3D4E5F60}"
    $props = [ordered]@{
        'ProductName'       = 'Blume Programming Language'
        'ProductVersion'    = $Version
        'ProductCode'       = $productCode
        'UpgradeCode'       = $upgradeCode
        'Manufacturer'      = 'Blume Language Project'
        'ProductLanguage'   = '1033'
        'MSIINSTALLPERUSER' = '1'
        'ARPCOMMENTS'       = 'Blume Compiler Toolchain (Swift/Kotlin/Assembly/LLVM-IR, 0% C)'
        'ARPURLINFOABOUT'   = 'https://github.com/CadabongaJuice149/blume'
        'ARPNOMODIFY'       = '1'
    }
    foreach ($k in $props.Keys) {
        $val = $props[$k].Replace("'", "''")
        Exec-MsiSql $db "INSERT INTO ``Property`` (``Property``, ``Value``) VALUES ('$k', '$val')"
    }

    # Populate Directory table
    foreach ($d in $directories) {
        $parentVal = if ($null -eq $d.Parent) { "NULL" } else { "'$($d.Parent)'" }
        Exec-MsiSql $db "INSERT INTO ``Directory`` (``Directory``, ``Directory_Parent``, ``DefaultDir``) VALUES ('$($d.Id)', $parentVal, '$($d.Default)')"
    }

    # Populate Feature table
    Exec-MsiSql $db "INSERT INTO ``Feature`` (``Feature``, ``Feature_Parent``, ``Title``, ``Description``, ``Display``, ``Level``, ``Directory_``, ``Attributes``) VALUES ('Complete', NULL, 'Blume Toolchain', 'Blume compiler, Kotlin middle-end/backend, stdlib, runtime, examples, and tooling', 1, 1, 'INSTALLDIR', 0)"

    # Populate Components, Files, Registry KeyPaths (Per-User HKCU compliant), and FeatureComponents
    # Component Attributes: 260 = 256 (64-bit component) | 4 (RegistryKeyPath)
    foreach ($fs in $fileSpecs) {
        $compGuid = New-UpperGuid
        $regKeyId = "Reg_$($fs.FileKey)"
        $shortLong = (New-ShortLongName $fs.FileName $fs.Sequence).Replace("'", "''")
        Exec-MsiSql $db "INSERT INTO ``Component`` (``Component``, ``ComponentId``, ``Directory_``, ``Attributes``, ``Condition``, ``KeyPath``) VALUES ('$($fs.CompId)', '$compGuid', '$($fs.DirId)', 260, NULL, '$regKeyId')"
        Exec-MsiSql $db "INSERT INTO ``Registry`` (``Registry``, ``Root``, ``Key``, ``Name``, ``Value``, ``Component_``) VALUES ('$regKeyId', 1, 'Software\Blume\Components', '$($fs.FileKey)', '1', '$($fs.CompId)')"
        Exec-MsiSql $db "INSERT INTO ``File`` (``File``, ``Component_``, ``FileName``, ``FileSize``, ``Version``, ``Language``, ``Attributes``, ``Sequence``) VALUES ('$($fs.FileKey)', '$($fs.CompId)', '$shortLong', $($fs.FileSize), NULL, NULL, 16384, $($fs.Sequence))"
        Exec-MsiSql $db "INSERT INTO ``FeatureComponents`` (``Feature_``, ``Component_``) VALUES ('Complete', '$($fs.CompId)')"
    }

    # Dedicated Environment + Install Metadata + Clean Folder Removal component
    $envGuid = New-UpperGuid
    Exec-MsiSql $db "INSERT INTO ``Component`` (``Component``, ``ComponentId``, ``Directory_``, ``Attributes``, ``Condition``, ``KeyPath``) VALUES ('CompEnv', '$envGuid', 'INSTALLDIR', 260, NULL, 'RegInstallDir')"
    Exec-MsiSql $db "INSERT INTO ``Registry`` (``Registry``, ``Root``, ``Key``, ``Name``, ``Value``, ``Component_``) VALUES ('RegInstallDir', 1, 'Software\Blume', 'InstallDir', '[INSTALLDIR]', 'CompEnv')"
    Exec-MsiSql $db "INSERT INTO ``Registry`` (``Registry``, ``Root``, ``Key``, ``Name``, ``Value``, ``Component_``) VALUES ('RegVersion', 1, 'Software\Blume', 'Version', '$Version', 'CompEnv')"
    # Add %LOCALAPPDATA%\Programs\Blume\bin to user PATH (removes cleanly on uninstall) and set BLUME_HOME
    Exec-MsiSql $db "INSERT INTO ``Environment`` (``Environment``, ``Name``, ``Value``, ``Component_``) VALUES ('EnvPath', '=-PATH', '[~];[BinDir]', 'CompEnv')"
    Exec-MsiSql $db "INSERT INTO ``Environment`` (``Environment``, ``Name``, ``Value``, ``Component_``) VALUES ('EnvBlumeHome', '=-BLUME_HOME', '[INSTALLDIR]', 'CompEnv')"
    Exec-MsiSql $db "INSERT INTO ``FeatureComponents`` (``Feature_``, ``Component_``) VALUES ('Complete', 'CompEnv')"

    # Clean folder removal on uninstall for all subdirectories
    $rfIdx = 0
    foreach ($d in $directories) {
        if ($d.Id -notin @('TARGETDIR', 'LocalAppDataFolder', 'ProgramsDir')) {
            $rfIdx++
            $rfKey = "RmDir_{0:D3}" -f $rfIdx
            Exec-MsiSql $db "INSERT INTO ``RemoveFile`` (``FileKey``, ``Component_``, ``FileName``, ``DirProperty``, ``InstallMode``) VALUES ('$rfKey', 'CompEnv', NULL, '$($d.Id)', 2)"
        }
    }

    # Media table pointing to embedded #blume.cab stream
    Exec-MsiSql $db "INSERT INTO ``Media`` (``DiskId``, ``LastSequence``, ``DiskPrompt``, ``Cabinet``, ``VolumeLabel``, ``Source``) VALUES (1, $($fileSpecs.Count), NULL, '#blume.cab', NULL, NULL)"

    # Standard InstallExecuteSequence
    $execSeq = @(
        @('CostInitialize',           800),
        @('FileCost',                 900),
        @('CostFinalize',            1000),
        @('InstallValidate',         1400),
        @('InstallInitialize',       1500),
        @('ProcessComponents',       1600),
        @('UnpublishFeatures',       1800),
        @('RemoveRegistryValues',    2600),
        @('RemoveEnvironmentStrings',3300),
        @('RemoveFiles',             3500),
        @('RemoveFolders',           3600),
        @('CreateFolders',           3700),
        @('InstallFiles',            4000),
        @('WriteRegistryValues',     5000),
        @('WriteEnvironmentStrings', 5200),
        @('RegisterUser',            6000),
        @('RegisterProduct',         6100),
        @('PublishFeatures',         6300),
        @('PublishProduct',          6400),
        @('InstallFinalize',         6600)
    )
    foreach ($item in $execSeq) {
        Exec-MsiSql $db "INSERT INTO ``InstallExecuteSequence`` (``Action``, ``Condition``, ``Sequence``) VALUES ('$($item[0])', NULL, $($item[1]))"
    }

    # Standard InstallUISequence
    $uiSeq = @(
        @('CostInitialize', 800),
        @('FileCost',       900),
        @('CostFinalize',  1000),
        @('ExecuteAction', 1300)
    )
    foreach ($item in $uiSeq) {
        Exec-MsiSql $db "INSERT INTO ``InstallUISequence`` (``Action``, ``Condition``, ``Sequence``) VALUES ('$($item[0])', NULL, $($item[1]))"
    }

    # Standard AdminExecuteSequence & AdminUISequence (supports msiexec /a extraction)
    $adminSeq = @(
        @('CostInitialize',      800),
        @('FileCost',            900),
        @('CostFinalize',       1000),
        @('InstallValidate',    1400),
        @('InstallInitialize',  1500),
        @('InstallAdminPackage',3900),
        @('InstallFiles',       4000),
        @('InstallFinalize',    6600)
    )
    foreach ($item in $adminSeq) {
        Exec-MsiSql $db "INSERT INTO ``AdminExecuteSequence`` (``Action``, ``Condition``, ``Sequence``) VALUES ('$($item[0])', NULL, $($item[1]))"
    }
    foreach ($item in $uiSeq) {
        Exec-MsiSql $db "INSERT INTO ``AdminUISequence`` (``Action``, ``Condition``, ``Sequence``) VALUES ('$($item[0])', NULL, $($item[1]))"
    }

    # Embed blume.cab into MSI _Streams table via canonical View.Modify(msiViewModifyInsert = 1)
    $streamRec = $installer.GetType().InvokeMember('CreateRecord', 'InvokeMethod', $null, $installer, ([object[]]@([int]2)))
    $null = $streamRec.GetType().InvokeMember('StringData', 'SetProperty', $null, $streamRec, ([object[]]@([int]1, [string]'blume.cab')))
    $null = $streamRec.GetType().InvokeMember('SetStream', 'InvokeMethod', $null, $streamRec, ([object[]]@([int]2, [string]$cabPath)))
    $streamView = $db.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $db, ([object[]]@("SELECT ``Name``, ``Data`` FROM ``_Streams``")))
    $null = $streamView.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $streamView, $null)
    $null = $streamView.GetType().InvokeMember('Modify', 'InvokeMethod', $null, $streamView, ([object[]]@([int]1, $streamRec)))
    $null = $streamView.GetType().InvokeMember('Close', 'InvokeMethod', $null, $streamView, $null)
    [System.Runtime.InteropServices.Marshal]::ReleaseComObject($streamView) | Out-Null
    [System.Runtime.InteropServices.Marshal]::ReleaseComObject($streamRec) | Out-Null

    # Populate SummaryInformation stream (mandatory for Windows Installer 5.0 x64!)
    $sum = $db.GetType().InvokeMember('SummaryInformation', 'GetProperty', $null, $db, ([object[]]@([int]20)))
    $sumProps = @(
        @([int]1,  [int]1252),
        @([int]2,  [string]'Blume Programming Language Installer'),
        @([int]3,  [string]"Blume $Version (x64)"),
        @([int]4,  [string]'Blume Language Project'),
        @([int]5,  [string]'Installer,Blume,Compiler,Swift,Kotlin,C-free'),
        @([int]6,  [string]"Blume $Version - Swift/Kotlin-influenced, self-hosted, embedded, universal, and strictly C-free"),
        @([int]7,  [string]'x64;1033'),
        @([int]9,  [string](New-UpperGuid)),
        @([int]14, [int]500),
        @([int]15, [int]2),
        @([int]18, [string]'Blume Native MSI Builder'),
        @([int]19, [int]2)
    )
    foreach ($sp in $sumProps) {
        $null = $sum.GetType().InvokeMember('Property', 'SetProperty', $null, $sum, ([object[]]@($sp[0], $sp[1])))
    }
    $null = $sum.GetType().InvokeMember('Persist', 'InvokeMethod', $null, $sum, $null)
    [System.Runtime.InteropServices.Marshal]::ReleaseComObject($sum) | Out-Null

    # Commit MSI database
    $null = Invoke-ComMethod $db 'Commit' $null
    [System.Runtime.InteropServices.Marshal]::ReleaseComObject($db) | Out-Null
    [System.Runtime.InteropServices.Marshal]::ReleaseComObject($installer) | Out-Null

    $msiInfo = Get-Item $OutputPath
    $msiMB = [math]::Round($msiInfo.Length / 1MB, 2)
    Write-Host "  -> Built $OutputPath ($msiMB MB)" -ForegroundColor Green
    Write-Host "`nInstall silently:  msiexec /i `"$OutputPath`" /qn" -ForegroundColor Cyan
    Write-Host "Install with UI:   msiexec /i `"$OutputPath`"" -ForegroundColor Cyan
    Write-Host "Uninstall cleanly: msiexec /x `"$OutputPath`" /qn" -ForegroundColor Cyan
} finally {
    if (Test-Path $tmpDir) { Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
}
