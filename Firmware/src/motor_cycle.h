#pragma once

#include <cstdint>

class MotorCycle {
public:
  static constexpr uint32_t durationMs = 60000;

  void update(uint32_t now, bool start, bool stop) {
    if (stop) {
      running_ = false;
      completed_ = false;
    } else if (running_) {
      if (now - startTime_ >= durationMs) {
        running_ = false;
        completed_ = true;
        completedAt_ = now;
      }
    } else if (start) {
      startTime_ = now;
      running_ = true;
      completed_ = false;
    } else if (completed_ && now - completedAt_ >= 1250) {
      completed_ = false;
    }
  }

  bool running() const { return running_; }

  bool shouldBuzz(uint32_t now) const {
    if (!completed_) return false;
    const auto elapsed = now - completedAt_;
    return elapsed < 250 || (elapsed >= 1000 && elapsed < 1250);
  }

private:
  uint32_t startTime_ = 0;
  uint32_t completedAt_ = 0;
  bool running_ = false;
  bool completed_ = false;
};