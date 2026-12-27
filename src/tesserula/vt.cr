require "vtutil/vt"
require "./base"

# Escape sequences for tesserula terminals.
#
# `require "tesserula/vt"` loads `VTUtil::Emulator` as
# `Tesserula::VT::Emulator`, which needs no screen;
# `require "tesserula/vt/runner"` adds `Tesserula::VT::Runner`, which runs a
# program in a view.
module Tesserula::VT
  include VTUtil
end
