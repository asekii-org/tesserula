class Tesserula::Terminal::View
  # Plain URLs in the text: a scheme and `//`, `mailto:`, or `www.`.
  private URL = %r{(?:(?:https?|ftp|file)://|mailto:|www\.)[^\s<>"'`]+}

  # Rows of a wrapped line `#url_at` joins, at most, on either side of the
  # row asked for.
  private URL_ROWS = 8

  # Returns the plain URL in the text at column *x*, row *y* of the view,
  # the rows of a wrapped line joined; nil when there is none. `www.`
  # addresses gain `https://`; trailing punctuation and closing brackets
  # that open nowhere in it are left out.
  def url_at(x : Int32, y : Int32) : String?
    t = @terminal
    return nil unless 0 <= x < t.cols && 0 <= y < t.rows
    list = t.shown_screen.list
    clicked = t.view_ref(y)
    row = clicked
    URL_ROWS.times do
      break unless row.flags.continued? && (prev = list.offset(row, -1))
      row = prev
    end
    hit = -1
    text = String.build do |io|
      (2 * URL_ROWS + 1).times do
        list.cols.times do |c|
          cell = row[c]
          next if cell.width.tail?
          hit = io.bytesize if row.same?(clicked) && (c == x || (c == x - 1 && cell.width.wide?))
          io << (cell.blank? || Terminal.placeholder?(cell.rune) ? ' ' : row.page.cluster(row.row, c) || cell.rune.unsafe_chr)
        end
        break unless row.flags.wrapped? && (following = list.offset(row, 1))
        row = following
      end
    end
    return nil if hit < 0
    text.scan(URL) do |m|
      url = View.trim_url(m[0])
      from = m.byte_begin(0)
      return View.full_url(url) if from <= hit < from + url.bytesize
    end
    nil
  end

  # *url* without trailing punctuation and closing brackets that open
  # nowhere in it.
  protected def self.trim_url(url : String) : String
    loop do
      last = url[-1]? || break
      if last.in?('.', ',', ';', ':', '!', '?', '*')
        url = url.rchop
      elsif (open = {')' => '(', ']' => '[', '}' => '{'}[last]?) && url.count(last) > url.count(open)
        url = url.rchop
      else
        break
      end
    end
    url
  end

  # *url*, with `https://` before a `www.` address.
  protected def self.full_url(url : String) : String
    url.starts_with?("www.") ? "https://#{url}" : url
  end
end
