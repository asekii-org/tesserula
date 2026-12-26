# API reference of `tesserula/render`, drawn from the doc comments in
# `src/tesserula/render/`; keep the two in step.
#
# Render (render.cr)
#   module Tesserula::Render: the grid's GPU drawing: glyph atlases, row
#     scenes with damage tracking, floating layers and their passes, over
#     gfxutil's GL, EGL, fonts and Slug text
#   VERSION : String           the shard's version (`shards version`)
#
# Images (image.cr)
#   enum ImageLayer : UInt8: where an image is drawn relative to the
#     text, bottom to top: BelowBackground (under the cell backgrounds),
#     BelowText (over them, under text), Placeholder (with the text, in
#     place of it), AboveText (over text)
#   record ImageView(image : Image, layer : ImageLayer, src_x, src_y,
#     src_w, src_h, dst_x, dst_y, dst_w, dst_h, clip_x, clip_y, clip_w,
#     clip_h : Int32): an image as drawn: source rectangle in image
#     pixels, destination (dst_*) and visible part (clip_*) in frame
#     pixels of the grid
#
# Damage (damage.cr)
#   record Rect(x, y, w, h : Int32): a rectangle in device pixels from
#     the frame's top left
#     #right, #bottom : Int32, #empty? : Bool, #union(o : Rect) : Rect,
#     #intersect(o : Rect) : Rect, #intersects?(o : Rect) : Bool
#     #minus(o : Rect) : Array(Rect)
#                              its parts outside *o*: up to four bands
#     .minus(rects : Array(Rect), cuts : Enumerable(Rect)) : Array(Rect)
#                              the parts of *rects* outside all of *cuts*
#   class Damage: what changed in the frame: rectangles collected while
#     a frame is built, merged when it ends, and kept for the last frames
#     so a back buffer of a known age (EGL_EXT_buffer_age) can be brought
#     up to date
#     MAX_RECTS = 8            more become their bounding box
#     HISTORY = 4              frames remembered; older buffers are drawn
#                              whole
#     FULL_SHARE = 0.5         damage covering more of the frame draws it
#                              whole: every pass runs once per rectangle,
#                              costing more than the pixels saved
#     #bounds : Rect
#     #resize(w : Int32, h : Int32)
#                              the new frame size: the next frame is
#                              drawn whole, older buffers are of no use
#     #full!, #full? : Bool, #empty? : Bool
#     #add(x : Int32, y : Int32, w : Int32, h : Int32)
#     #band(y0 : Int32, y1 : Int32)
#                              rows y0...y1 across the whole width
#     #finish : Array(Rect)?   ends the frame and returns its damage
#                              (nil: the whole frame, also when most of
#                              it changed)
#     #since(age : Int32) : Array(Rect)?
#                              what a buffer last drawn *age* frames ago
#                              lacks, the frame just finished included
#                              (nil: the whole frame, also when most)
#
# From gfxutil (gfx.cr): `GL`, `EGL`, `Dmabuf`, `DmabufPlane`, `Image`,
# `Font` and the Slug types (`OutlineFont`, `CurveAtlas`, `Path`,
# `TextRenderer`, `TextBatch`, `Style`, `Instance`, `Placement`, `Shape`,
# `Glyph`, `Plane`, `TextMetrics`, `FontMetrics`, `OutlineStyle`,
# `CurveAtlasDesc`, `ColorFormat`, `FillRule`, `PaletteInfo`,
# `PaletteColor`, `Result`, `Error`, `GetProc`) are aliases of the
# `GfxUtil` types; their API is in gfxutil's README. `GfxUtil.emit_text`,
# `.emit_glyphs`, `.emit_shape` and `.measure_text` build instances.
#
# Scenes (scene.cr)
#   struct Quad: an atlas glyph on the frame, uploaded as is (fields in
#     the order of `shaders/text.slang`'s attributes: pos, rect, fg,
#     flags)
#     .new(x : Int16, y : Int16, ax : UInt16, ay : UInt16, aw : UInt16,
#       ah : UInt16, fg : UInt32, flags : UInt32)
#     COLOR = 1_u32            in flags: the color atlas, not coverage in
#                              the foreground
#     fg : UInt32, #left, #right, #top, #bottom : Int32
#     #moved(dx : Int32, dy : Int32) : Quad
#   record Fill(x, y, w, h : Int32, rgba : UInt32): an opaque rectangle
#     drawn over everything, from the frame's top left
#   record Shift(left, top, right, bottom, dx, dy, edge_top, edge_bottom,
#     ex, ey : Int32): a smooth scroll region (OSC 2254) as the passes
#     draw it: the cells *left*..*right* x *top*..*bottom* moved *dx*,
#     *dy* pixels, and the edge rows *edge_top*..*edge_bottom* (none when
#     *edge_top* is greater) after the grid moved *ex*, *ey* pixels onto
#     the strip the shift uncovers; positions from the grid's top left
#     #includes?(col : Int32, row : Int32) : Bool, #edge?(row : Int32)
#     #rect(cw : Int32, ch : Int32, border : {Int32, Int32}) : Rect
#                              the region's rectangle in frame pixels,
#                              for *cw* x *ch* cells and the grid at
#                              *border*
#   class Scene: what the frame shows, kept between frames: each row's
#     drawing, the cell backgrounds and what changed; plain data, no GL
#     rows : Array(Array(Quad))
#                              glyphs from the atlases, sprites and
#                              decorations
#     text : Array(Array(Instance))
#                              Slug's glyphs
#     clipped : Array(Array(Instance))
#                              Slug's glyphs cut to their row: parts of
#                              taller text
#     changed? (property)      whether `rows`, `text`, `clipped` or `bg`
#                              changed since `GPU` last took them
#     extents : Array({Int32, Int32})
#                              pixels each row's drawing reaches, from
#                              the grid's top: its cells and glyphs
#                              reaching out of them
#     volatile : Array(Bool)   rows drawn with something that stays put
#                              when the text moves (cursors, hover,
#                              selection, search hits, the status line)
#     force : Array(Bool)      rows to rebuild
#     bg : Slice(UInt32), damage : Damage, cols, nrows : Int32,
#     border : {Int32, Int32}; cw, ch : Int32 (properties)
#     edges : Int32, #edges=(n : Int32)
#                              rows after the grid holding the edges of
#                              `#shifts`: their drawing and backgrounds
#                              follow the grid's in `rows`, `text`,
#                              `clipped`, `extents` and `bg`; the setter
#                              makes room for *n*
#     shifts : Array(Shift), #shifts=(shifts)
#                              the smooth scroll regions drawn shifted
#     #resize(cols : Int32, rows : Int32, border : {Int32, Int32})
#                              a new grid: every row is rebuilt
#     #rebuild_all, #cell_band(y : Int32) : {Int32, Int32}
#     #damage_row(y : Int32)   damages the pixels row *y*'s quads reach;
#                              the first and the last row take the border
#                              above and below the grid along
#     #measure_row(y : Int32, reach : {Int32, Int32}? = nil)
#                              records what row *y* reaches: its cells,
#                              its quads and *reach*, the pixels its Slug
#                              glyphs reach
#     #shift(top : Int32, bot : Int32, n : Int32, rebuild : Bool = false)
#                              moves the drawing of rows *top*..*bot*
#                              with the text (row y takes row y + n's),
#                              so rows the terminal does not report dirty
#                              stay valid; rows coming in, and rows whose
#                              drawing had something that stays put, are
#                              rebuilt; *rebuild*: all of them are,
#                              nothing moves
#     #move(left : Int32, top : Int32, right : Int32, bottom : Int32,
#       dx : Int32, dy : Int32, scroll : Bool, rebuild : Bool = false)
#                              moves the drawing of the cells a
#                              `Terminal::Move` moved: columns
#                              *left*..*right* of rows *top*..*bottom*
#                              take what cell (x + *dx*, y + *dy*)
#                              showed; with *scroll* the rectangle is its
#                              own source and cells whose source lies
#                              outside it are blank. Rows whose drawing
#                              reaches across the edges of the parts, has
#                              something that stays put or cut parts of
#                              taller text are rebuilt
#     .move(row : Array(Instance), dx : Int32, dy : Int32)
#                              moves Slug's glyphs *dx* pixels right and
#                              *dy* down
#     .moved(i : Instance, dx : Int32, dy : Int32) : Instance
#     .span(i : Instance) : {Float32, Float32}
#                              the pixels Slug's glyph *i* reaches from
#                              left to right
#
# Registered glyph outlines (outlines.cr, outlines/*.cr), module Glyphs:
# the glyph protocol's registrations, parsed
#   MAX_PAYLOAD = 65536        largest decoded payload
#   MAX_OUTLINES = 1024        most outlines in a color payload
#   MAX_TOTAL_POINTS = 0x40000 most points of all outlines of one
#                              registration
#   record Tables(glyphs : Array(Bytes), colr : Bytes, cpal : Bytes): the
#     OpenType data of a registration as sent: a `glyf` record per
#     outline, the `COLR` and `CPAL` tables (empty for `glyf`)
#   class Glossary (outlines/glossary.cr): the registrations of one
#     terminal: at most `CAPACITY`, the oldest evicted first; registering
#     a code point again makes it the newest
#     CAPACITY = 1024
#     generation : UInt64      bumped by every change
#     size : Int32, empty? : Bool
#     #[]?(cp : UInt32) : Registration?
#     #width?(cp : UInt32) : Int32?
#                              width in cells of registered *cp* (nil
#                              when not registered)
#     #add(reg : Registration) : Nil
#     #clear(cp : UInt32? = nil) : Nil
#                              removes *cp* (every registration when nil)
#     #each(& : Registration ->) : Nil
#   class Registration (outlines/registration.cr): a registered glyph:
#     its outlines (outline 0 is the glyph for `glyf`), the color paint
#     graph (nil for `glyf`), its raw tables and how it is laid out:
#     units per em, authored advance and line height, cells, size mode,
#     alignment and padding (top, right, bottom, left fractions);
#     *serial* is unique per registration
#     .new(cp, format, outlines, colr, tables, upm, aw, lh, width, size,
#       halign, valign, pad, serial)
#     cp : UInt32, format : Format, outlines : Array(Outline),
#       colr : COLR?, tables : Tables
#     upm, aw, lh, width : Int32, size : SizeMode, halign : HAlign,
#       valign : VAlign
#     pad : {Float64, Float64, Float64, Float64}, serial : UInt64
#     .parse_payload(format : Format,
#       payload : Bytes) : {Array(Outline), COLR?, Tables}
#                              parses a decoded *payload* of *format*
#                              into outlines, the paint graph and its
#                              tables; raises `Error` with the reply's
#                              reason
#   record Point(x : Int32, y : Int32, on : Bool) (outlines/outline.cr):
#     a point of an outline in font units (Y up); *on* tells on-curve
#     points from quadratic control points
#   class Outline: a simple TrueType glyph (OpenType `glyf` record
#     without composites or instructions): closed contours of points,
#     walked with TrueType rules
#     MAX_POINTS = 0xffff      most points one outline may have
#                              (FreeType's outline limit)
#     EMPTY = new([] of Point, [] of Int32)   no points, no contours
#     .new(points : Array(Point), ends : Array(Int32))
#     points : Array(Point)
#     ends : Array(Int32)      index of the last point of each contour
#     #empty? : Bool
#     .parse(data : Bytes) : Outline
#                              parses a simple-glyph record; an empty
#                              record is an empty glyph
#     #bounds : {Int32, Int32, Int32, Int32}?
#                              bounds of the points in font units:
#                              {x_min, y_min, x_max, y_max}
#   module CPAL (outlines/cpal.cr): the first palette of an OpenType
#     `CPAL` table: colors as RGBA (red in the low byte, straight alpha)
#     .parse(data : Bytes) : Array(UInt32)
#   class COLR (outlines/colr.cr): a COLR v0 or v1 table with its CPAL
#     palette, resolved for the base glyph (outline 0): the root paint,
#     its clip box, the palette (RGBA) and whether any paint uses the
#     foreground (palette index 0xffff)
#     MAX_DEPTH = 64           deepest paint nesting accepted
#     .new(root : Paint, clip : ClipBox?, palette : Array(UInt32),
#       foreground : Bool)
#     root : Paint, clip : ClipBox?, palette : Array(UInt32),
#       foreground? : Bool
#     .parse(colr : Bytes, cpal : Bytes, outlines : Int32,
#       max_version : Int32) : COLR
#   enum Extend : UInt8: how a color line continues outside its stops:
#     Pad Repeat Reflect
#   enum CompositeMode : UInt8: COLR v1 composite modes, Porter-Duff then
#     blend: Clear Src Dest SrcOver DestOver SrcIn DestIn SrcOut DestOut
#     SrcAtop DestAtop Xor Plus Screen Overlay Darken Lighten ColorDodge
#     ColorBurn HardLight SoftLight Difference Exclusion Multiply HSLHue
#     HSLSaturation HSLColor HSLLuminosity
#   record Affine(xx, yx, xy, yy, dx, dy : Float64): x' = xx x + xy y +
#     dx, y' = yx x + yy y + dy
#     IDENTITY
#     .translate(x, y), .scale(x, y)
#     .rotate(degrees)         counter-clockwise (Y up)
#     .skew(x_degrees, y_degrees)
#                              COLR v1 skew, counter-clockwise
#     #around(cx, cy)          about (cx, cy) instead of the origin
#     #*(o)                    applying *o* first, then this one
#     #apply(x, y) : {Float64, Float64}
#     #invert : Affine?
#   record Stop(offset : Float64, palette : UInt16, alpha : Float64):
#     palette 0xffff: the foreground
#   record ColorLine(extend : Extend, stops : Array(Stop)): stops sorted
#     by offset
#   record ClipBox(x0, y0, x1, y1 : Float64): in font units
#   abstract class Paint: a node of a COLR paint graph (v0 layers become
#     the same nodes); subclasses:
#     PaintLayers(layers)      in order (src-over)
#     PaintSolid(palette : UInt16, alpha)
#                              palette color (0xffff: foreground) times
#                              *alpha*
#     PaintLinear(line, x0, y0, x1, y1, x2, y2)
#                              along p0-p1, its lines parallel to p0-p2
#     PaintRadial(line, x0, y0, r0, x1, y1, r1)
#                              two-point conical from circle (c0, r0) to
#                              (c1, r1)
#     PaintSweep(line, cx, cy, start, stop)
#                              around (cx, cy) from *start* to *stop*
#                              degrees, counter-clockwise
#     PaintGlyph(glyph : Int32, paint)
#                              *paint* clipped to outline *glyph*
#     PaintColrGlyph(paint, clip : ClipBox?)
#                              another base glyph's paint graph, cut to
#                              its clip box
#     PaintTransform(matrix : Affine, paint)
#                              *paint* drawn through *matrix*
#     PaintComposite(mode, source, backdrop)
#                              *source* composited onto *backdrop* with
#                              *mode*
#
# Slug outlines of the process (glyphs/outlines.cr)
#   module Outlines: the glyph outlines of the process, drawn by Slug:
#     one atlas for every window and a Slug font per distinct face,
#     size-independent unless the font is hinted; all of it runs on the
#     "ui" thread
#     BUDGET = 96_i64 * 1024 * 1024
#                              atlas bytes before idle glyphs are dropped
#     KEEP_FRAMES = 3600_u32   frames a glyph stays once the atlas is
#                              over `BUDGET`
#     INITIAL_ROWS = 16_u32    rows the atlas textures start with: each
#                              is 4 KiB texels wide
#     generation               counts the times every emitted instance
#                              became invalid
#     .atlas : CurveAtlas
#     .path(reg : Glyphs::Registration) : Path?
#                              outline 0 of *reg* as a path in em, y up;
#                              nil when it has to be rasterized: color
#                              glyphs and variations need data a path
#                              cannot hold
#     .varied?(colr : Bytes) : Bool
#                              whether the `COLR` table *colr* has a
#                              variation index map or store
#     .next_frame : Nil        starts a frame; drops idle glyphs when the
#                              atlas is over `BUDGET`
#     .compact : Nil           empties the atlas of what is not in use:
#                              for when it cannot grow
#
# Glyph cache (glyphs/glyph_cache.cr)
#   record AtlasGlyph(color : Bool, x, y, w, h : UInt16, left,
#     top : Int16): a glyph in an atlas: the color (RGBA) one when
#     *color*, else the coverage one; *x*, *y* its corner there, *w* x *h*
#     its size in pixels; *left*, *top* place its bitmap from the pen on
#     the baseline (font glyphs) or the span's top left (registered
#     ones); an empty glyph is all 0
#   record OutlineGlyph(font : OutlineFont, gid : UInt32,
#     template : Instance, empty : Bool, layered : Bool, size : Float32,
#     slant : Float32, x0, y0, x1, y1 : Float32): a glyph Slug draws;
#     *template* is its instance at the origin in em; *layered* glyphs
#     (color layers) are emitted per use instead; *size* is the face's
#     pixels per em, *slant* the shear of its synthetic italic and *x0*
#     to *y1* its bounds in em
#   record RegisteredOutline(shape : Shape, empty : Bool, x0, y0, x1,
#     y1 : Float32): a registered glyph Slug draws: its path in em stored
#     as *shape*, with bounds *x0* to *y1* in em
#   record Layout(x0, cell_w, top, height, ascent : Int32, sx,
#     sy : Float64, clip : Bool = false, clip_top : Int32 = 0,
#     clip_bot : Int32 = 0): where a row's cells go: *cell_w* pixels per
#     cell from *x0*; glyphs are scaled by *sx* and *sy* and laid out in
#     a box from *top*, *height* high with the baseline *ascent* below
#     its top; a clipped row keeps what falls in *clip_top*...*clip_bot*
#     (a slice of a taller box)
#     #scaled? : Bool
#   class GlyphCache: the glyphs in the atlases: font glyphs by face,
#     glyph id, span and scale, sprites (decorations, cursors), box
#     drawing shapes and registered glyphs (glyph protocol); lookups
#     return nil once an atlas is full (`#full?`): the caller empties the
#     cache and draws again
#     SPRITE_FACE = UInt16::MAX   the face index in the keys of sprite
#                              glyphs (box drawing, blocks), no font's
#     REGISTERED_MAX = 4096    registered glyphs rasterized at most
#                              before the atlases are emptied
#     gray, color : Atlas
#     full? : Bool             (property)
#     generation               counts `#clear`s: the renderers sharing
#                              the cache rebuild their rows when it moved
#     #clear : Nil
#     #outline(face_id : Int32, gid : UInt32) : OutlineGlyph?
#                              glyph *gid* of face *face_id* as an
#                              outline; nil when it has to be rasterized
#     #registered_outline(owner : UInt64, reg : Glyphs::Registration,
#       bold : Bool = false) : RegisteredOutline?
#                              registered glyph *reg* of terminal *owner*
#                              as an outline, grown when *bold*; nil when
#                              it has to be rasterized
#     #emit(glyph : RegisteredOutline, style : Style) : Instance?
#                              nil when empty or Slug refuses *style*
#     #emit(glyph : OutlineGlyph, style : Style) : Array(Instance)
#                              instances of *glyph* drawn with *style*
#     #glyph(face_id : Int32, gid : UInt32, span : Int32,
#       lay : Layout) : AtlasGlyph?
#                              glyph *gid* of face *face_id* for *span*
#                              cells at the scale of *lay*
#     #sprite(sprite : Font::Sprite) : AtlasGlyph?
#     #drawn(cp : UInt32, cells : Int32, bold : Bool) : AtlasGlyph?
#                              code point *cp* drawn as a sprite *cells*
#                              wide, heavier when *bold*; nil when no
#                              sprite covers it or the atlas is full
#     #registered(owner : UInt64, reg : Glyphs::Registration,
#       span_w : Int32, lay : Layout, fg : UInt32) : AtlasGlyph?
#                              registered glyph *reg* of terminal *owner*
#                              (registrations are per terminal) in
#                              foreground *fg*, laid out for a span
#                              *span_w* pixels wide in the box of *lay*
#     #registered(vec : ::Tesserula::Glyphs::Vector, span_w : Int32,
#       lay : Layout, fg : UInt32) : AtlasGlyph?
#                              vector glyph *vec* (glyph protocol `vg`)
#     #close : Nil
#
# Glyph rasterizing (glyphs/glyph_raster.cr, glyphs/vector_raster.cr,
# glyphs/blend.cr)
#   class GlyphRaster: rasterizes registered glyphs (glyph protocol) into
#     a span of cells: outlines with FreeType, COLR paint graphs
#     composited in premultiplied sRGB (gradients, transforms, clip
#     boxes, every composite mode); `vg` glyphs: layers of fills, strokes
#     and clips with FreeType, painted with solid colours or gradients
#     interpolated in straight sRGB, composited src-over; a `vg` glyph
#     whose colours are all the foreground comes out as coverage, any
#     other in straight RGBA, with the foreground opaque
#     record Result(gray : Bool, x, y, w, h : Int32, data : Bytes)
#                              coverage (gray) or straight RGBA pixels,
#                              placed *x*, *y* pixels from the span's top
#                              left corner
#     MAX_VISITS = 4096        paint nodes visited per glyph at most (a
#                              shared subgraph counts each time)
#     alias G = Glyphs
#     #render(reg : G::Registration, span_w : Int32, span_h : Int32,
#       ascent : Int32, fg : UInt32) : Result?
#                              draws *reg* for a span *span_w* x *span_h*
#                              pixels with the baseline *ascent* below
#                              its top, in foreground *fg* (RGBA); nil
#                              when nothing shows
#     #render(vec : ::Tesserula::Glyphs::Vector, span_w : Int32,
#       span_h : Int32, fg : UInt32) : Result?
#                              draws `vg` glyph *vec* likewise
#     .layout(reg : G::Registration, span_w : Int32, span_h : Int32,
#       ascent : Int32) : G::Affine
#                              font units (Y up) to span pixels (Y down)
#                              per the registration's padding, size mode
#                              and alignment; the authored descender is
#                              placed like the terminal font's: its share
#                              of the line height
#     #color(index : UInt16, alpha : Float64) : {Float64, Float64,
#       Float64, Float64}      premultiplied color of palette entry
#                              *index* (0xffff: the foreground) times
#                              *alpha*
#     abstract struct Shade    colors of a solid or gradient paint at
#                              glyph-space points
#     Shade.for(p : G::Paint, raster : GlyphRaster) : Shade?
#     Shade#at(x : Float64, y : Float64) : RGBA
#                              abstract; alias RGBA = {Float64, Float64,
#                              Float64, Float64}
#     struct Solid < Shade, .new(c : RGBA)
#     struct Line              a color line's stops resolved to
#                              premultiplied colors
#     Line.new(line : G::ColorLine, raster : GlyphRaster),
#       Line#at(t : Float64) : RGBA
#     struct Linear < Shade    linear gradient: p0-p1 turned
#                              perpendicular to p0-p2
#     struct Radial < Shade    two-point conical gradient: the largest t
#                              whose circle covers the point with a
#                              radius of at least 0
#     struct Sweep < Shade     sweep gradient: counter-clockwise angle
#                              around the center, from the start angle
#                              (offset 0) to the end angle (offset 1)
#   module Blend: COLR v1 composite modes on premultiplied RGBA buffers:
#     Porter-Duff operators and the W3C compositing spec's blend modes
#     alias Mode = Glyphs::CompositeMode
#     alias RGB = {Float64, Float64, Float64}
#     .composite(mode : Mode, src : Slice(Float32),
#       dst : Slice(Float32)) : Nil
#                              composites *src* onto *dst* with *mode*;
#                              the result replaces *dst*
#
# GPU (gpu/gpu.cr, gpu/shared.cr, gpu/pass.cr, gpu/atlas.cr,
# gpu/textures.cr)
#   class GPU: the GL side of a window's terminal: draws a `Scene` into
#     the frame and the target; every pass runs once per damaged
#     rectangle under a scissor
#     .new(shared : Shared)
#     property target = 0_u32  the framebuffer the frame ends up in (0:
#                              the window)
#     property origin = {0, 0} the frame's bottom left corner in the
#                              target, in GL window coordinates
#     property? flip = false   whether the target's rows run top-down
#                              (dma-bufs read by a compositor), not
#                              bottom-up as GL draws
#     textures : Textures
#     #resize(w : Int32, h : Int32) : Nil
#                              a frame of *w* x *h* pixels; raises
#                              `GL::Error` when GL cannot make it
#     #ready? : Bool           false until the first `#resize`
#     #texture : UInt32        the frame's texture
#     #render(scene : Scene, views : Array(ImageView),
#       glyphs : GlyphCache, fills : Array(Fill),
#       clear : {UInt32, Float64}, pad_extend : Bool,
#       rects : Array(Rect), screen : Array(Rect), invert : Bool,
#       direct : Bool) : Nil   redraws the frame in *rects* and copies
#                              *screen* of it into the target; *direct*,
#                              draws *screen* (what the target's contents
#                              lack) into the target instead
#     #close : Nil
#   class Shared: what the renderers of one GL context share: the shader
#     programs and a glyph cache per font collection and line thickness,
#     counted by its users
#     .new
#     bg : Pass(Shaders::Bg), text : GL::Program,
#       image : Pass(Shaders::Image), final : Pass(Shaders::Final),
#       fill : Pass(Shaders::Fill), blur : Pass(Shaders::Blur),
#       float : Pass(Shaders::Floating), yuv : Pass(Shaders::Yuv)
#     view : GL::UniformBuffer(Shaders::View)
#                              the drawing area of the bound framebuffer,
#                              for the passes of `GPU`
#     slug : TextRenderer      the outline text renderer in this context:
#                              programs and the atlas's textures
#     #release(cache : GlyphCache) : Nil
#     #close : Nil
#   class Pass(T): a shader program and the uniform buffer of its
#     parameters *T*, a `Shaders` block at `Shaders::PARAMS_BINDING`
#     .new(vertex : String, fragment : String)
#                              raises `GL::Error` with the GL log when
#                              the program does not build
#     program : GL::Program
#     #use(params : T) : Nil   makes the program current with *params*
#     #update(params : T) : Nil
#                              sets the parameters of the current program
#                              to *params*
#     #delete : Nil
#   class Atlas: a GL texture glyph bitmaps are packed into, on shelves;
#     it doubles in size until GL's largest
#     INITIAL = 512            the width and height of a new atlas
#     .new(internal : UInt32, format : UInt32, bpp : Int32)
#                              texture format *internal* (`GL::R8`) filled
#                              from *format* (`GL::RED`) pixels of *bpp*
#                              bytes; needs a current GL context
#     texture : UInt32         the GL texture name
#     width, height : Int32    the texture's size in pixels
#     generation : Int32       counts the times `#clear` emptied it
#     #insert(w : Int32, h : Int32, data : Bytes,
#       pitch : Int32) : {Int32, Int32}?
#                              copies a bitmap in, returns its corner; nil
#                              when it does not fit at the largest size
#                              (the atlas is then cleared)
#     #clear : Nil             forgets every place, bumps `#generation`
#     #close : Nil             deletes the texture
#   class Textures: the textures of image views (RGBA8, clamped to the
#     edge, mipmapped): one per image and source rectangle, so filtering
#     does not blend in pixels around a part of an image
#     #next_frame : Nil
#     #id(v : ImageView) : UInt32
#     #trim(limit : Int64, & : UInt64 -> Bool) : Nil
#                              frees the textures of images the block
#                              (given the image serial) says are gone,
#                              then the least recently drawn ones beyond
#                              *limit* bytes, never one drawn in this
#                              frame
#     #prepare(views : Array(ImageView), shared : Shared) : Nil
#                              draws the pictures among *views* drawn on
#                              the GPU: painted images (what changed) and
#                              YUV dma-bufs converted to RGB; call before
#                              the frame binds its framebuffer and state
#     #close : Nil
#
# Shaders (gpu/shaders.cr)
#   module Shaders: the renderer's passes, Slang modules in `shaders/`
#     compiled to GLSL when the app is built, and the uniform blocks they
#     read; colors stay sRGB encoded: the frame is premultiplied and
#     blended as it is stored
#     Binding points: samplers from 0, `View` at `VIEW_BINDING`, a pass's
#     parameters at `PARAMS_BINDING`, the background cells at
#     `CELLS_BINDING` (`TextRenderer` takes uniform block 2). Each struct
#     below mirrors its block's std140 layout field by field.
#     VIEW_BINDING = 3, PARAMS_BINDING = 4, CELLS_BINDING = 5
#     FULLSCREEN_VS, BG_FS, TEXT_VS, TEXT_FS, IMAGE_VS, IMAGE_FS,
#       FINAL_FS, FILL_FS, BLUR_FS, FLOAT_FS, YUV_FS
#                              `GL.slang` of shaders/fullscreen, bg,
#                              text, image, final, fill, blur, float and
#                              yuv.slang (`vertex_main` for _VS,
#                              `fragment_main` for _FS)
#     struct View              the drawing area: *w* x *h* pixels, the
#                              grid *border* in the frame and the
#                              *origin* of the bound framebuffer's
#                              drawing area
#     View.new(w : Int32, h : Int32, border : {Int32, Int32},
#       origin : {Int32, Int32})
#     struct Bg                cells of *cell* pixels in a *grid* of
#                              columns and rows; *extend*, edge cells
#                              fill the border; *shifts*: the smooth
#                              scroll regions drawn shifted, at most
#                              `SHIFTS`
#     Bg::SHIFTS = 4
#     Bg.new(cell : {Int32, Int32}, grid : {Int32, Int32}, extend : Bool,
#       shifts : Array(Render::Shift))
#     struct Image             the *dst* part of an image in pixels (x,
#                              y, width, height) and its texture
#                              coordinates *src* (left, top, right,
#                              bottom)
#     Image.new(dst : StaticArray(Float32, 4),
#       src : StaticArray(Float32, 4))
#     struct Final             the final pass's parameters: colors
#                              inverted or not; *flip* turns rows over
#                              for a top-down target; *height* the
#                              frame's height in pixels
#     Final.new(invert : Bool, flip : Bool, height : Int32)
#     struct Yuv               YUV to RGB: a row per output channel over
#                              (Y, U, V, 1) and the frame size; *matrix*
#                              0 BT.601, 1 BT.709, 2 BT.2020; *scale*
#                              stretches the sampled values (P010 keeps
#                              10 bits in the top of 16)
#     Yuv.new(matrix : Int32, full_range : Bool, scale : Float64,
#       w : Int32, h : Int32)
#     struct Fill              one premultiplied color
#     Fill.new(fill : StaticArray(Float32, 4))
#     struct Blur              one blur step: the source texture's
#                              *size*, the *used* part of it, the source
#                              pixels per target pixel *scale*, the tap
#                              spread *offset*, halving or doubling
#                              (*up*)
#     Blur.new(size : StaticArray(Float32, 2),
#       used : StaticArray(Float32, 2), scale : StaticArray(Float32, 2),
#       offset : Float32, up : Bool)
#     struct Floating          a floating pane, in GL window coordinates:
#                              its *area* and the ring's outer edge
#                              *frame* (x, y, width, height), where the
#                              backdrop textures start (*back*), the
#                              blurred one's size *bsize*, the corner
#                              *radii* of area and frame, the *shadow*
#                              size and drop, the premultiplied *ring*
#                              and *dim* colors, inverted colors
#     Floating.new(area : StaticArray(Float32, 4),
#       frame : StaticArray(Float32, 4), back : StaticArray(Float32, 2),
#       bsize : StaticArray(Float32, 2), radii : StaticArray(Float32, 2),
#       shadow : StaticArray(Float32, 2), ring : StaticArray(Float32, 4),
#       dim : StaticArray(Float32, 4), invert : Bool)
#
# Compositor (compositor.cr)
#   class Compositor: lays floating panes over what the target shows
#     beneath them: rounded corners, the ring around them, a shadow and a
#     blurred backdrop; rectangles in window device pixels from the top
#     left
#     .new(shared : Shared)
#     record Layer(texture : UInt32, area : Rect, frame : Rect,
#       radius : Int32, shadow : Int32, blur : Int32, ring : UInt32,
#       ring_alpha : Float64, dim : UInt32, dim_alpha : Float64,
#       invert : Bool): a float to lay over the target: the frame
#       *texture* of its *area*, corners of *radius*, the *ring* color at
#       *ring_alpha* out to *frame*, a *shadow* and a backdrop *blur*
#       that far, *dim* at *dim_alpha* laid over the frame, inverted
#       colors
#       #drop : Int32          how far the shadow drops below the frame
#       #region : Rect         the pixels the layer sets
#       #back : Rect           the pixels the layer reads
#     MAX_LEVELS = 6           most halvings of the backdrop a blur takes
#     #begin(target : UInt32, w : Int32, h : Int32)
#                              composites into *target* of *w* x *h*
#                              device pixels
#     #kept?(layer : Layer) : Bool
#                              whether *layer* can be laid with
#                              `#composite` and *again* over the backdrop
#                              it saw last: the same area and blur
#     #keep(layers : Enumerable(Layer))
#                              forgets the backdrops of textures not in
#                              *layers*
#     #composite(layer : Layer, again : Bool = false)
#                              sets the pixels of *layer* in the target,
#                              which shows what lies beneath it; *again*
#                              lays it over the backdrop it saw last
#                              (`#kept?`) instead
#     #close
#
# Chrome (chrome.cr)
#   class Chrome: what a window draws around and over its panes, straight
#     into the target: fills between them and translucent overlays;
#     rectangles in window device pixels from the top left
#     .new(shared : Shared)
#     #begin(target : UInt32, w : Int32, h : Int32)
#                              starts drawing into *target* of *w* x *h*
#                              device pixels; panes may draw between the
#                              calls until `#finish`
#     #fill(rects : Array(Rect), rgba : UInt32, alpha : Float64)
#                              sets *rects* to *rgba* at opacity *alpha*
#     #blend(rects : Array(Rect), rgba : UInt32, alpha : Float64)
#                              blends *rgba* at opacity *alpha* over
#                              *rects*
#     #finish                  ends drawing
#     #close
#
# Custom shaders (pipeline/)
#   class ShaderPipeline: shaders of the user over the finished picture,
#     in groups, each with its animation; files as kitty reads them
#     .load(name : String, dirs = default_dirs) : ShaderPipeline
#                              the `.pipeline` or `.slang` file *name*,
#                              compiled; raises `ShaderPipeline::Error`
#     .parse(source : String, dirs = default_dirs,
#       name = "pipeline") : ShaderPipeline
#                              the same for the text of a pipeline
#     .default_dirs : Array(::Path)
#                              where names are looked up
#     #listens?(event : String) : Bool
#                              whether *event* starts or stops a group
#
# Internal (:nodoc:): `ShaderChain`, `ShaderInputs`, `ShaderParams` and
# the other types of pipeline/; `Context` (a host's GL context);
# `RowBuilder` with `Ink`, `Block` and `BuilderOptions`; `Shared#cache`,
# `GlyphCache.new`, `GlyphRaster.new` and `Outlines.font`, which take
# gfxutil's font types;
# the aliases of gfxutil's internals (`LibEGL`, `LibFT`, `LibFC`,
# `LibHB`, `Vec2`, `Curve`, `Outline`, `ColorLayer`, `ColorGlyph`,
# `LayerList`, `Color`, `BandRef`, `Bands`, `Affine`, `Half`,
# `TextLayout`, `Emitter`); registrations: the `Glyphs` aliases of
# `::Tesserula::Glyphs` (Reason, Format, SizeMode, HAlign, VAlign, Error),
# `Glyphs::Reader`, `Glyphs::Variations`, `COLR::Parser`.

require "log"
require "./base"
require "./render/gfx"

module Tesserula
  # The grid's GPU drawing: glyph atlases, row scenes with damage tracking,
  # floating layers and their passes, over gfxutil's GL, EGL, fonts and Slug
  # text.
  module Render
    VERSION = {{ `shards version #{__DIR__}`.chomp.stringify }}

    # :nodoc:
    Log = ::Log.for("tesserula.render")
  end
end

require "./render/image"
require "./render/damage"
require "./render/scene"
require "./render/row_builder"
require "./render/outlines"
require "./render/gpu/context"
require "./render/gpu/gpu"
require "./render/compositor"
require "./render/chrome"
require "./render/pipeline/chain"
require "./render/pipeline/inputs"
