class Tesserula::Terminal::View
  # Returns a thing on the screen hints label: *text* starting at column
  # *x*, row *y* of the view, the hyperlink when it is one, and the *label*
  # that picks it.
  record Hint, label : String, text : String, x : Int32, y : Int32, link : Link? = nil

  # What hints find in the text besides hyperlinks, the first that matches
  # a place winning: URLs, IP addresses with an optional port, paths with a
  # slash and an optional `:line:column`, and git commit hashes.
  private HINT_PATTERNS = {
    URL,
    /\b(?:\d{1,3}\.){3}\d{1,3}(?::\d{1,5})?\b/,
    %r{(?:~|\.{1,2})?/?[\w.\-+@%~]+(?:/[\w.\-+@%~]+)+/?(?::\d+(?::\d+)?)?},
    /\b(?=[0-9]*[a-f])(?=[a-f]*[0-9])[0-9a-f]{7,40}\b/,
  }
  # The characters of labels, easy ones first.
  private HINT_KEYS = "asdfghjklqwertyuiopzxcvbnm"

  # Returns whether hints show.
  getter? hinting = false
  # Returns the hints that show, the nearest to the bottom first.
  getter hints = [] of Hint
  # What was typed of a label so far.
  @hint_typed = ""
  # The view's top row when the hints were found.
  @hint_top = 0

  # Labels the URLs, paths, git hashes and hyperlinks the view shows. Typing
  # a label opens its hyperlink or URL through `#on_link`, or copies the text
  # where there is no handler or it is neither; typed in capitals it always
  # copies. Escape ends it, Backspace takes back a character.
  def start_hints : Nil
    return if @closed || hinting?
    stop_copy_mode if copying?
    close_search if searching?
    @hinting = true
    @hint_typed = ""
    find_hints
    redraw
  end

  # Ends hints.
  def stop_hints : Nil
    return unless hinting?
    @hinting = false
    @hints.clear
    redraw
  end

  private def find_hints : Nil
    @hint_top = @terminal.view_top
    found = [] of {String, Int32, Int32, Link?}
    line = String::Builder.new
    places = [] of {Int32, Int32}
    seen_links = Set(Link).new
    rows = @terminal.rows
    @terminal.each_view_row do |y, ref|
      break if y >= rows
      ref.page.cols.times do |x|
        cell = ref[x]
        next if cell.width.tail? || cell.width.head?
        if cell.link != 0 && (link = ref.page.links[cell.link]) && seen_links.add?(link)
          found << {link.uri, x, y, link}
        end
        text = Terminal.placeholder?(cell.rune) || cell.blank? ? " " : ref.page.cluster(ref.row, x) || cell.rune.unsafe_chr.to_s
        text.each_char do |char|
          line << char
          places << {x, y}
        end
      end
      next if ref.flags.wrapped? && y + 1 < rows
      text = line.to_s
      taken = [] of Range(Int32, Int32)
      HINT_PATTERNS.each_with_index do |pattern, kind|
        text.scan(pattern) do |m|
          word = kind == 0 ? View.trim_url(m[0]) : m[0]
          span = m.byte_begin...(m.byte_begin + word.bytesize)
          next if word.empty? || taken.any? { |r| r.begin < span.end && span.begin < r.end }
          taken << span
          start = text.byte_index_to_char_index(m.byte_begin) || next
          x0, y0 = places[start]
          word = View.full_url(word) if kind == 0
          found << {word, x0, y0, nil} unless found.any? { |f| f[3] && f[1] == x0 && f[2] == y0 }
        end
      end
      line = String::Builder.new
      places.clear
    end
    found.sort_by! { |(_, x, y, _)| {-y, x} }
    labels = hint_labels(found.size)
    @hints = found.first(labels.size).map_with_index { |(text, x, y, link), i| Hint.new(labels[i], text, x, y, link) }
  end

  # *count* labels: single keys while they go round, else pairs.
  private def hint_labels(count : Int32) : Array(String)
    keys = HINT_KEYS.chars
    return keys.first(count).map(&.to_s) if count <= keys.size
    keys.flat_map { |a| keys.map { |b| "#{a}#{b}" } }.first(count)
  end

  # Runs hints' keys that type nothing; returns whether *key* is one.
  private def hint_key(key : KeyEvent) : Bool
    case key.key
    when Key::Escape then stop_hints
    when Key::Backspace
      @hint_typed = @hint_typed.rchop
      redraw
    else
      return false
    end
    true
  end

  private def hint_text(text : String) : Nil
    text.each_char do |char|
      return unless hinting?
      copy = char.uppercase?
      @hint_typed += char.downcase
      matching = @hints.select(&.label.starts_with?(@hint_typed))
      if matching.empty?
        @hint_typed = @hint_typed.rchop
      elsif matching.size == 1 && matching[0].label == @hint_typed
        pick_hint(matching[0], copy)
        return
      end
    end
    redraw
  end

  private def pick_hint(hint : Hint, copy : Bool) : Nil
    stop_hints
    link = hint.link || (Link.new("", hint.text) if hint.text.matches?(/\A(?:[a-z]+:\/\/|mailto:)/))
    if link && !copy && !@link_handlers.empty?
      @link_handlers.each &.call(link)
    else
      @region.surface.copy(hint.text)
    end
  end

  # Writes the labels still typed toward over the start of their hints.
  private def draw_hints(canvas : Grid::Canvas) : Nil
    return stop_hints if @terminal.view_top != @hint_top
    painter = Grid::Painter.new(canvas, @region.surface.styles, label_style)
    typed = label_style.with(faint: true)
    @hints.each do |hint|
      next unless hint.label.starts_with?(@hint_typed) && hint.y < canvas.rows
      x = Math.min(hint.x, canvas.cols - hint.label.size)
      next if x < 0
      painter.text(x, hint.y, @hint_typed, typed)
      painter.text(x + @hint_typed.size, hint.y, hint.label[@hint_typed.size..], label_style.with(bold: true))
    end
  end
end
