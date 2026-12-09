@echo off
rem orch-lite hook launcher - Windows cmd twin of bin/orch-lite (sh).
rem
rem Same contract: subcommand map (session-start, pre-tool-use, and gc ->
rem scripts\orch-lite worktree gc with its flags), stdin passthrough, the hook's
rem exit code propagates, unknown subcommand -> usage on stderr + exit 0, and no
rem interpreter found -> fail-open warning JSON on stdout + exit 0.
rem Interpreter search order: ORCH_LITE_PYTHON, py -3, python, python3, uv.
setlocal

set "ROOT=%~dp0.."

set "SCRIPT="
set "EXTRA="
if /I "%~1"=="session-start" set "SCRIPT=%ROOT%\hooks\session-init.py"
if /I "%~1"=="pre-tool-use" set "SCRIPT=%ROOT%\hooks\dispatch-validate.py"
if /I "%~1"=="gc" set "SCRIPT=%ROOT%\scripts\orch-lite"
if not defined SCRIPT (
  echo usage: orch-lite.cmd session-start or pre-tool-use or gc [flags] 1>&2
  exit /b 0
)

rem The gc subcommand is the CLI's `worktree gc`, so rewrite the arguments here
rem and pass any remaining flags (--dry-run, --branches, ...) through. %* is
rem parse-time expanded, so the extras are collected one shift at a time
rem instead.
if /I not "%~1"=="gc" goto dispatch
shift

:collect
if "%~1"=="" goto dispatch
set "EXTRA=%EXTRA% %~1"
goto collect

:dispatch
if defined ORCH_LITE_PYTHON goto run_override
goto run_search

:run_override
"%ORCH_LITE_PYTHON%" -B "%SCRIPT%"%EXTRA%
exit /b %ERRORLEVEL%

:run_search
rem Presence alone is not enough: hosts can carry a broken stub
rem (py.exe with no registered runtime exits 103 before the hook
rem ever runs), so probe each interpreter with a trivial -c first.
where py >nul 2>nul && py -3 -c "pass" >nul 2>nul && goto run_py
where python >nul 2>nul && python -c "pass" >nul 2>nul && goto run_python
where python3 >nul 2>nul && python3 -c "pass" >nul 2>nul && goto run_python3
where uv >nul 2>nul && goto run_uv
goto no_python

:run_py
py -3 -B "%SCRIPT%"%EXTRA%
exit /b %ERRORLEVEL%

:run_python
python -B "%SCRIPT%"%EXTRA%
exit /b %ERRORLEVEL%

:run_python3
python3 -B "%SCRIPT%"%EXTRA%
exit /b %ERRORLEVEL%

:run_uv
uv run --python 3.12 python -B "%SCRIPT%"%EXTRA%
exit /b %ERRORLEVEL%

:no_python
rem Fail open: never block the host over a missing interpreter; surface it.
echo {"hookSpecificOutput":{"additionalContext":"orch-lite hooks are INACTIVE: no Python interpreter found (search order: ORCH_LITE_PYTHON, py -3, python, python3, uv run). The dispatch gate is not enforcing and the skill context was not injected. Install a Python 3 or set ORCH_LITE_PYTHON."}}
exit /b 0
