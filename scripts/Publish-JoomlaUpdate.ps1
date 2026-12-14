<#
.SYNOPSIS
    Stages a Joomla extension release for its update server: update XML, changelog
    XML and the installation zip, in a local folder that mirrors the remote one.

.DESCRIPTION
    The rules this script enforces are written up in includes\joomla-update-server.md.
    In short, for the extension whose manifest is given:

      1. Reads type, element, client, folder and version from the manifest, and the
         remote folder from its <updateservers><server> URL.
      2. Checks the zip: its file name and the manifest inside it must carry the same
         version as the repository manifest.
      3. Checks the changelog: Updates\{ext}-changelog.xml must hold a block for the
         version, with at least one item. For a package the block is generated
         instead, from the members' own changelogs, and written back to the repo.
      4. Writes {StagingDir}\{ext}\{ext}-update.xml from Updates\{ext}-update.xml,
         setting every element that is a fact rather than a decision (element, type,
         client, folder, version, changelogurl, downloadurl, sha512).
      5. Copies the changelog and the zip beside it. For a package, each member's
         changelog goes to that member's own folder.

    It never uploads anything and never needs credentials. Upload the staged folder
    by hand: the zip first, the update XML last.

    A released version is never replaced: a different zip of the same version already
    staged stops the run. An identical one is left alone.

.PARAMETER Manifest
    The extension's manifest XML in the repository, e.g.
    E:\repositories\Foo\admin\com_foo\foo.xml or ...\plugins\user\bar\bar.xml.

.PARAMETER Zip
    The built installation zip. Defaults to {BuildDir}\{ext}.{version}.zip, the name
    the Phing templates produce.

.PARAMETER BuildDir
    Where Phing writes zips. Defaults to BUILD_DIR in config.bat, then
    E:\Extensions\install_files.

.PARAMETER StagingDir
    The local mirror of the update server. Defaults to UPDATE_STAGING_DIR in
    config.bat.

.PARAMETER UpdatesDir
    The repository folder holding {ext}-update.xml and {ext}-changelog.xml. Defaults
    to Updates\ at the root of the git repository containing the manifest.

.PARAMETER Force
    Replace a different zip of the same version that is already staged. Only for a
    version that has not been uploaded yet - a released version is bumped, not
    replaced.

.PARAMETER Regenerate
    Package only: rebuild the generated items in this version's changelog block
    instead of keeping the ones already there.

.EXAMPLE
    powershell -File scripts\Publish-JoomlaUpdate.ps1 -Manifest E:\repositories\Foo\plugins\user\bar\bar.xml -WhatIf

.NOTES
    ASCII only: Windows PowerShell 5.1 reads a script without a byte-order mark as
    ANSI.

    Two PowerShell XML traps this script works around:
      - An XmlDocument or XmlElement returned from a function is enumerated into its
        child nodes; hence "return ,$doc".
      - $node.Name returns the text of a child <name> element when there is one (a
        manifest always has one), not the node's own name; hence $node.get_Name().
#>

