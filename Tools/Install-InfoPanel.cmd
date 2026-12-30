@echo off
rem Installs (or updates) the W11PPI info panel on this machine (Install-InfoPanel.ps1). Double-click this file; it asks for administrator rights.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-InfoPanel.ps1"
