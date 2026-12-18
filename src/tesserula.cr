require "./tesserula/base"
require "./tesserula/render"
require "./tesserula/grid"
require "./tesserula/term"
require "./tesserula/term/view"

# An embeddable terminal drawn on the GPU and driven from Crystal.
#
# `require "tesserula"` loads the grid, its renderer and the terminal;
# `require "tesserula/window"` adds `Tesserula::Window`, a Wayland window
# that shows a surface.
module Tesserula
  VERSION = {{ `shards version "#{__DIR__}"`.chomp.stringify }}
end
