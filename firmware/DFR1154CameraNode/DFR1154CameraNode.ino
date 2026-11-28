/*!
 * @file DFR1154CameraNode.ino
 * @brief STAGE 5: DFRobot ESP32-S3 AI Camera (DFR1154, OV3660) - Telegram photos + motion trigger + live RTSP.
 *
 * Everything Stage 3 did, unchanged:
 *   - WiFi via captive portal (WiFiManager): AP "DFRobotCam-Setup" (12345678) -> 192.168.4.1. "CLR" on serial wipes it.
 *   - Telegram bot: /photo /sensor /status /privacy on|off /help.
 *   - HTTP GET /trigger from the C6 motion node -> photo to Telegram (15 s cooldown, IR in the dark).
 *   - Privacy mode (persisted in NVS) blocks every capture.
 * New in Stage 5:
 *   - Live RTSP stream (MJPEG over RTP) at rtsp://RTSP_USER:RTSP_PASS@<ip>:554/  - for PhoneBox's Camera widget,
 *     VLC, etc. Sent from its own FreeRTOS task, so Telegram uploads no longer freeze anything.
 *   - HTTP GET /snapshot -> one JPEG (same privacy rule).
 *   - Privacy mode also stops the stream (no frames are sent at all while it is ON).
 *   - In the dark (last light from the C6 below the threshold) the IR illuminator stays on while someone is watching.
 *
 * Board settings (arduino-cli FQBN):
 *   esp32:esp32:esp32s3:PSRAM=opi,FlashSize=16M,PartitionScheme=huge_app,CDCOnBoot=cdc
 * Libraries: WiFiManager (tzapu), ArduinoJson 7, ESP32-RTSPServer 1.3.5 (rjsachse).
 */
#include "secrets.h"          // BOT_TOKEN, CHAT_ID, RTSP_USER, RTSP_PASS
#include <WiFi.h>
#include <WiFiManager.h>
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <WebServer.h>
#include <ESPmDNS.h>
#include <ArduinoJson.h>
#include <Preferences.h>
#include "src/rtsp/ESP32-RTSPServer.h"   // vendored ESP32-RTSPServer 1.3.5 (MIT) with a Session-header fix
#include "esp_camera.h"

#ifndef RTSP_USER
#define RTSP_USER ""
#endif
#ifndef RTSP_PASS
#define RTSP_PASS ""
#endif

// ---- OV3660 camera pin map for DFR1154 ----
#define PWDN_GPIO_NUM  -1
#define RESET_GPIO_NUM -1
#define XCLK_GPIO_NUM   5
#define SIOD_GPIO_NUM   8
#define SIOC_GPIO_NUM   9
#define Y9_GPIO_NUM     4
#define Y8_GPIO_NUM     6
#define Y7_GPIO_NUM     7
#define Y6_GPIO_NUM     14
#define Y5_GPIO_NUM     17
#define Y4_GPIO_NUM     21
#define Y3_GPIO_NUM     18
#define Y2_GPIO_NUM     16
#define VSYNC_GPIO_NUM  1
#define HREF_GPIO_NUM   2
#define PCLK_GPIO_NUM   15

#define LED_GPIO_NUM    3     // onboard LED
#define IR_GPIO_NUM     47    // IR illuminator

#define AP_NAME  "DFRobotCam-Setup"
#define AP_PASS  "12345678"

const char *TELEGRAM_HOST = "api.telegram.org";
const uint32_t POLL_INTERVAL_MS = 1500;

int64_t  lastUpdateId = 0;
uint32_t lastPoll = 0;

WebServer server(80);
uint32_t lastTriggerMs = 0;
const uint32_t TRIGGER_COOLDOWN_MS = 15000;
#define MDNS_NAME "dfrobotcam"

volatile int lastLight = -1;           // last light value reported by the C6 (-1 = unknown)
#define LIGHT_DARK_THRESHOLD 100

Preferences prefs;
volatile bool privacyMode = false;

#define C6_MDNS "dfrobotmotion"
#define C6_FALLBACK_IP "192.168.1.27"
String c6BaseUrl;

// ---- RTSP ----
#define RTSP_PORT        554
#define STREAM_MAX_FPS   12          // cap: PhoneBox asks 1-10 fps, VLC is happy with ~12
RTSPServer rtspServer;
TaskHandle_t videoTaskHandle = NULL;
SemaphoreHandle_t camMutex = NULL;   // one user of the camera driver at a time
volatile uint32_t lastStreamFrameMs = 0;
volatile uint32_t streamFrames = 0;
bool rtspUp = false;
int jpegQuality = 12;

