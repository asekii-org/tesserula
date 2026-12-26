require "../grid"
require "./terminal"

module Tesserula
  class Terminal
    # Shows a terminal in a grid region: its text, cursor, images, glyphs and
    # smooth scrolling regions. The terminal takes the region's size.
    #
    # ```
    # surface = Tesserula::Grid::Surface.new
    # view = Tesserula::Terminal::View.new(surface.root)
    # view.terminal.write("hello\n")
    # view.region.on(Tesserula::Grid::Event::Text) { |ev| view.terminal.write(ev.text) }
    # ```
    #
    # Input goes to the region's handlers as typed events: keys, text, pastes,
    # the mouse in cells, focus and drops. The view itself selects text with the
    # mouse (`#selectable?`), scrolls the history with the wheel, opens
    # hyperlinks (`#on_link`), puts `Terminal#copy`'s text on the clipboard and
    # sets the mouse pointer. While its search prompt, copy mode or hints are open, keys
    # and text go there and to no other handler. A terminal shows in one view at
    # a time.
    #
    # The region gets the actions `terminal.copy`, `terminal.paste`,
    # `terminal.select_all`, `terminal.search`, `terminal.copy_mode` and
    # `terminal.hints`, on the keys of `ACTIONS` where the surface has no
    # binding for them.
    class View
      # Styles a surface may hold before the view has it drop unused ones.
      private STYLE_LIMIT = 32768
      # Links on and off the screen before the view numbers them anew.
      private LINK_LIMIT = 4096
      # Half the period of blinking text and cursors, and how long a visual
      # bell flashes, in milliseconds.
      private BLINK_MS = 500
      private FLASH_MS = 100

      # What shows on a cell besides its own style.
      @[Flags]
      private enum Mark : UInt8
        Selected
        # A match of the search, and the current one.
        Match
        Current
        # An extra cursor: a block, or a line.
        CursorBlock
        CursorLine
        # Part of the hyperlink under the pointer.
        Hovered
        # Output from another machine, or with more privileges.
        Remote
        Elevated
      end

      # The colors of search matches and of what the view writes over the text.
      private MATCH_COLOR        = Color.index(0)
      private MATCH_BACKGROUND   = Color.index(11)
      private CURRENT_BACKGROUND = Color.index(208)
      # The height of the progress bar, in rows.
      private PROGRESS_HEIGHT = 0.15
      # How much of the tint color goes into the background of remote (blue)
      # and elevated (red) output.
      private TINT_SHARE = 0.14

      getter region : Grid::Region
      getter terminal : Terminal
      # Returns whether the bell flashes the view for a moment: in
      # `Colors#visual_bell` when the terminal has one, else in reverse video.
      property? visual_bell = false
      # Returns whether text with SGR 5 blinks, as by default.
      getter? blink = true
      # Returns how far text fades toward its background while the region has
      # no focus, from 0.0, not at all as by default, to 1.0.
      getter dim_inactive = 0.0

      # Style ids by the terminal's styles, for the surface's `@styles`
      # generation.
      @ids = {} of {Style, Mark} => UInt16
      @styles_generation : UInt64 | Int32 | Nil = nil
      # Hyperlinks by the tag of their cells, less one.
      @links = [] of Link
      @link_tags = {} of Link => UInt32
      # The hyperlink under the pointer, underlined while links open.
      @hovered : Link? = nil
      # The badge as drawn last, a block of the canvas.
      @badge : Grid::BigText? = nil
      # One pixel of each color of the progress bar.
      @bar_images = {} of UInt32 => Grid::Image
      # Images as the grid takes them, with the version they show.
      @pictures = {} of Placement => {UInt64, Grid::Image}
      @slices = {} of {InlineImage, Int32, Int32, Int32} => {UInt64, Grid::Image}
      @generation = 0_u64
      @graphics_generation = 0_u64
      @top = -1
      @stale = true
      # Whether the part of a row the view is scrolled by changed.
      @shifted = false
      @theme : Grid::Theme? = nil
      @reverse = false
      @flashing = false
      # The color the view flashes in, nil while it does not or flashes in
      # reverse video.
      @bell : Palette::RGB? = nil
      @preedit = ""
      @preedit_cursor = 0
      @link_handlers = [] of Proc(Link, Nil)
      @blink_off = false
      @blink_timer : Grid::Timer? = nil
      @cursor_off = false
      @cursor_shown : Grid::Cursor? = nil
      @cursor_timer : Grid::Timer? = nil
      @animation_timer : Grid::Timer? = nil
      @flash_timer : Grid::Timer? = nil
      @closed = false
      @before_frame : Proc(Float64, Nil)?
      @on_theme : Proc(Grid::Theme, Nil)?
      @on_event : Proc(AnyEvent, Nil)?
      @resize_handler : Proc(Int32, Int32, Nil)?
      @region_handlers = [] of Proc(Grid::Region, Nil)

      # Shows *terminal* in *region* and gives it the region's size.
      def initialize(@region : Grid::Region, @terminal : Terminal = Terminal.new)
        raise ArgumentError.new("the region already shows a terminal") if @region.own_action?("terminal.copy")
        surface = @region.surface
        @terminal.notify = -> { surface.invalidate }
        @before_frame = surface.before_frame { draw }
        @on_theme = surface.on_theme { redraw }
        @on_event = @terminal.on_event { |event| heard(event) }
        hook
        sync_theme(surface.theme)
        fit
      end

      # Moves the view to *region*, of the same surface; the old region keeps
      # what it shows. Search, copy mode and hints end.
      #
      # Raises `ArgumentError` when *region* belongs to another surface or
      # shows a terminal already.
      def region=(region : Grid::Region) : Grid::Region
        return region if region.same?(@region)
        raise ArgumentError.new("the region belongs to another surface") unless region.surface.same?(@region.surface)
        raise ArgumentError.new("the region already shows a terminal") if region.own_action?("terminal.copy")
        unhook
        @region = region
        hook
        @region_handlers.each &.call(region)
        fit
        redraw
        region
      end

      # Calls *block* with the region the view moved to (`#region=`).
      def on_region(&block : Grid::Region ->) : Nil
        @region_handlers << ->(region : Grid::Region) { block.call(region); nil }
      end

      # Readies the region to show the terminal.
      private def hook : Nil
        @region.focusable = true
        @region.idle_cursor = true
        @region.glyphs = @terminal.glyphs
        @region.pointer = @terminal.pointer_shape || PointerShape::Text
        @region.input_method = @terminal.input_method?
        show_pointer_colors
        add_actions
        listen
      end

      # Takes what the view added off the region.
      private def unhook : Nil
        stop_copy_mode if copying?
        stop_hints if hinting?
        close_search if searching?
        @prompt.try(&.remove)
        @prompt = nil
        ACTIONS.each { |action| @region.remove_action("terminal.#{action[0]}") }
        @region.cursor = nil
        @region.glyphs = nil
        @region.pointer_colors = nil
        @region.idle_cursor = false
      end

      # Calls *block* with the hyperlink the user clicks with the left button.
      # From then on the link under the pointer is underlined.
      #
      # ```
      # view.on_link { |link| Tesserula::Window.open(link.uri) }
      # ```
      def on_link(&block : Link ->) : Nil
        @link_handlers << ->(link : Link) { block.call(link); nil }
      end

      # Sets `#dim_inactive`, clamped to 0.0..1.0.
      def dim_inactive=(amount : Float64) : Float64
        @dim_inactive = amount.clamp(0.0, 1.0)
        redraw
        @dim_inactive
      end

      # Sets whether text with SGR 5 blinks; off, it shows steadily.
      def blink=(blink : Bool) : Bool
        @blink = blink
        unless blink
          @blink_timer.try &.cancel
          @blink_timer = nil
          @blink_off = false
        end
        redraw
        blink
      end

      # Calls *block* with the region's size in cells whenever it changes,
      # instead of giving it to the terminal: for a terminal that mirrors one of
      # another size, whose size the mirrored one sets. The region shows as much
      # as fits.
      def on_resize(&block : Int32, Int32 ->) : Nil
        @resize_handler = ->(cols : Int32, rows : Int32) { block.call(cols, rows); nil }
        fit
      end

      # Handles *uri* as a click on a hyperlink to it, as a program asks with
      # OSC 5525; returns `false` when no `#on_link` handler takes links.
      def open_link(uri : String) : Bool
        return false if @link_handlers.empty?
        link = Link.new("", uri)
        @link_handlers.each &.call(link)
        true
      end

      # Returns the hyperlink at column *x*, row *y* of the region, nil when
      # there is none.
      def link_at(x : Int32, y : Int32) : Link?
        tag = @region.tag_at(x, y)
        @links[tag - 1]? if tag > 0
      end

      # Draws everything again at the next frame.
      def redraw : Nil
        @stale = true
        @ids.clear
        @region.surface.invalidate
      end

      # Stops showing the terminal; the region keeps what it shows. The
      # terminal can then go into another view.
      def close : Nil
        return if @closed
        unhook
        @closed = true
        surface = @region.surface
        @before_frame.try { |block| surface.off_before_frame(block) }
        @on_theme.try { |block| surface.off_theme(block) }
        @on_event.try { |block| @terminal.off(block) }
        @terminal.notify = nil
        {@blink_timer, @cursor_timer, @animation_timer, @flash_timer, @edge_timer, @glide}.each &.try(&.cancel)
      end

      def closed? : Bool
        @closed
      end

      # ---- input and events

      private def listen : Nil
        hear(Grid::Event::Resize) { fit }
        hear(Grid::Event::Focus) { focus_changed }
        hear(Grid::Event::Blur) { focus_changed }
        hear(Grid::Event::Scroll) { |ev| scroll(ev) }
        hear(Grid::Event::Press) { |ev| press(ev) }
        hear(Grid::Event::Motion) do |ev|
          hover(*pointed(ev), ev.mods)
          drag(ev)
        end
        hear(Grid::Event::Release) { |ev| release(ev) }
        hear(Grid::Event::Leave) { hover(-1, -1, Mods::None) }
        hear(Grid::Event::Click) do |ev|
          next unless ev.button == 1 && !@dragged && !copying? && !@link_handlers.empty? && (link = clicked_link(ev))
          @link_handlers.each &.call(link)
          ev.stop
        end
        hear(Grid::Event::Input) { |ev| capturing? ? captured_key(ev) : follow(ev) }
        hear(Grid::Event::Text) { |ev| capturing? ? captured_text(ev, ev.text) : follow(ev) }
        hear(Grid::Event::Paste) do |ev|
          capturing? ? captured_text(ev, ev.text.lines.first? || "", pasted: true) : follow(ev)
        end
        hear(Grid::Event::Preedit) do |ev|
          next if capturing?
          @preedit = ev.text
          @preedit_cursor = ev.cursor.clamp(0, ev.text.bytesize)
          @stale = true
          @region.surface.invalidate
        end
      end

      private def hear(type : T.class, &block : T ->) : Nil forall T
        region = @region
        @region.on(T, first: true) { |ev| block.call(ev) unless @closed || !region.same?(@region) }
      end

      # Whether keys and text are for the search prompt or copy mode.
      private def capturing? : Bool
        searching? || copying? || hinting?
      end

      private def captured_key(ev : Grid::Event::Input) : Nil
        ev.claim
        return if ev.key.action.release?
        handled = if hinting?
                    hint_key(ev.key)
                  else
                    searching? ? search_key(ev.key) : copy_key(ev.key)
                  end
        ev.stop if handled
      end

      private def captured_text(ev : Grid::Event, text : String, pasted : Bool = false) : Nil
        ev.claim
        ev.stop
        if hinting?
          hint_text(text) unless pasted
        elsif searching?
          type_query(text)
        elsif !pasted
          copy_text(text)
        end
      end

      private def fit : Nil
        return if @region.width <= 0 || @region.height <= 0
        if handler = @resize_handler
          handler.call(@region.width, @region.height)
        else
          @terminal.resize(@region.width, @region.height)
        end
        @stale = true
      end

      private def focus_changed : Nil
        @dim_inactive > 0 ? redraw : @region.surface.invalidate
        @stale = true
      end

      # The hyperlink a click of *ev* opens: the one at the pointer, else the
      # plain URL there with Ctrl held.
      private def clicked_link(ev : Grid::Event::Pointer) : Link?
        x, y = pointed(ev)
        link_at(x, y) || (url_at(x, y).try { |url| Link.new("", url) } if ev.mods.control?)
      end

      private def hover(x : Int32, y : Int32, mods : Mods) : Nil
        link = link_at(x, y) unless @link_handlers.empty?
        url = !@link_handlers.empty? && mods.control? && url_at(x, y)
        @region.pointer = (link || url ? PointerShape::Pointer : nil) || @terminal.pointer_shape || PointerShape::Text
        return if link == @hovered
        @hovered = link
        @stale = true
        @region.surface.invalidate
      end

      private def heard(event : AnyEvent) : Nil
        case event
        when Event::Clipboard
          surface = @region.surface
          if data = event.data
            surface.copy(data, primary: !event.target.clipboard?)
          else
            event.target.clipboard? ? surface.copy(event.text) : surface.select(event.text)
          end
        when Event::ClipboardRead
          reply = event.reply
          known = @region.surface.read_clipboard(event.mime, primary: !event.target.clipboard?) { |data| reply.call(data) }
          (event.unavailable || reply.partial(nil)).call unless known
        when Event::ClipboardTypes
          types = event.reply
          known = @region.surface.clipboard_types(primary: !event.target.clipboard?) { |list| types.call(list) }
          types.call([] of String) unless known
        when Event::PointerChanged then @region.pointer = event.shape || PointerShape::Text
        when Event::InputMethod    then @region.input_method = event.on
        when Event::StatusChanged  then redraw if event.id.empty?
        when Event::Badge, Event::UserVar, Event::WorkingDirectory
          redraw if event.is_a?(Event::Badge) || !@terminal.badge.empty?
        when Event::Bell
          @region.surface.report_to_shaders &.bell
          flash if visual_bell?
        when Event::CommandStarted
          @region.surface.report_to_shaders &.command(true, Tesserula.now_ms)
        when Event::CommandFinished
          @region.surface.report_to_shaders &.command(false, Tesserula.now_ms)
        when Event::ColorsChanged
          show_pointer_colors
          redraw
        end
      end

      # Gives the region the pointer colors the terminal set, the one left out
      # black or white.
      private def show_pointer_colors : Nil
        fg = @terminal.colors.pointer_foreground
        bg = @terminal.colors.pointer_background
        @region.pointer_colors = if fg || bg
                                   Grid::PointerColors.new(fg || {0_u8, 0_u8, 0_u8}, bg || {255_u8, 255_u8, 255_u8})
                                 end
      end

      # Flashes the view for a moment, as the bell does with `#visual_bell?`.
      def flash : Nil
        @flashing = true
        redraw
        @flash_timer.try &.cancel
        @flash_timer = @region.surface.after(FLASH_MS) do
          @flashing = false
          @flash_timer = nil
          redraw
        end
      end

      # ---- drawing

      # Copies what changed of the terminal into the region.
      private def draw : Nil
        t = @terminal
        return if t.updating?
        leave_copy_mode if copying? && !t.copy_mode?
        surface = @region.surface
        measure(surface)
        sync_theme(surface.theme)
        # A selection goes once its text changed, which is a change too.
        t.selection?
        surface.shader_inputs.try &.alternate_screen(t.alternate_screen?, Tesserula.now_ms)
        return unless @stale || @shifted || t.generation != @generation
        @generation = t.generation
        surface.compact_styles if surface.styles.size > STYLE_LIMIT
        bell = t.colors.visual_bell if @flashing
        reverse = t.mode?(Mode::ReverseVideo) != (@flashing && bell.nil?)
        if surface.styles.generation != @styles_generation || reverse != @reverse || bell != @bell
          @ids.clear
          @styles_generation = surface.styles.generation
          @reverse = reverse
          @bell = bell
        end
        canvas = @region.canvas
        top = t.view_top
        # What an input method's text covers shows again once it moves.
        full = t.take_full_damage | (top != @top) | @stale | !@preedit.empty? | (@links.size > LINK_LIMIT)
        @top = top
        @stale = false
        @shifted = false
        draw_rows(canvas, t, full)
        draw_badge(canvas, t)
        draw_images(canvas, t)
        draw_progress(canvas, t)
        canvas.shifts.clear
        canvas.shifts.concat(shifts(t))
        draw_preedit(canvas, t)
        draw_copy_label(canvas) if copying?
        draw_hints(canvas) if hinting?
        place_cursor(t)
        surface.invalidate
      end

      # Draws `Terminal#badge_text` faint over the top right: across half the
      # width and a fifth of the height, at most. Copy mode's label takes
      # that place.
      private def draw_badge(canvas : Grid::Canvas, t : Terminal) : Nil
        @badge.try { |old| canvas.blocks.reject!(&.==(old)) }
        @badge = nil
        text = t.badge_text.split.join(' ')
        return if text.empty? || copying? || canvas.cols < 2 || canvas.rows < 1
        cols = canvas.cols // 2
        rows = Math.max(canvas.rows // 5, 1)
        style = @region.surface.styles.intern(Grid::Style.new(faint: true))
        badge = Grid::BigText.new(canvas.cols - cols, 0, cols, rows, text, rows.to_f, style, Grid::Align::End,
          Grid::Align::Start)
        canvas.blocks << badge
        @badge = badge
      end

      # Draws the progress the program reports for the terminal (its status
      # with id `""`) as a line along the top: blue while `Working`, yellow
      # while `Blocked`, across the share done; red across all on `Error`.
      private def draw_progress(canvas : Grid::Canvas, t : Terminal) : Nil
        status = t.statuses.find(&.id.empty?) || return
        share, color = case status.state
                       when .error?   then {1.0, 1}
                       when .working? then {(status.progress || return) / 100, 4}
                       when .blocked? then {(status.progress || return) / 100, 3}
                       else                return
                       end
        return if share <= 0 || canvas.rows == 0
        rgba = @region.surface.theme.rgba(Color.index(color))
        image = @bar_images[rgba] ||= Grid::Image.new(1, 1, Bytes[rgba & 0xff, (rgba >> 8) & 0xff, (rgba >> 16) & 0xff, 255])
        show(canvas, image, {0.0, 0.0, canvas.cols * share, PROGRESS_HEIGHT}, 1, Grid::Fit::Stretch,
          Render::ImageLayer::AboveText)
      end

      private def measure(surface : Grid::Surface) : Nil
        width, height = surface.cell_pixels
        pixels = {Math.max(width.round.to_i, 1), Math.max(height.round.to_i, 1)}
        return if pixels == @terminal.cell_pixels
        @terminal.cell_pixels = pixels
        @stale = true
      end

      # Gives the terminal the theme's colors as its own.
      private def sync_theme(theme : Grid::Theme) : Nil
        return if theme.same?(@theme)
        @theme = theme
        colors = @terminal.colors
        256.times { |i| colors.set_default(i.to_u32, rgb(theme.rgba(Color.index(i)))) }
        colors.set_default(Palette::FOREGROUND, rgb(theme.rgba(Color::FOREGROUND)))
        colors.set_default(Palette::BACKGROUND, rgb(theme.rgba(Color::BACKGROUND)))
        colors.set_default(Palette::CURSOR, rgb(theme.cursor_rgba))
        @ids.clear
        @stale = true
      end

      private def rgb(rgba : UInt32) : Palette::RGB
        {(rgba & 0xff).to_u8, ((rgba >> 8) & 0xff).to_u8, ((rgba >> 16) & 0xff).to_u8}
      end

      private def draw_rows(canvas : Grid::Canvas, t : Terminal, full : Bool) : Nil
        if full
          canvas.blocks.clear
          canvas.cells.fill(Grid::Cell.new(style: grid_style(Style::DEFAULT)))
          @links.clear
          @link_tags.clear
        end
        cursors = extra_cursors(t)
        tints = t.tints
        top = t.view_top
        t.each_view_row do |y, ref|
          next unless full || ref.flags.dirty?
          tint = tints.reverse_each.find { |(range, _)| range.includes?(top + y) }.try(&.[1])
          draw_row(canvas, y, ref, row_marks(t, ref, y, cursors, tint))
        end
        return unless status = t.status_screen
        ref = status.ref(0)
        draw_row(canvas, t.rows, ref, nil) if full || ref.flags.dirty?
      end

      # The extra cursors, none while the view shows the history.
      private def extra_cursors(t : Terminal) : Array({Int32, Int32, Mark})
        return [] of {Int32, Int32, Mark} if t.view_offset > 0
        t.extra_cursors.map do |(x, y, style)|
          {x, y, shape(style.default? ? t.cursor_style : style).block? ? Mark::CursorBlock : Mark::CursorLine}
        end
      end

      # The marks of the cells of *ref*, row *y* of the view, nil without any.
      private def row_marks(t : Terminal, ref : Ref, y : Int32, cursors : Array({Int32, Int32, Mark}),
                            tint : Context::Kind?) : Slice(Mark)?
        selected = t.selection_span(ref)
        matches = t.search_spans(ref)
        return unless tint || selected || !matches.empty? || cursors.any? { |cursor| cursor[1] == y }
        marks = Slice(Mark).new(ref.page.cols, tint.nil? ? Mark::None : tint.elevate? ? Mark::Elevated : Mark::Remote)
        last = marks.size - 1
        (selected[0]..Math.min(selected[1], last)).each { |x| marks[x] |= Mark::Selected } if selected
        matches.each do |(from, to, current)|
          (from..Math.min(to, last)).each { |x| marks[x] |= current ? Mark::Current : Mark::Match }
        end
        cursors.each { |(x, row, mark)| marks[x] |= mark if row == y && x <= last }
        marks
      end

      # Copies row *ref* into row *y* of *canvas*.
      private def draw_row(canvas : Grid::Canvas, y : Int32, ref : Ref, marks : Slice(Mark)?) : Nil
        return if y >= canvas.rows
        ref.page.flag(ref.row, RowFlags::Dirty, false)
        canvas.blocks.reject! { |block| block.top == y }
        cols = Math.min(ref.page.cols, canvas.cols)
        if (ref.flags & RowFlags::SIZE).none?
          cols.times { |x| canvas.cells[y * canvas.cols + x] = grid_cell(canvas, ref, x, y, marks ? marks[x] : Mark::None) }
        else
          draw_double(canvas, y, ref, cols, marks)
        end
      end

      # Copies row *ref* of double width or height: each cell takes two.
      private def draw_double(canvas : Grid::Canvas, y : Int32, ref : Ref, cols : Int32, marks : Slice(Mark)?) : Nil
        row = canvas.cells[y * canvas.cols, canvas.cols]
        row.fill(Grid::Cell.new(style: grid_style(Style::DEFAULT)))
        flags = ref.flags
        (cols // 2).times do |i|
          x = 2 * i
          cell = grid_cell(canvas, ref, i, y, marks ? marks[i] : Mark::None)
          if flags.double_width?
            # A wide character covers four cells: its halves stay blank.
            wide = cell.wide == 0
            row[x] = wide ? cell.copy_with(wide: 1_u8) : Grid::Cell.new(style: cell.style, tag: cell.tag)
            row[x + 1] = Grid::Cell.new(style: cell.style, wide: wide ? 2_u8 : 0_u8, tag: cell.tag)
            big_text(canvas, cell, x, y, 4, 1, 1.0) if cell.wide == 1 && x + 4 <= canvas.cols
          else
            row[x] = row[x + 1] = Grid::Cell.new(style: cell.style, tag: cell.tag)
            next unless flags.double_top? && cell.wide != 2 && y + 1 < canvas.rows
            width = cell.wide == 1 ? 4 : 2
            big_text(canvas, cell, x, y, width, 2, 2.0) if x + width <= canvas.cols
          end
        end
      end

      private def big_text(canvas : Grid::Canvas, cell : Grid::Cell, x : Int32, y : Int32, cols : Int32, rows : Int32,
                           scale : Float64) : Nil
        text = cell.cluster || cell.rune.unsafe_chr.to_s
        return if text == " "
        canvas.blocks << Grid::BigText.new(x, y, cols, rows, text, scale, cell.style, Grid::Align::Start,
          Grid::Align::Start)
      end

      # Cell *x* of *ref* as the grid's cell at the same column of row *y*.
      private def grid_cell(canvas : Grid::Canvas, ref : Ref, x : Int32, y : Int32, mark : Mark) : Grid::Cell
        packed = ref[x]
        page = ref.page
        return Grid::Cell.new(style: grid_style(page.styles[packed.style], mark)) if Terminal.placeholder?(packed.rune)
        tag = 0_u32
        if packed.link != 0
          link = page.links[packed.link]
          tag = tag_of(link)
          mark |= Mark::Hovered if link == @hovered
        end
        style = grid_style(page.styles[packed.style], mark)
        if sized = page.multi(ref.row, x)
          if sized.head?
            text = page.cluster(ref.row, x) || packed.rune.unsafe_chr.to_s
            canvas.blocks << Grid::BigText.new(x - sized.dx, y - sized.dy, sized.cols.to_i, sized.rows, text,
              sized.text_scale, style, align(sized.halign), align(sized.valign), sized.whole? ? nil : sized.part)
          end
          return Grid::Cell.new(style: style, tag: tag)
        end
        wide = packed.width.wide? ? 1_u8 : packed.width.tail? ? 2_u8 : 0_u8
        Grid::Cell.new(rune(packed), page.cluster(ref.row, x), style, wide, tag)
      end

      private def rune(packed : Packed) : UInt32
        packed.blank? || packed.width.head? || Terminal.placeholder?(packed.rune) ? 0x20_u32 : packed.rune
      end

      private def align(value : UInt8) : Grid::Align
        case Align.new(value)
        in .start?  then Grid::Align::Start
        in .end?    then Grid::Align::End
        in .center? then Grid::Align::Center
        end
      end

      private def tag_of(link : Link) : UInt32
        @link_tags[link] ||= begin
          @links << link
          @links.size.to_u32
        end
      end

      # The surface's style for *style* under *mark*.
      private def grid_style(style : Style, mark : Mark = Mark::None) : UInt16
        @ids[{style, mark}] ||= begin
          attr = style.attr
          attr ^= Attr::Reverse if @reverse
          fg = color(foreground(style))
          bg = color(style.bg)
          ul = style.ul == Palette::UNSET ? nil : color(style.ul)
          @bell.try { |rgb| bg = Color.rgb(rgb) }
          colors = @terminal.colors
          if mark.selected?
            chosen = {colors.selection_foreground, colors.selection_background}
            if chosen[0] || chosen[1]
              fg, bg = bg, fg if attr.reverse?
              attr &= ~Attr::Reverse
              fg = chosen[0].try { |rgb| Color.rgb(rgb) } || fg
              bg = chosen[1].try { |rgb| Color.rgb(rgb) } || bg
            else
              attr ^= Attr::Reverse
            end
          end
          if mark.current? || mark.match?
            fg, bg = MATCH_COLOR, mark.current? ? CURRENT_BACKGROUND : MATCH_BACKGROUND
            attr &= ~Attr::Reverse
          end
          if (mark.remote? || mark.elevated?) && style.bg == Palette::BACKGROUND && !attr.reverse? &&
             (mark & (Mark::Selected | Mark::Match | Mark::Current)).none?
            bg = tint(mark.elevated? ? 1 : 4)
          end
          cursor = @terminal.extra_cursor_color || Color.new(Palette::CURSOR)
          if mark.cursor_block?
            fg = @terminal.extra_cursor_text_color || (attr.reverse? ? fg : bg)
            bg = cursor
            attr &= ~Attr::Reverse
          elsif mark.cursor_line?
            attr = attr.with_underline(UnderlineStyle::Single)
            ul = cursor
          end
          if mark.hovered? && !mark.cursor_line?
            attr = attr.with_underline(attr.underline_style.single? ? UnderlineStyle::Double : UnderlineStyle::Single)
          end
          theme = @region.surface.theme
          contrast = theme.minimum_contrast > 1.0
          dim = @dim_inactive > 0 && !mark.current? && !mark.match? && !@region.focused?
          if (contrast || dim) && !attr.invisible?
            if attr.reverse?
              fg, bg = bg, fg
              attr &= ~Attr::Reverse
            end
            back = rgb(theme.rgba(bg))
            fg = Color.rgb(Palette.ensure_contrast(rgb(theme.rgba(fg)), back, theme.minimum_contrast)) if contrast
            if dim
              fg = fade(rgb(theme.rgba(fg)), back)
              ul = ul.try { |color| fade(rgb(theme.rgba(color)), back) }
            end
          end
          start_blink if attr.blink? && @blink
          @region.surface.styles.intern(Grid::Style.new(fg, bg, bold: attr.bold?, faint: attr.faint?,
            italic: attr.italic?, underline: attr.underline_style, struck: attr.struck?, reverse: attr.reverse?,
            invisible: attr.invisible? || (@blink_off && attr.blink?), underline_color: ul, overline: style.overline))
        end
      end

      # *fore* moved `#dim_inactive` of the way to *back*.
      private def fade(fore : Palette::RGB, back : Palette::RGB) : Color
        mix = ->(a : UInt8, b : UInt8) { (a + (b.to_f - a) * @dim_inactive).round.to_u8 }
        Color.rgb({mix.call(fore[0], back[0]), mix.call(fore[1], back[1]), mix.call(fore[2], back[2])})
      end

      # The background mixed with a share of palette color *index*.
      private def tint(index : Int32) : Color
        theme = @region.surface.theme
        back = rgb(theme.rgba(Color::BACKGROUND, background: true))
        over = rgb(theme.rgba(Color.index(index)))
        mix = ->(a : UInt8, b : UInt8) { (a + (b.to_f - a) * TINT_SHARE).round.to_u8 }
        Color.rgb({mix.call(back[0], over[0]), mix.call(back[1], over[1]), mix.call(back[2], over[2])})
      end

      # The foreground of *style*: the color of its first attribute that has
      # one, where the style has the default foreground.
      private def foreground(style : Style) : UInt32
        return style.fg unless style.fg == Palette::FOREGROUND
        attr = style.attr
        { {attr.bold?, Palette::SPECIAL_BOLD}, {attr.underline?, Palette::SPECIAL_UNDERLINE},
         {attr.blink?, Palette::SPECIAL_BLINK}, {attr.reverse?, Palette::SPECIAL_REVERSE},
         {attr.italic?, Palette::SPECIAL_ITALIC} }.each do |(on, index)|
          return index if on && @terminal.colors.changed?(index)
        end
        style.fg
      end

      # The color of *value* with the terminal's changes applied.
      private def color(value : UInt32) : Color
        return Color.new(value) if TrueColor.true?(value)
        (rgb = @terminal.colors.changed?(value)) ? Color.rgb(rgb) : Color.new(value)
      end

      private def start_blink : Nil
        @blink_timer ||= @region.surface.every(BLINK_MS) do
          @blink_off = !@blink_off
          # Drawing again starts the timer anew if there still is blinking text.
          if @blink_off
            redraw
          else
            @blink_timer.try &.cancel
            @blink_timer = nil
            redraw
          end
        end
      end

      # ---- images

      private def draw_images(canvas : Grid::Canvas, t : Terminal) : Nil
        graphics = t.graphics
        graphics.prune
        animate unless graphics.generation == @graphics_generation
        @graphics_generation = graphics.generation
        return if graphics.placements.empty? && graphics.inline.empty? && canvas.pictures.empty?
        canvas.pictures.clear
        live = t.placements
        @pictures.select! { |placement, _| live.any?(&.same?(placement)) }
        live.sort_by!(&.z)
        width, height = t.cell_pixels
        live.each do |placement|
          row, col = t.placement_cell(placement)
          next if row + placement.rows <= 0 || row >= t.rows
          show(canvas, picture(placement), {col + placement.offset[0] / width, row + placement.offset[1] / height,
                                            placement.cols.to_f, placement.rows.to_f},
            t.rows, placement.contain? ? Grid::Fit::Contain : Grid::Fit::Stretch, layer(placement.layer))
        end
        draw_inline(canvas, t)
      end

      # Moves the animations on to *now* and wakes the view for their next
      # frame, which moves them on to when it was due: they keep their pace
      # however late timers run.
      private def animate(now : Float64 = Tesserula.now_ms) : Nil
        @animation_timer.try &.cancel
        @animation_timer = nil
        return unless wait = @terminal.graphics.animate(now)
        at = now + wait
        @animation_timer = @region.surface.after(Math.max(at - Tesserula.now_ms, 1.0)) do
          @animation_timer = nil
          animate(Math.max(at, Tesserula.now_ms))
          redraw
        end
      end

      # Shows *image* in *area* (x, y, width, height in cells), cut to the
      # region's columns and the first *rows* rows.
      private def show(canvas : Grid::Canvas, image : Grid::Image, area : {Float64, Float64, Float64, Float64},
                       rows : Int32, fit : Grid::Fit, layer : Render::ImageLayer) : Nil
        x, y, w, h = area
        x0 = Math.max(x.floor.to_i, 0)
        y0 = Math.max(y.floor.to_i, 0)
        x1 = Math.min((x + w).ceil.to_i, canvas.cols)
        y1 = Math.min((y + h).ceil.to_i, Math.min(rows, canvas.rows))
        return if x0 >= x1 || y0 >= y1
        canvas.pictures << Grid::Picture.new(x0, y0, x1 - x0, y1 - y0, image.image, fit, area, layer)
      end

      private def layer(layer : ImageLayer) : Render::ImageLayer
        case layer
        in .below_background? then Render::ImageLayer::BelowBackground
        in .below_text?       then Render::ImageLayer::BelowText
        in .above_text?       then Render::ImageLayer::AboveText
        end
      end

      # Draws the cells of inline images: each run gets its part of the image,
      # fitted to all of the image's cells.
      private def draw_inline(canvas : Grid::Canvas, t : Terminal) : Nil
        inline = t.graphics.inline
        @slices.select! { |key, _| inline[key[0].id]?.same?(key[0]) }
        return if inline.empty?
        width, height = t.cell_pixels
        t.each_view_row do |y, ref|
          t.each_inline(ref) do |x, count, image, row, col|
            _, _, w, h = image.source
            scale = Math.min(image.cols * width / w, image.rows * height / h)
            left = (image.cols * width - w * scale) / 2 - col * width
            top = (image.rows * height - h * scale) / 2 - row * height
            x0 = Math.max(left, 0.0)
            y0 = Math.max(top, 0.0)
            x1 = Math.min(left + w * scale, (count * width).to_f)
            y1 = Math.min(top + h * scale, height.to_f)
            next if x1 <= x0 || y1 <= y0
            part = slice(image, {image, row, col, count}, (x0 - left) / scale, (y0 - top) / scale,
              (x1 - left) / scale, (y1 - top) / scale)
            show(canvas, part, {x + x0 / width, y + y0 / height, (x1 - x0) / width, (y1 - y0) / height}, t.rows,
              Grid::Fit::Stretch, Render::ImageLayer::Placeholder)
          end
        end
      end

      # The part of *placement*'s image it shows.
      private def picture(placement : Placement) : Grid::Image
        image = placement.image
        cached = @pictures[placement]?
        return cached[1] if cached && cached[0] == image.version
        made = crop(image, *placement.source)
        @pictures[placement] = {image.version, made}
        made
      end

      # The part of *inline* between *x0*, *y0* and *x1*, *y1* of its source.
      private def slice(inline : InlineImage, key : {InlineImage, Int32, Int32, Int32}, x0 : Float64, y0 : Float64,
                        x1 : Float64, y1 : Float64) : Grid::Image
        image = inline.image
        cached = @slices[key]?
        return cached[1] if cached && cached[0] == image.version
        sx, sy, w, h = inline.source
        left = x0.floor.to_i.clamp(0, w - 1)
        top = y0.floor.to_i.clamp(0, h - 1)
        right = x1.ceil.to_i.clamp(left + 1, w)
        bottom = y1.ceil.to_i.clamp(top + 1, h)
        made = crop(image, sx + left, sy + top, right - left, bottom - top)
        @slices[key] = {image.version, made}
        made
      end

      private def crop(image : Image, x : Int32, y : Int32, w : Int32, h : Int32) : Grid::Image
        return Grid::Image.new(w, h, image.pixels) if w == image.width && h == image.height
        pixels = Bytes.new(w * h * 4)
        h.times { |row| image.pixels[((y + row) * image.width + x) * 4, w * 4].copy_to(pixels + row * w * 4) }
        Grid::Image.new(w, h, pixels)
      end

      # ---- smooth scrolling, input method, cursor

      private def shifts(t : Terminal) : Array(Grid::Shift)
        list = [] of Grid::Shift
        if shift = scroll_shift(t)
          return list << shift
        end
        return list if t.view_offset > 0
        scale = @region.surface.scale
        t.smooth_regions.each do |region|
          offset = (region.offset * scale).round.to_i
          next if offset == 0
          vertical = region.vertical?
          edge = Array(Grid::Cell).new(vertical ? region.width : region.height) { Grid::Cell.new }
          if ref = region.edge(t.smooth_history_edge)
            Math.min(edge.size, ref.page.cols).times { |i| edge[i] = edge_cell(ref, i, vertical) }
          end
          list << Grid::Shift.new(region.x, region.y, region.width, region.height, vertical ? 0 : offset,
            vertical ? offset : 0, edge)
        end
        list
      end

      # Cell *x* of *ref* as an edge cell; a sideways edge is one column, whose
      # cells are never wide.
      private def edge_cell(ref : Ref, x : Int32, vertical : Bool) : Grid::Cell
        packed = ref[x]
        wide = !vertical ? 0_u8 : packed.width.wide? ? 1_u8 : packed.width.tail? ? 2_u8 : 0_u8
        Grid::Cell.new(rune(packed), page_cluster(ref, x), grid_style(ref.page.styles[packed.style]), wide)
      end

      private def page_cluster(ref : Ref, x : Int32) : String?
        ref.page.cluster(ref.row, x) unless Terminal.placeholder?(ref[x].rune)
      end

      # Writes the input method's text, underlined, from the cursor on.
      private def draw_preedit(canvas : Grid::Canvas, t : Terminal) : Nil
        return if @preedit.empty? || capturing?
        x, y = t.cursor
        return unless y < canvas.rows && x < canvas.cols
        style = Grid::Style.new(color(Palette::FOREGROUND), color(Palette::BACKGROUND), underline: UnderlineStyle::Single)
        Grid::Painter.new(canvas, @region.surface.styles, style).text(x, y, @preedit, style)
      end

      private def place_cursor(t : Terminal) : Nil
        return show_cursor(nil, false) if searching?
        if at = t.copy_cursor
          x, y = at
          return show_cursor(0 <= y < t.rows ? Grid::Cursor.new(grid_column(x, y), y) : nil, false)
        end
        return show_cursor(nil, false) unless t.cursor_visible?
        x, y = t.cursor
        screen = y < t.rows ? t.shown_screen : (t.status_screen || t.shown_screen)
        x *= 2 unless (screen.ref(y < t.rows ? y : 0).flags & RowFlags::SIZE).none?
        style = t.cursor_style
        shape = shape(style)
        blink = style.default? ? @region.surface.theme.cursor_blink? || t.mode?(Mode::CursorBlink) : style.blinking?
        unless @preedit.empty?
          x = Math.min(x + UnicodeWidth.of(@preedit.byte_slice(0, @preedit_cursor)), t.cols - 1)
          shape = Grid::CursorShape::Bar
        end
        colors = t.colors
        caret, caret_text = {Palette::CURSOR, Palette::REVERSE_CURSOR}.map do |index|
          colors.changed?(index).try { |rgb| Color.rgb(rgb) }
        end
        cx, cy = t.cursor
        if cy < t.rows && (colors.dynamic?(Palette::CURSOR) || colors.dynamic?(Palette::REVERSE_CURSOR))
          # A dynamic cursor takes the colors of the text under it.
          cell = t.cell(cx, cy)
          ink, paper = cell.attr.reverse? ? {cell.bg, cell.fg} : {cell.fg, cell.bg}
          caret = color(ink) if colors.dynamic?(Palette::CURSOR)
          caret_text = color(paper) if colors.dynamic?(Palette::REVERSE_CURSOR)
        end
        show_cursor(Grid::Cursor.new(x, y, shape, caret, caret_text), blink)
      end

      private def shape(style : CursorStyle) : Grid::CursorShape
        case style
        in .default?                                then @region.surface.theme.cursor_shape
        in .blinking_block?, .steady_block?         then Grid::CursorShape::Block
        in .blinking_underline?, .steady_underline? then Grid::CursorShape::Underline
        in .blinking_bar?, .steady_bar?             then Grid::CursorShape::Bar
        end
      end

      # Shows *cursor*, blinking with *blink* while the region has the focus;
      # it shows at once wherever it moves.
      private def show_cursor(cursor : Grid::Cursor?, blink : Bool) : Nil
        unless cursor && blink && @region.focused?
          @cursor_timer.try &.cancel
          @cursor_timer = nil
          @cursor_off = false
          @cursor_shown = nil
          @region.cursor = cursor
          return
        end
        @cursor_off = false unless cursor == @cursor_shown
        @cursor_shown = cursor
        @cursor_timer ||= @region.surface.every(BLINK_MS) do
          @cursor_off = !@cursor_off
          @region.cursor = @cursor_off ? nil : @cursor_shown
        end
        @region.cursor = @cursor_off ? nil : cursor
      end
    end
  end
end

require "./view/scrolling"
require "./view/selection"
require "./view/search"
require "./view/copy_mode"
require "./view/hints"
require "./view/urls"
