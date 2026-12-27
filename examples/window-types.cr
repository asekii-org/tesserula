# Tesserula as every kind of window Fenestra can open, one after another.
#
#   crystal run examples/window-types.cr
#   crystal run examples/window-types.cr -- panel overlay   # only these
#   crystal run examples/window-types.cr -- lock            # locks the session for a moment
#
# A guide window lists the kinds and stays open. Each kind shows for a few
# seconds; any key or a click goes on to the next, q or Escape quits.
#
# `Tesserula::Window` opens windows and docks by itself. This example hosts a
# grid on any `Fenestra::Surface` instead, through `Grid::BufferEmbed`.

require "../src/tesserula"
require "../src/tesserula/window"

alias Grid = Tesserula::Grid

SECONDS = 6
TITLE   = Grid::Style.new(fg: "#8fd0ff", bold: true)
TEXT    = Grid::Style.new(fg: "#c8c8d0")
FAINT   = Grid::Style.new(fg: "#80808c")
CURRENT = Grid::Style.new(fg: "#16161c", bg: "#8fd0ff", bold: true)

# Tells a shown kind from the guide behind it.
SHOWN = Grid::Theme.new(background: "#2a3550")

# What the user asked for while a kind was showing.
enum Step
  Stay
  Next
  Quit
end

# A grid shown on one Fenestra surface, whatever its kind.
class Pane
  # Whether a frame of the grid has reached the surface.
  getter? drawn = false

  def initialize(@native : Fenestra::Surface, font : Grid::Font, theme : Grid::Theme = Grid::Theme::DEFAULT,
                 &@paint : Grid::Painter ->)
    @surface = Grid::Surface.new(80, 24, theme)
    @embed = Grid::BufferEmbed.new(@surface, font, 8)
    @embed.on_wake { @native.wake }
    @embed.on_frame do |frame|
      @native.blit(@embed.pixels(frame), frame.width, frame.height)
      @embed.recycle(frame)
      @drawn = true
    end
    fit(@native.pixel_width, @native.pixel_height, @native.scale)
  end

  # Paints the grid again, for text that changed.
  def paint : Nil
    @surface.root.paint { |painter| @paint.call(painter) }
  end

  # Handles waiting events, draws what changed and returns what the user asked for.
  def update : Step
    step = Step::Stay
    @native.each_event do |event|
      case event
      when Fenestra::ResizeEvent
        fit(event.pixel_width, event.pixel_height, event.scale)
      when Fenestra::FocusEvent
        @embed.active = event.focused?
      when Fenestra::CloseEvent, Fenestra::MousePressEvent
        step = Step::Next unless step.quit?
      when Fenestra::KeyEvent
        next unless event.action.press?
        step = event.key.escape? || event.text == "q" ? Step::Quit : Step::Next
      end
    end
    @embed.update
    step
  end

  def close : Nil
    @native.close
    @embed.close
  end

  private def fit(width : Int32, height : Int32, scale : Float64) : Nil
    return unless width > 0 && height > 0
    @embed.resize(width, height, scale)
    paint
  end
end

# One kind of window: *open* returns its surfaces, given the guide window and
# the place of the kind's line in it.
record Kind,
  name : String,
  note : String,
  supported : Proc(Bool),
  open : Proc(Fenestra::Window, {Int32, Int32, Int32, Int32}, Array(Fenestra::Surface))

ALWAYS = -> { true }
LAYERS = -> { Fenestra::LayerSurface.supported? }

# Returns a kind that opens the one surface its block returns.
def kind(name : String, note : String, supported : Proc(Bool) = ALWAYS,
         &open : Fenestra::Window, {Int32, Int32, Int32, Int32} -> Fenestra::Surface) : Kind
  Kind.new(name, note, supported, ->(guide : Fenestra::Window, line : {Int32, Int32, Int32, Int32}) {
    [open.call(guide, line).as(Fenestra::Surface)]
  })
end

KINDS = [
  kind("window", "A plain desktop window.") do |_, _|
    Fenestra::Window.new("tesserula: window", 520, 260).as(Fenestra::Surface)
  end,
  kind("dialog", "Belongs to the guide and blocks it.") do |guide, _|
    Fenestra::Window.dialog(guide, "tesserula: dialog", 420, 200).as(Fenestra::Surface)
  end,
  kind("menu", "A popup. A click elsewhere closes it.") do |guide, line|
    Fenestra::Popup.menu(guide, 320, 190, at: line).as(Fenestra::Surface)
  end,
  kind("tooltip", "A popup that leaves input alone.") do |guide, line|
    Fenestra::Popup.tooltip(guide, 320, 190, at: line).as(Fenestra::Surface)
  end,
  kind("subsurface", "Part of the guide, moves with it.") do |guide, _|
    Fenestra::Subsurface.new(guide, 320, 190, x: 270, y: 60).as(Fenestra::Surface)
  end,
  kind("panel", "On a screen edge, keeps its space free.", LAYERS) do |_, _|
    Fenestra::LayerSurface.panel(:top, 140).as(Fenestra::Surface)
  end,
  kind("wallpaper", "Behind every window, takes no input.", LAYERS) do |_, _|
    Fenestra::LayerSurface.wallpaper.as(Fenestra::Surface)
  end,
  kind("overlay", "Above everything, takes the keyboard.", LAYERS) do |_, _|
    Fenestra::LayerSurface.overlay(460, 200, keyboard: :exclusive).as(Fenestra::Surface)
  end,
]

