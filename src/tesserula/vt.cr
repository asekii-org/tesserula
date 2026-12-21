require "./term"
require "./vt/file_transfer"
require "./vt/report"
require "./vt/emulator"

# Escape sequences for tesserula terminals.
#
# `require "tesserula/vt"` loads `Tesserula::VT::Emulator`, which needs no
# screen; `require "tesserula/vt/runner"` adds `Tesserula::VT::Runner`, which
# runs a program in a view.
module Tesserula::VT
  VERSION = {{ `shards version "#{__DIR__}"`.chomp.stringify }}
end
