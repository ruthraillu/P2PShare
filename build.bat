@echo off
setlocal

cd /d "%~dp0"

if "%CUSTOMUI_DIR%"=="" (
    if exist "F:\Software\AI-Projects\UI\CustomUI\ui\ui_core.odin" (
        set "CUSTOMUI_DIR=F:/Software/AI-Projects/UI/CustomUI"
    ) else (
        set "CUSTOMUI_DIR=vendor/customui"
    )
)

set "BUILD_FLAGS=-o:speed -linker:lld -subsystem:windows"
if /I "%~1"=="debug" (
    set "BUILD_FLAGS=-debug -linker:lld"
)

if /I "%STARTUP_TIMING%"=="1" (
    set "BUILD_FLAGS=%BUILD_FLAGS% -define:STARTUP_TIMING=true"
)
if /I "%STARTUP_TIMING%"=="true" (
    set "BUILD_FLAGS=%BUILD_FLAGS% -define:STARTUP_TIMING=true"
)

if not exist shaders mkdir shaders
if not exist shaders\rect_sdf_vs.dxbc (
    if exist "%CUSTOMUI_DIR%\shaders\rect_sdf_vs.dxbc" (
        copy /Y "%CUSTOMUI_DIR%\shaders\rect_sdf_vs.dxbc" shaders\ >nul
        copy /Y "%CUSTOMUI_DIR%\shaders\rect_sdf_ps.dxbc" shaders\ >nul
    )
)

set "RES_FLAG="
if exist assets\app.rc (
    set "RES_FLAG=-resource:assets/app.rc"
)

echo [Build] odin build src -collection:customui=%CUSTOMUI_DIR% %BUILD_FLAGS% %RES_FLAG% -out:P2PShare.exe
odin build src -collection:customui=%CUSTOMUI_DIR% %BUILD_FLAGS% -extra-linker-flags:"/DELAYLOAD:SDL3.dll /DELAYLOAD:datachannel.dll delayimp.lib" %RES_FLAG% -out:P2PShare.exe
if %errorlevel% neq 0 (
    echo [Build] FAILED
    exit /b 1
)

echo [Build] SUCCESS: P2PShare.exe
endlocal