# Not shown unless named: a crash while it holds would leave the session locked.
LOCK = "lock"

# Shows the kinds one after another beside a guide window.
class Show
  @current = 0
  @left = SECONDS

  def initialize(@kinds : Array(Kind), @lock : Bool)
    @font = Grid::Font.new("monospace", 12.0)
    _, @line_height = Grid::BufferEmbed.cell_size(@font)
    @window = Fenestra::Window.new("tesserula: window types", 620, 340, resizable: false)
    @guide = Pane.new(@window, @font) { |painter| paint_guide(painter) }
  end

  def run : Nil
    # A popup or subsurface shows only on a parent that is itself on screen.
    until @guide.drawn?
      @guide.update
      @window.wait_events(10.milliseconds)
    end
    @kinds.each_with_index do |kind, index|
      @current = index
      unless kind.supported.call
        puts "#{kind.name}: not supported by this compositor, skipped"
        next
      end
      surfaces = kind.open.call(@window, {8, 8 + (index + 2) * @line_height, 120, @line_height})
      return if show(kind.name, kind.note, surfaces).quit?
    end
    lock if @lock
  ensure
    @guide.close
  end

  private def lock : Nil
    unless Fenestra::SessionLock.supported?
      puts "#{LOCK}: not supported by this compositor, skipped"
      return
    end
    @current = @kinds.size
    session = Fenestra::SessionLock.new
    begin
      surfaces = Fenestra.outputs.map { |output| session.surface(output).as(Fenestra::Surface) }
      show(LOCK, "Covers every screen. No password here.", surfaces) { session.unlock }
    ensure
      session.unlock unless session.finished?
    end
  end

  private def show(name : String, note : String, surfaces : Array(Fenestra::Surface)) : Step
    show(name, note, surfaces) { }
  end

  # Shows *surfaces* until their time is up or the user goes on. The block runs
  # before they close.
  private def show(name : String, note : String, surfaces : Array(Fenestra::Surface), & : ->) : Step
    @left = SECONDS
    panes = surfaces.map do |native|
      Pane.new(native, @font, SHOWN) { |painter| paint_kind(painter, name, note) }
    end
    begin
      watch(panes)
    ensure
      yield
      panes.each(&.close)
    end
  end

  private def watch(panes : Array(Pane)) : Step
    shown = panes + [@guide]
    shown.each(&.paint)
    finish = Time.instant + SECONDS.seconds
    loop do
      steps = shown.map(&.update)
      return Step::Quit if steps.any?(&.quit?) || @window.should_close?
      return Step::Next if steps.any?(&.next?)

      left = (finish - Time.instant).total_seconds.ceil.to_i
      return Step::Next if left <= 0
      if left != @left
        @left = left
        shown.each(&.paint)
      end
      # A wait ends early only for events of its own surface.
      @window.wait_events(30.milliseconds)
    end
  end

  private def paint_guide(painter : Grid::Painter) : Nil
    painter.clear(TEXT)
    painter.text(0, 0, "tesserula as", TITLE)
    names = @kinds.map(&.name)
    names << LOCK if @lock
    names.each_with_index do |name, index|
      painter.text(0, index + 2, " #{name.ljust(12)}", index == @current ? CURRENT : TEXT)
    end
    painter.text(0, painter.height - 1, "any key: next   q: quit   #{@left} s", FAINT)
  end

  private def paint_kind(painter : Grid::Painter, name : String, note : String) : Nil
    painter.clear(TEXT)
    painter.big(1, 0, painter.width - 2, 3, name, 2.0, TITLE, halign: :start)
    painter.wrap(1, 3, painter.width - 2, note, TEXT)
    painter.text(1, painter.height - 1, "next in #{@left} s", FAINT)
  end
end

names = ARGV.map(&.downcase)
known = KINDS.map(&.name) << LOCK
unknown = names - known
abort "unknown: #{unknown.join(", ")}\nkinds: #{known.join(", ")}" unless unknown.empty?

kinds = names.empty? ? KINDS : KINDS.select { |kind| names.includes?(kind.name) }

# OpenGL contexts belong to one thread, so everything runs on a thread of its own.
failure = nil
Fiber::ExecutionContext::Isolated.new("window-types") do
  Show.new(kinds, names.includes?(LOCK)).run
rescue error
  failure = error
end.wait
failure.try { |error| abort error.message }
