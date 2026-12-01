@echo off
title Move build caches from C: to D:
echo This moves the big build caches from C: to D:\dev_cache  (nothing is lost).
echo Close Android Studio and VS Code first, then
pause
taskkill /IM java.exe /F >nul 2>&1
taskkill /IM dart.exe /F >nul 2>&1
taskkill /IM dartaotruntime.exe /F >nul 2>&1
if not exist D:\dev_cache mkdir D:\dev_cache
echo.
echo 1 of 3: Moving the Android (Gradle) cache... this can take several minutes
if exist "%USERPROFILE%\.gradle" robocopy "%USERPROFILE%\.gradle" "D:\dev_cache\gradle" /E /MOVE /NFL /NDL /NJH /NJS /R:1 /W:1 >nul
echo 2 of 3: Moving the Flutter packages cache...
if exist "%LOCALAPPDATA%\Pub\Cache" robocopy "%LOCALAPPDATA%\Pub\Cache" "D:\dev_cache\pub" /E /MOVE /NFL /NDL /NJH /NJS /R:1 /W:1 >nul
setx GRADLE_USER_HOME D:\dev_cache\gradle >nul
setx PUB_CACHE D:\dev_cache\pub >nul
echo 3 of 3: Removing old build files of WrapStock and Ujrat (they are made again at the next build)...
if exist C:\wrapstock\build rmdir /s /q C:\wrapstock\build
if exist C:\payroll_app\build rmdir /s /q C:\payroll_app\build
echo.
echo Done. From now on the builds keep their caches on D:.
echo Check "This PC" to see the free space on C:.
pause
