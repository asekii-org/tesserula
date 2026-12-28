require "gridutil/render"
require "./base"

module Tesserula
  # The grid's GPU drawing, from gridutil: glyph atlases, row scenes with damage
  # tracking, floating layers, their passes and custom shaders.
  alias Render = ::GridUtil::Render
end

Tesserula::Render::ShaderPipeline.app = "tesserula"
