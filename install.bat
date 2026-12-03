@echo off
rem Double-click to install this mpv setup into %APPDATA%\mpv (your old one is backed up first)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
pause
