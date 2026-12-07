@echo off
cd /d "%~dp0"
py -3 -m venv venv || goto fail
venv\Scripts\python -m pip install -r requirements.txt || goto fail
if not exist voices mkdir voices
venv\Scripts\python -m piper_tts.download_voices --download-dir voices en_US-lessac-medium en_US-ryan-medium en_US-joe-medium en_US-amy-medium || goto fail
if not exist config.env copy config.example.env config.env >nul
echo Done. Paste your Gemini key after GEMINI_API_KEY= in the window that opens, save, then run start.bat
notepad config.env
pause
exit /b 0
:fail
echo Install failed. Python 3.11 or newer is required: https://www.python.org/downloads/
pause
exit /b 1
