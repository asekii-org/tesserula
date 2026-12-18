require "gfxutil"

module Tesserula::Render
  # GL, EGL, images and GPU text come from gfxutil; these names keep them
  # under `Render`.

  alias GL = ::GfxUtil::GL
  alias Font = ::GfxUtil::Font
  alias EGL = ::GfxUtil::EGL
  alias Dmabuf = ::GfxUtil::Dmabuf
  alias DmabufPlane = ::GfxUtil::DmabufPlane
  alias Image = ::GfxUtil::Image
  # :nodoc:
  alias LibEGL = ::GfxUtil::LibEGL
  # :nodoc:
  alias LibFC = ::GfxUtil::LibFC
  # :nodoc:
  alias LibFT = ::GfxUtil::LibFT
  # :nodoc:
  alias LibHB = ::GfxUtil::LibHB
  # :nodoc:
  alias Affine = ::GfxUtil::Affine
  # :nodoc:
  alias Bands = ::GfxUtil::Bands
  # :nodoc:
  alias BandRef = ::GfxUtil::BandRef
  # :nodoc:
  alias LayerList = ::GfxUtil::LayerList
  # :nodoc:
  alias Color = ::GfxUtil::Color
  # :nodoc:
  alias ColorGlyph = ::GfxUtil::ColorGlyph
  # :nodoc:
  alias ColorLayer = ::GfxUtil::ColorLayer
  alias CurveAtlas = ::GfxUtil::CurveAtlas
  # :nodoc:
  alias Emitter = ::GfxUtil::Emitter
  # :nodoc:
  alias TextLayout = ::GfxUtil::TextLayout
  alias Error = ::GfxUtil::Error
  # :nodoc:
  alias Half = ::GfxUtil::Half
  # :nodoc:
  alias Outline = ::GfxUtil::Outline
  # :nodoc:
  alias Curve = ::GfxUtil::Curve
  # :nodoc:
  alias Vec2 = ::GfxUtil::Vec2
  alias OutlineFont = ::GfxUtil::OutlineFont
  alias Path = ::GfxUtil::Path
  alias Result = ::GfxUtil::Result
  alias GetProc = ::GfxUtil::GetProc
  alias TextBatch = ::GfxUtil::TextBatch
  alias TextRenderer = ::GfxUtil::TextRenderer
  alias ColorFormat = ::GfxUtil::ColorFormat
  alias FillRule = ::GfxUtil::FillRule
  alias CurveAtlasDesc = ::GfxUtil::CurveAtlasDesc
  alias FontMetrics = ::GfxUtil::FontMetrics
  alias Glyph = ::GfxUtil::Glyph
  alias Instance = ::GfxUtil::Instance
  alias OutlineStyle = ::GfxUtil::OutlineStyle
  alias PaletteColor = ::GfxUtil::PaletteColor
  alias PaletteInfo = ::GfxUtil::PaletteInfo
  alias Placement = ::GfxUtil::Placement
  alias Plane = ::GfxUtil::Plane
  alias Shape = ::GfxUtil::Shape
  alias Style = ::GfxUtil::Style
  alias TextMetrics = ::GfxUtil::TextMetrics
end
