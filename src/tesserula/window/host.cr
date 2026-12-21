require "../term/view"

class Tesserula::Window
  # A notification on the desktop: `notify-send` waiting for it, and the id the
  # desktop gave it.
  private class Shown
    getter process : Process
    property number : String? = nil

    def initialize(@process : Process)
    end
  end

  @notes = {} of Terminal::Notification => Shown
  # The notification of each id that is on the desktop.
  @notes_by_id = {} of String => Shown

  # Does for the terminal of *view* what it asks of its window: takes its title
  # and app id, shows its notifications, opens clicked links, and minimizes, maximizes,
  # resizes or raises the window. Turn off what your app handles itself.
  #
  # ```
  # view = Tesserula::Terminal::View.new(surface.root)
  # window = Tesserula::Window.new(surface)
  # window.serve(view)
  # window.run
  # ```
  #
  # Wayland lets no program move its window, lower it or light the keyboard's
  # LEDs, and the compositor decides whether a window may come to the front.
  # The badge, program statuses and user variables are left to your app.
  def serve(view : Terminal::View, *, title : Bool = true, app_id : Bool = true, notifications : Bool = true, links : Bool = true,
            actions : Bool = true, size : Bool = true) : Nil
    term = view.terminal
    if title
      self.title = term.title unless term.title.empty?
      term.on(Terminal::Event::Title) { |ev| self.title = ev.text }
    end
    if app_id
      own = self.app_id
      self.app_id = term.app_id unless term.app_id.empty?
      term.on(Terminal::Event::AppId) { |ev| self.app_id = ev.id.presence || own }
    end
    if notifications
      term.on(Terminal::Event::Notification) { |ev| notify(ev.notification) }
      term.on(Terminal::Event::NotificationClosed) { |ev| withdraw(ev.notification) }
    end
    view.on_link { |link| Window.open(link.uri) } if links
    if actions
      term.on(Terminal::Event::WindowOp) { |ev| perform(ev.action, view) }
      term.on(Terminal::Event::AttentionRequest) { |ev| @surface.request_attention unless ev.request.no? }
    end
    return unless size
    term.on(Terminal::Event::SizeRequest) do |ev|
      # The surface may hold more than the terminal.
      resize(@surface.cols + (ev.cols || term.cols) - term.cols, @surface.rows + (ev.rows || term.height) - term.height)
    end
  end

  # Asks the compositor for a size of *cols* x *rows* cells; any thread may call
  # it. It does nothing while the compositor sets the size (maximized,
  # fullscreen, tiled) and for a dock.
  def resize(cols : Int32, rows : Int32) : Nil
    request do |native|
      next unless embed = @embed
      padding = 2 * embed.padding
      native.resize(((Math.max(cols, MIN_CELLS[0]) * embed.cell_width + padding) / native.scale).ceil.to_i,
        ((Math.max(rows, MIN_CELLS[1]) * embed.cell_height + padding) / native.scale).ceil.to_i)
    end
  end

  # Shows *note* on the desktop, when its occasion is there, and tells it of
  # clicks and its end; any thread may call it. It runs `notify-send` (libnotify
  # 0.8 or later), and does nothing without it.
  def notify(note : Terminal::Notification) : Nil
    return if (note.occasion.unfocused? && @focused) || (note.occasion.hidden? && !@suspended)
    picture = note.image.try { |image| save_picture(image) }
    replaced = note.id.try { |id| @lock.synchronize { @notes_by_id.delete(id) } }
    process = Process.new("notify-send", note_arguments(note, picture, replaced.try(&.number)), input: :close, output: :pipe, error: :close)
    shown = Shown.new(process)
    @lock.synchronize do
      @notes[note] = shown
      note.id.try { |id| @notes_by_id[id] = shown }
    end
    # It would hear of the clicks on the one in its place.
    replaced.try { |old| signal(old, Signal::TERM) }
    spawn { follow(note, shown, picture) }
  rescue ex : IO::Error
    picture.try { |path| File.delete?(path) }
    Log.warn { "cannot run notify-send: #{ex.message}" }
  end

  private def save_picture(image : Terminal::Image) : String
    File.tempfile("tesserula", ".png") do |file|
      file.write(PNG.encode(image.pixels, image.width, image.height))
    end.path
  end

  private def note_arguments(note : Terminal::Notification, picture : String?, number : String?) : Array(String)
    icon = picture || note.icon
    list = ["--app-name=#{note.app_name || @app_id}", "--print-id", "--wait",
            "--urgency=#{note.urgency.to_s.downcase}", "--action=default=Open"]
    # The app icon goes as the icon, the notification's own as its image.
    if app_icon = note.app_icon
      list << "--icon=#{app_icon}"
      icon.try { |name| list << "--hint=string:image-path:#{name}" }
    else
      list << "--icon=#{icon || @app_id}"
    end
    note.buttons.each_with_index { |label, i| list << "--action=#{i}=#{label}" }
    note.timeout.try { |time| list << "--expire-time=#{time.total_milliseconds.to_i}" }
    case sound = note.sound
    when "silent" then list << "--hint=boolean:suppress-sound:true"
    when String   then list << "--hint=string:sound-name:#{sound}"
    end
    list << "--replace-id=#{number}" if number
    # Desktops read the body as markup.
    title, body = note.title.empty? ? {note.body, ""} : {note.title, note.body}
    list << "--" << title << body.gsub({'&' => "&amp;", '<' => "&lt;"})
  end

  # Reads what `notify-send` tells: the notification's number, then the name of
  # the action chosen; it ends with the notification.
  private def follow(note : Terminal::Notification, shown : Shown, picture : String?) : Nil
    while line = shown.process.output.gets
      if shown.number.nil?
        @lock.synchronize { shown.number = line }
      elsif line == "default" || line.to_i?
        # The desktop closes it now: one of the same id shown from here on must
        # not take its place.
        retire(note, shown)
        @surface.request_attention if note.focus?
        @surface.update { note.activated(line.to_i?) }
      end
    end
    shown.process.wait
    retire(note, shown)
    @lock.synchronize { @notes.delete(note) }
    @surface.update { note.closed! }
  rescue ex : IO::Error
    Log.debug { "notify-send: #{ex.message}" }
  ensure
    picture.try { |path| File.delete?(path) }
  end

  private def retire(note : Terminal::Notification, shown : Shown) : Nil
    return unless id = note.id
    @lock.synchronize { @notes_by_id.delete(id) if @notes_by_id[id]?.same?(shown) }
  end

  # Takes *note* off the desktop: `notify-send` closes it when interrupted.
  private def withdraw(note : Terminal::Notification) : Nil
    @lock.synchronize { @notes[note]? }.try { |shown| signal(shown, Signal::INT) }
  end

  # Stops waiting for the notifications still shown; they stay on the desktop.
  private def forget_notes : Nil
    @lock.synchronize { @notes.values }.each { |shown| signal(shown, Signal::TERM) }
  end

  private def signal(shown : Shown, signal : Signal) : Nil
    shown.process.signal(signal) unless shown.process.terminated?
  rescue RuntimeError
    # It ended in the meantime.
  end

  private def perform(action : Terminal::WindowAction, view : Terminal::View) : Nil
    case action
    in .iconify?                                                  then minimize
    in .deiconify?, .raise?, .focus?                              then @surface.request_attention
    in .maximize?, .maximize_vertically?, .maximize_horizontally? then self.maximized = true
    in .restore?                                                  then self.maximized = false
    in .fullscreen_on?                                            then self.fullscreen = true
    in .fullscreen_off?                                           then self.fullscreen = false
    in .fullscreen_toggle?                                        then self.fullscreen = !fullscreen?
    in .refresh?                                                  then view.redraw
    in .lower? # no protocol for it
    end
  end
end
