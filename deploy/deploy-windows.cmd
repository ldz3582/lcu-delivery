@echo off
rem ============================================================
rem  Windows wrapper for deploy/deploy.sh
rem
rem  WHY THIS FILE IS PURE ASCII:
rem  cmd.exe reads .bat/.cmd using the system ANSI codepage (GBK on
rem  Chinese Windows). A UTF-8 file with CJK text gets mis-parsed and
rem  swallows following ASCII characters, breaking the commands.
rem  Keep every line in this file ASCII-only.
rem
rem  It fills in the three things deploy.sh cannot guess:
rem    JAVA_HOME  -> JDK 21+ (this project compiles with release 21)
rem    MVN        -> Maven shell script (bash cannot run mvn.cmd)
rem    PATH       -> Node 22 (PATH node is v16 from WeChat DevTools)
rem
rem  No rsync required: deploy.sh falls back to tar-over-ssh.
rem
rem  Usage:
rem    deploy\deploy-windows.cmd root@47.102.49.46
rem    deploy\deploy-windows.cmd root@47.102.49.46 --reuse-jar
rem ============================================================
setlocal

if "%~1"=="" (
  echo Usage: %~nx0 root@SERVER_IP [--reuse-jar]
  exit /b 1
)

rem deploy.sh reads the target from the SERVER env var, NOT from $1.
set "TARGET=%~1"
set "REUSE="
if /I "%~2"=="--reuse-jar" set "REUSE=--reuse-jar"

set "BASH=D:\Git\bin\bash.exe"
if not exist "%BASH%" (
  for /f "delims=" %%i in ('where bash 2^>nul') do if not defined BASH set "BASH=%%i"
)
if not exist "%BASH%" (
  echo [deploy] Git Bash not found ^(need its ssh/tar^). Install Git for Windows.
  exit /b 1
)

rem --- build the exported environment, only for paths that exist ---
set "EXPORTS="
if exist "D:\develop\jdk\bin\java.exe" set "EXPORTS=%EXPORTS% export JAVA_HOME=/d/develop/jdk;"
if exist "D:\develop\waimai-env\maven\bin\mvn" set "EXPORTS=%EXPORTS% export MVN=/d/develop/waimai-env/maven/bin/mvn;"
if exist "D:\develop\waimai-env\node22\node.exe" set "EXPORTS=%EXPORTS% export PATH=/d/develop/waimai-env/node22:$PATH;"

pushd "%~dp0.."
echo [deploy] repo   : %CD%
echo [deploy] target : %TARGET%
echo [deploy] tip    : enter the server root password if asked
echo.

"%BASH%" -lc "%EXPORTS% export SERVER='%TARGET%'; ./deploy/deploy.sh %REUSE%"

set "RC=%ERRORLEVEL%"
popd
if not "%RC%"=="0" (
  echo.
  echo [deploy] FAILED with exit code %RC%
  echo [deploy] diagnose: ssh %TARGET% "cd /opt/lcu && docker compose ps"
)
exit /b %RC%
