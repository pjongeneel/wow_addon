@echo off
setlocal
cd /d "%~dp0"
python -X utf8 -u profit.py watch
if errorlevel 1 pause
