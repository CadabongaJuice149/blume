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
        @{ Id = 'SpecDir';           Parent = 'INSTALLDIR';        Default = 'spec' },
        @{ Id = 'TestsDir';          Parent = 'INSTALLDIR';        Default = 'tests' },
        @{ Id = 'TestsPassDir';      Parent = 'TestsDir';          Default = 'pass' }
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
    Add-FileSpec (Join-Path $root 'tests\pass\unit_suite.blume') 'TestsPassDir'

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
    # Native Windows Installer Wizard UI tables
    Exec-MsiSql $db "CREATE TABLE ``TextStyle`` (``TextStyle`` CHAR(72) NOT NULL, ``FaceName`` CHAR(32) NOT NULL, ``Size`` SHORT NOT NULL, ``Color`` LONG, ``StyleBits`` SHORT PRIMARY KEY ``TextStyle``)"
    Exec-MsiSql $db "CREATE TABLE ``Dialog`` (``Dialog`` CHAR(72) NOT NULL, ``HCentering`` SHORT NOT NULL, ``VCentering`` SHORT NOT NULL, ``Width`` SHORT NOT NULL, ``Height`` SHORT NOT NULL, ``Attributes`` LONG, ``Title`` CHAR(128) LOCALIZABLE, ``Control_First`` CHAR(50) NOT NULL, ``Control_Default`` CHAR(50), ``Control_Cancel`` CHAR(50) PRIMARY KEY ``Dialog``)"
    Exec-MsiSql $db "CREATE TABLE ``Control`` (``Dialog_`` CHAR(72) NOT NULL, ``Control`` CHAR(50) NOT NULL, ``Type`` CHAR(20) NOT NULL, ``X`` SHORT NOT NULL, ``Y`` SHORT NOT NULL, ``Width`` SHORT NOT NULL, ``Height`` SHORT NOT NULL, ``Attributes`` LONG, ``Property`` CHAR(50), ``Text`` LONGCHAR LOCALIZABLE, ``Control_Next`` CHAR(50), ``Help`` CHAR(50) LOCALIZABLE PRIMARY KEY ``Dialog_``, ``Control``)"
    Exec-MsiSql $db "CREATE TABLE ``ControlEvent`` (``Dialog_`` CHAR(72) NOT NULL, ``Control_`` CHAR(50) NOT NULL, ``Event`` CHAR(50) NOT NULL, ``Argument`` CHAR(255) NOT NULL, ``Condition`` CHAR(255), ``Ordering`` SHORT PRIMARY KEY ``Dialog_``, ``Control_``, ``Event``, ``Argument``, ``Condition``)"
    Exec-MsiSql $db "CREATE TABLE ``EventMapping`` (``Dialog_`` CHAR(72) NOT NULL, ``Control_`` CHAR(50) NOT NULL, ``Event`` CHAR(50) NOT NULL, ``Attribute`` CHAR(50) NOT NULL PRIMARY KEY ``Dialog_``, ``Control_``, ``Event``)"
    Exec-MsiSql $db "CREATE TABLE ``ActionText`` (``Action`` CHAR(72) NOT NULL, ``Description`` CHAR(255) LOCALIZABLE, ``Template`` CHAR(255) LOCALIZABLE PRIMARY KEY ``Action``)"
    Exec-MsiSql $db "CREATE TABLE ``UIText`` (``Key`` CHAR(72) NOT NULL, ``Text`` CHAR(255) LOCALIZABLE PRIMARY KEY ``Key``)"
    Exec-MsiSql $db "CREATE TABLE ``Error`` (``Error`` SHORT NOT NULL, ``Message`` LONGCHAR LOCALIZABLE PRIMARY KEY ``Error``)"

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
        'REBOOT'            = 'ReallySuppress'
        'ARPCOMMENTS'       = 'Blume Compiler Toolchain (Swift/Kotlin/Assembly/LLVM-IR, 0% C)'
        'ARPURLINFOABOUT'   = 'https://github.com/CadabongaJuice149/blume'
        'ARPNOMODIFY'       = '1'
        'DefaultUIFont'     = 'DefaultFont'
        'ErrorDialog'       = 'ErrorDlg'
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

    # =========================================================================
    # Native Interactive Windows Installer Setup Wizard UI
    # =========================================================================
    Exec-MsiSql $db "INSERT INTO ``TextStyle`` (``TextStyle``, ``FaceName``, ``Size``, ``Color``, ``StyleBits``) VALUES ('DefaultFont', 'Segoe UI', 9, 0, 0)"
    Exec-MsiSql $db "INSERT INTO ``TextStyle`` (``TextStyle``, ``FaceName``, ``Size``, ``Color``, ``StyleBits``) VALUES ('TitleFont', 'Segoe UI', 13, 0, 1)"
    Exec-MsiSql $db "INSERT INTO ``TextStyle`` (``TextStyle``, ``FaceName``, ``Size``, ``Color``, ``StyleBits``) VALUES ('BoldFont', 'Segoe UI', 9, 0, 1)"

    # Helper to add controls cleanly
    function Add-MsiCtrl($dlg, $id, $type, $x, $y, $w, $h, $attr, $prop, $text, $next) {
        $pVal = if ($null -eq $prop) { "NULL" } else { "'$prop'" }
        $tVal = if ($null -eq $text) { "NULL" } else { "'" + $text.Replace("'", "''") + "'" }
        $nVal = if ($null -eq $next) { "NULL" } else { "'$next'" }
        Exec-MsiSql $db "INSERT INTO ``Control`` (``Dialog_``, ``Control``, ``Type``, ``X``, ``Y``, ``Width``, ``Height``, ``Attributes``, ``Property``, ``Text``, ``Control_Next``, ``Help``) VALUES ('$dlg', '$id', '$type', $x, $y, $w, $h, $attr, $pVal, $tVal, $nVal, NULL)"
    }
    function Add-MsiEvt($dlg, $ctrl, $ev, $arg, $cond, $ord) {
        Exec-MsiSql $db "INSERT INTO ``ControlEvent`` (``Dialog_``, ``Control_``, ``Event``, ``Argument``, ``Condition``, ``Ordering``) VALUES ('$dlg', '$ctrl', '$ev', '$arg', '$cond', $ord)"
    }

    # --- 1. WelcomeDlg (First-time interactive install wizard) ---
    Exec-MsiSql $db "INSERT INTO ``Dialog`` (``Dialog``, ``HCentering``, ``VCentering``, ``Width``, ``Height``, ``Attributes``, ``Title``, ``Control_First``, ``Control_Default``, ``Control_Cancel``) VALUES ('WelcomeDlg', 50, 50, 370, 230, 3, 'Blume Programming Language $Version Setup', 'InstallBtn', 'InstallBtn', 'CancelBtn')"
    Add-MsiCtrl 'WelcomeDlg' 'Title'       'Text'       20  18 330 24 65539 $null '{\TitleFont}Welcome to Blume Programming Language Setup' $null
    Add-MsiCtrl 'WelcomeDlg' 'TopLine'     'Line'        0  48 370  2     1 $null $null $null
    Add-MsiCtrl 'WelcomeDlg' 'Desc1'       'Text'       20  62 330 34 65539 $null 'This wizard will install Blume 1.0.0 (Swift frontend with Lambda/Omega verifier, Kotlin middle-end/backend with Phi borrow checker, Assembly runtimes, stdlib, and tooling).' $null
    Add-MsiCtrl 'WelcomeDlg' 'Desc2'       'Text'       20 106 330 22 65539 $null '{\BoldFont}Install folder:  {\DefaultFont}[LocalAppDataFolder]Programs\Blume' $null
    Add-MsiCtrl 'WelcomeDlg' 'Desc3'       'Text'       20 128 330 26 65539 $null 'Automatically adds blume.exe to your user PATH and sets BLUME_HOME (no admin rights required).' $null
    Add-MsiCtrl 'WelcomeDlg' 'BottomLine'  'Line'        0 186 370  2     1 $null $null $null
    Add-MsiCtrl 'WelcomeDlg' 'InstallBtn'  'PushButton' 236 198 56 17     3 $null '&Install' 'CancelBtn'
    Add-MsiCtrl 'WelcomeDlg' 'CancelBtn'   'PushButton' 300 198 56 17     3 $null 'Cancel'   'InstallBtn'
    Add-MsiEvt  'WelcomeDlg' 'InstallBtn'  'EndDialog' 'Return' '1' 1
    Add-MsiEvt  'WelcomeDlg' 'CancelBtn'   'EndDialog' 'Exit'   '1' 1

    # --- 2. MaintenanceDlg (Shown when Blume is already installed: Repair / Uninstall) ---
    Exec-MsiSql $db "INSERT INTO ``Dialog`` (``Dialog``, ``HCentering``, ``VCentering``, ``Width``, ``Height``, ``Attributes``, ``Title``, ``Control_First``, ``Control_Default``, ``Control_Cancel``) VALUES ('MaintenanceDlg', 50, 50, 370, 230, 3, 'Blume Programming Language $Version Setup', 'RepairBtn', 'RepairBtn', 'CancelBtn')"
    Add-MsiCtrl 'MaintenanceDlg' 'Title'      'Text'       20  18 330 24 65539 $null '{\TitleFont}Blume Programming Language $Version' $null
    Add-MsiCtrl 'MaintenanceDlg' 'TopLine'    'Line'        0  48 370  2     1 $null $null $null
    Add-MsiCtrl 'MaintenanceDlg' 'Desc'       'Text'       20  66 330 40 65539 $null 'Blume Programming Language is already installed on this computer. Choose Repair to reinstall all files and PATH entries, or Uninstall to remove Blume cleanly.' $null
    Add-MsiCtrl 'MaintenanceDlg' 'BottomLine' 'Line'        0 186 370  2     1 $null $null $null
    Add-MsiCtrl 'MaintenanceDlg' 'RepairBtn'  'PushButton' 172 198 56 17     3 $null '&Repair'    'RemoveBtn'
    Add-MsiCtrl 'MaintenanceDlg' 'RemoveBtn'  'PushButton' 236 198 56 17     3 $null '&Uninstall' 'CancelBtn'
    Add-MsiCtrl 'MaintenanceDlg' 'CancelBtn'  'PushButton' 300 198 56 17     3 $null 'Cancel'     'RepairBtn'
    Add-MsiEvt  'MaintenanceDlg' 'RepairBtn'  'ReinstallMode' 'omus' '1' 1
    Add-MsiEvt  'MaintenanceDlg' 'RepairBtn'  'Reinstall'     'ALL'  '1' 2
    Add-MsiEvt  'MaintenanceDlg' 'RepairBtn'  'EndDialog'     'Return' '1' 3
    Add-MsiEvt  'MaintenanceDlg' 'RemoveBtn'  'Remove'        'ALL'  '1' 1
    Add-MsiEvt  'MaintenanceDlg' 'RemoveBtn'  'EndDialog'     'Return' '1' 2
    Add-MsiEvt  'MaintenanceDlg' 'CancelBtn'  'EndDialog'     'Exit'   '1' 1

    # --- 3. ProgressDlg (Modeless live progress bar during ExecuteAction) ---
    Exec-MsiSql $db "INSERT INTO ``Dialog`` (``Dialog``, ``HCentering``, ``VCentering``, ``Width``, ``Height``, ``Attributes``, ``Title``, ``Control_First``, ``Control_Default``, ``Control_Cancel``) VALUES ('ProgressDlg', 50, 50, 370, 230, 1, 'Blume Programming Language $Version Setup', 'CancelBtn', 'CancelBtn', 'CancelBtn')"
    Add-MsiCtrl 'ProgressDlg' 'Title'       'Text'        20  18 330 24 65539 $null '{\TitleFont}Installing Blume Programming Language...' $null
    Add-MsiCtrl 'ProgressDlg' 'TopLine'     'Line'         0  48 370  2     1 $null $null $null
    Add-MsiCtrl 'ProgressDlg' 'StatusText'  'Text'        20  76 330 18 65539 $null 'Please wait while Windows Installer configures Blume...' $null
    Add-MsiCtrl 'ProgressDlg' 'ProgressBar' 'ProgressBar' 20 102 330 14 65537 $null 'Progress done' $null
    Add-MsiCtrl 'ProgressDlg' 'BottomLine'  'Line'         0 186 370  2     1 $null $null $null
    Add-MsiCtrl 'ProgressDlg' 'CancelBtn'   'PushButton' 300 198  56 17     3 $null 'Cancel' 'CancelBtn'
    Add-MsiEvt  'ProgressDlg' 'CancelBtn'   'EndDialog' 'Exit' '1' 1
    Exec-MsiSql $db "INSERT INTO ``EventMapping`` (``Dialog_``, ``Control_``, ``Event``, ``Attribute``) VALUES ('ProgressDlg', 'ProgressBar', 'SetProgress', 'Progress')"
    Exec-MsiSql $db "INSERT INTO ``EventMapping`` (``Dialog_``, ``Control_``, ``Event``, ``Attribute``) VALUES ('ProgressDlg', 'StatusText', 'ActionText', 'Text')"

    # --- 4. ExitDlg (Completion dialog — sequence -1) ---
    Exec-MsiSql $db "INSERT INTO ``Dialog`` (``Dialog``, ``HCentering``, ``VCentering``, ``Width``, ``Height``, ``Attributes``, ``Title``, ``Control_First``, ``Control_Default``, ``Control_Cancel``) VALUES ('ExitDlg', 50, 50, 370, 230, 3, 'Blume Programming Language $Version Setup', 'FinishBtn', 'FinishBtn', 'FinishBtn')"
    Add-MsiCtrl 'ExitDlg' 'Title'      'Text'       20  18 330 24 65539 $null '{\TitleFont}Setup Complete' $null
    Add-MsiCtrl 'ExitDlg' 'TopLine'    'Line'        0  48 370  2     1 $null $null $null
    Add-MsiCtrl 'ExitDlg' 'Desc1'      'Text'       20  66 330 30 65539 $null 'Blume Programming Language $Version has been successfully configured.' $null
    Add-MsiCtrl 'ExitDlg' 'Desc2'      'Text'       20 104 330 40 65539 $null 'Open a new PowerShell or Terminal window and run:  blume version' $null
    Add-MsiCtrl 'ExitDlg' 'BottomLine' 'Line'        0 186 370  2     1 $null $null $null
    Add-MsiCtrl 'ExitDlg' 'FinishBtn'  'PushButton' 300 198 56 17     3 $null '&Finish' 'FinishBtn'
    Add-MsiEvt  'ExitDlg' 'FinishBtn'  'EndDialog' 'Return' '1' 1

    # --- 5. UserExitDlg (-2), FatalErrorDlg (-3), ErrorDlg ---
    Exec-MsiSql $db "INSERT INTO ``Dialog`` (``Dialog``, ``HCentering``, ``VCentering``, ``Width``, ``Height``, ``Attributes``, ``Title``, ``Control_First``, ``Control_Default``, ``Control_Cancel``) VALUES ('UserExitDlg', 50, 50, 370, 230, 3, 'Blume Setup Cancelled', 'FinishBtn', 'FinishBtn', 'FinishBtn')"
    Add-MsiCtrl 'UserExitDlg' 'Title'     'Text'       20  18 330 24 65539 $null '{\TitleFont}Setup Interrupted' $null
    Add-MsiCtrl 'UserExitDlg' 'Desc'      'Text'       20  66 330 40 65539 $null 'Blume Programming Language setup was cancelled before completion. No changes were made.' $null
    Add-MsiCtrl 'UserExitDlg' 'FinishBtn' 'PushButton' 300 198 56 17     3 $null '&Close' 'FinishBtn'
    Add-MsiEvt  'UserExitDlg' 'FinishBtn' 'EndDialog' 'Exit' '1' 1

    Exec-MsiSql $db "INSERT INTO ``Dialog`` (``Dialog``, ``HCentering``, ``VCentering``, ``Width``, ``Height``, ``Attributes``, ``Title``, ``Control_First``, ``Control_Default``, ``Control_Cancel``) VALUES ('FatalErrorDlg', 50, 50, 370, 230, 3, 'Blume Setup Error', 'FinishBtn', 'FinishBtn', 'FinishBtn')"
    Add-MsiCtrl 'FatalErrorDlg' 'Title'     'Text'       20  18 330 24 65539 $null '{\TitleFont}Setup Ended Prematurely' $null
    Add-MsiCtrl 'FatalErrorDlg' 'Desc'      'Text'       20  66 330 40 65539 $null 'Blume Programming Language setup ended prematurely because of an error.' $null
    Add-MsiCtrl 'FatalErrorDlg' 'FinishBtn' 'PushButton' 300 198 56 17     3 $null '&Close' 'FinishBtn'
    Add-MsiEvt  'FatalErrorDlg' 'FinishBtn' 'EndDialog' 'Exit' '1' 1

    Exec-MsiSql $db "INSERT INTO ``Dialog`` (``Dialog``, ``HCentering``, ``VCentering``, ``Width``, ``Height``, ``Attributes``, ``Title``, ``Control_First``, ``Control_Default``, ``Control_Cancel``) VALUES ('ErrorDlg', 50, 50, 270, 105, 65539, 'Blume Setup Information', 'ErrorText', NULL, NULL)"
    Add-MsiCtrl 'ErrorDlg' 'ErrorText' 'Text'       18 14 234 52 3 $null 'Information text' $null
    Add-MsiCtrl 'ErrorDlg' 'Y'         'PushButton' 100 78 56 17 3 $null '&Yes'    $null
    Add-MsiCtrl 'ErrorDlg' 'N'         'PushButton' 100 78 56 17 3 $null '&No'     $null
    Add-MsiCtrl 'ErrorDlg' 'O'         'PushButton' 100 78 56 17 3 $null '&OK'     $null
    Add-MsiCtrl 'ErrorDlg' 'C'         'PushButton' 100 78 56 17 3 $null '&Cancel' $null
    Add-MsiCtrl 'ErrorDlg' 'A'         'PushButton' 100 78 56 17 3 $null '&Abort'  $null
    Add-MsiCtrl 'ErrorDlg' 'R'         'PushButton' 100 78 56 17 3 $null '&Retry'  $null
    Add-MsiCtrl 'ErrorDlg' 'I'         'PushButton' 100 78 56 17 3 $null '&Ignore' $null
    Add-MsiEvt  'ErrorDlg' 'Y' 'EndDialog' 'ErrorYes'    '1' 1
    Add-MsiEvt  'ErrorDlg' 'N' 'EndDialog' 'ErrorNo'     '1' 1
    Add-MsiEvt  'ErrorDlg' 'O' 'EndDialog' 'ErrorOk'     '1' 1
    Add-MsiEvt  'ErrorDlg' 'C' 'EndDialog' 'ErrorCancel' '1' 1
    Add-MsiEvt  'ErrorDlg' 'A' 'EndDialog' 'ErrorAbort'  '1' 1
    Add-MsiEvt  'ErrorDlg' 'R' 'EndDialog' 'ErrorRetry'  '1' 1
    Add-MsiEvt  'ErrorDlg' 'I' 'EndDialog' 'ErrorIgnore' '1' 1

    # ActionText, UIText, and Error tables
    $actionTexts = @(
        @('InstallFiles',            'Copying Blume toolchain files...',          'File: [1]'),
        @('RemoveFiles',             'Removing Blume files...',                   'File: [1]'),
        @('WriteRegistryValues',     'Writing Blume configuration...',            'Key: [1]'),
        @('WriteEnvironmentStrings', 'Adding Blume to your user PATH...',         'Name: [1]'),
        @('RemoveEnvironmentStrings','Removing Blume from your user PATH...',     'Name: [1]'),
        @('PublishProduct',          'Registering Blume in Windows Installed Apps...', $null)
    )
    foreach ($at in $actionTexts) {
        $tpl = if ($null -eq $at[2]) { "NULL" } else { "'$($at[2])'" }
        Exec-MsiSql $db "INSERT INTO ``ActionText`` (``Action``, ``Description``, ``Template``) VALUES ('$($at[0])', '$($at[1])', $tpl)"
    }
    Exec-MsiSql $db "INSERT INTO ``UIText`` (``Key``, ``Text``) VALUES ('bytes', 'bytes')"
    Exec-MsiSql $db "INSERT INTO ``UIText`` (``Key``, ``Text``) VALUES ('KB', 'KB')"
    Exec-MsiSql $db "INSERT INTO ``UIText`` (``Key``, ``Text``) VALUES ('MB', 'MB')"
    Exec-MsiSql $db "INSERT INTO ``Error`` (``Error``, ``Message``) VALUES (0, '{{Fatal error: }}')"
    Exec-MsiSql $db "INSERT INTO ``Error`` (``Error``, ``Message``) VALUES (1707, 'Installation operation completed successfully.')"
    Exec-MsiSql $db "INSERT INTO ``Error`` (``Error``, ``Message``) VALUES (1708, 'Installation operation failed.')"
    Exec-MsiSql $db "INSERT INTO ``Error`` (``Error``, ``Message``) VALUES (1709, 'Product: [2] -- [3]')"
    Exec-MsiSql $db "INSERT INTO ``Error`` (``Error``, ``Message``) VALUES (1728, 'Configuration completed successfully.')"

    # Full Interactive InstallUISequence
    $uiSeq = @(
        @('FatalErrorDlg',  $null,            -3),
        @('UserExitDlg',    $null,            -2),
        @('ExitDlg',        $null,            -1),
        @('CostInitialize', $null,           800),
        @('FileCost',       $null,           900),
        @('CostFinalize',   $null,          1000),
        @('WelcomeDlg',     'NOT Installed',1200),
        @('MaintenanceDlg', 'Installed',    1250),
        @('ProgressDlg',    $null,          1290),
        @('ExecuteAction',  $null,          1300)
    )
    foreach ($item in $uiSeq) {
        $cond = if ($null -eq $item[1]) { "NULL" } else { "'$($item[1])'" }
        Exec-MsiSql $db "INSERT INTO ``InstallUISequence`` (``Action``, ``Condition``, ``Sequence``) VALUES ('$($item[0])', $cond, $($item[2]))"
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
    foreach ($item in @(@('CostInitialize', 800), @('FileCost', 900), @('CostFinalize', 1000), @('ExecuteAction', 1300))) {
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
