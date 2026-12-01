@echo off
title Build a new Restockk version
REM Version is one number (v22, v23...). Shown as 1.0.22 in phone settings.
REM Makes a NEW VERSION of Restockk (Windows + Android) in C:\wrapstock\release
REM Then: Restockk - Logins - Publish app update - choose the 2 new files.
taskkill /IM wrapstock.exe /F >nul 2>&1
cd /d C:\wrapstock
REM big build caches live on D: (see "Move caches to D.bat")
if not exist D:\dev_cache mkdir D:\dev_cache
set GRADLE_USER_HOME=D:\dev_cache\gradle
set PUB_CACHE=D:\dev_cache\pub
powershell -NoProfile -Command "$p='C:\wrapstock\pubspec.yaml'; $t=[IO.File]::ReadAllText($p); $m=[regex]::Match($t,'(?m)^version:\s*[\d.]+\+(\d+)'); $b=[int]$m.Groups[1].Value+1; $t=$t.Remove($m.Index,$m.Length).Insert($m.Index,'version: 1.0.'+$b+'+'+$b); [IO.File]::WriteAllText($p,$t); [IO.File]::WriteAllText($env:TEMP+'\wrapstock_ver.txt',[string]$b)"
set /p VER=<"%TEMP%\wrapstock_ver.txt"
echo New version: v%VER%
echo.
echo Getting packages...
call flutter pub get
if errorlevel 1 goto fail
echo.
echo Step 1 of 3: Windows app...
call flutter build windows --release
if errorlevel 1 goto fail
echo.
echo Step 2 of 3: Android app...
echo (stopping old build helpers to free memory)
pushd android
call gradlew.bat --stop >nul 2>&1
popd
call flutter build apk --release --target-platform android-arm64
if errorlevel 1 goto fail
echo.
echo Step 3 of 3: Packing...
if not exist release mkdir release
robocopy build\windows\x64\runner\Release release\WrapStock_windows /MIR /NFL /NDL /NJH /NJS >nul
powershell -NoProfile -Command "$d=[Environment]::GetFolderPath('Desktop'); Remove-Item -ErrorAction SilentlyContinue (Join-Path $d 'WrapStock.lnk'),(Join-Path $d 'Restockk.lnk'); $s=(New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path $d 'Restockk.lnk')); $s.TargetPath='C:\wrapstock\release\WrapStock_windows\wrapstock.exe'; $s.WorkingDirectory='C:\wrapstock\release\WrapStock_windows'; $s.IconLocation='C:\wrapstock\release\WrapStock_windows\wrapstock.exe,0'; $s.Save()" >nul 2>&1
copy /Y build\app\outputs\flutter-apk\app-release.apk release\Restockk_phone_v%VER%.apk >nul
if exist release\Restockk_windows_v%VER%.zip del release\Restockk_windows_v%VER%.zip
tar -a -c -f "C:\wrapstock\release\Restockk_windows_v%VER%.zip" -C "C:\wrapstock\build\windows\x64\runner\Release" .
if errorlevel 1 goto fail
echo.
echo Done! In C:\wrapstock\release:
echo   Restockk_windows_v%VER%.zip and Restockk_phone_v%VER%.apk  (choose these in "Publish app update")
echo   WrapStock_windows folder  (this computer: run wrapstock.exe from here, or the Restockk shortcut)
start "" C:\wrapstock\release
pause
exit /b 0
:fail
echo.
echo Something went wrong. Send a screenshot of this window to Claude.
pause
exit /b 1
