@echo off
setlocal enabledelayedexpansion

cd /d "%~dp0\.."
set "ROOT=%CD%"
set "VS_INSTALL="
set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
if exist "%VSWHERE%" (
    for /f "usebackq tokens=*" %%i in (`"%VSWHERE%" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VS_INSTALL=%%i"
)
if not "%VS_INSTALL%"=="" (
    set "VS_VCVARS=%VS_INSTALL%\VC\Auxiliary\Build\vcvars64.bat"
    set "VS_CMAKE=%VS_INSTALL%\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
    set "VS_NINJA=%VS_INSTALL%\Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja"
) else (
    set "VS_VCVARS=C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat"
    set "VS_CMAKE=C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
    set "VS_NINJA=C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja"
)

call "%VS_VCVARS%" >nul || exit /b 1
set "PATH=%VS_NINJA%;%PATH%"

if not exist vendor\lib mkdir vendor\lib
if not exist vendor\include mkdir vendor\include
if not exist vendor\build mkdir vendor\build

echo [1/3] Building static opus.lib (v1.5.2, /MT)...
"%VS_CMAKE%" -S vendor\src\opus -B vendor\build\opus -G Ninja ^
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 ^
  -DCMAKE_BUILD_TYPE=Release ^
  -DBUILD_SHARED_LIBS=OFF ^
  -DOPUS_BUILD_TESTING=OFF ^
  -DOPUS_BUILD_PROGRAMS=OFF ^
  -DOPUS_STATIC_RUNTIME=ON || exit /b 1
"%VS_CMAKE%" --build vendor\build\opus || exit /b 1
copy /Y vendor\build\opus\opus.lib vendor\lib\opus.lib >nul || exit /b 1
if not exist vendor\include\opus mkdir vendor\include\opus
copy /Y vendor\src\opus\include\*.h vendor\include\opus\ >nul || exit /b 1

echo [2/3] Building static lz4.lib (v1.10.0, /MT)...
if not exist vendor\build\lz4 mkdir vendor\build\lz4
pushd vendor\build\lz4
cl /nologo /O2 /MT /DNDEBUG /c ^
  "%ROOT%\vendor\src\lz4\lib\lz4.c" ^
  "%ROOT%\vendor\src\lz4\lib\lz4hc.c" ^
  "%ROOT%\vendor\src\lz4\lib\lz4frame.c" ^
  "%ROOT%\vendor\src\lz4\lib\xxhash.c" || (popd & exit /b 1)
lib /nologo /OUT:"%ROOT%\vendor\lib\lz4.lib" lz4.obj lz4hc.obj lz4frame.obj xxhash.obj || (popd & exit /b 1)
popd
if not exist vendor\include\lz4 mkdir vendor\include\lz4
copy /Y vendor\src\lz4\lib\lz4.h vendor\include\lz4\ >nul || exit /b 1
copy /Y vendor\src\lz4\lib\lz4hc.h vendor\include\lz4\ >nul || exit /b 1
copy /Y vendor\src\lz4\lib\lz4frame.h vendor\include\lz4\ >nul || exit /b 1

echo [3/3] Building static miniz.lib (3.0.2, /MT)...
"%VS_CMAKE%" -S vendor\src\miniz -B vendor\build\miniz -G Ninja ^
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 ^
  -DCMAKE_BUILD_TYPE=Release ^
  -DBUILD_SHARED_LIBS=OFF ^
  -DBUILD_EXAMPLES=OFF ^
  -DCMAKE_POLICY_DEFAULT_CMP0091=NEW ^
  -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded || exit /b 1
"%VS_CMAKE%" --build vendor\build\miniz || exit /b 1
copy /Y vendor\build\miniz\miniz.lib vendor\lib\miniz.lib >nul || exit /b 1
if not exist vendor\include\miniz mkdir vendor\include\miniz
copy /Y vendor\src\miniz\miniz*.h vendor\include\miniz\ >nul || exit /b 1
if exist vendor\build\miniz\miniz_export.h copy /Y vendor\build\miniz\miniz_export.h vendor\include\miniz\ >nul

echo [4/5] Building static ffmpeg_shim.lib (/MT)...
if not exist vendor\build\shims mkdir vendor\build\shims
pushd vendor\build\shims
cl /nologo /O2 /MT /EHsc /DNDEBUG /std:c++17 /I"%ROOT%\vendor\include\ffmpeg" /c ^
  "%ROOT%\vendor\shims\ffmpeg_shim.cpp" || (popd & exit /b 1)
lib /nologo /OUT:"%ROOT%\vendor\lib\ffmpeg_shim.lib" ffmpeg_shim.obj || (popd & exit /b 1)

echo [5/6] Building static wgc_shim.lib (/MT)...
cl /nologo /O2 /MT /EHsc /DNDEBUG /std:c++17 /c ^
  "%ROOT%\vendor\shims\wgc_shim.cpp" || (popd & exit /b 1)
lib /nologo /OUT:"%ROOT%\vendor\lib\wgc_shim.lib" wgc_shim.obj || (popd & exit /b 1)

echo [6/6] Building static wasapi_shim.lib (/MT)...
cl /nologo /O2 /MT /EHsc /DNDEBUG /std:c++17 /c ^
  "%ROOT%\vendor\shims\wasapi_shim.cpp" || (popd & exit /b 1)
lib /nologo /OUT:"%ROOT%\vendor\lib\wasapi_shim.lib" wasapi_shim.obj || (popd & exit /b 1)
popd

echo VENDOR_BUILD_OK
endlocal