[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [string] $Manifest,

    [string] $Zip,

    [string] $BuildDir,

    [string] $StagingDir,

    [string] $UpdatesDir,

    [switch] $Force,

    [switch] $Regenerate
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:Warnings = New-Object System.Collections.Generic.List[string]
$script:Changed = New-Object System.Collections.Generic.List[string]

function Write-Status {
    param([string] $Message, [string] $Colour = 'Gray')
    Write-Host $Message -ForegroundColor $Colour
}

function Stop-Release {
    param([string] $Message)
    Write-Status ''
    Write-Status "Refused: $Message" 'Red'
    Write-Status 'Nothing was staged.' 'Red'
    exit 1
}

function Add-Warning {
    param([string] $Message)
    $script:Warnings.Add($Message)
}

function Read-XmlFile {
    param([string] $Path)
    $doc = New-Object System.Xml.XmlDocument
    $doc.PreserveWhitespace = $false
    try {
        $doc.Load($Path)
    } catch {
        Stop-Release "$Path is not valid XML: $($_.Exception.Message)"
    }
    return ,$doc
}

function Save-XmlFile {
    param([System.Xml.XmlDocument] $Doc, [string] $Path)
    $settings = New-Object System.Xml.XmlWriterSettings
    $settings.Indent = $true
    $settings.IndentChars = '    '
    $settings.Encoding = New-Object System.Text.UTF8Encoding($false)
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $writer = [System.Xml.XmlWriter]::Create($Path, $settings)
    try { $Doc.Save($writer) } finally { $writer.Close() }
}

function Get-ChildText {
    param([System.Xml.XmlNode] $Node, [string] $Name)
    $child = $Node.SelectSingleNode($Name)
    if ($null -eq $child) { return '' }
    return $child.InnerText.Trim()
}

function ConvertTo-Cmd {
    # Joomla's InputFilter 'cmd': letters, digits, underscore, dot, dash.
    param([string] $Text)
    return (($Text.ToLowerInvariant()) -replace '[^a-z0-9_.\-]', '')
}

function Compare-Version {
    param([string] $A, [string] $B)
    $pa = @($A.Split('.') | ForEach-Object { [int]($_ -replace '[^0-9].*$', '0') })
    $pb = @($B.Split('.') | ForEach-Object { [int]($_ -replace '[^0-9].*$', '0') })
    $n = [Math]::Max($pa.Count, $pb.Count)
    for ($i = 0; $i -lt $n; $i++) {
        $x = 0; $y = 0
        if ($i -lt $pa.Count) { $x = $pa[$i] }
        if ($i -lt $pb.Count) { $y = $pb[$i] }
        if ($x -lt $y) { return -1 }
        if ($x -gt $y) { return 1 }
    }
    return 0
}

function Get-RepoRoot {
    param([string] $Path)
    # The repository root: the nearest folder holding .git, or - for a repository
    # not under git yet - the nearest holding Phing, as every extension repo does.
    $dir = Split-Path -Parent $Path
    while ($dir) {
        if (Test-Path -LiteralPath (Join-Path $dir '.git')) { return $dir }
        if (Test-Path -LiteralPath (Join-Path $dir 'Phing') -PathType Container) { return $dir }
        $parent = Split-Path -Parent $dir
        if ($parent -eq $dir) { break }
        $dir = $parent
    }
    return $null
}

# Reads what Joomla would record for this manifest. $Doc is an already-parsed
# manifest; $Path is used for the plugin/module fallback element.
function Get-ExtensionInfo {
    param([System.Xml.XmlDocument] $Doc, [string] $Path)

    $root = $Doc.DocumentElement
    if ($null -eq $root -or $root.get_Name() -ne 'extension') { return $null }

    $type = $root.GetAttribute('type')
    $base = [System.IO.Path]::GetFileNameWithoutExtension($Path).ToLowerInvariant()
    $info = [ordered]@{
        Type         = $type
        Element      = ''
        Client       = 'site'
        Folder       = ''
        Name         = ''
        Version      = (Get-ChildText $root 'version')
        Path         = $Path
        ServerUrl    = ''
        ServerCount  = 0
        ChangelogUrl = (Get-ChildText $root 'changelogurl')
        Doc          = $Doc
    }

    $servers = $root.SelectNodes('updateservers/server')
    $info.ServerCount = $servers.Count
    if ($servers.Count -gt 0) { $info.ServerUrl = $servers[0].InnerText.Trim() }

    switch ($type) {
        'component' {
            $el = ConvertTo-Cmd (Get-ChildText $root 'name')
            if (-not $el.StartsWith('com_')) { $el = 'com_' + $el }
            $info.Element = $el
            $info.Name = $el
            $info.Client = 'administrator'
        }
        'plugin' {
            $el = ''
            $node = $root.SelectSingleNode('files/*[@plugin]')
            if ($null -ne $node) { $el = $node.GetAttribute('plugin') }
            if (-not $el) { $el = $base }
            $group = $root.GetAttribute('group')
            $info.Element = $el.ToLowerInvariant()
            $info.Folder = $group
            $info.Name = "plg_${group}_$($info.Element)"
        }
        'module' {
            $el = ''
            $node = $root.SelectSingleNode('files/*[@module]')
            if ($null -ne $node) { $el = $node.GetAttribute('module') }
            if (-not $el) { $el = $base }
            $info.Element = $el.ToLowerInvariant()
            $info.Name = $info.Element
            $client = $root.GetAttribute('client')
            if ($client) { $info.Client = $client }
        }
        'library' {
            $lib = Get-ChildText $root 'libraryname'
            if (-not $lib) { $lib = $base }
            $info.Element = $lib
            $info.Name = 'lib_' + ($lib.ToLowerInvariant() -replace '[/\\]', '_')
        }
        'package' {
            $pkg = ConvertTo-Cmd (Get-ChildText $root 'packagename')
            if (-not $pkg) { $pkg = $base -replace '^pkg_', '' }
            $info.Element = 'pkg_' + $pkg
            $info.Name = $info.Element
        }
        default { return $null }
    }

    return [pscustomobject]$info
}

function Find-RepoManifests {
    param([string] $Root)
    $skip = '\\(\.git|vendor|node_modules|Phing|Updates|media|tmpl|forms|layouts|sql|language)\\'
    $found = @()
    foreach ($file in Get-ChildItem -LiteralPath $Root -Recurse -File -Filter '*.xml' -ErrorAction SilentlyContinue) {
        if ($file.FullName -match $skip) { continue }
        $doc = New-Object System.Xml.XmlDocument
        try { $doc.Load($file.FullName) } catch { continue }
        $info = Get-ExtensionInfo $doc $file.FullName
        if ($null -ne $info) { $found += $info }
    }
    return $found
}

# Validates that a manifest URL is {base}/{ext}/{ext}-{suffix}.xml and returns {base}/{ext}.
function Get-RemoteFolder {
    param([string] $Url, [string] $Ext, [string] $Suffix, [string] $What)
    $pattern = '^(https?://.+)/' + [regex]::Escape($Ext) + '/' + [regex]::Escape("$Ext-$Suffix.xml") + '$'
    if ($Url -notmatch $pattern) {
        Stop-Release "$What is '$Url'; expected {UPDATE_SERVER_URL}/$Ext/$Ext-$Suffix.xml."
    }
    return "$($Matches[1])/$Ext"
}

function Get-ChangelogBlock {
    param([System.Xml.XmlDocument] $Doc, [string] $Version)
    foreach ($block in $Doc.DocumentElement.SelectNodes('changelog')) {
        if ((Compare-Version (Get-ChildText $block 'version') $Version) -eq 0) { return ,$block }
    }
    return $null
}

$script:Sections = @('security', 'fix', 'language', 'addition', 'change', 'remove', 'note')

function Get-BlockItemCount {
    param([System.Xml.XmlNode] $Block)
    $n = 0
    foreach ($s in $script:Sections) {
        foreach ($item in $Block.SelectNodes("$s/item")) {
            if ($item.InnerText.Trim()) { $n++ }
        }
    }
    return $n
}

function Add-BlockItem {
    param([System.Xml.XmlNode] $Block, [string] $Section, [string] $Text)
    $doc = $Block.OwnerDocument
    $sec = $Block.SelectSingleNode($Section)
    if ($null -eq $sec) {
        $sec = $doc.CreateElement($Section)
        # Keep the fixed section order Joomla documents.
        $after = $null
        foreach ($s in $script:Sections) {
            if ($s -eq $Section) { break }
            $n = $Block.SelectSingleNode($s)
            if ($null -ne $n) { $after = $n }
        }
        if ($null -eq $after) { $after = $Block.SelectSingleNode('version') }
        if ($null -eq $after) { [void]$Block.AppendChild($sec) } else { [void]$Block.InsertAfter($sec, $after) }
    }
    $item = $doc.CreateElement('item')
    $item.InnerText = $Text
    [void]$sec.AppendChild($item)
}

function Read-ZipManifestVersion {
    param([string] $ZipPath)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        foreach ($entry in $archive.Entries) {
            if ($entry.FullName -match '[/\\]' -or $entry.Name -notmatch '\.xml$') { continue }
            $reader = New-Object System.IO.StreamReader($entry.Open())
            try { $text = $reader.ReadToEnd() } finally { $reader.Close() }
            $doc = New-Object System.Xml.XmlDocument
            try { $doc.LoadXml($text) } catch { continue }
            if ($doc.DocumentElement -and $doc.DocumentElement.get_Name() -eq 'extension') {
                return (Get-ChildText $doc.DocumentElement 'version')
            }
        }
    } finally {
        $archive.Dispose()
    }
    return $null
}

