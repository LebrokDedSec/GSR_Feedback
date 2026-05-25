// GSR firmware v1
// Protokol wyjsciowy: JSON lines (1 rekord = 1 linia), latwe do parsowania w aplikacji Flutter.

// Piny ukladu pomiarowego
const uint8_t PIN_DISCHARGE = A1;  // Tranzystor rozladowania (NPN)
const uint8_t PIN_CHARGE = 34;     // Tranzystor ladowania (PNP)
const uint8_t PIN_SENSE = A7;      // Wejscie ADC napiecia kondensatora

// Parametry modelu RC
const float CAPACITANCE_F = 680e-6f;     // 680 uF
const float SUPPLY_VOLTAGE = 5.0f;       // Vcc (dla Mega zwykle 5V)
const float TARGET_VOLTAGE = 1.2f;       // Nizszy prog = szybszy pomiar (kosztem nieco wiekszego szumu)

// Parametry pomiaru i transmisji
const unsigned long CHARGE_TIMEOUT_US = 10000000UL;  // 10 s
const unsigned long DISCHARGE_MS = 60;               // Krotszy cykl -> szybsza odpowiedz wykresu
const unsigned long SAMPLE_PERIOD_MS = 50;           // Docelowo do ~20 Hz, realnie zalezne od czasu pomiaru
const uint8_t ADC_AVG_SAMPLES = 4;                   // Mniejsze usrednianie = mniejsza latencja
const float EMA_ALPHA = 0.55f;                       // Wieksza alpha = szybsza reakcja filtra

unsigned long lastSampleMs = 0;
unsigned long sequenceId = 0;
float filteredResistance = 0.0f;
bool hasFiltered = false;

static float adcToVoltage(uint16_t raw) {
  return (raw * SUPPLY_VOLTAGE) / 1023.0f;
}

static uint16_t analogReadAveraged(uint8_t sampleCount) {
  unsigned long sum = 0;
  for (uint8_t i = 0; i < sampleCount; i++) {
    sum += analogRead(PIN_SENSE);
    delayMicroseconds(50);
  }
  return (uint16_t)(sum / sampleCount);
}

static bool measureResistance(float& resistanceOhm, float& startVoltage, float& endVoltage, unsigned long& chargeUs) {
  digitalWrite(PIN_DISCHARGE, HIGH);
  delay(DISCHARGE_MS);
  digitalWrite(PIN_DISCHARGE, LOW);

  startVoltage = adcToVoltage(analogReadAveraged(ADC_AVG_SAMPLES));

  const unsigned long t0 = micros();
  digitalWrite(PIN_CHARGE, LOW);

  endVoltage = 0.0f;
  chargeUs = 0;

  while (endVoltage < TARGET_VOLTAGE) {
    endVoltage = adcToVoltage(analogReadAveraged(ADC_AVG_SAMPLES));
    chargeUs = micros() - t0;

    if (chargeUs >= CHARGE_TIMEOUT_US) {
      digitalWrite(PIN_CHARGE, HIGH);
      return false;
    }
  }

  digitalWrite(PIN_CHARGE, HIGH);

  const float tSec = chargeUs / 1000000.0f;
  const float logArg = 1.0f - (endVoltage / SUPPLY_VOLTAGE);

  if (logArg <= 0.001f) {
    return false;
  }

  const float denominator = CAPACITANCE_F * log(logArg);
  resistanceOhm = -tSec / denominator;

  return isfinite(resistanceOhm) && resistanceOhm > 0.0f;
}

static void printMeasurementOk(unsigned long seq, float rOhm, float rFilteredOhm, float vStart, float vEnd, unsigned long tUs) {
  Serial.print('{');
  Serial.print("\"type\":\"gsr\",");
  Serial.print("\"seq\":"); Serial.print(seq); Serial.print(',');
  Serial.print("\"ms\":"); Serial.print(millis()); Serial.print(',');
  Serial.print("\"ok\":1,");
  Serial.print("\"r_ohm\":"); Serial.print(rOhm, 2); Serial.print(',');
  Serial.print("\"r_filtered_ohm\":"); Serial.print(rFilteredOhm, 2); Serial.print(',');
  Serial.print("\"v_start\":"); Serial.print(vStart, 4); Serial.print(',');
  Serial.print("\"v_end\":"); Serial.print(vEnd, 4); Serial.print(',');
  Serial.print("\"t_us\":"); Serial.print(tUs);
  Serial.println('}');
}

static void printMeasurementError(unsigned long seq, const char* errCode) {
  Serial.print('{');
  Serial.print("\"type\":\"gsr\",");
  Serial.print("\"seq\":"); Serial.print(seq); Serial.print(',');
  Serial.print("\"ms\":"); Serial.print(millis()); Serial.print(',');
  Serial.print("\"ok\":0,");
  Serial.print("\"error\":\""); Serial.print(errCode); Serial.print("\"");
  Serial.println('}');
}

void setup() {
  Serial.begin(115200);

  pinMode(PIN_DISCHARGE, OUTPUT);
  pinMode(PIN_CHARGE, OUTPUT);

  // Stan bezpieczny: brak ladowania i brak aktywnego rozladowania.
  digitalWrite(PIN_CHARGE, HIGH);
  digitalWrite(PIN_DISCHARGE, LOW);

  Serial.println(F("{\"type\":\"meta\",\"fw\":\"gsr-v1\",\"baud\":115200,\"format\":\"jsonl\"}"));
}

void loop() {
  const unsigned long now = millis();
  if (now - lastSampleMs < SAMPLE_PERIOD_MS) {
    return;
  }
  lastSampleMs = now;

  float resistanceOhm = 0.0f;
  float startVoltage = 0.0f;
  float endVoltage = 0.0f;
  unsigned long chargeUs = 0;
  const unsigned long seq = sequenceId++;

  if (!measureResistance(resistanceOhm, startVoltage, endVoltage, chargeUs)) {
    printMeasurementError(seq, "MEASURE_TIMEOUT_OR_INVALID");
    return;
  }

  if (!hasFiltered) {
    filteredResistance = resistanceOhm;
    hasFiltered = true;
  } else {
    filteredResistance = EMA_ALPHA * resistanceOhm + (1.0f - EMA_ALPHA) * filteredResistance;
  }

  printMeasurementOk(seq, resistanceOhm, filteredResistance, startVoltage, endVoltage, chargeUs);
}
