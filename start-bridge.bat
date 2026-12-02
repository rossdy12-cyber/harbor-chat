@echo off
REM Harbor Chat bridge - run this on any machine whose DeepAI Code chats you want on the phone.
REM Reads that machine's own ~/.deepai-code/userdata/statev2.sqlite and serves it on the tailnet.
setlocal
cd /d "%~dp0"
if "%HARBOR_CHAT_PORT%"=="" set HARBOR_CHAT_PORT=8787
where python >nul 2>nul || (echo [x] python not found on PATH & pause & exit /b 1)
echo Starting Harbor Chat bridge on port %HARBOR_CHAT_PORT% ...
python bridge.py
pause
