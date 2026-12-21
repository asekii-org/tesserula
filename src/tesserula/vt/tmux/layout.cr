require "json"

module Tesserula::VT::Tmux
  # The layout of a tmux window (`#{window_layout}`): a pane, or cells
  # side by side (`#horizontal?`) or stacked, each with its size and
  # position in cells.
  struct Layout
    getter width : Int32
    getter height : Int32
    getter x : Int32
    getter y : Int32
    # The pane this cell shows; nil for a split.
    getter pane : Int32?
    # The cells of a split; empty for a pane.
    getter children : Array(Layout)
    # Whether the children are side by side, else stacked.
    getter? horizontal : Bool

    def initialize(@width, @height, @x, @y, @pane = nil, @children = [] of Layout, @horizontal = false)
    end

    # Returns the layout *text* describes, checksum first, or as the JSON
    # of tmux 3.8 and later; nil when it is not valid or the checksum does
    # not match.
    def self.parse?(text : String) : Layout?
      return json?(text) if text.starts_with?('{')
      sum, comma, body = text.partition(',')
      return unless comma == "," && sum.size == 4 && sum.to_u16?(16) == checksum(body)
      reader = Reader.new(body)
      layout = reader.cell
      layout if layout && reader.done?
    end

    # Reads `{"V":2,"L":cell}`, a cell being `{"t":"p","w":W,"h":H,"x":X,
    # "y":Y,"I":"%ID"}`, or with `"t"` `"h"` (side by side) or `"v"`
    # (stacked) and the cells in `"c"`.
    private def self.json?(text : String) : Layout?
      root = JSON.parse(text)
      json_cell?(root["L"]?)
    rescue JSON::ParseException
    end

    private def self.json_cell?(any : JSON::Any?) : Layout?
      return unless any && (cell = any.as_h?)
      w, h, x, y = {"w", "h", "x", "y"}.map { |k| cell[k]?.try(&.as_i?) || return }
      case cell["t"]?.try(&.as_s?)
      when "p"
        id = cell["I"]?.try(&.as_s?).try(&.lchop('%').to_i?) || return
        Layout.new(w, h, x, y, id)
      when "h", "v"
        children = cell["c"]?.try(&.as_a?) || return
        cells = [] of Layout
        children.each { |c| cells << (json_cell?(c) || return) }
        Layout.new(w, h, x, y, nil, cells, cell["t"] == "h")
      end
    end

    # The tmux checksum of *text*.
    def self.checksum(text : String) : UInt16
      sum = 0_u16
      text.each_byte { |b| sum = ((sum >> 1) | ((sum & 1) << 15)) &+ b }
      sum
    end

    # Yields each pane with its cell, in layout order.
    def each_pane(& : Int32, Layout ->) : Nil
      cells.each { |cell| yield cell.pane.not_nil!, cell }
    end

    # The panes in layout order.
    def panes : Array(Int32)
      cells.map(&.pane.not_nil!)
    end

    # The cells of panes in layout order.
    private def cells : Array(Layout)
      list = [] of Layout
      collect(list)
      list
    end

    protected def collect(list : Array(Layout)) : Nil
      if @pane
        list << self
      else
        @children.each(&.collect(list))
      end
    end

    private struct Reader
      def initialize(@text : String)
        @at = 0
      end

      def done? : Bool
        @at == @text.bytesize
      end

      # `WxH,X,Y` then `,ID`, `{cells}` or `[cells]`.
      def cell : Layout?
        w = number || return
        return unless take('x')
        h = number || return
        return unless take(',')
        x = number || return
        return unless take(',')
        y = number || return
        if take(',')
          id = number || return
          Layout.new(w, h, x, y, id)
        elsif take('{')
          cells('}').try { |c| Layout.new(w, h, x, y, nil, c, true) }
        elsif take('[')
          cells(']').try { |c| Layout.new(w, h, x, y, nil, c, false) }
        end
      end

      private def cells(close : Char) : Array(Layout)?
        list = [] of Layout
        loop do
          list << (cell || return)
          return list if take(close)
          return unless take(',')
        end
      end

      private def number : Int32?
        start = @at
        while @at < @text.bytesize && @text.byte_at(@at).unsafe_chr.ascii_number?
          @at += 1
        end
        @text.byte_slice(start, @at - start).to_i? if @at > start
      end

      private def take(c : Char) : Bool
        return false unless @at < @text.bytesize && @text.byte_at(@at) == c.ord
        @at += 1
        true
      end
    end
  end
end
