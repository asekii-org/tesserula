require "gridutil/image"

module Tesserula::Grid
  # How `Painter#image` fits an image into its block of cells.
  alias Fit = ::GridUtil::Fit
  # A picture to paint into regions with `Painter#image`.
  alias Image = ::GridUtil::Image
  # A Linux dma-buf to show in a `Texture`.
  alias Dmabuf = ::GridUtil::Dmabuf
  # An image whose pixels change.
  alias Texture = ::GridUtil::Texture
  # A picture the app draws with OpenGL.
  alias GpuImage = ::GridUtil::GpuImage
end
