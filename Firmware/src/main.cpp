#include <Arduino.h>
#include <Wire.h>
#include <LiquidCrystal_I2C.h>
#include <HX711.h>

// --- Load Cell Pins (HX711) ---
const int LOADCELL_DOUT_PIN = 19; // Connect to DT
const int LOADCELL_SCK_PIN = 18;  // Connect to SCK
HX711 scale;
float loadCellValue = 0.0;

// --- LCD Display Pins (I2C) ---
// By default, the ESP32 uses the following pins for I2C:
// SDA -> Pin 21
// SCL -> Pin 22
// Set the LCD address to 0x27 for a 20 chars and 4 line display
LiquidCrystal_I2C lcd(0x27, 20, 4);

// --- IBT_2 Motor Driver Pins ---
// Board Header mapping:
// VCC  -> 5V or 3.3V
// GND  -> GND
// R_IS -> Not Connected (Current Sense)
// L_IS -> Not Connected (Current Sense)
// R_EN & L_EN -> Pin 27 (Connect both to this pin)
// RPWM -> Pin 25
// LPWM -> Pin 26
const int motorR_PWM = 25;
const int motorL_PWM = 26;
const int motorEnable = 27;
const int buzzerPin = 4;

const int encoderChA = 32; // Encoder Channel A (interrupt pin)
const int encoderChB = 33; // Encoder Channel B (direction)

// --- Motor & Encoder Variables (PG45 24V 120RPM) ---
volatile long encoder_pos = 0; 
float countSpeed_PPM;
float gearRatio = 71.0;  // PG45 24V 120RPM planetary gear ratio (1:71)
float encoderPPR = 7.0;  // PG45 magnetic Hall encoder (7 PPR; change to 200.0 if using 200 PPR optical variant)
float encoderSpeedRPM;   
float gearBoxoutputSpeedRPM; 
int rawEncoderCounts = 0;
float rawFrequencyHz = 0.0;

// --- Load-dependent Motor PWM ---
const float maxLoadCellValue = 2147483.0f;
const float loadCellPwmThreshold = maxLoadCellValue * 0.40f;
const float loadCellMotorStopThreshold = 100000.0f;
const int baseMotorPWM = 240;
int motorPWM = baseMotorPWM;

// --- Motor and Buzzer Cycle ---
const unsigned long motorOnDurationMs = 10000UL;
const unsigned long motorOffDurationMs = 15000UL;
const unsigned long motorCycleDurationMs = motorOnDurationMs + motorOffDurationMs;
const unsigned long buzzerBeepDurationMs = 500UL;
const unsigned long buzzerGapDurationMs = 250UL;
const unsigned long buzzerPauseDurationMs = 1000UL;
const unsigned long buzzerPatternDurationMs =
    buzzerBeepDurationMs * 2 + buzzerGapDurationMs + buzzerPauseDurationMs;
const unsigned int buzzerFrequencyHz = 2000;
unsigned long motorCycleStartTime = 0;
bool buzzerIsOn = false;
bool loadThresholdStopActive = false;
bool loadThresholdEnabled = false;

/* PID speed control, disabled while using fixed PWM:
int motorSetSpeed = 100; // Desired motor speed in RPM
double error = 0;
double error_I = 0;
double error_D = 0;
double past_error = 0;
const float Kp = 3.0;
const float Ki = 2.0;
const float Kd = 0.0;
*/

// --- Timer Variables ---
unsigned long timeStamp = 0;
unsigned long timeElapsed = 0; 
int sampleRate = 200; // Speed measurement calculation rate in ms

portMUX_TYPE mux = portMUX_INITIALIZER_UNLOCKED;

// --- ESP32 PWM Channels (For backward compatibility) ---
const int rPwmChannel = 0;
const int lPwmChannel = 1;
const int pwmFreq = 5000;
const int pwmResolution = 8;

