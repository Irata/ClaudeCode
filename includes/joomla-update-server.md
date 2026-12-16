# Joomla Update Server

How an extension tells Joomla where its updates and changelog live, which files are
hosted for it, where they come from, and how a release is staged for upload.

The project's own `CLAUDE.md` holds the two values this file never does — the update
server base URL and the local staging directory — under **Update Server**. This file
is shared publicly, so it carries placeholders only:

- `{UPDATE_SERVER_URL}` — e.g. `https://www.example.com/updates`
- `{UPDATE_STAGING_DIR}` — e.g. `E:\Extensions\updateserver`

## The Pieces

| Piece | Lives in | Written by |
|---|---|---|
| `<changelogurl>` + `<updateservers>` in the manifest | Extension repo, shipped in the zip | Once, when the extension is enabled for updates |
| `Updates/{ext}-update.xml` — static metadata | Extension repo (committed) | Once; edited only when name, description or platform support change |
| `Updates/{ext}-changelog.xml` — one block per version | Extension repo (committed) | `/version-bump` opens the block, each commit adds its items |
| `{ext}.{version}.zip` | Build output (`E:\Extensions\install_files\` or the project's build dir) | Phing |
| Staged `{ext}-update.xml`, `{ext}-changelog.xml`, zip | `{UPDATE_STAGING_DIR}\{ext}\` | `/release-update` (runs `scripts/Publish-JoomlaUpdate.ps1`) |
| Hosted copies | `{UPDATE_SERVER_URL}/{ext}/` | Uploaded by hand (FTP) — the staging folder mirrors the remote one-to-one |

`{ext}` is always the **full extension name** — `com_x`, `plg_{group}_{name}`,
`mod_x`, `lib_x`, `pkg_x` — the same string as the Phing build file's name. It is
used for the remote folder and every file name, so one extension's files can never
collide with another's.

No credentials, hostnames-with-logins or FTP details are ever written to a manifest,
a build file, a skill or this repository.

## Manifest Elements

Add both, conventionally at the end of the manifest just before `</extension>`:

```xml
<changelogurl>{UPDATE_SERVER_URL}/{ext}/{ext}-changelog.xml</changelogurl>
<updateservers>
    <server type="extension" priority="1" name="{Human readable name}">{UPDATE_SERVER_URL}/{ext}/{ext}-update.xml</server>
</updateservers>
```

- The `<server>` URL is the **single source** of the extension's remote folder. The
  release script derives the download URL and the changelog URL from it, and refuses
  to stage if either manifest URL does not follow the `{ext}/{ext}-….xml` pattern.
- Keep the URL on one line. Joomla trims it, but the release script compares it as
  written.
- Joomla records the update site **at install/update time** from the manifest it is
  installing (`plg_extension_joomla`, `processUpdateSites()`). It only ever *adds* or
  refreshes sites: a later version that drops or changes `<updateservers>` does not
  remove the old site. Changing the URL therefore reaches a site only after it
  installs a version carrying the new URL, and the old row stays behind. Choose the
  URL once.
- `<changelogurl>` is independent of `<updateservers>`: it drives the *Changelog*
  button in System → Manage → Extensions for the installed version.

## Update XML

The repo template `Updates/{ext}-update.xml` holds only what a human decides:

```xml
<?xml version="1.0" encoding="utf-8"?>
<updates>
    <update>
        <name>Readable Extension Name</name>
        <description>One line on what it does.</description>
        <infourl title="Readable Extension Name">https://www.example.com/page-about-it</infourl>
        <maintainer>Vendor Name</maintainer>
        <maintainerurl>https://www.example.com/</maintainerurl>
        <targetplatform name="joomla" version="(5\.[2-4]|[67]\.)" />
        <php_minimum>8.3</php_minimum>
        <tags>
            <tag>stable</tag>
        </tags>
    </update>
</updates>
```

The script writes the staged copy, setting the elements that are facts rather than
decisions — so they cannot drift:

| Element | Source |
|---|---|
| `<element>`, `<type>`, `<client>`, `<folder>` | Manifest (see table below) |
| `<version>` | Manifest `<version>` |
| `<changelogurl>` | Manifest `<changelogurl>` |
| `<downloads><downloadurl type="full" format="zip">` | `<server>` folder + zip file name |
| `<sha512>` | Computed from the zip |

### Matching an installed extension

Joomla's updater (`Updater::getUpdateObjectsForSite`, verified on 6.2) finds the
installed extension by **element + type + client_id + folder** — all four must equal
the `#__extensions` row, or the update is treated as a *new* extension and never
appears against the installed one. The values are therefore not free text:

| Type | `<element>` | `<client>` | `<folder>` |
|---|---|---|---|
| component | `com_x` | `administrator` | — |
| plugin | plugin element only, e.g. `tokenviewer` | `site` | the group, e.g. `user` |
| module | `mod_x` | `site` or `administrator` (manifest `client` attribute) | — |
| library | `<libraryname>` | `site` | — |
| package | `pkg_x` | `site` | — |

A component **must** carry `<client>administrator</client>`: components are installed
with `client_id = 1`, while an update without `<client>` defaults to `0`.

### `targetplatform`

`version` is a regular expression, anchored only at the start
(`preg_match('/^' . $version . '/', JVERSION)`). Write it so every alternative is
anchored and ends at a dot:

- Correct: `(5\.[2-4]|[67]\.)` — 5.2–5.4, any 6.x or 7.x
- Wrong: `5|6|7` — becomes `/^5|6|7/`, which matches *any* version containing a 6
  or a 7, e.g. 4.4.7

Extend it when a new Joomla major is confirmed to work, not before.

### `sha512`

Always present. Joomla verifies the downloaded package against it and refuses the
update on mismatch, which also catches a zip re-uploaded without re-staging.

## Changelog XML

One `<changelog>` block **per version**, newest first. Joomla's `Changelog` parser
keeps only the block whose `<version>` equals the version being shown — the installed
version under Manage, the offered version under Update — so a cumulative single
block (every change ever, prefixed with its version) shows everything under every
version and nothing to the version that was actually released.

```xml
<?xml version="1.0" encoding="utf-8"?>
<changelogs>
    <changelog>
        <element>com_x</element>
        <type>component</type>
        <version>1.2.0</version>
        <security><item>…</item></security>
        <fix><item>…</item></fix>
        <language><item>…</item></language>
        <addition><item>…</item></addition>
        <change><item>…</item></change>
        <remove><item>…</item></remove>
        <note><item>…</item></note>
    </changelog>
    <changelog>
        <!-- 1.1.0 … -->
    </changelog>
</changelogs>
```

- Section names are fixed — only those seven are read. Omit empty sections.
- Items are plain sentences for a site administrator, not commit subjects. Wrap in
  `<![CDATA[…]]>` when the text has `<` or `&`.
- **Lifecycle:** `/version-bump` inserts the empty block for the new version;
  each commit that changes what ships adds its items to that block **in the same
  commit** (`/ship-repo` checks); `/release-update` refuses a version whose block has
  no items.
- A released block is sealed, like a committed SQL update file. Corrections go in
  the next version's block.

## Packages

`<updateservers>` (delivery) and `<changelogurl>` (what changed) are independent, and
a package uses them differently:

| | Package `pkg_x` | Each member |
|---|---|---|
| `<updateservers>` | **Yes — the only one** | **No** |
| `<changelogurl>` | Yes | Yes |
| Changelog XML | **Generated** roll-up | Hand-maintained, as for any extension |
| Hosted | `pkg_x-update.xml`, `pkg_x-changelog.xml`, `pkg_x.{v}.zip` | `{member}-changelog.xml` only |

**Why no member update server:** Joomla core does not suppress updates for extensions
that belong to a package — the updater matches on element/type/client/folder and
ignores `package_id`. A member with its own server is offered separately, can be
updated out of step with the package, and installs a zip the package never vetted.

**Why members keep `<changelogurl>`:** each member's *Changelog* button under Manage
shows that member's installed version. Members own their entries; the package does
not repeat them by hand.

**The package changelog is generated.** For each package version the release script
writes one block into `Updates/pkg_x-changelog.xml`:

- `<note>` items `Includes {member} {version}` for every member, read from the
  package manifest's `<files>` and each member's manifest;
- the items of every member version released since the previous package version,
  in their own sections, prefixed with the member name.

The script reports the repo file as changed; commit it with the package release.

**The package has its own version, in its own manifest.** Bump it whenever a
member's version changes; the package build reuses every member zip whose version
already exists. A package manifest whose `<version>` is a token filled in at build
time (e.g. `__VERSION__`, borrowing the component's version) cannot be released:
the update XML, the zip name and the changelog block all key on the version in the
repository manifest.

**Adoption:** installing a package over extensions already installed on their own
links them to the package (`package_id`). An update site a member registered
earlier is **not** removed — installing a member version without `<updateservers>`
leaves the old row in `#__update_sites`. Stop hosting the member's update XML (so the
stale site finds nothing) and delete the row under System → Update Sites, or remove
it in the package's `script.php` `postflight()` when many sites are affected.

### Bundle-only package (the alternative)

A project may instead ship **each extension on its own update server** and keep the
package only for a first install. Choose this when members release on their own
cadence, e.g. a plugin fix that should not mean a new package version. The project
`CLAUDE.md` must say which model it uses.

| | Package `pkg_x` | Each member |
|---|---|---|
| `<updateservers>` | **No** | **Yes**, its own `{ext}/{ext}-update.xml` |
| `<changelogurl>` | Optional | Yes |
| Changelog XML | Not maintained | Hand-maintained |
| Released with `/release-update` | **Never** | Yes, each on its own |

- Never give both the package and its members a server: Joomla would offer the same
  files twice, once by each route.
- The package version may stay a build-time token (e.g. `__VERSION__` taking the
  main component's), because the package is never staged. The script's refusals for
  a token version and for members with servers apply only when releasing a package.
- Installing the package installs each member from its own manifest, so each member
  registers its own update site at that moment.

## Enabling an Existing Extension

1. `/version-bump` — the first release that carries the update server is a new
   version; sites only learn the URL by installing it.
2. Add `<changelogurl>` and `<updateservers>` to the manifest (or, for a package
   member, `<changelogurl>` only).
3. Create `Updates/{ext}-update.xml` and `Updates/{ext}-changelog.xml` from
   `templates/Updates/` (the init script copies them into a new repository).
   Back-fill a block for the current version so the Changelog button works at once.
4. Convert a legacy Phing build file (hardcoded `version` property) to the
   manifest-read pattern — see `joomla-build-agent`.
5. `/release-update {ext}`, then upload `{UPDATE_STAGING_DIR}\{ext}\` to
   `{UPDATE_SERVER_URL}/{ext}/`.

Sites already running an older version without the update server must install this
version by hand once; every release after that arrives through Joomla.

## Releasing

```
/version-bump …          opens the version and its changelog block
… work, commits add changelog items …
/release-update {ext}    build if the zip is missing, verify, stage
FTP                      upload {UPDATE_STAGING_DIR}\{ext}\ to {UPDATE_SERVER_URL}/{ext}/
```

The zip must be named `{ext}.{version}.zip`, which the Phing templates produce when
`ext_prefix` ends in an underscore (`plg_system_`, not `plg_system` — the latter
builds `plg_systemfoo.1.0.0.zip`).

The repository root is the nearest folder above the manifest holding `.git` or
`Phing\`; `Updates\` sits there.

The script refuses, rather than staging something wrong, when:

- the manifest `<version>` is not a version (a build-time token);
- the zip's file name version, or the manifest inside the zip, differs from the
  repository manifest;
- the changelog has no block, or an empty block, for the version;
- a manifest URL does not follow `{UPDATE_SERVER_URL}/{ext}/{ext}-….xml`;
- a package member carries `<updateservers>`;
- a different zip of the same version is already staged (a released version is never
  replaced; bump instead). An identical one is left alone.

Upload the zip **before** the update XML, so no site is ever offered a download that
is not there yet. Older zips may stay on the server; only the update XML decides what
is offered.

## Verifying a Release

- Open `{UPDATE_SERVER_URL}/{ext}/{ext}-update.xml` in a browser after upload.
  When the update server is itself a Joomla site, a **Joomla-styled 404 means the
  file is not there**: Joomla's `.htaccess` only hands paths that do not exist to
  `index.php`, and existing files are served directly. Probe the folder: `403` means
  it exists (no index, listing off); a Joomla 404 means the folder is missing or
  misnamed. `curl -I` shows which.
- On a site with the previous version: System → Update → Extensions → *Find Updates*
  lists the new version; its *Changelog* shows this version's block; *Update*
  installs without a checksum warning.
- Before upload, the staging folder can be tested by serving it from the local web
  server and pointing the dev site's `#__update_sites.location` at it temporarily.
