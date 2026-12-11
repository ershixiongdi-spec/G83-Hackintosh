@echo off
chcp 936 >nul
title Ñ¹ËõCÅÌÖúÊÖ v1.0.0
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Ñ¹ËõCÅÌÖúÊÖ.ps1"
if errorlevel 1 pause