// ISR must be in IRAM for ESP32
void IRAM_ATTR encoderISR()
{   
  portENTER_CRITICAL_ISR(&mux);
  if (digitalRead(encoderChB) == HIGH) {
    encoder_pos++;
  } else {
    encoder_pos--;
  }  
  portEXIT_CRITICAL_ISR(&mux);
}

void setup()
{
  Serial.begin(115200);  
  
  // Print CSV Header
  Serial.println("Time(ms),Actual_RPM,PWM,Encoder_Counts,Freq_Hz,LoadCell");

  // Load Cell setup
  scale.begin(LOADCELL_DOUT_PIN, LOADCELL_SCK_PIN);
  scale.set_scale(); // Set calibration factor here later
  scale.tare();      // Auto-zero

  // Initialize LCD
  lcd.init();
  lcd.backlight();
  lcd.setCursor(0, 0);
  lcd.print("ESP32 Motor Control");
  lcd.setCursor(0, 1);
  lcd.print("Initializing...");
  delay(500);
  lcd.clear();

  // Encoder setup
  pinMode(encoderChA, INPUT_PULLUP);  
  pinMode(encoderChB, INPUT_PULLUP);
  attachInterrupt(digitalPinToInterrupt(encoderChA), encoderISR, RISING);

  // Motor driver setup
  pinMode(motorEnable, OUTPUT);
  digitalWrite(motorEnable, HIGH); // Enable both R_EN and L_EN
  pinMode(buzzerPin, OUTPUT);
  digitalWrite(buzzerPin, LOW);

  // Initialize PWM channels (Handles both old and new ESP32 Cores)
#if ESP_ARDUINO_VERSION_MAJOR >= 3

  pinMode(motorR_PWM, OUTPUT);
  pinMode(motorL_PWM, OUTPUT);

  analogWriteFrequency(motorR_PWM, pwmFreq);
  analogWriteFrequency(motorL_PWM, pwmFreq);

  analogWriteResolution(motorR_PWM, pwmResolution);
  analogWriteResolution(motorL_PWM, pwmResolution);

  analogWrite(motorR_PWM, 0);
  analogWrite(motorL_PWM, 0);

#else

  ledcSetup(rPwmChannel, pwmFreq, pwmResolution);
  ledcAttachPin(motorR_PWM, rPwmChannel);

  ledcSetup(lPwmChannel, pwmFreq, pwmResolution);
  ledcAttachPin(motorL_PWM, lPwmChannel);

  ledcWrite(rPwmChannel, 0);
  ledcWrite(lPwmChannel, 0);

#endif

  motorCycleStartTime = millis();
}

void getSpeed()
{  
  long current_pos;
  
  portENTER_CRITICAL(&mux);
  current_pos = encoder_pos;
  encoder_pos = 0; 
  portEXIT_CRITICAL(&mux);

  // Use abs() so speed reading is always positive regardless of ChA/ChB wiring phase
  long pulseCount = abs(current_pos);
  rawEncoderCounts = current_pos;
  rawFrequencyHz = 1000.0 * (float)pulseCount / timeElapsed; // Pulses per second (Hz)

  countSpeed_PPM = 1000.0 * 60.0 * (float)pulseCount / timeElapsed; 
  encoderSpeedRPM = countSpeed_PPM / encoderPPR; 
  gearBoxoutputSpeedRPM = encoderSpeedRPM / gearRatio; 
}

/* void computePID()
{
  error = motorSetSpeed - gearBoxoutputSpeedRPM;
  error_I = error_I + error;
  error_D = past_error - error;
  past_error = error;

  if (error_I > 200) error_I = 0; // limit integral windup

  motorPWM = Kp * error + Ki * error_I + Kd * error_D;

  if (motorPWM >= 255) motorPWM = 255;
  else if (motorPWM <= 0) motorPWM = 0;
} */

void driveMotor(int pwm, bool clockwise)
{
#if ESP_ARDUINO_VERSION_MAJOR >= 3
  if (clockwise) {
    analogWrite(motorL_PWM, 0);
    analogWrite(motorR_PWM, pwm);
  } else {
    analogWrite(motorR_PWM, 0);
    analogWrite(motorL_PWM, pwm);
  }
#else
  if (clockwise) {
    ledcWrite(lPwmChannel, 0);
    ledcWrite(rPwmChannel, pwm);
  } else {
    ledcWrite(rPwmChannel, 0);
    ledcWrite(lPwmChannel, pwm);
  }
#endif
}

