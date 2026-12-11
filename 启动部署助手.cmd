@echo off
chcp 936 >nul
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0OpenCore²¿ÊğÖúÊÖ.ps1"
if errorlevel 1 pause