bool isDark() { return lastLight >= 0 && lastLight < LIGHT_DARK_THRESHOLD; }
bool streaming() { return lastStreamFrameMs != 0 && millis() - lastStreamFrameMs < 2000; }

// ------------------------------------------------------------------ camera
bool initCamera()
{
  camera_config_t config = {};
  config.ledc_channel = LEDC_CHANNEL_0;
  config.ledc_timer   = LEDC_TIMER_0;
  config.pin_d0 = Y2_GPIO_NUM;
  config.pin_d1 = Y3_GPIO_NUM;
  config.pin_d2 = Y4_GPIO_NUM;
  config.pin_d3 = Y5_GPIO_NUM;
  config.pin_d4 = Y6_GPIO_NUM;
  config.pin_d5 = Y7_GPIO_NUM;
  config.pin_d6 = Y8_GPIO_NUM;
  config.pin_d7 = Y9_GPIO_NUM;
  config.pin_xclk     = XCLK_GPIO_NUM;
  config.pin_pclk     = PCLK_GPIO_NUM;
  config.pin_vsync    = VSYNC_GPIO_NUM;
  config.pin_href     = HREF_GPIO_NUM;
  config.pin_sccb_sda = SIOD_GPIO_NUM;
  config.pin_sccb_scl = SIOC_GPIO_NUM;
  config.pin_pwdn     = PWDN_GPIO_NUM;
  config.pin_reset    = RESET_GPIO_NUM;
  config.xclk_freq_hz = 20000000;
  config.pixel_format = PIXFORMAT_JPEG;
  config.frame_size   = FRAMESIZE_SVGA;   // 800x600 for both the stream and the photos
  config.jpeg_quality = jpegQuality;
  // Streaming: two buffers, always the newest frame (no stale photos either).
  config.fb_count     = 2;
  config.fb_location  = CAMERA_FB_IN_PSRAM;
  config.grab_mode    = CAMERA_GRAB_LATEST;

  if (!psramFound()) {
    Serial.println("WARN: no PSRAM found - dropping to DRAM/VGA, 1 buffer");
    config.frame_size  = FRAMESIZE_VGA;
    config.fb_location = CAMERA_FB_IN_DRAM;
    config.fb_count    = 1;
    config.grab_mode   = CAMERA_GRAB_WHEN_EMPTY;
  }

  esp_err_t err = esp_camera_init(&config);
  if (err != ESP_OK) {
    Serial.printf("Camera init failed: 0x%x\n", err);
    return false;
  }

  sensor_t *s = esp_camera_sensor_get();
  if (s) {
    s->set_vflip(s, 1);       // sensor is mounted upside down
    s->set_hmirror(s, 1);
    jpegQuality = s->status.quality;
  }
  return true;
}

/// Captures one fresh frame into a PSRAM copy (caller frees it), so the camera is free again at once and the
/// stream keeps running while the copy is uploaded. useIR lights the scene first.
uint8_t *captureCopy(size_t &len, uint16_t &w, uint16_t &h, bool useIR)
{
  len = 0;
  if (xSemaphoreTake(camMutex, pdMS_TO_TICKS(3000)) != pdTRUE) return nullptr;
  bool irWasOn = digitalRead(IR_GPIO_NUM) == HIGH;
  if (useIR && !irWasOn) { digitalWrite(IR_GPIO_NUM, HIGH); delay(150); }

  for (int i = 0; i < 3; i++) {           // let auto-exposure settle
    camera_fb_t *f = esp_camera_fb_get();
    if (f) esp_camera_fb_return(f);
    delay(80);
  }
  camera_fb_t *fb = esp_camera_fb_get();
  if (useIR && !irWasOn) digitalWrite(IR_GPIO_NUM, LOW);

  uint8_t *copy = nullptr;
  if (fb) {
    copy = (uint8_t *)(psramFound() ? ps_malloc(fb->len) : malloc(fb->len));
    if (copy) {
      memcpy(copy, fb->buf, fb->len);
      len = fb->len; w = fb->width; h = fb->height;
    }
    esp_camera_fb_return(fb);
  }
  xSemaphoreGive(camMutex);
  return copy;
}

