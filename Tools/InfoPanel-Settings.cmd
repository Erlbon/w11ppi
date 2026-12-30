@echo off
rem Opens the W11PPI info panel settings window (InfoPanel-Settings.ps1). Double-click this file; it asks for administrator rights.
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0InfoPanel-Settings.ps1"
