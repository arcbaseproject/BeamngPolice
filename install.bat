@echo off
rem Installs BeamNG Police Sim on Windows.
rem   install.bat            install, and add a Start menu launcher that updates the mod before you play
rem   install.bat play       what the launcher runs: update the mod, then start BeamNG
rem   install.bat uninstall  remove the mod and the launcher
setlocal
set "URL=https://raw.githubusercontent.com/arcbaseproject/BeamngPolice/main"
set "DATA=%LOCALAPPDATA%\BeamNGPoliceSim"
set "LAUNCHER=%APPDATA%\Microsoft\Windows\Start Menu\Programs\BeamNG Police Sim.bat"
set "BEAMNG=%LOCALAPPDATA%\BeamNG\BeamNG.drive\current"
if exist "%DATA%\beamng_dir.txt" set /p BEAMNG=<"%DATA%\beamng_dir.txt"

if /i "%~1"=="play" goto play
if /i "%~1"=="uninstall" goto uninstall
if not "%~1"=="" echo Unknown option %1& exit /b 1

if exist "%BEAMNG%\" goto found
echo BeamNG's user folder was not found. The BeamNG launcher shows it under Manage User Folder.
set "BEAMNG="
set /p "BEAMNG=Path of the folder that contains mods: "
if not defined BEAMNG goto missing
if not exist "%BEAMNG%\" goto missing
:found
if exist "%BEAMNG%\mods\unpacked\trafficstops\" goto conflict
echo Mods folder: %BEAMNG%\mods
if not exist "%BEAMNG%\mods\" mkdir "%BEAMNG%\mods"
if not exist "%DATA%\" mkdir "%DATA%"
call :update
if errorlevel 1 pause & exit /b 1
>"%DATA%\beamng_dir.txt" echo(%BEAMNG%
if /i not "%~f0"=="%DATA%\install.bat" copy /y "%~f0" "%DATA%\install.bat" >nul
>"%LAUNCHER%" echo @call "%%LOCALAPPDATA%%\BeamNGPoliceSim\install.bat" play
echo Installed. Start the game with "BeamNG Police Sim" in your Start menu to get updates.
pause
exit /b 0

:missing
echo Error: BeamNG's folder was not found. Start the game once, then try again.
pause
exit /b 1

:conflict
echo Error: "%BEAMNG%\mods\unpacked\trafficstops" is already installed and would conflict.
pause
exit /b 1

:play
call :update
echo Starting BeamNG...
start "" steam://rungameid/284160
timeout /t 3 >nul
exit /b 0

:uninstall
if exist "%BEAMNG%\mods\police_sim.zip" del "%BEAMNG%\mods\police_sim.zip"
if exist "%LAUNCHER%" del "%LAUNCHER%"
if exist "%DATA%\beamng_dir.txt" del "%DATA%\beamng_dir.txt"
echo Police Sim was removed.
pause
rem this deletes the running script, so it must be the last line reached
del "%DATA%\install.bat" 2>nul & exit /b 0

rem returns 1, leaving the installed mod alone, if anything goes wrong
:update
set "MOD=%BEAMNG%\mods\police_sim.zip"
set "WANT="
set "HAVE="
curl -fsSL --max-time 15 "%URL%/dist/police_sim.zip.sha256" -o "%DATA%\latest.txt"
if errorlevel 1 echo Could not check for updates.& exit /b 1
set /p WANT=<"%DATA%\latest.txt"
del "%DATA%\latest.txt"
if not defined WANT echo Could not check for updates.& exit /b 1
if exist "%MOD%" call :hash "%MOD%"
if /i "%HAVE%"=="%WANT%" echo Police Sim is up to date.& exit /b 0
tasklist /fi "imagename eq BeamNG.drive.x64.exe" 2>nul | find /i "BeamNG.drive" >nul
if not errorlevel 1 echo Close BeamNG to update Police Sim.& exit /b 1
echo Downloading Police Sim...
curl -fsSL --max-time 120 "%URL%/dist/police_sim.zip" -o "%MOD%.new"
if errorlevel 1 goto badupdate
set "HAVE="
call :hash "%MOD%.new"
if /i not "%HAVE%"=="%WANT%" goto badupdate
move /y "%MOD%.new" "%MOD%" >nul
if errorlevel 1 goto badupdate
echo Police Sim was updated.
exit /b 0

:badupdate
if exist "%MOD%.new" del "%MOD%.new"
echo The download failed or was damaged. Try again in a few minutes.
exit /b 1

:hash
for /f "skip=1 delims=" %%h in ('certutil -hashfile "%~1" SHA256') do if not defined HAVE set "HAVE=%%h"
set "HAVE=%HAVE: =%"
exit /b 0
