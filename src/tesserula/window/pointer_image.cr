class Tesserula::Window
  # Pointers of the user's cursor theme drawn in other colors, read from its
  # Xcursor files: compositors draw a theme's pointers in its own colors only.
  private class PointerImages
    record Image, rgba : Bytes, width : Int32, height : Int32, hot_x : Int32, hot_y : Int32

    private MAGIC = 0x72756358_u32 # "Xcur"
    private IMAGE = 0xfffd0002_u32
    # The largest side of an image, as in libXcursor.
    private MAX_SIDE = 0x7fff
    # The themes a theme inherits from, followed at most this deep.
    private MAX_DEPTH = 8

    private SEARCH_PATH = "~/.local/share/icons:~/.icons:/usr/share/icons:/usr/share/pixmaps"

    # The names of X11 for pointers that older themes lack the CSS name of.
    private ALIASES = {
      "default" => %w[left_ptr], "text" => %w[xterm ibeam], "pointer" => %w[hand2 hand1 hand],
      "wait" => %w[watch], "progress" => %w[left_ptr_watch half-busy], "crosshair" => %w[cross tcross],
      "help" => %w[question_arrow whats_this], "move" => %w[fleur], "not-allowed" => %w[crossed_circle],
      "ew-resize" => %w[sb_h_double_arrow], "ns-resize" => %w[sb_v_double_arrow], "grabbing" => %w[closedhand],
      "grab" => %w[openhand],
    }

    @images = {} of {PointerShape, Grid::PointerColors} => Image?

    # Returns the pointer *shape* in *colors*, nil when the theme lacks it.
    def [](shape : PointerShape, colors : Grid::PointerColors) : Image?
      @images.fetch({shape, colors}) do |key|
        @images.clear if @images.size > 64
        @images[key] = load(shape.css, colors)
      end
    end

    private def load(name : String, colors : Grid::PointerColors) : Image?
      size = ENV["XCURSOR_SIZE"]?.try(&.to_i?) || 24
      [name].concat(ALIASES[name]? || [] of String).each do |candidate|
        next unless path = find(ENV["XCURSOR_THEME"]?.presence || "default", candidate)
        image = parse(File.read(path).to_slice, size, colors)
        return image if image
      end
      nil
    rescue File::Error | IO::Error | IndexError
      nil
    end

    # The file of pointer *name* in *theme* or one it inherits from.
    private def find(theme : String, name : String, depth : Int32 = 0) : String?
      return if depth > MAX_DEPTH
      roots = (ENV["XCURSOR_PATH"]?.presence || SEARCH_PATH).split(':').map { |dir| Path[dir].expand(home: true) }
      roots.each do |root|
        path = root / theme / "cursors" / name
        return path.to_s if File.file?(path)
      end
      roots.each do |root|
        index = root / theme / "index.theme"
        next unless File.file?(index)
        File.each_line(index) do |line|
          key, _, value = line.partition('=')
          next unless key.strip == "Inherits"
          value.split(/[,;:\s]+/, remove_empty: true).each do |parent|
            find(parent, name, depth + 1).try { |path| return path }
          end
        end
      end
      nil
    end

    # The first image of *data* nearest to *size* in *colors*.
    private def parse(data : Bytes, size : Int32, colors : Grid::PointerColors) : Image?
      return unless word(data, 0) == MAGIC
      first = word(data, 4)
      entries = Array({Int32, Int32}).new
      word(data, 12).times do |i|
        at = first.to_i + i.to_i * 12
        entries << {word(data, at + 4).to_i, word(data, at + 8).to_i} if word(data, at) == IMAGE
      end
      return if entries.empty?
      at = entries.min_by { |(nominal, _)| (nominal - size).abs }[1]
      width, height, hot_x, hot_y = {16, 20, 24, 28}.map { |offset| word(data, at + offset).to_i }
      return unless 0 < width <= MAX_SIDE && 0 < height <= MAX_SIDE
      rgba = Bytes.new(width * height * 4)
      (width * height).times { |i| recolor(word(data, at + 36 + i * 4), colors).to_slice.copy_to(rgba + i * 4) }
      Image.new(rgba, width, height, hot_x, hot_y)
    end

    private def word(data : Bytes, at : Int32) : UInt32
      IO::ByteFormat::LittleEndian.decode(UInt32, data[at, 4])
    end

    # Premultiplied *argb* as straight RGBA, its dark parts in the foreground
    # and its light ones in the background.
    private def recolor(argb : UInt32, colors : Grid::PointerColors) : StaticArray(UInt8, 4)
      alpha = (argb >> 24).to_i
      return StaticArray(UInt8, 4).new(0_u8) if alpha == 0
      r, g, b = {16, 8, 0}.map { |shift| ((argb >> shift) & 0xff).to_i / alpha }
      light = (0.299 * r + 0.587 * g + 0.114 * b).clamp(0.0, 1.0)
      StaticArray(UInt8, 4).new do |i|
        next alpha.to_u8 if i == 3
        (colors.foreground[i] * (1 - light) + colors.background[i] * light).round.to_u8
      end
    end
  end
end