function Get-Sha512 {
    # .NET rather than Get-FileHash: under -WhatIf, Get-FileHash skips reading the
    # file and returns nothing. Hashing changes nothing, so it always runs.
    param([string] $Path)
    $sha = [System.Security.Cryptography.SHA512]::Create()
    $stream = [System.IO.File]::OpenRead($Path)
    try { $bytes = $sha.ComputeHash($stream) } finally { $stream.Dispose(); $sha.Dispose() }
    return (($bytes | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Copy-Staged {
    param([string] $Source, [string] $Destination)
    if ($PSCmdlet.ShouldProcess($Destination, "Copy $Source")) {
        $dir = Split-Path -Parent $Destination
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        Copy-Item -LiteralPath $Source -Destination $Destination -Force
    }
}

# --- Configuration --------------------------------------------------------

$sharedDir = Split-Path -Parent $PSScriptRoot
$config = @{}
$configPath = Join-Path $sharedDir 'config.bat'
if (Test-Path -LiteralPath $configPath) {
    foreach ($line in Get-Content -LiteralPath $configPath) {
        if ($line -match '^\s*SET\s+(\w+)\s*=\s*(.+?)\s*$') { $config[$Matches[1]] = $Matches[2] }
    }
}

if (-not (Test-Path -LiteralPath $Manifest -PathType Leaf)) { Stop-Release "manifest not found: $Manifest" }
$Manifest = (Resolve-Path -LiteralPath $Manifest).Path

if (-not $StagingDir) { $StagingDir = $config['UPDATE_STAGING_DIR'] }
if (-not $StagingDir) { Stop-Release 'pass -StagingDir, or set UPDATE_STAGING_DIR in config.bat.' }
if (-not $BuildDir) { $BuildDir = $config['BUILD_DIR'] }
if (-not $BuildDir) { $BuildDir = 'E:\Extensions\install_files' }

$repoRoot = Get-RepoRoot $Manifest
if (-not $UpdatesDir) {
    if (-not $repoRoot) { Stop-Release "no repository root (.git or Phing) above $Manifest; pass -UpdatesDir." }
    $UpdatesDir = Join-Path $repoRoot 'Updates'
}

# --- The extension ----------------------------------------------------------

$ext = Get-ExtensionInfo (Read-XmlFile $Manifest) $Manifest
if ($null -eq $ext) { Stop-Release "$Manifest is not a component, plugin, module, library or package manifest." }
if (-not $ext.Version) { Stop-Release "$Manifest has no <version>." }
if ($ext.Version -notmatch '^\d+(\.\d+)*([-+][0-9A-Za-z.]+)?$') {
    Stop-Release "$Manifest has version '$($ext.Version)', a build-time token rather than a version. The manifest must carry its real version: a package whose version is written in at build time cannot be released by this script until its manifest holds the version itself."
}

Write-Status "Releasing $($ext.Name) $($ext.Version) ($($ext.Type))" 'Cyan'

if ($ext.ServerCount -eq 0) { Stop-Release "$Manifest has no <updateservers><server>. See includes\joomla-update-server.md, 'Manifest Elements'." }
if ($ext.ServerCount -gt 1) { Add-Warning "Manifest lists $($ext.ServerCount) update servers; only the first is staged." }
if (-not $ext.ChangelogUrl) { Stop-Release "$Manifest has no <changelogurl>." }

$remote = Get-RemoteFolder $ext.ServerUrl $ext.Name 'update' '<updateservers><server>'
$remoteCl = Get-RemoteFolder $ext.ChangelogUrl $ext.Name 'changelog' '<changelogurl>'
if ($remote -ne $remoteCl) { Stop-Release "<changelogurl> and <server> point at different folders: $remoteCl, $remote." }

# --- The zip ----------------------------------------------------------------

if (-not $Zip) { $Zip = Join-Path $BuildDir "$($ext.Name).$($ext.Version).zip" }
if (-not (Test-Path -LiteralPath $Zip -PathType Leaf)) { Stop-Release "zip not found: $Zip. Build it first (Phing\$($ext.Name).xml)." }
$Zip = (Resolve-Path -LiteralPath $Zip).Path
$zipName = Split-Path -Leaf $Zip

if ($zipName -notmatch [regex]::Escape($ext.Version) + '\.zip$') {
    Stop-Release "zip name $zipName does not end in $($ext.Version).zip."
}
$innerVersion = Read-ZipManifestVersion $Zip
if (-not $innerVersion) { Stop-Release "no extension manifest at the root of $zipName." }
if ((Compare-Version $innerVersion $ext.Version) -ne 0) {
    Stop-Release "the manifest inside $zipName says $innerVersion; the repository says $($ext.Version). Rebuild."
}

$hash = (Get-Sha512 $Zip)

# --- Update XML template ----------------------------------------------------

$updateTemplate = Join-Path $UpdatesDir "$($ext.Name)-update.xml"
if (-not (Test-Path -LiteralPath $updateTemplate)) { Stop-Release "missing $updateTemplate. Copy templates\Updates\ext_example-update.xml." }
$templateRaw = Get-Content -LiteralPath $updateTemplate -Raw
if ($templateRaw -match '\{\{[A-Z_]+\}\}') { Stop-Release "$updateTemplate still has {{PLACEHOLDER}} values." }
$tpl = Read-XmlFile $updateTemplate
$tplUpdate = $tpl.DocumentElement.SelectSingleNode('update')
if ($null -eq $tplUpdate) { Stop-Release "$updateTemplate has no <update> element." }
if (-not (Get-ChildText $tplUpdate 'name')) { Stop-Release "$updateTemplate has no <name>." }
$tp = $tplUpdate.SelectSingleNode('targetplatform')
if ($null -eq $tp) { Stop-Release "$updateTemplate has no <targetplatform>." }
$tpVersion = $tp.GetAttribute('version')
foreach ($alt in ($tpVersion.Trim('()') -split '\|')) {
    if ($alt -notmatch '\\\.') {
        Add-Warning "targetplatform alternative '$alt' does not stop at a dot; '/^$tpVersion/' may match unintended Joomla versions."
    }
}

# --- Changelog --------------------------------------------------------------

$changelogPath = Join-Path $UpdatesDir "$($ext.Name)-changelog.xml"
$memberStaging = @()

if ($ext.Type -eq 'package') {
    if (-not $repoRoot) { Stop-Release 'a package needs its repository root (.git or Phing) to find the member manifests.' }
    $all = Find-RepoManifests $repoRoot
    $members = @()
    foreach ($file in $ext.Doc.DocumentElement.SelectNodes('files/file')) {
        $ftype = $file.GetAttribute('type')
        $id = $file.GetAttribute('id')
        # if/elseif, not switch: 'continue' inside a switch only leaves the switch.
        if ($ftype -eq 'component') {
            $mname = $id.ToLowerInvariant(); if (-not $mname.StartsWith('com_')) { $mname = 'com_' + $mname }
        } elseif ($ftype -eq 'plugin') {
            $mname = "plg_$($file.GetAttribute('group'))_$($id.ToLowerInvariant())"
        } elseif ($ftype -eq 'module') {
            $mname = $id.ToLowerInvariant()
        } elseif ($ftype -eq 'library') {
            $mname = 'lib_' + ($id.ToLowerInvariant() -replace '[/\\]', '_')
        } else {
            Add-Warning "package member '$id' of type '$ftype' is not checked."
            continue
        }
        $m = @($all | Where-Object { $_.Name -eq $mname })
        if ($m.Count -eq 0) { Stop-Release "package member ${mname}: no manifest for it found under $repoRoot." }
        if ($m.Count -gt 1) { Add-Warning "package member ${mname}: $($m.Count) manifests found; using $($m[0].Path)." }
        $members += $m[0]
    }
    if ($members.Count -eq 0) { Stop-Release "$Manifest lists no members under <files>." }

    foreach ($m in $members) {
        if ($m.ServerCount -gt 0) {
            Stop-Release "$($m.Name) has its own <updateservers> ($($m.Path)). Package members must not: remove it and bump that member."
        }
    }

    if (Test-Path -LiteralPath $changelogPath) {
        $cl = Read-XmlFile $changelogPath
    } else {
        $cl = New-Object System.Xml.XmlDocument
        [void]$cl.AppendChild($cl.CreateXmlDeclaration('1.0', 'utf-8', $null))
        [void]$cl.AppendChild($cl.CreateElement('changelogs'))
    }

    # Previous package version: the newest older block carrying generated "Includes" notes.
    $previous = @{}
    $prevVersion = $null
    foreach ($block in $cl.DocumentElement.SelectNodes('changelog')) {
        $bv = Get-ChildText $block 'version'
        if ((Compare-Version $bv $ext.Version) -ge 0) { continue }
        if ($prevVersion -and (Compare-Version $bv $prevVersion) -le 0) { continue }
        $map = @{}
        foreach ($item in $block.SelectNodes('note/item')) {
            if ($item.InnerText.Trim() -match '^Includes (\S+) (\S+)') { $map[$Matches[1]] = $Matches[2] }
        }
        if ($map.Count -gt 0) { $previous = $map; $prevVersion = $bv }
    }

    $block = Get-ChangelogBlock $cl $ext.Version
    $hasGenerated = $false
    if ($null -ne $block) {
        foreach ($item in $block.SelectNodes('note/item')) { if ($item.InnerText.Trim() -like 'Includes *') { $hasGenerated = $true } }
    }

    if ($null -ne $block -and $hasGenerated -and -not $Regenerate) {
        Write-Status "  Package changelog block $($ext.Version) already generated; kept (use -Regenerate to rebuild it)."
    } else {
        if ($null -eq $block) {
            $block = $cl.CreateElement('changelog')
            foreach ($pair in @(@('element', $ext.Element), @('type', 'package'), @('version', $ext.Version))) {
                $e = $cl.CreateElement($pair[0]); $e.InnerText = $pair[1]; [void]$block.AppendChild($e)
            }
            $first = $cl.DocumentElement.SelectSingleNode('changelog')
            if ($null -eq $first) { [void]$cl.DocumentElement.AppendChild($block) } else { [void]$cl.DocumentElement.InsertBefore($block, $first) }
        } else {
            # Drop earlier generated items; keep anything written by hand.
            $prefixes = @($members | ForEach-Object { $_.Name + ' ' })
            foreach ($s in $script:Sections) {
                foreach ($item in @($block.SelectNodes("$s/item"))) {
                    $t = $item.InnerText.Trim()
                    $gen = $t -like 'Includes *'
                    foreach ($p in $prefixes) { if ($t.StartsWith($p)) { $gen = $true } }
                    if ($gen) { [void]$item.ParentNode.RemoveChild($item) }
                }
                $sec = $block.SelectSingleNode($s)
                if ($null -ne $sec -and $sec.SelectNodes('item').Count -eq 0) { [void]$block.RemoveChild($sec) }
            }
        }

        foreach ($m in $members) {
            $was = $previous[$m.Name]
            $label = "Includes $($m.Name) $($m.Version)"
            if ($was -and (Compare-Version $was $m.Version) -eq 0) { $label += ' (unchanged)' }
            Add-BlockItem $block 'note' $label
        }

        foreach ($m in $members) {
            $mcPath = Join-Path $UpdatesDir "$($m.Name)-changelog.xml"
            if (-not (Test-Path -LiteralPath $mcPath)) { Add-Warning "$($m.Name) has no $mcPath; its changes are not rolled up."; continue }
            $mc = Read-XmlFile $mcPath
            $was = $previous[$m.Name]
            foreach ($mb in $mc.DocumentElement.SelectNodes('changelog')) {
                $mv = Get-ChildText $mb 'version'
                if ((Compare-Version $mv $m.Version) -gt 0) { continue }
                if ($was) {
                    if ((Compare-Version $mv $was) -le 0) { continue }
                } elseif ((Compare-Version $mv $m.Version) -ne 0) {
                    continue
                }
                foreach ($s in $script:Sections) {
                    foreach ($item in $mb.SelectNodes("$s/item")) {
                        $t = $item.InnerText.Trim()
                        if ($t) { Add-BlockItem $block $s "$($m.Name) ${mv}: $t" }
                    }
                }
            }
        }

        if ($PSCmdlet.ShouldProcess($changelogPath, 'Write generated package changelog block')) {
            Save-XmlFile $cl $changelogPath
        }
        $script:Changed.Add($changelogPath)
    }

    # Members keep their own changelog for the Manage > Changelog button.
    foreach ($m in $members) {
        if (-not $m.ChangelogUrl) { Add-Warning "$($m.Name) has no <changelogurl>; its Changelog button under Manage will be empty."; continue }
        [void](Get-RemoteFolder $m.ChangelogUrl $m.Name 'changelog' "$($m.Name) <changelogurl>")
        $mcPath = Join-Path $UpdatesDir "$($m.Name)-changelog.xml"
        if (-not (Test-Path -LiteralPath $mcPath)) { Stop-Release "$($m.Name) has <changelogurl> but no $mcPath." }
        $mb = Get-ChangelogBlock (Read-XmlFile $mcPath) $m.Version
        if ($null -eq $mb -or (Get-BlockItemCount $mb) -eq 0) { Stop-Release "$mcPath has no items for $($m.Name) $($m.Version)." }
        $memberStaging += [pscustomobject]@{ Source = $mcPath; Name = $m.Name }
    }
} else {
    if (-not (Test-Path -LiteralPath $changelogPath)) { Stop-Release "missing $changelogPath. Copy templates\Updates\ext_example-changelog.xml." }
    $cl = Read-XmlFile $changelogPath
}

$clBlock = Get-ChangelogBlock $cl $ext.Version
if ($null -eq $clBlock) { Stop-Release "$changelogPath has no <changelog> block for $($ext.Version)." }
if ((Get-BlockItemCount $clBlock) -eq 0) { Stop-Release "the $($ext.Version) block in $changelogPath has no items." }

# --- Build the staged update XML ---------------------------------------------

$out = New-Object System.Xml.XmlDocument
[void]$out.AppendChild($out.CreateXmlDeclaration('1.0', 'utf-8', $null))
$updatesEl = $out.CreateElement('updates')
[void]$out.AppendChild($updatesEl)
$u = $out.CreateElement('update')
[void]$updatesEl.AppendChild($u)

$facts = [ordered]@{
    element = $ext.Element
    type    = $ext.Type
    client  = $ext.Client
    folder  = $ext.Folder
    version = $ext.Version
}
$dynamic = @('element', 'type', 'client', 'folder', 'version', 'changelogurl', 'downloads', 'sha512', 'sha256', 'sha384')

function Add-Text {
    param([string] $Name, [string] $Text)
    $e = $out.CreateElement($Name); $e.InnerText = $Text; [void]$u.AppendChild($e)
}
function Add-FromTemplate {
    param([string] $Name)
    foreach ($n in $tplUpdate.SelectNodes($Name)) { [void]$u.AppendChild($out.ImportNode($n, $true)) }
}

Add-FromTemplate 'name'
Add-FromTemplate 'description'
foreach ($k in $facts.Keys) { if ($facts[$k]) { Add-Text $k $facts[$k] } }
Add-Text 'changelogurl' $ext.ChangelogUrl
Add-FromTemplate 'infourl'
$downloads = $out.CreateElement('downloads')
$dl = $out.CreateElement('downloadurl')
$dl.SetAttribute('type', 'full')
$dl.SetAttribute('format', 'zip')
$dl.InnerText = "$remote/$zipName"
[void]$downloads.AppendChild($dl)
[void]$u.AppendChild($downloads)
Add-Text 'sha512' $hash
$placed = @('name', 'description', 'infourl')
foreach ($n in $tplUpdate.ChildNodes) {
    if ($n.NodeType -ne [System.Xml.XmlNodeType]::Element) { continue }
    if ($placed -contains $n.get_Name() -or $dynamic -contains $n.get_Name()) { continue }
    [void]$u.AppendChild($out.ImportNode($n, $true))
}

# --- Stage --------------------------------------------------------------------

$stageDir = Join-Path $StagingDir $ext.Name
$stagedZip = Join-Path $stageDir $zipName
$stagedUpdate = Join-Path $stageDir "$($ext.Name)-update.xml"
$stagedChangelog = Join-Path $stageDir "$($ext.Name)-changelog.xml"

$zipState = 'staged'
if (Test-Path -LiteralPath $stagedZip) {
    $existing = (Get-Sha512 $stagedZip)
    if ($existing -eq $hash) {
        $zipState = 'already staged, identical'
    } elseif (-not $Force) {
        Stop-Release "a different $zipName is already staged in $stageDir. A released version is never replaced - bump it. If this version was never uploaded, rerun with -Force."
    } else {
        $zipState = 'replaced (-Force)'
    }
}

if ($zipState -ne 'already staged, identical') { Copy-Staged $Zip $stagedZip }
if ($PSCmdlet.ShouldProcess($stagedUpdate, 'Write update XML')) { Save-XmlFile $out $stagedUpdate }
Copy-Staged $changelogPath $stagedChangelog

$memberTargets = @()
foreach ($ms in $memberStaging) {
    $target = Join-Path (Join-Path $StagingDir $ms.Name) "$($ms.Name)-changelog.xml"
    Copy-Staged $ms.Source $target
    $memberTargets += [pscustomobject]@{ Local = $target; Remote = "$(($remote -replace '/[^/]+$', ''))/$($ms.Name)/$($ms.Name)-changelog.xml" }
}

# Parse back what was written, so a malformed file is caught here and not by Joomla.
if (-not $WhatIfPreference) {
    foreach ($f in @($stagedUpdate, $stagedChangelog)) { [void](Read-XmlFile $f) }
}

# --- Report -------------------------------------------------------------------

Write-Status ''
if ($WhatIfPreference) { Write-Status "What if: $($ext.Name) $($ext.Version) would be staged in $stageDir (nothing written)" 'Yellow' } else { Write-Status "$($ext.Name) $($ext.Version) staged in $stageDir" 'Green' }
Write-Status "  element=$($ext.Element) type=$($ext.Type) client=$($ext.Client)$(if ($ext.Folder) { " folder=$($ext.Folder)" })"
Write-Status "  zip: $zipState"
Write-Status "  sha512: $hash"
Write-Status ''
Write-Status 'Upload, in this order:' 'Cyan'
Write-Status "  1. $stagedZip"
Write-Status "     -> $remote/$zipName"
$i = 2
foreach ($mt in $memberTargets) {
    Write-Status "  $i. $($mt.Local)"
    Write-Status "     -> $($mt.Remote)"
    $i++
}
Write-Status "  $i. $stagedChangelog"
Write-Status "     -> $remote/$($ext.Name)-changelog.xml"
$i++
Write-Status "  $i. $stagedUpdate   (last: this is what offers the update)"
Write-Status "     -> $($ext.ServerUrl)"

if ($script:Changed.Count -gt 0) {
    Write-Status ''
    Write-Status 'Repository files written (commit them with this release):' 'Yellow'
    foreach ($c in $script:Changed) { Write-Status "  $c" 'Yellow' }
}
if ($script:Warnings.Count -gt 0) {
    Write-Status ''
    Write-Status 'Warnings:' 'Yellow'
    foreach ($w in $script:Warnings) { Write-Status "  $w" 'Yellow' }
}
exit 0
