require "spec"
require "../../src/tesserula/term/view"

private alias Grid = Tesserula::Grid
private alias Render = Tesserula::Render

private DIRS    = [Path[__DIR__, "../render/shaders"]]
private COUNTER = "textures a persist\n" \
                  "startgroup\nshaders count\noutput_texture a\nendgroup\n" \
                  "startgroup\nshaders from_a\noutput_texture persist\nendgroup\n" \
                  "startgroup\nshaders from_persist\nendgroup\n"

private def pipeline(source : String) : Render::ShaderPipeline
  Render::ShaderPipeline.parse(source, DIRS)
end

private def group(shader : String, directives : String = "") : String
  "startgroup\n#{directives}\nshaders #{shader}\nendgroup\n"
end

# An embed whose frames are read back and given up at once.
private class Host
  getter surface = Grid::Surface.new
  getter embed : Grid::BufferEmbed
  getter pictures = [] of Bytes
  getter damage = [] of Array(Grid::Rect)?

  def initialize(background : String = "#404040")
    @surface.root.draw { |p| p.fill(0, 0, p.width, p.height, style: Grid::Style.new(bg: background)) }
    @embed = Grid::BufferEmbed.new(@surface, Grid::Font.new("monospace", 12.0), padding: 0)
    @embed.on_frame do |frame|
      @pictures << @embed.pixels(frame).dup
      @damage << frame.damage
      @embed.recycle(frame)
    end
    @embed.resize(64, 48)
  end

  def shaders=(source : String) : Nil
    @embed.shaders = [pipeline(source)]
  end

  # Draws what is due and returns the picture, or nil when nothing was.
  def update : Bytes?
    before = @pictures.size
    @embed.update
    @pictures.last if @pictures.size > before
  end
end

private def host(background : String = "#404040", &) : Nil
  host = Host.new(background)
  begin
    yield host
  ensure
    host.embed.close
  end
end

describe "custom shaders of an embed" do
  it "keep the picture when they change nothing" do
    host do |h|
      plain = h.update.not_nil!
      h.shaders = group("identity")
      h.update.not_nil!.should eq plain
    end
  end

  it "change the whole picture, and stop when taken away" do
    host do |h|
      plain = h.update.not_nil!
      h.shaders = group("double")
      h.update.not_nil![0].should be > plain[0]
      h.damage.last.should be_nil
      h.embed.shaders = [] of Render::ShaderPipeline
      h.update.not_nil!.should eq plain
    end
  end

  it "need no frames of their own when they do not move" do
    host do |h|
      h.shaders = group("double", "animation_step 0")
      h.update.should_not be_nil
      h.embed.timeout.should be_nil
      h.update.should be_nil
    end
  end

  it "draw again at their step without the surface changing" do
    host do |h|
      h.shaders = COUNTER
      first = h.update.not_nil!
      wait = h.embed.timeout.not_nil!
      wait.should be <= 50
      sleep (wait + 5).milliseconds
      h.update.not_nil![0].should be > first[0]
    end
  end

  it "rest while the surface is suspended" do
    host do |h|
      h.shaders = COUNTER
      h.update
      h.embed.suspended = true
      h.embed.timeout.should be_nil
      h.embed.suspended = false
      h.embed.timeout.should_not be_nil
    end
  end

  it "start with an event" do
    host do |h|
      h.shaders = group("double", "animation_start user:flash\nanimation_duration 1000")
      plain = h.update.not_nil!
      h.embed.timeout.should be_nil
      h.surface.shader_event("user:flash")
      h.update.not_nil![0].should be > plain[0]
    end
  end

  it "hear the bell and the alternate screen of a terminal" do
    {"bell-in-window", "alternate-screen-enter"}.each do |event|
      host do |h|
        view = Tesserula::Terminal::View.new(h.surface.root)
        h.shaders = group("add_tenth", "animation_start #{event}\nanimation_duration 1000")
        plain = h.update.not_nil!
        h.surface.update do
          if event == "bell-in-window"
            view.terminal.bell
          else
            view.terminal.set_mode(:alt_screen, true)
          end
        end
        h.update.not_nil![0].should be > plain[0]
      end
    end
  end

  it "move the pointer with the picture" do
    host do |h|
      columns = [] of Int32
      h.surface.root.on(Grid::Event::Press) { |e| columns << e.x }
      h.update
      h.embed.motion(62.0, 20.0)
      h.embed.press(62.0, 20.0, 1)
      h.embed.release(62.0, 20.0, 1)
      h.shaders = group("mirror")
      h.update
      h.embed.motion(62.0, 20.0)
      h.embed.press(62.0, 20.0, 1)
      columns.size.should eq 2
      columns[0].should be > 0
      columns[1].should eq 0
    end
  end
end
