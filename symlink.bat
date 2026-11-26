@echo off
setlocal enabledelayedexpansion

REM ============================================================================
REM Joomla Development Symlink Script
REM
REM Creates Windows junction links from repository source directories into a
REM local Joomla installation for live development.
REM
REM Supports:
REM   - Components: admin/, site/, api/, media/ subdirectories
REM   - Plugins: auto-detects single-level and group/name structures
REM   - Modules: modules/administrator/* and modules/site/*
REM
REM Requires: Administrator privileges (for mklink /J)
REM ============================================================================

REM --- Check for Administrator privileges and self-elevate if needed ---
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Requesting Administrator privileges...
    powershell -Command "Start-Process -Verb RunAs -FilePath '%~f0'"
    exit /b
)

REM --- Load configuration ---
set "CLAUDECODE_DIR=%~dp0"
set "CLAUDECODE_DIR=!CLAUDECODE_DIR:~0,-1!"
if exist "!CLAUDECODE_DIR!\config.bat" (
    call "!CLAUDECODE_DIR!\config.bat"
) else (
    echo Error: config.bat not found. Copy config.bat.example to config.bat and edit it.
    pause
    exit /b 1
)

echo.
echo ============================================
echo   Joomla Development Symlink Creator
echo ============================================
echo.

REM --- Gather information ---
set /p REPO_NAME="Repository folder name (under %REPOS_DIR%\): "
if "%REPO_NAME%"=="" (
    echo Error: Repository name cannot be empty.
    pause
    exit /b 1
)

set "REPO_DIR=%REPOS_DIR%\%REPO_NAME%"
if not exist "%REPO_DIR%" (
    echo Error: Repository not found at %REPO_DIR%
    pause
    exit /b 1
)

set /p EXT_SUBDIR="Extensions subdirectory (press Enter if at repo root): "
if not "%EXT_SUBDIR%"=="" (
    set "REPO_DIR=%REPO_DIR%\%EXT_SUBDIR%"
    if not exist "!REPO_DIR!" (
        echo Error: Extensions directory not found at !REPO_DIR!
        pause
        exit /b 1
    )
)

set /p DOMAIN="Joomla instance folder name (under %JOOMLA_DIR%\): "
if "%DOMAIN%"=="" (
    echo Error: Domain name cannot be empty.
    pause
    exit /b 1
)

set "JOOMLA_INSTANCE=%JOOMLA_DIR%\%DOMAIN%"
if not exist "%JOOMLA_INSTANCE%" (
    echo Error: Joomla installation not found at %JOOMLA_INSTANCE%
    pause
    exit /b 1
)

echo.
echo   Repository: %REPO_DIR%
echo   Joomla:     %JOOMLA_INSTANCE%
echo.

set LINK_COUNT=0

REM ============================================================================
REM Component Linking (admin, site, api, media)
REM ============================================================================

REM --- admin/com_* -> administrator/components/com_* ---
if exist "%REPO_DIR%\admin\" (
    for /d %%C in ("%REPO_DIR%\admin\com_*") do (
        set "COMP_NAME=%%~nxC"
        set "TARGET=%JOOMLA_INSTANCE%\administrator\components\!COMP_NAME!"
        if exist "!TARGET!" (
            echo   SKIP: admin\!COMP_NAME! ^(already exists^)
        ) else (
            echo   LINK: admin\!COMP_NAME! -^> administrator\components\!COMP_NAME!
            mklink /J "!TARGET!" "%%C" >nul
            set /a LINK_COUNT+=1
        )
    )
)

REM --- site/com_* -> components/com_* ---
if exist "%REPO_DIR%\site\" (
    for /d %%C in ("%REPO_DIR%\site\com_*") do (
        set "COMP_NAME=%%~nxC"
        set "TARGET=%JOOMLA_INSTANCE%\components\!COMP_NAME!"
        if exist "!TARGET!" (
            echo   SKIP: site\!COMP_NAME! ^(already exists^)
        ) else (
            echo   LINK: site\!COMP_NAME! -^> components\!COMP_NAME!
            mklink /J "!TARGET!" "%%C" >nul
            set /a LINK_COUNT+=1
        )
    )
)

REM --- api/com_* -> api/components/com_* ---
if exist "%REPO_DIR%\api\" (
    if not exist "%JOOMLA_INSTANCE%\api\components" (
        mkdir "%JOOMLA_INSTANCE%\api\components"
    )
    for /d %%C in ("%REPO_DIR%\api\com_*") do (
        set "COMP_NAME=%%~nxC"
        set "TARGET=%JOOMLA_INSTANCE%\api\components\!COMP_NAME!"
        if exist "!TARGET!" (
            echo   SKIP: api\!COMP_NAME! ^(already exists^)
        ) else (
            echo   LINK: api\!COMP_NAME! -^> api\components\!COMP_NAME!
            mklink /J "!TARGET!" "%%C" >nul
            set /a LINK_COUNT+=1
        )
    )
)

REM --- media/com_* -> media/com_* ---
if exist "%REPO_DIR%\media\" (
    for /d %%C in ("%REPO_DIR%\media\com_*") do (
        set "COMP_NAME=%%~nxC"
        set "TARGET=%JOOMLA_INSTANCE%\media\!COMP_NAME!"
        if exist "!TARGET!" (
            echo   SKIP: media\!COMP_NAME! ^(already exists^)
        ) else (
            echo   LINK: media\!COMP_NAME! -^> media\!COMP_NAME!
            mklink /J "!TARGET!" "%%C" >nul
            set /a LINK_COUNT+=1
        )
    )
)

REM ============================================================================
REM Plugin Linking (auto-detect depth)
REM ============================================================================

if exist "%REPO_DIR%\plugins\" (
    echo.
    echo   Scanning plugins...

    for /d %%G in ("%REPO_DIR%\plugins\*") do (
        set "GROUP_NAME=%%~nxG"
        set "IS_PLUGIN=0"

        REM Check if this directory is itself a plugin (has src/ or .xml manifest)
        if exist "%%G\src\" set "IS_PLUGIN=1"
        if "!IS_PLUGIN!"=="0" (
            for %%X in ("%%G\*.xml") do set "IS_PLUGIN=1"
        )

        if "!IS_PLUGIN!"=="1" (
            REM Single-level: plugins/{name} is a plugin directly
            set "TARGET=%JOOMLA_INSTANCE%\plugins\!GROUP_NAME!"
            if exist "!TARGET!" (
                echo   SKIP: plugins\!GROUP_NAME! ^(already exists^)
            ) else (
                echo   LINK: plugins\!GROUP_NAME! -^> plugins\!GROUP_NAME!
                mklink /J "!TARGET!" "%%G" >nul
                set /a LINK_COUNT+=1
            )
        ) else (
            REM Group directory: iterate sub-plugins
            for /d %%P in ("%%G\*") do (
                set "PLUGIN_NAME=%%~nxP"
                set "IS_SUB_PLUGIN=0"

                if exist "%%P\src\" set "IS_SUB_PLUGIN=1"
                if "!IS_SUB_PLUGIN!"=="0" (
                    for %%X in ("%%P\*.xml") do set "IS_SUB_PLUGIN=1"
                )

                if "!IS_SUB_PLUGIN!"=="1" (
                    if not exist "%JOOMLA_INSTANCE%\plugins\!GROUP_NAME!" (
                        mkdir "%JOOMLA_INSTANCE%\plugins\!GROUP_NAME!"
                    )
                    set "TARGET=%JOOMLA_INSTANCE%\plugins\!GROUP_NAME!\!PLUGIN_NAME!"
                    if exist "!TARGET!" (
                        echo   SKIP: plugins\!GROUP_NAME!\!PLUGIN_NAME! ^(already exists^)
                    ) else (
                        echo   LINK: plugins\!GROUP_NAME!\!PLUGIN_NAME! -^> plugins\!GROUP_NAME!\!PLUGIN_NAME!
                        mklink /J "!TARGET!" "%%P" >nul
                        set /a LINK_COUNT+=1
                    )
                )
            )
        )
    )
)

REM ============================================================================
REM Module Linking
REM   modules/administrator/{mod} -> administrator/modules/{mod}
REM   modules/site/{mod}          -> modules/{mod}
REM ============================================================================

if exist "%REPO_DIR%\modules\administrator\" (
    echo.
    echo   Scanning administrator modules...
    if not exist "%JOOMLA_INSTANCE%\administrator\modules" (
        mkdir "%JOOMLA_INSTANCE%\administrator\modules"
    )
    for /d %%M in ("%REPO_DIR%\modules\administrator\*") do (
        set "MOD_NAME=%%~nxM"
        set "TARGET=%JOOMLA_INSTANCE%\administrator\modules\!MOD_NAME!"
        if exist "!TARGET!" (
            echo   SKIP: modules\administrator\!MOD_NAME! ^(already exists^)
        ) else (
            echo   LINK: modules\administrator\!MOD_NAME! -^> administrator\modules\!MOD_NAME!
            mklink /J "!TARGET!" "%%M" >nul
            set /a LINK_COUNT+=1
        )
    )
)

if exist "%REPO_DIR%\modules\site\" (
    echo.
    echo   Scanning site modules...
    for /d %%M in ("%REPO_DIR%\modules\site\*") do (
        set "MOD_NAME=%%~nxM"
        set "TARGET=%JOOMLA_INSTANCE%\modules\!MOD_NAME!"
        if exist "!TARGET!" (
            echo   SKIP: modules\site\!MOD_NAME! ^(already exists^)
        ) else (
            echo   LINK: modules\site\!MOD_NAME! -^> modules\!MOD_NAME!
            mklink /J "!TARGET!" "%%M" >nul
            set /a LINK_COUNT+=1
        )
    )
)

REM ============================================================================
REM Summary
REM ============================================================================

echo.
echo ============================================
echo   Done: !LINK_COUNT! junction^(s^) created
echo ============================================
echo.

pause