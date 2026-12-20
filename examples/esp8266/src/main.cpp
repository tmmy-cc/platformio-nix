#include <Arduino.h>
#include <ArduinoJson.h>

void setup() {
    Serial.begin(115200);
    JsonDocument doc;
    doc["board"] = "d1_mini";
    serializeJson(doc, Serial);
}

void loop() {}
