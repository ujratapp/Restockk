@echo off
REM Puts a "Restockk" shortcut on the Desktop of this computer.
powershell -NoProfile -Command "$d=[Environment]::GetFolderPath('Desktop'); $s=(New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path $d 'Restockk.lnk')); $s.TargetPath='C:\wrapstock\release\WrapStock_windows\wrapstock.exe'; $s.WorkingDirectory='C:\wrapstock\release\WrapStock_windows'; $s.IconLocation='C:\wrapstock\release\WrapStock_windows\wrapstock.exe,0'; $s.Save()"
echo Restockk shortcut is now on your Desktop.
pause
