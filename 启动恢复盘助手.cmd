@echo off
chcp 936 >nul
title 恢复盘制作助手 v1.2.0
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0恢复盘制作助手.ps1"
if errorlevel 1 pause