void loop()
{
  // Non-blocking Load Cell read
  if (scale.is_ready()) {
    loadCellValue = scale.get_units(1); // Read once without blocking the loop
  }

  motorPWM = loadCellValue >= loadCellPwmThreshold ? 250 : baseMotorPWM;

  unsigned long cyclePosition =
      (millis() - motorCycleStartTime) % motorCycleDurationMs;
  bool withinMotorOnWindow = cyclePosition < motorOnDurationMs;
  if (withinMotorOnWindow) {
    if (loadThresholdEnabled &&
        loadCellValue >= loadCellMotorStopThreshold) {
      loadThresholdStopActive = true;
    }
  } else {
    loadThresholdEnabled = true;
    loadThresholdStopActive = false;
  }

  bool motorRunning = withinMotorOnWindow && !loadThresholdStopActive;
  int appliedMotorPWM = motorRunning ? motorPWM : 0;

  if (withinMotorOnWindow) {
    if (buzzerIsOn) {
      noTone(buzzerPin);
      buzzerIsOn = false;
    }
  } else {
    unsigned long offElapsed = cyclePosition - motorOnDurationMs;
    unsigned long patternPosition = offElapsed % buzzerPatternDurationMs;
    bool shouldBuzz =
        patternPosition < buzzerBeepDurationMs ||
        (patternPosition >= buzzerBeepDurationMs + buzzerGapDurationMs &&
         patternPosition < buzzerBeepDurationMs * 2 + buzzerGapDurationMs);

    if (shouldBuzz != buzzerIsOn) {
      if (shouldBuzz) {
        tone(buzzerPin, buzzerFrequencyHz);
      } else {
        noTone(buzzerPin);
      }
      buzzerIsOn = shouldBuzz;
    }
  }

  timeElapsed = millis() - timeStamp; 
  if (timeElapsed >= sampleRate)
  {
    getSpeed();
    // computePID();
    
    timeStamp = millis();
    
    // Output formatted as CSV
    Serial.print(millis());
    Serial.print(",");
    Serial.print(gearBoxoutputSpeedRPM);
    Serial.print(",");
    Serial.print(appliedMotorPWM);
    Serial.print(",");
    Serial.print(rawEncoderCounts);
    Serial.print(",");
    Serial.print(rawFrequencyHz);
    Serial.print(",");
    Serial.println(loadCellValue);
    
    // Update LCD
    // Line 0: Motor state and applied PWM
    lcd.setCursor(0, 0);
    lcd.print(motorRunning ? "Motor ON PWM: " : "Motor OFF PWM: ");
    lcd.print(appliedMotorPWM);
    lcd.print("    "); 
    
    // Line 1: Stopwatch (MM:SS)
    unsigned long totalSeconds = millis() / 1000;
    unsigned long minutes = totalSeconds / 60;
    unsigned long seconds = totalSeconds % 60;
    
    lcd.setCursor(0, 1);
    lcd.print("Stopwatch:");
    if (minutes < 10) lcd.print("0");
    lcd.print(minutes);
    lcd.print(":");
    if (seconds < 10) lcd.print("0");
    lcd.print(seconds);
    lcd.print("   "); 
    
    // Line 2: Actual RPM
    lcd.setCursor(0, 2);
    lcd.print("Act RPM:  ");
    lcd.print(gearBoxoutputSpeedRPM, 1); 
    lcd.print("    ");
    
    // Line 3: PWM Output
    lcd.setCursor(0, 3);
    lcd.print("PWM Out:  ");
    lcd.print(appliedMotorPWM);
    lcd.print("    ");
  }
  
  driveMotor(appliedMotorPWM, true); // Change to 'false' for CCW rotation
}
