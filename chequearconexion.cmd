@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0chequearconexion.ps1" %*
exit /b %ERRORLEVEL%
