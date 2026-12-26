require "spec"
require "../../src/tesserula/render"

private alias Render = Tesserula::Render

private DIRS   = [Path[__DIR__, "shaders"]]
private WIDTH  = 8
private HEIGHT = 4

private def pipeline(source : String) : Render::ShaderPipeline
  Render::ShaderPipeline.parse(source, DIRS)
end

private def group(*shaders : String) : String
  "startgroup\nshaders #{shaders.join(' ')}\nendgroup\n"
end

private def context : Nil
  egl = Render::EGL.new
  egl.make_current
  Render::GL.load { |name| Render::LibEGL.eglGetProcAddress(name) } unless Render::GL.loaded?
end

# A picture in premultiplied sRGB: a color per pixel, first row at the bottom.
private def picture(& : Int32, Int32 -> StaticArray(UInt8, 4)) : Render::GL::Framebuffer
  frame = Render::GL::Framebuffer.new(WIDTH, HEIGHT, Render::GL::NEAREST)
  pixels = Bytes.new(WIDTH * HEIGHT * 4)
  HEIGHT.times do |y|
    WIDTH.times { |x| (yield x, y).each_with_index { |byte, i| pixels[(y * WIDTH + x) * 4 + i] = byte } }
  end
  Render::GL.bind_texture(Render::GL::TEXTURE_2D, frame.texture)
  Render::GL.tex_sub_image2d(Render::GL::TEXTURE_2D, 0, 0, 0, WIDTH, HEIGHT, Render::GL::RGBA,
    Render::GL::UNSIGNED_BYTE, pixels.to_unsafe.as(Void*))
  frame
end

private def gray(level : Int32) : Render::GL::Framebuffer
  picture { |_, _| UInt8.static_array(level, level, level, 255) }
end

# Draws *frame* through the pipelines at every time of *times* and returns the last picture.
private def shade(frame : Render::GL::Framebuffer, pipelines : Array(Render::ShaderPipeline),
                  data = Render::ShaderData.new, times = [0.0], events = [] of String) : Bytes
  chain = Render::ShaderChain.new(pipelines)
  target = Render::GL::Framebuffer.new(WIDTH, HEIGHT, Render::GL::NEAREST)
  times.each_with_index do |now, i|
    chain.advance(now, i == 0 ? events : [] of String)
    chain.render(frame, target.id, WIDTH, HEIGHT, data, now)
  end
  chain.close
  Render::GL.get_error.should eq 0
  target.read_rgba
end

# The pixel at *x*, *y* counted from the bottom left; the readback has its top row first.
private def at(pixels : Bytes, x : Int32, y : Int32) : Array(Int32)
  pixels[((HEIGHT - 1 - y) * WIDTH + x) * 4, 4].map(&.to_i).to_a
end

private def srgb(linear : Float64) : Int32
  ((linear <= 0.0031308 ? linear * 12.92 : 1.055 * linear ** (1 / 2.4) - 0.055) * 255).round.to_i
end

private def linear(level : Int32) : Float64
  c = level / 255
  c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4
end

