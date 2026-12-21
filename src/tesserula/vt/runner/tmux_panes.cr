module Tesserula::VT
  # Shows the panes of the tmux control mode session (`Emulator#tmux`) of a
  # `Runner`'s emulator over its view: a region with a `Terminal::View` for
  # each pane of the window tmux shows, laid out as tmux lays it out, with
  # lines between them. Keys, text and pastes go to the pane with the focus;
  # a click on a pane gives it the focus in tmux too.
  #
  # A `Runner` makes one while tmux runs; see `Runner#tmux_panes`.
  class TmuxPanes
    # Returns the region holding the panes, over the runner's view.
    getter region : Grid::Region
    # The views of the panes shown, by pane id.
    @views = {} of Int32 => Terminal::View
    @closed = false
    # What `#update` last showed: the window, its layout, whether zoomed, its
    # active pane and the panes known.
    @shown : {Int32, Tmux::Layout?, Bool, Int32?, Int32}? = nil

    protected def initialize(@host : Terminal::View, @session : Tmux::Session)
      @region = @host.region.add("#{@host.region.name}.tmux") do |width, height|
        {0, 0, width, height}
      end
      @region.draw { |painter| draw_lines(painter) }
    end

    # Returns the view of pane *id*, nil when it does not show.
    def view?(id : Int32) : Terminal::View?
      @views[id]?
    end

    # Returns the ids of the panes shown.
    def shown : Array(Int32)
      @views.keys
    end

    # Shows the panes of the window tmux shows as tmux now lays them out.
    protected def update : Nil
      return if @closed
      window = @session.window
      shown = window.try { |w| {w.id, w.layout, w.zoomed?, w.active_pane, @session.panes.size} }
      return if shown == @shown
      active_changed = shown.try(&.[3]) != @shown.try(&.[3])
      @shown = shown
      had_focus = focused?
      cells = {} of Int32 => {Int32, Int32, Int32, Int32}
      if window && (layout = window.layout)
        if window.zoomed? && (id = window.active_pane)
          cells[id] = {0, 0, layout.width, layout.height}
        else
          layout.each_pane { |id, cell| cells[id] = {cell.x, cell.y, cell.width, cell.height} }
        end
      end
      @views.reject! do |id, view|
        next false if cells.has_key?(id) && @session.pane(id)
        view.close
        view.region.remove
        true
      end
      cells.each do |id, (x, y, width, height)|
        next unless pane = @session.pane(id)
        if view = @views[id]?
          view.region.place(x, y, width, height)
        else
          @views[id] = show(pane, x, y, width, height)
        end
      end
      @region.redraw
      focus if had_focus && (active_changed || !focused?)
    end

    # Gives the focus to the pane with the focus in tmux.
    def focus : Nil
      active = @session.window.try(&.active_pane)
      view = active.try { |id| @views[id]? } || @views.first_value?
      view ? view.region.focus : @region.focus
    end

    private def focused? : Bool
      @region.focused? || @views.each_value.any?(&.region.focused?)
    end

    # Stops showing the panes and removes their regions.
    protected def close : Nil
      return if @closed
      @closed = true
      @views.each_value(&.close)
      @views.clear
      @region.remove
    end

    private def show(pane : Tmux::Pane, x : Int32, y : Int32, width : Int32, height : Int32) : Terminal::View
      region = @region.add("#{@region.name}.%#{pane.id}", x, y, width, height, focusable: true)
      view = Terminal::View.new(region, pane.terminal)
      emulator = pane.emulator
      region.on(Grid::Event::Input) do |ev|
        next unless emulator.key(ev.key)
        ev.stop
        pane.terminal.scroll_to_bottom unless ev.key.action.release?
        @session.flush
      end
      region.on(Grid::Event::Text) do |ev|
        emulator.text(ev.text)
        ev.stop
        @session.flush
      end
      region.on(Grid::Event::Paste) do |ev|
        emulator.paste(ev.text)
        ev.stop
        @session.flush
      end
      region.on(Grid::Event::Focus) do
        emulator.focused = true
        @session.flush
      end
      region.on(Grid::Event::Blur) do
        emulator.focused = false
        @session.flush
      end
      region.on(Grid::Event::Press, first: true) do
        @session.select_pane(pane.id) unless @session.window.try(&.active_pane) == pane.id
        region.focus
      end
      view
    end

    # Draws the lines between the panes.
    private def draw_lines(painter : Grid::Painter) : Nil
      painter.clear
      window = @session.window
      return unless window && (layout = window.layout) && !window.zoomed?
      style = Grid::Style.new(faint: true)
      lines(painter, layout, style)
    end

    private def lines(painter : Grid::Painter, cell : Tmux::Layout, style : Grid::Style) : Nil
      cell.children.each_with_index do |child, i|
        lines(painter, child, style)
        next if i == cell.children.size - 1
        if cell.horizontal?
          x = child.x + child.width
          child.height.times { |dy| painter.put(x, child.y + dy, '│', style) }
        else
          y = child.y + child.height
          painter.fill(child.x, y, child.width, 1, '─', style)
        end
      end
    end
  end
end
