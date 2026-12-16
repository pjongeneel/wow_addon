@echo off
setlocal
cd /d "%~dp0"
python -X utf8 profit.py install-probe
if errorlevel 1 (
  echo No existing add-on folder will be replaced. See README.md for manual setup.
  pause
  exit /b 1
)
echo Enable WoWGold at character select. Open the Alliance AH and type /wgscan.
pause
