#include <cassert>
#include <cstdint>
#include "motor_cycle.h"

int main() {
  MotorCycle cycle;
  cycle.update(80000, false, false);
  assert(!cycle.running());
  assert(!cycle.shouldBuzz(80000));

  cycle.update(90000, true, false);
  assert(cycle.running());
  cycle.update(149999, true, false);
  assert(cycle.running());
  cycle.update(150000, true, false);
  assert(!cycle.running());
  assert(cycle.shouldBuzz(150000));

  cycle.update(150001, true, true);
  assert(!cycle.running());
  assert(!cycle.shouldBuzz(150001));
  cycle.update(150002, true, false);
  assert(cycle.running());
  cycle.update(150003, false, true);
  cycle.update(150004, false, false);
  assert(!cycle.running());

  MotorCycle rollover;
  const uint32_t start = UINT32_MAX - 1000;
  rollover.update(start, true, false);
  rollover.update(start + 59999u, false, false);
  assert(rollover.running());
  rollover.update(start + 60000u, false, false);
  assert(!rollover.running());
}