// ------------------------------------------------------------------ RTSP video task
void videoTask(void *)
{
  const TickType_t minGap = pdMS_TO_TICKS(1000 / STREAM_MAX_FPS);
  TickType_t lastSend = 0;
  for (;;) {
    if (privacyMode || !rtspServer.readyToSendFrame()) {
      // nobody watching (or privacy ON): IR off unless a photo is using it
      if (!streaming() && digitalRead(IR_GPIO_NUM) == HIGH && xSemaphoreTake(camMutex, 0) == pdTRUE) {
        digitalWrite(IR_GPIO_NUM, LOW);
        xSemaphoreGive(camMutex);
      }
      vTaskDelay(pdMS_TO_TICKS(10));
      continue;
    }
    TickType_t now = xTaskGetTickCount();
    if (now - lastSend < minGap) { vTaskDelay(minGap - (now - lastSend)); continue; }

    if (xSemaphoreTake(camMutex, pdMS_TO_TICKS(50)) == pdTRUE) {
      digitalWrite(IR_GPIO_NUM, isDark() ? HIGH : LOW);   // night: light the scene while watched
      camera_fb_t *fb = esp_camera_fb_get();
      if (fb) {
        rtspServer.sendRTSPFrame(fb->buf, fb->len, jpegQuality, fb->width, fb->height);
        esp_camera_fb_return(fb);
        lastStreamFrameMs = millis();
        streamFrames++;
      }
      xSemaphoreGive(camMutex);
      lastSend = xTaskGetTickCount();
    }
    vTaskDelay(1);
  }
}

bool startRtsp()
{
  rtspServer.maxRTSPClients = 3;
  if (strlen(RTSP_USER) && strlen(RTSP_PASS)) rtspServer.setCredentials(RTSP_USER, RTSP_PASS);
  if (!rtspServer.init(RTSPServer::VIDEO_ONLY, RTSP_PORT)) {
    Serial.println("RTSP server failed to start");
    return false;
  }
  xTaskCreatePinnedToCore(videoTask, "rtspVideo", 8192, NULL, 9, &videoTaskHandle, 1);
  Serial.printf("RTSP up: rtsp://%s%s@%s:%d/\n", RTSP_USER, strlen(RTSP_PASS) ? ":****" : "",
                WiFi.localIP().toString().c_str(), RTSP_PORT);
  return true;
}

// ------------------------------------------------------------------ telegram helpers
String urlEncode(const String &s)
{
  static const char *hex = "0123456789ABCDEF";
  String out;
  for (size_t i = 0; i < s.length(); i++) {
    char c = s[i];
    if (isalnum((unsigned char)c) || c == '-' || c == '_' || c == '.' || c == '~') {
      out += c;
    } else {
      out += '%';
      out += hex[(c >> 4) & 0xF];
      out += hex[c & 0xF];
    }
  }
  return out;
}

String tgApiGet(const String &method, const String &query)
{
  WiFiClientSecure client;
  client.setInsecure();
  client.setTimeout(10000);
  HTTPClient https;
  String url = "https://" + String(TELEGRAM_HOST) + "/bot" + String(BOT_TOKEN) +
               "/" + method + "?" + query;
  if (!https.begin(client, url)) return "";
  int code = https.GET();
  String body = (code > 0) ? https.getString() : "";
  https.end();
  return body;
}

void tgSendMessage(const String &chatId, const String &text)
{
  tgApiGet("sendMessage", "chat_id=" + chatId + "&text=" + urlEncode(text));
}

