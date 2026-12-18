require "./gfx"

module Tesserula::Render
  # Where an image is drawn relative to the text, bottom to top.
  enum ImageLayer : UInt8
    BelowBackground # under the cell backgrounds
    BelowText       # over the cell backgrounds, under text
    Placeholder     # with the text, in place of it
    AboveText       # over text
  end

  # An image as drawn: source rectangle in image pixels, destination
  # (`dst_*`) and visible part (`clip_*`) in frame pixels of the grid.
  record ImageView, image : Image, layer : ImageLayer,
    src_x : Int32, src_y : Int32, src_w : Int32, src_h : Int32,
    dst_x : Int32, dst_y : Int32, dst_w : Int32, dst_h : Int32,
    clip_x : Int32, clip_y : Int32, clip_w : Int32, clip_h : Int32
end
