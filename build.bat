@echo off
rem Builds vicape3k.prg from screens.json and game.asm, packed by tools/pack.py.
rem The packer isn't optional: the game stages code in screen RAM ($1E00), which a
rem plain load would lose to BASIC's READY and RUN.
cd /d "%~dp0"
python tools\build_data.py || exit /b 1
C:\app\acme\acme.exe -f cbm -o gen\vicape3k.raw.prg -l gen\labels.txt game.asm || exit /b 1
python tools\pack.py gen\vicape3k.raw.prg gen\labels.txt vicape3k.prg || exit /b 1
echo built vicape3k.prg
