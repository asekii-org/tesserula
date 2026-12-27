require "vtutil/base"

# The base types (`Cell`, `Color`, `Key`, `PointerShape`, ...) and the terminal
# are vtutil's; including it makes them reachable as `Tesserula::Cell` and so
# on.
module Tesserula
  include VTUtil

  # Returns the monotonic clock in milliseconds, as surfaces and timers use it.
  def self.now_ms : Float64
    VTUtil.now_ms
  end
end
