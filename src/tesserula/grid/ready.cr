module Tesserula::Grid
  # What a watched file descriptor is ready for (`Surface#watch`).
  @[Flags]
  enum Ready
    Read
    Write
    # The other side closed or the descriptor failed.
    Hangup
  end
end
