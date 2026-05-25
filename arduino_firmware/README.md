# Arduino Firmware

Folder roboczy na firmware Arduino.

## Struktura

- src/src.ino - firmware GSR (pomiar rezystancji skory metoda RC + JSON na Serial)

## Co robi firmware

1. Rozladowuje kondensator przez tranzystor rozladowania.
2. Laduje obwod RC przez skore i mierzy czas dojscia do progu napiecia.
3. Wylicza rezystancje z modelu RC:
   R = -t / (C * ln(1 - Vc/Vin))
4. Wysyla wynik jako jedna linie JSON (JSONL), gotowa do parsowania w aplikacji.

Domyslnie:

- baud rate: 115200
- probkowanie: ok. 5 Hz
- filtracja: EMA (wygladzanie) na wartosci rezystancji

## Protokol Serial (pod Flutter)

Na starcie firmware wysyla rekord meta:

{"type":"meta","fw":"gsr-v1","baud":115200,"format":"jsonl"}

Kazdy pomiar to jedna linia JSON:

{"type":"gsr","seq":12,"ms":5023,"ok":1,"r_ohm":73456.12,"r_filtered_ohm":72990.40,"v_start":0.0123,"v_end":2.5031,"t_us":40123}

W przypadku bledu pomiaru:

{"type":"gsr","seq":13,"ms":5230,"ok":0,"error":"MEASURE_TIMEOUT_OR_INVALID"}

## Jak wgrać na Arduino (Arduino IDE)

1. Otwórz Arduino IDE.
2. Wejdź w File -> Open i wskaż plik `src/src.ino` z tego folderu.
3. Wybierz płytkę: Tools -> Board.
4. Wybierz port: Tools -> Port.
5. Kliknij Upload.

## Jak wgrać z Arduino CLI (opcjonalnie)

Przykład dla Arduino Mega 2560 (zmień port, jeśli masz inny):

1. Kompilacja:
   arduino-cli compile --fqbn arduino:avr:mega .\src

2. Wgrywanie:
   arduino-cli upload -p COM3 --fqbn arduino:avr:mega .\src

## Jak wgrać z VS Code

W workspace dodane są zadania w pliku `.vscode/tasks.json`:

1. Uruchom `Terminal -> Run Task`.
2. Wybierz `Arduino: Upload`.
3. Podaj port COM (FQBN domyślnie jest ustawiony na Mega).

Możesz też uruchomić `Arduino: Board List`, żeby sprawdzić dostępne porty.

### Tryb 1 klik (Mega)

Dodany jest task:

- `Arduino: Upload Mega (One Click COM3)`

Jak to działa:

1. VS Code najpierw uruchamia kompilację (`Arduino: Compile Mega`).
2. Jeśli kompilacja się powiedzie, automatycznie uruchamia upload na `COM3` i `arduino:avr:mega`.

Jeśli masz inny port niż COM3, zmień jedną wartość w [../.vscode/tasks.json](../.vscode/tasks.json):

- w tasku `Arduino: Upload Mega (One Click COM3)` podmień `-p COM3` na swój port, np. `-p COM10`.

## Przydatne FQBN

- UNO: arduino:avr:uno
- Nano (ATmega328P): arduino:avr:nano
- Mega 2560: arduino:avr:mega
