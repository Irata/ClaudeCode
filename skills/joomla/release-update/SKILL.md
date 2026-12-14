---
name: release-update
description: Stage a Joomla extension release for its update server — build the zip if this version has none, verify version, changelog and URLs, and write the update XML, changelog and zip to the local staging folder ready to upload
disable-model-invocation: true
argument-hint: <extension, e.g. plg_user_example | com_example | pkg_example> [--force]
---

# Release Update

Stage one extension's release for Joomla's update server. The rules — manifest
elements, file formats, packages, what is refused and why — are in
`includes/joomla-update-server.md`. This skill runs them; it does not restate them.

Nothing is uploaded. The output is a folder to FTP by hand.

## Arguments

`$ARGUMENTS` is the full extension name — the name of its `Phing/<ext>.xml` build
file. With none, list the repository's `Phing/*.xml` (leaving out `com_example.xml`
and `plg_type_example.xml`) and ask which.

`--force` is passed to the script only when the user says this version was never
uploaded. Never add it to get past a refusal.

## Steps

### 1. Read the project's Update Server settings

From the project `CLAUDE.md`, section **Update Server**: the server base URL and the
staging directory. Started inside a repository rather than a project, read
`UPDATE_SERVER_URL` and `UPDATE_STAGING_DIR` from `E:\repositories\ClaudeCode\config.bat`
instead — the script does the same. If neither has them, stop and say so:
re-running `init_joomla_project.bat` on the project adds the section, and
`config.bat.example` shows the two lines.

### 2. Find the manifest and check it is enabled

Find the manifest the build file reads (`xmlproperty file=…`). It must have
`<changelogurl>` and `<updateservers>` pointing at `{base}/{ext}/{ext}-….xml`, and
`Updates/{ext}-update.xml` and `Updates/{ext}-changelog.xml` must exist.

If any of this is missing, the extension is not enabled yet. Follow *Enabling an
Existing Extension* in the include — which starts with a version bump — and say what
was added. Do not stage the current, already-released version under a new URL.

For a package member (another manifest's `<files>` lists it), release the
package, not the member.

### 3. Check the changelog block

`Updates/{ext}-changelog.xml` must have a block for the manifest version with
items that describe the release for a site administrator. If the block is empty,
draft items from the commits since the previous version (`git log`, the
`[V.R.M]` commit suffixes) and show them for confirmation before writing — a
changelog is not invented.

For a package this step is skipped: the script generates the block.

### 4. Build only if needed

The zip is `{build dir}\{ext}.{version}.zip`. If it exists, reuse it — never rebuild
a released version (see *Rebuild Only What Changed* in `joomla-build-agent`). If
not, run the extension's build file:

```bash
phing -f Phing/<ext>.xml build
```

A legacy build file with a hardcoded `version` property is converted to the
manifest-read pattern first.

### 5. Stage

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File E:\repositories\ClaudeCode\scripts\Publish-JoomlaUpdate.ps1 -Manifest <manifest> [-StagingDir <dir>]
```

Pass `-StagingDir` from the CLAUDE.md value when `config.bat` might not have it.
Run with `-WhatIf` first when anything about the extension changed this session.

A refusal is the answer, not an obstacle: report it and fix the cause (bump, rebuild,
fill the changelog, correct the URL).

### 6. Report

- Extension, version, element/type/client/folder as the script printed them
- Whether the zip was built now or reused, and its date
- The upload list, in the script's order — zip first, update XML last
- Any repository file the script wrote (a package changelog): it is committed with
  the release, under the package's scope
- Warnings, verbatim
