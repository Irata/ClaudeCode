<#
.SYNOPSIS
    Puts the Update Server section into a project's CLAUDE.md.

.DESCRIPTION
    Called by init_joomla_project.bat. The section text is
    templates\CLAUDE.md.update-server-section, with {{UPDATE_SERVER_URL}} and
    {{UPDATE_STAGING_DIR}} filled in.

      - A CLAUDE.md fresh from a template holds {{UPDATE_SERVER_SECTION}}: the
        section replaces it, where the template placed it.
      - A CLAUDE.md that was kept, and has no "## Update Server" heading, gets the
        section appended. This is how an existing project is retro-fitted: re-run
        the init script and keep the file.
      - A CLAUDE.md that already has the heading is left as it is. Its values are
        the project's to change.

    Prints one word - inserted, appended, present or skipped - for the batch file.

.PARAMETER ClaudeMd
    The CLAUDE.md to update.

.PARAMETER Url
    The update server base URL. Empty skips the section, and removes the
    placeholder so it is not left in the file.

.PARAMETER StagingDir
    The local folder mirroring the update server.

.NOTES
    ASCII only: Windows PowerShell 5.1 reads a script without a byte-order mark as
    ANSI.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string] $ClaudeMd,

    [string] $Url,

    [string] $StagingDir
)

$ErrorActionPreference = 'Stop'

$sectionFile = Join-Path (Split-Path -Parent $PSScriptRoot) 'templates\CLAUDE.md.update-server-section'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$text = [System.IO.File]::ReadAllText($ClaudeMd, $utf8)
$placeholder = '{{UPDATE_SERVER_SECTION}}'

if (-not $Url) {
    if ($text.Contains($placeholder)) {
        $text = [regex]::Replace($text, '(\r?\n)?' + [regex]::Escape($placeholder) + '\r?\n?', '')
        [System.IO.File]::WriteAllText($ClaudeMd, $text, $utf8)
    }
    Write-Output 'skipped'
    exit 0
}

$section = [System.IO.File]::ReadAllText($sectionFile, $utf8).TrimEnd()
$section = $section.Replace('{{UPDATE_SERVER_URL}}', $Url.TrimEnd('/')).Replace('{{UPDATE_STAGING_DIR}}', $StagingDir.TrimEnd('\'))

if ($text.Contains($placeholder)) {
    $text = $text.Replace($placeholder, $section)
    $state = 'inserted'
} elseif ($text -notmatch '(?m)^## Update Server\s*$') {
    $text = $text.TrimEnd() + "`n`n" + $section + "`n"
    $state = 'appended'
} else {
    Write-Output 'present'
    exit 0
}

[System.IO.File]::WriteAllText($ClaudeMd, $text, $utf8)
Write-Output $state
