@echo off
echo Arrancando el widget... (esta ventana muestra los errores, si los hay)
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0UsageWidget.ps1"
echo.
echo El widget se ha cerrado. Codigo de salida: %errorlevel%
pause
