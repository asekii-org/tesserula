require "./base"
require "./render"

module Tesserula
  # Returns an embeddable grid of character cells drawn on the GPU, driven
  # by code through regions, events, actions and hooks instead of escape
  # sequences.
  module Grid
    VERSION = {{ `shards version "#{__DIR__}"`.chomp.stringify }}
  end
end

require "./grid/style"
require "./grid/image"
require "./grid/canvas"
require "./grid/painter"
require "./grid/ready"
require "./grid/drag"
require "./grid/event"
require "./grid/action"
require "./grid/timer"
require "./grid/region"
require "./grid/layer"
require "./grid/surface"
require "./grid/screen"
require "./grid/renderer"
require "./grid/embed"
require "./grid/embed/gl_embed"
require "./grid/embed/buffer_embed"
