#pragma once

#include <Arduino.h>
#include <BLE2902.h>
#include <BLEDevice.h>
#include <BLESecurity.h>
#include <atomic>

class OtoCprBleTelemetry : public BLEServerCallbacks, public BLESecurityCallbacks, public BLECharacteristicCallbacks {
public:
  static constexpr size_t lineCapacity = 112;
  static constexpr unsigned startCommand = 1;
  static constexpr unsigned stopCommand = 2;

  unsigned takeMotorCommands() { return motorCommands_.exchange(0); }
  bool isAuthenticated() const { return authenticated_.load(); }

  void begin() {
    queue_ = xQueueCreate(1, sizeof(Line));
    if (!queue_) return;
    if (xTaskCreate(sendTask, "ble-telemetry", 4096, this, 1, nullptr) != pdPASS) {
      vQueueDelete(queue_);
      queue_ = nullptr;
      return;
    }

    constexpr char name[] = "OtoCPR_Kelompok20_DesproMantap";
    constexpr char serviceUuid[] = "4FAFC201-1FB5-459E-8FCC-C5C9C331914B";
    constexpr char motorUuid[] = "BEB5483E-36E1-4688-B7F5-EA07361B26A9";
    constexpr char txUuid[] = "BEB5483E-36E1-4688-B7F5-EA07361B26A8";

    BLEDevice::init(name);
    security_.setStaticPIN(passkey);
    security_.setAuthenticationMode(ESP_LE_AUTH_REQ_SC_MITM_BOND);
    security_.setRespEncryptionKey(ESP_BLE_ENC_KEY_MASK | ESP_BLE_ID_KEY_MASK);
    BLEDevice::setEncryptionLevel(ESP_BLE_SEC_ENCRYPT_MITM);
    BLEDevice::setSecurityCallbacks(this);

    auto *server = BLEDevice::createServer();
    server->setCallbacks(this);
    auto *service = server->createService(serviceUuid);
    tx_ = service->createCharacteristic(
        txUuid, BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY);
    tx_->setAccessPermissions(ESP_GATT_PERM_READ_ENC_MITM);

    subscription_ = new BLE2902();
    subscription_->setAccessPermissions(ESP_GATT_PERM_READ_ENC_MITM |
                                        ESP_GATT_PERM_WRITE_ENC_MITM);
    tx_->addDescriptor(subscription_);
    auto *motor = service->createCharacteristic(motorUuid, BLECharacteristic::PROPERTY_WRITE);
    motor->setAccessPermissions(ESP_GATT_PERM_WRITE_ENC_MITM);
    motor->setCallbacks(this);
    service->start();

    // The 30-byte GAP name exceeds the 29-byte limit for a scan response.
    BLEAdvertisementData advertisement;
    advertisement.setFlags(ESP_BLE_ADV_FLAG_GEN_DISC | ESP_BLE_ADV_FLAG_BREDR_NOT_SPT);
    advertisement.setCompleteServices(BLEUUID(serviceUuid));
    BLEAdvertisementData scanResponse;
    scanResponse.setShortName(std::string(name, 29));

    auto *advertising = BLEDevice::getAdvertising();
    advertising->setAdvertisementData(advertisement);
    advertising->setScanResponseData(scanResponse);
    BLEDevice::startAdvertising();
  }

  void notifyLine(const char *data, size_t size) {
    if (!queue_ || !authenticated_.load() || size == 0 || size > lineCapacity) return;
    Line line;
    line.connection = connection_.load();
    line.size = size;
    memcpy(line.data, data, size);
    // Keep the newest complete sample if BLE is busy, without blocking the motor loop.
    xQueueOverwrite(queue_, &line);
  }

  void onConnect(BLEServer *) override {
    connection_.fetch_add(1);
    subscription_->setNotifications(false);
  }

  void onDisconnect(BLEServer *server) override {
    authenticated_.store(false);
    motorCommands_.fetch_or(stopCommand);
    server->startAdvertising();
  }

  void onWrite(BLECharacteristic *characteristic) override {
    if (!authenticated_.load()) return;
    const auto command = characteristic->getValue();
    if (command == "S") motorCommands_.fetch_or(startCommand);
    if (command == "X") motorCommands_.fetch_or(stopCommand);
  }

  uint32_t onPassKeyRequest() override { return passkey; }
  void onPassKeyNotify(uint32_t) override {}
  bool onConfirmPIN(uint32_t) override { return false; }
  bool onSecurityRequest() override { return true; }
  void onAuthenticationComplete(esp_ble_auth_cmpl_t result) override {
    authenticated_.store(result.success);
  }

private:
  static constexpr uint32_t passkey = 6767;
  // The default ATT MTU of 23 leaves 20 bytes for notification payload.
  static constexpr size_t chunkSize = 20;
  struct Line {
    unsigned connection;
    size_t size;
    uint8_t data[lineCapacity];
  };

  static void sendTask(void *arg) {
    auto &ble = *static_cast<OtoCprBleTelemetry *>(arg);
    Line line;
    for (;;) {
      if (xQueueReceive(ble.queue_, &line, portMAX_DELAY) != pdPASS) continue;
      for (size_t offset = 0; offset < line.size; offset += chunkSize) {
        if (!ble.authenticated_.load() || line.connection != ble.connection_.load()) break;
        const size_t remaining = line.size - offset;
        ble.tx_->setValue(line.data + offset, remaining < chunkSize ? remaining : chunkSize);
        ble.tx_->notify();
      }
    }
  }

  BLESecurity security_;
  BLECharacteristic *tx_ = nullptr;
  BLE2902 *subscription_ = nullptr;
  QueueHandle_t queue_ = nullptr;
  std::atomic<unsigned> motorCommands_{0};
  std::atomic<bool> authenticated_{false};
  std::atomic<unsigned> connection_{0};
};