describe Render::ShaderChain do
  it "lays its uniform block out as the shaders read it" do
    sizeof(Render::ShaderData).should eq 656
    sizeof(Render::ShaderParams).should eq 704
  end

  it "keeps every pixel through a shader that changes nothing" do
    context
    frame = picture do |x, y|
      alpha = {255, 200, 128, 40}[y]
      UInt8.static_array(x * 36 * alpha // 255, (7 - x) * 36 * alpha // 255, alpha // 3, alpha)
    end
    before = frame.read_rgba
    before.any? { |byte| byte > 0 }.should be_true
    after = shade(frame, [pipeline(group("identity", "identity"))])
    before.zip(after) { |a, b| b.should be_close(a, 1) }
  end

  it "has its origin at the bottom left" do
    context
    after = shade(gray(80), [pipeline(group("lower_half"))])
    at(after, 0, 0).should eq [255, 0, 0, 255]
    at(after, 0, 1).should eq [255, 0, 0, 255]
    at(after, 0, 2).should eq [80, 80, 80, 255]
    at(after, 0, 3).should eq [80, 80, 80, 255]
  end

  it "runs shaders, groups and pipelines in order, in linear light" do
    context
    light = linear(80)
    first = srgb((light + 0.1) * 2)
    second = srgb(light * 2 + 0.1)
    [
      [pipeline(group("add_tenth", "double"))],
      [pipeline(group("add_tenth") + group("double"))],
      [pipeline(group("add_tenth")), pipeline(group("double"))],
    ].each { |chain| at(shade(gray(80), chain), 3, 1)[0].should be_close(first, 1) }
    at(shade(gray(80), [pipeline(group("double", "add_tenth"))]), 3, 1)[0].should be_close(second, 1)
  end

  it "gives a group its input as the backbuffer" do
    context
    at(shade(gray(80), [pipeline(group("double", "backdrop"))]), 3, 1)[0].should be_close(80, 1)
    at(shade(gray(80), [pipeline(group("double") + group("backdrop"))]), 3, 1)[0].should be_close(srgb(linear(80) * 2), 1)
  end

  it "draws into a texture that later groups read" do
    context
    source = "textures a\nstartgroup\nshaders double\noutput_texture a\nendgroup\n"
    at(shade(gray(80), [pipeline(source + group("identity"))]), 3, 1)[0].should be_close(80, 1)
    at(shade(gray(80), [pipeline(source + group("from_a"))]), 3, 1)[0].should be_close(srgb(linear(80) * 2), 1)
  end

  it "keeps the persist texture between frames" do
    context
    # A group cannot read the texture it draws into, so the count goes through `a`.
    source = "textures a persist\nstartgroup\nshaders count\noutput_texture a\nendgroup\n" \
             "startgroup\nshaders from_a\noutput_texture persist\nendgroup\n" + group("from_persist")
    at(shade(gray(80), [pipeline(source)]), 3, 1)[0].should be_close(srgb(0.25), 1)
    at(shade(gray(80), [pipeline(source)], times: [0.0, 50.0, 100.0]), 3, 1)[0].should be_close(srgb(0.75), 1)
  end

  it "passes data, size and progress" do
    context
    data = Render::ShaderData.new
    data.background = Render::Float4[0.1_f32, 0.2_f32, 0.3_f32, 1_f32]
    data.mouse_pos = Render::Float4[0.5_f32, 0.6_f32, 0.7_f32, 0.8_f32]
    ages = data.cursor_trail_history_age
    ages[7] = 0.4_f32
    data.cursor_trail_history_age = ages
    data.active_window_command_state_age = 0.9_f32
    source = "startgroup\nanimation_start bell-in-window\nanimation_duration 1000\nshaders fields\nendgroup\n"
    after = shade(gray(80), [pipeline(source)], data, [0.0, 500.0], ["bell-in-window"])
    [0.2, 0.6, 0.4, 0.9, 0.5, 0.25].each_with_index { |value, x| at(after, x, 1)[0].should be_close(srgb(value), 1) }
  end

  it "skips a group whose animation has not started" do
    context
    source = "startgroup\nanimation_start bell-in-window\nanimation_duration 1000\nshaders double\nendgroup\n"
    at(shade(gray(80), [pipeline(source)]), 3, 1).should eq [80, 80, 80, 255]
    at(shade(gray(80), [pipeline(source)], events: ["bell-in-window"]), 3, 1)[0].should be_close(srgb(linear(80) * 2), 1)
  end

  it "replaces constants by the variables of a pipeline" do
    context
    source = "var float4 PAINT = float4(0.0f, 0.0f, 1.0f, 1.0f)\n" + group("lower_half")
    at(shade(gray(80), [pipeline(source)]), 0, 0).should eq [0, 0, 255, 255]
  end

  it "raises the compiler's message for a broken shader" do
    expect_raises(Render::ShaderPipeline::Error, /missing/) { pipeline(group("broken")) }
  end
end
