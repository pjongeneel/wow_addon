@echo off
setlocal
cd /d "%~dp0"
python -X utf8 profit.py scan
if errorlevel 1 (
  pause
  exit /b 1
)
start "" "%~dp0reports\latest.html"
