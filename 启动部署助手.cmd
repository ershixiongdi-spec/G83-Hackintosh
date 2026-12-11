@echo off
chcp 936 >nul
title OpenCore EFI 部署助手 v1.2.0
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0OpenCore部署助手.ps1"
if errorlevel 1 pause