// Capture a frame and POST it to Telegram sendPhoto (multipart Content-Length must be 32-bit).
bool sendPhotoToTelegram(const String &chatId, const String &caption, bool useIR)
{
  size_t len; uint16_t w = 0, h = 0;
  uint8_t *jpg = captureCopy(len, w, h, useIR);
  if (!jpg) { Serial.println("Capture failed"); return false; }
  Serial.printf("Captured %u bytes (%ux%u)%s\n", (unsigned)len, w, h, useIR ? " [IR]" : "");

  WiFiClientSecure client;
  client.setInsecure();
  client.setTimeout(15000);
  if (!client.connect(TELEGRAM_HOST, 443)) {
    Serial.println("TLS connect to Telegram failed");
    free(jpg);
    return false;
  }

  String boundary = "DFRobotCamBoundary";
  String head = "--" + boundary + "\r\n"
                "Content-Disposition: form-data; name=\"chat_id\"\r\n\r\n" + chatId + "\r\n";
  if (caption.length()) {
    head += "--" + boundary + "\r\n"
            "Content-Disposition: form-data; name=\"caption\"\r\n\r\n" + caption + "\r\n";
  }
  head += "--" + boundary + "\r\n"
          "Content-Disposition: form-data; name=\"photo\"; filename=\"cam.jpg\"\r\n"
          "Content-Type: image/jpeg\r\n\r\n";
  String tail = "\r\n--" + boundary + "--\r\n";
  uint32_t totalLen = head.length() + len + tail.length();

  client.printf("POST /bot%s/sendPhoto HTTP/1.1\r\n", BOT_TOKEN);
  client.printf("Host: %s\r\n", TELEGRAM_HOST);
  client.printf("Content-Length: %u\r\n", (unsigned)totalLen);
  client.printf("Content-Type: multipart/form-data; boundary=%s\r\n", boundary.c_str());
  client.print("Connection: close\r\n\r\n");
  client.print(head);

  const uint8_t *buf = jpg;
  size_t remaining = len;
  while (remaining) {
    size_t chunk = remaining > 1024 ? 1024 : remaining;
    client.write(buf, chunk);
    buf += chunk;
    remaining -= chunk;
  }
  client.print(tail);
  free(jpg);

  uint32_t t0 = millis();
  String statusLine;
  while (millis() - t0 < 15000) {
    if (client.available()) { statusLine = client.readStringUntil('\n'); break; }
    delay(10);
  }
  client.stop();
  Serial.print("sendPhoto response: ");
  Serial.println(statusLine.length() ? statusLine : "(timeout)");
  return statusLine.indexOf("200") >= 0;
}

void resolveC6()
{
  IPAddress ip = MDNS.queryHost(C6_MDNS, 2000);
  if (ip == IPAddress((uint32_t)0)) ip.fromString(C6_FALLBACK_IP);
  c6BaseUrl = "http://" + ip.toString();
}

String fetchSensorData()
{
  if (WiFi.status() != WL_CONNECTED) return "";
  if (c6BaseUrl.isEmpty()) resolveC6();

  HTTPClient http;
  if (!http.begin(c6BaseUrl + "/sensor")) return "";
  http.setTimeout(8000);
  int code = http.GET();
  String body = (code == 200) ? http.getString() : String("");
  http.end();
  if (code != 200) c6BaseUrl = "";
  return body;
}

String uptimeStr()
{
  uint32_t s = millis() / 1000;
  uint32_t h = s / 3600; uint32_t m = (s % 3600) / 60; s %= 60;
  char buf[24];
  snprintf(buf, sizeof(buf), "%luh %lum %lus", (unsigned long)h, (unsigned long)m, (unsigned long)s);
  return String(buf);
}

String rtspUrlForHumans()
{
  return "rtsp://" + WiFi.localIP().toString() + ":" + String(RTSP_PORT) + "/";
}

const char *HELP_TEXT =
  "DFRobot Motion Cam - commands\n\n"
  "/photo - take a photo now\n"
  "/sensor - live sensor readings (no photo)\n"
  "/status - system status\n"
  "/privacy on - stop all captures and the live stream\n"
  "/privacy off - resume captures\n"
  "/help - show this message\n\n"
  "Motion is detected automatically; when armed it sends a photo with sensor info. "
  "In the dark the IR illuminator turns on for night shots. "
  "Live view: RTSP stream (PhoneBox / VLC).";

void setPrivacy(bool on)
{
  privacyMode = on;
  prefs.putBool("privacy", on);
  if (on) digitalWrite(IR_GPIO_NUM, LOW);
}

