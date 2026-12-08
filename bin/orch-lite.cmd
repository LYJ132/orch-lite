@echo off
rem orch-lite hook launcher - Windows cmd twin of bin/orch-lite (sh).
rem
rem Same contract: subcommand map, stdin passthrough, the hook's exit code
rem propagates, unknown subcommand -> usage on stderr + exit 0, and no
rem interpreter found -> fail-open warning JSON on stdout + exit 0.
rem Interpreter search order: ORCH_LITE_PYTHON, py -3, python, python3, uv.
setlocal

set "ROOT=%~dp0.."

set "SCRIPT="
if /I "%~1"=="session-start" set "SCRIPT=%ROOT%\hooks\session-init.py"
if /I "%~1"=="pre-tool-use" set "SCRIPT=%ROOT%\hooks\dispatch-validate.py"
if not defined SCRIPT (
  echo usage: orch-lite.cmd session-start or pre-tool-use 1>&2
  exit /b 0
)

if defined ORCH_LITE_PYTHON goto run_override

:run_override
"%ORCH_LITE_PYTHON%" -B "%SCRIPT%"
exit /b %ERRORLEVEL%

where py >nul 2>nul && goto run_py
where python >nul 2>nul && goto run_python
where python3 >nul 2>nul && goto run_python3
where uv >nul 2>nul && goto run_uv
goto no_python

:run_py
py -3 -B "%SCRIPT%"
exit /b %ERRORLEVEL%

:run_python
python -B "%SCRIPT%"
exit /b %ERRORLEVEL%

:run_python3
python3 -B "%SCRIPT%"
exit /b %ERRORLEVEL%

:run_uv
uv run --python 3.12 python -B "%SCRIPT%"
exit /b %ERRORLEVEL%

:no_python
rem Fail open: never block the host over a missing interpreter; surface it.
echo {"hookSpecificOutput":{"additionalContext":"orch-lite hooks are INACTIVE: no Python interpreter found (search order: ORCH_LITE_PYTHON, py -3, python, python3, uv run). The dispatch gate is not enforcing and the skill context was not injected. Install a Python 3 or set ORCH_LITE_PYTHON."}}
exit /b 0
