#include <WiFi.h>
#include <WebSocketsClient.h>
#include <OneWire.h>
#include <DallasTemperature.h>

// WIFI
const char* ssid = "Dule";
const char* password = "20042004";

// SERVER
const char* host = "192.168.68.103";
const uint16_t port = 8080;

// ECG pins
#define ECG_OUTPUT 32
#define LO_MINUS 26
#define LO_PLUS 27

// TEMP pin
#define TEMP_PIN 4

const uint32_t SAMPLE_PERIOD_MS = 4;        // 250 EKG uzoraka u sekundi
const int BATCH_SIZE = 25;                  // 10 poruka u sekundi
const uint32_t TEMP_INTERVAL_MS = 2000;
const uint32_t TEMP_CONVERSION_MS = 800;    // DS18B20 treba do 750 ms (12 bita)

struct EcgSample {
  uint16_t value;
  bool leadsOff;
};

OneWire oneWire(TEMP_PIN);
DallasTemperature sensors(&oneWire);
WebSocketsClient webSocket;
QueueHandle_t ecgQueue;

float temperature = DEVICE_DISCONNECTED_C;
bool converting = false;
uint32_t lastTempRequest = 0;

EcgSample batch[BATCH_SIZE];
int batchCount = 0;

void webSocketEvent(WStype_t type, uint8_t * payload, size_t length) {
  switch (type) {
    case WStype_CONNECTED:
      Serial.println("WebSocket connected");
      break;
    case WStype_DISCONNECTED:
      Serial.println("WebSocket disconnected");
      break;
    default:
      break;
  }
}

// Zaseban task: razmak izmedju uzoraka ostaje 4 ms i dok loop() salje podatke.
void ecgTask(void *) {
  TickType_t lastWake = xTaskGetTickCount();
  for (;;) {
    vTaskDelayUntil(&lastWake, pdMS_TO_TICKS(SAMPLE_PERIOD_MS));
    EcgSample s;
    s.leadsOff = digitalRead(LO_PLUS) == HIGH || digitalRead(LO_MINUS) == HIGH;
    s.value = analogRead(ECG_OUTPUT);
    xQueueSend(ecgQueue, &s, 0);
  }
}

// Pokrene mjerenje i pokupi rezultat kasnije, bez cekanja.
void updateTemperature() {
  uint32_t now = millis();
  if (converting && now - lastTempRequest >= TEMP_CONVERSION_MS) {
    temperature = sensors.getTempCByIndex(0);
    converting = false;
    Serial.printf("Temp: %.2f\n", temperature);
  } else if (!converting && now - lastTempRequest >= TEMP_INTERVAL_MS) {
    sensors.requestTemperatures();
    lastTempRequest = now;
    converting = true;
  }
}

// {"ecg":[...],"temp":25.12,"leadsOff":false}
// ecg je prazan kad elektrode nisu spojene; temp je null kad senzor ne odgovara.
void sendBatch() {
  // Smetnje od 50 Hz kratko podignu LO pinove i kad su elektrode spojene,
  // zato odlucuje vecina uzoraka u paketu (100 ms = 5 perioda mreze).
  int offCount = 0;
  for (const EcgSample &s : batch) offCount += s.leadsOff;
  bool leadsOff = offCount > BATCH_SIZE / 2;

  String payload;
  payload.reserve(200);
  payload = "{\"ecg\":[";
  if (!leadsOff) {
    for (int i = 0; i < BATCH_SIZE; i++) {
      if (i > 0) payload += ',';
      payload += batch[i].value;
    }
  }
  payload += "],\"temp\":";
  if (temperature == DEVICE_DISCONNECTED_C) payload += "null";
  else payload += String(temperature, 2);
  payload += ",\"leadsOff\":";
  payload += leadsOff ? "true" : "false";
  payload += "}";

  webSocket.sendTXT(payload);
}

void setup() {
  Serial.begin(9600);

  pinMode(LO_MINUS, INPUT);
  pinMode(LO_PLUS, INPUT);

  sensors.begin();
  sensors.setWaitForConversion(false);

  // WIFI CONNECT
  WiFi.begin(ssid, password);
  Serial.print("Connecting WiFi");
  while (WiFi.status() != WL_CONNECTED) {
    delay(500);
    Serial.print(".");
  }
  Serial.println("\nWiFi connected");

  // WEBSOCKET CONNECT
  webSocket.begin(host, port, "/");
  webSocket.onEvent(webSocketEvent);
  webSocket.setReconnectInterval(2000);

  ecgQueue = xQueueCreate(250, sizeof(EcgSample));  // 1 sekunda rezerve
  xTaskCreatePinnedToCore(ecgTask, "ecg", 4096, NULL, 5, NULL, 1);
}

void loop() {
  webSocket.loop();
  updateTemperature();

  EcgSample s;
  while (xQueueReceive(ecgQueue, &s, 0) == pdTRUE) {
    batch[batchCount++] = s;
    if (batchCount == BATCH_SIZE) {
      if (webSocket.isConnected()) sendBatch();
      batchCount = 0;
    }
  }
  delay(1);
}