void pollTelegram()
{
  char offset[24];
  snprintf(offset, sizeof(offset), "%lld", (long long)(lastUpdateId + 1));
  String body = tgApiGet("getUpdates", "offset=" + String(offset) + "&timeout=0");
  if (body.isEmpty()) return;

  JsonDocument doc;
  DeserializationError err = deserializeJson(doc, body);
  if (err) { Serial.printf("JSON parse err: %s\n", err.c_str()); return; }
  if (!doc["ok"].as<bool>()) return;

  for (JsonObject upd : doc["result"].as<JsonArray>()) {
    int64_t uid = upd["update_id"] | (int64_t)0;
    if (uid > lastUpdateId) lastUpdateId = uid;

    const char *text = upd["message"]["text"] | "";
    int64_t chat = upd["message"]["chat"]["id"] | (int64_t)0;
    char chatBuf[24];
    snprintf(chatBuf, sizeof(chatBuf), "%lld", (long long)chat);
    String chatId = String(chatBuf);

    Serial.printf("msg from %s: \"%s\"\n", chatId.c_str(), text);
    String t = String(text);

    if (t.startsWith("/help") || t.startsWith("/start")) {
      tgSendMessage(chatId, HELP_TEXT);

    } else if (t.startsWith("/photo")) {
      if (privacyMode) {
        tgSendMessage(chatId, "Privacy mode is ON - captures are blocked. Send /privacy off to resume.");
      } else {
        bool dark = isDark();
        tgSendMessage(chatId, "Taking a photo...");
        digitalWrite(LED_GPIO_NUM, HIGH);
        sendPhotoToTelegram(chatId, dark ? "On-demand photo (IR night mode)" : "On-demand photo", dark);
        digitalWrite(LED_GPIO_NUM, LOW);
      }

    } else if (t.startsWith("/sensor")) {
      tgSendMessage(chatId, "Reading sensor...");
      String data = fetchSensorData();
      tgSendMessage(chatId, data.length() ? data : "Could not reach the motion sensor (C6 offline?).");

    } else if (t.startsWith("/privacy")) {
      String arg = t.substring(8);
      arg.trim();
      if (arg.startsWith("on")) {
        setPrivacy(true);
        tgSendMessage(chatId, "Privacy mode ON. No photos will be captured (motion or /photo) and the live stream is off.");
      } else if (arg.startsWith("off")) {
        setPrivacy(false);
        tgSendMessage(chatId, "Privacy mode OFF. Camera is armed again.");
      } else {
        tgSendMessage(chatId, String("Privacy mode is currently ") + (privacyMode ? "ON" : "OFF") +
                              ".\nUse /privacy on or /privacy off.");
      }

    } else if (t.startsWith("/status")) {
      String s = "DFRobot Motion Cam status\n";
      s += "Privacy: " + String(privacyMode ? "ON (captures + stream blocked)" : "OFF (armed)") + "\n";
      s += "Last light: " + (lastLight >= 0 ? String(lastLight) : String("unknown")) + "\n";
      s += "IP: " + WiFi.localIP().toString() + "\n";
      s += "Live stream: " + String(rtspUp ? rtspUrlForHumans() : String("off")) +
           (streaming() ? " (someone is watching)" : "") + "\n";
      s += "Uptime: " + uptimeStr();
      tgSendMessage(chatId, s);

    } else {
      tgSendMessage(chatId, "Unknown command. Send /help for the list.");
    }
  }
}

// ------------------------------------------------------------------ http server
void setupHttpServer()
{
  if (MDNS.begin(MDNS_NAME)) {
    MDNS.addService("http", "tcp", 80);
    MDNS.addService("rtsp", "tcp", RTSP_PORT);
    Serial.printf("mDNS up: http://%s.local/\n", MDNS_NAME);
  } else {
    Serial.println("mDNS start failed");
  }

  server.on("/", []() {
    String s = "DFRobot Motion Cam OK\nIP: " + WiFi.localIP().toString() +
               "\nGET /trigger to capture + send a photo.\n"
               "GET /snapshot for one JPEG.\n"
               "Live: " + rtspUrlForHumans() + " (RTSP, login required)\n"
               "Privacy: " + String(privacyMode ? "ON" : "OFF") + "\n";
    server.send(200, "text/plain", s);
  });

  // One JPEG, for a quick look in a browser (same privacy rule as photos).
  server.on("/snapshot", []() {
    if (privacyMode) { server.send(403, "text/plain", "privacy"); return; }
    size_t len; uint16_t w = 0, h = 0;
    uint8_t *jpg = captureCopy(len, w, h, isDark());
    if (!jpg) { server.send(503, "text/plain", "capture failed"); return; }
    server.sendHeader("Cache-Control", "no-store");
    server.setContentLength(len);
    server.send(200, "image/jpeg", "");
    server.client().write(jpg, len);
    free(jpg);
  });

  // Called by the C6 when it detects motion.
  server.on("/trigger", []() {
    if (privacyMode) {
      Serial.println("HTTP /trigger ignored (privacy mode)");
      server.send(200, "text/plain", "privacy");
      return;
    }
    uint32_t now = millis();
    if (lastTriggerMs != 0 && now - lastTriggerMs < TRIGGER_COOLDOWN_MS) {
      Serial.println("HTTP /trigger ignored (cooldown)");
      server.send(429, "text/plain", "cooldown");
      return;
    }
    lastTriggerMs = now;

    int light = server.hasArg("light") ? server.arg("light").toInt() : -1;
    String info = server.hasArg("info") ? server.arg("info") : String("Motion detected");
    if (light >= 0) lastLight = light;
    bool dark = isDark();
    if (dark) info += "\n(IR night mode ON)";

    server.send(200, "text/plain", "triggered");
    Serial.printf("HTTP /trigger -> capturing (light=%d dark=%d)\n", light, dark);
    digitalWrite(LED_GPIO_NUM, HIGH);
    sendPhotoToTelegram(String(CHAT_ID), info, dark);
    digitalWrite(LED_GPIO_NUM, LOW);
  });

  server.onNotFound([]() { server.send(404, "text/plain", "not found"); });
  server.begin();
  Serial.println("HTTP server started on port 80 (/ /trigger /snapshot)");
}

