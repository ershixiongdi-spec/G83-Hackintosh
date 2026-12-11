@echo off
chcp 936 >nul
title macOS单系统装机助手 v1.0.0 — 单盘只装 macOS
pushd "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\macOS单系统装机助手.ps1"
popd
if errorlevel 1 pause
