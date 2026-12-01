@echo off
title Install Restockk update
REM Put this file and the newest Restockk_windows_v....zip in the same folder, then double-click it.
cd /d "%~dp0"
set ZIP=
for /f "delims=" %%f in ('dir /b /o:d *_windows_v*.zip 2^>nul') do set ZIP=%%f
if "%ZIP%"=="" (
  echo No Restockk_windows_v....zip found next to this file.
  pause
  exit /b 1
)
echo Installing %ZIP% into C:\WrapStock ...
taskkill /IM wrapstock.exe /F >nul 2>&1
timeout /t 2 /nobreak >nul
if not exist C:\WrapStock mkdir C:\WrapStock
tar -x -f "%ZIP%" -C C:\WrapStock
if errorlevel 1 (
  echo Something went wrong. Send a screenshot of this window to Claude.
  pause
  exit /b 1
)
start "" /D C:\WrapStock C:\WrapStock\wrapstock.exe
echo Done. Restockk is opening.
timeout /t 3 >nul