// ------------------------------------------------------------------ setup / loop
void setup()
{
  Serial.begin(115200);
  delay(2000);
  Serial.println();
  Serial.println("=== DFR1154 Camera Node - Stage 5 (Telegram + /trigger + RTSP live) ===");

  pinMode(LED_GPIO_NUM, OUTPUT);
  pinMode(IR_GPIO_NUM, OUTPUT);
  digitalWrite(IR_GPIO_NUM, LOW);
  camMutex = xSemaphoreCreateMutex();

  prefs.begin("dfrobotcam", false);
  privacyMode = prefs.getBool("privacy", false);
  Serial.printf("Privacy mode restored: %s\n", privacyMode ? "ON" : "OFF");

  WiFi.mode(WIFI_STA);
  WiFi.setSleep(false);

  WiFiManager wm;
  wm.setConfigPortalTimeout(300);
  wm.setConnectTimeout(20);
  Serial.printf("If unconfigured, join WiFi AP '%s' (pass '%s') -> 192.168.4.1\n", AP_NAME, AP_PASS);

  if (!wm.autoConnect(AP_NAME, AP_PASS)) {
    Serial.println("WiFi not configured / portal timed out. Restarting...");
    delay(1000);
    ESP.restart();
    return;
  }
  Serial.print("WiFi OK, IP = ");
  Serial.println(WiFi.localIP());

  if (!initCamera()) {
    Serial.println("Halting: camera init failed.");
    return;
  }
  Serial.println("Camera OK.");

  String body = tgApiGet("getUpdates", "offset=-1");
  JsonDocument doc;
  if (!deserializeJson(doc, body)) {
    for (JsonObject upd : doc["result"].as<JsonArray>()) {
      int64_t uid = upd["update_id"] | (int64_t)0;
      if (uid > lastUpdateId) lastUpdateId = uid;
    }
  }
  setupHttpServer();
  rtspUp = startRtsp();

  tgSendMessage(String(CHAT_ID),
                String("Camera online. Privacy mode is ") + (privacyMode ? "ON" : "OFF") +
                ".\nLive stream: " + (rtspUp ? rtspUrlForHumans() : String("failed to start")) +
                "\nSend /help for commands.");
  Serial.println("Ready. Waiting for /photo, HTTP /trigger or RTSP viewers ...");
}

void loop()
{
  if (Serial.available()) {
    String cmd = Serial.readStringUntil('\n');
    cmd.trim();
    if (cmd == "CLR") {
      Serial.println("Erasing saved WiFi, restarting...");
      WiFiManager wm;
      wm.resetSettings();
      delay(500);
      ESP.restart();
    } else if (cmd == "STAT") {
      Serial.printf("stream frames=%lu watching=%d privacy=%d heap=%u psram=%u\n",
                    (unsigned long)streamFrames, streaming(), privacyMode,
                    (unsigned)ESP.getFreeHeap(), (unsigned)ESP.getFreePsram());
    }
  }

  server.handleClient();

  if (millis() - lastPoll >= POLL_INTERVAL_MS) {
    lastPoll = millis();
    if (WiFi.status() == WL_CONNECTED) pollTelegram();
  }
  delay(20);
}
