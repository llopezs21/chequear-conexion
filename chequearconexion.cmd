@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0chequearconexion-core.ps1" %*
exit /b %ERRORLEVEL%
