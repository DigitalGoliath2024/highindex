@echo off
cd /d "%~dp0"
title HighIndex Local Server
where py >nul 2>nul
if not errorlevel 1 (
  py -3 server.py --open
) else (
  where python >nul 2>nul
  if errorlevel 1 (
    echo Python 3.10 or newer is required. Install from https://www.python.org/downloads/ and enable Add Python to PATH.
  ) else (
    python server.py --open
  )
)
echo.
echo HighIndex server stopped. If port 8080 is already in use, close the older server window first.
pause
