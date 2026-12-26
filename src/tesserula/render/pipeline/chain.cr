require "../gfx"
require "../gpu/shaders"
require "./data"
require "./pipeline"

module Tesserula::Render
  # :nodoc:
  #
  # Draws a finished frame through the groups of `ShaderPipeline`s. Everything
  # but `#deadline` and `#advance` needs the context it was made in current.
  #
  # Between the groups the picture is premultiplied linear RGB in half floats;
  # the frame that comes in and the one that goes out are premultiplied sRGB.
  class ShaderChain
    # A half float texture to draw into, clamped at its edges.
    private class Target
      getter id = 0_u32
      getter texture = 0_u32

      def initialize(width : Int32, height : Int32)
        GL.gen_textures(1, pointerof(@texture))
        GL.bind_texture(GL::TEXTURE_2D, @texture)
        GL.tex_image2d(GL::TEXTURE_2D, 0, GL::RGBA16F, width, height, 0, GL::RGBA, GL::HALF_FLOAT, nil)
        GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_MIN_FILTER, GL::LINEAR)
        GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_MAG_FILTER, GL::LINEAR)
        GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_WRAP_S, GL::CLAMP_TO_EDGE)
        GL.tex_parameteri(GL::TEXTURE_2D, GL::TEXTURE_WRAP_T, GL::CLAMP_TO_EDGE)
        GL.gen_framebuffers(1, pointerof(@id))
        GL.bind_framebuffer(GL::FRAMEBUFFER, @id)
        GL.framebuffer_texture2d(GL::FRAMEBUFFER, GL::COLOR_ATTACHMENT0, GL::TEXTURE_2D, @texture, 0)
        status = GL.check_framebuffer_status(GL::FRAMEBUFFER)
        unless status == GL::FRAMEBUFFER_COMPLETE
          delete
          raise GL::Error.new("GL: shader framebuffer incomplete (0x#{status.to_s(16)})")
        end
        clear
      end

      def clear : Nil
        GL.bind_framebuffer(GL::FRAMEBUFFER, @id)
        GL.clear_color(0_f32, 0_f32, 0_f32, 0_f32)
        GL.clear(GL::COLOR_BUFFER_BIT)
      end

      def delete : Nil
        GL.delete_framebuffers(1, pointerof(@id))
        GL.delete_textures(1, pointerof(@texture))
        @id = @texture = 0_u32
      end
    end

    # A group with its programs and the state of its animation. *before* is the
    # group ahead of it in its pipeline, which an attached group follows.
    private class Stage
      getter group : ShaderPipeline::Group
      getter programs : Array(GL::Program)
      getter pipeline : Int32

      def initialize(@group, @programs, @pipeline, @before : Stage?)
        @animation = Animation.new(@group.timing)
      end

      def advance(now : Float64, events : Array(String)) : Nil
        @animation.advance(now, events)
      end

      def active? : Bool
        @animation.active? || (@group.timing.attach? && !!@before.try(&.active?))
      end

      def progress(now : Float64) : Float64
        return @animation.progress(now) if @animation.active?
        @group.timing.attach? ? (@before.try(&.progress(now)) || 0.0) : 0.0
      end

      # When the group has to be drawn again after a frame at *drawn*.
      def next_frame(drawn : Float64) : Float64?
        return @animation.next_frame(drawn) if @animation.active?
        drawn + @group.timing.step if active? && @group.timing.step > 0
      end
    end

    WHOLE = Float4[0_f32, 0_f32, 1_f32, 1_f32]

    @vao = 0_u32
    @width = 0
    @height = 0
    @started : Float64? = nil
    @drawn = 0.0
    @frames = 0_u32

    # Links the shaders of *pipelines*, drawn one pipeline after the other.
    # Raises `GL::Error` when the driver refuses one.
    def initialize(@pipelines : Array(ShaderPipeline))
      @decode = GL::Program.new(vertex: Shaders::FULLSCREEN_VS, fragment: Shaders::DECODE_FS)
      @encode = GL::Program.new(vertex: Shaders::FULLSCREEN_VS, fragment: Shaders::ENCODE_FS)
      @programs = [@decode, @encode]
      @stages = [] of Stage
      @scratch = [] of Target
      @textures = [] of Hash(ShaderPipeline::Output, Target)
      GL.gen_vertex_arrays(1, pointerof(@vao))
      @params = GL::UniformBuffer(ShaderParams).new(ShaderParams::BINDING)
      begin
        @pipelines.each_with_index do |pipeline, i|
          before = nil
          pipeline.groups.each do |group|
            before = Stage.new(group, group.shaders.map { |s| link(s.glsl) }, i, before)
            @stages << before
          end
        end
      rescue error
        close
        raise error
      end
    end

    private def link(fragment : String) : GL::Program
      GL::Program.new(vertex: Shaders::FULLSCREEN_VS, fragment: fragment).tap { |program| @programs << program }
    end

    # Hands *events* to the animations and returns whether the picture changes
    # without the frame below it changing.
    def advance(now : Float64, events : Array(String)) : Bool
      due = (at = deadline) ? now >= at : false
      before = @stages.map(&.active?)
      @stages.each(&.advance(now, events))
      due || before != @stages.map(&.active?) ||
        events.any? { |event| @pipelines.any?(&.listens?(event)) }
    end

    # When the next frame of an animation is due, in milliseconds.
    def deadline : Float64?
      return unless @started
      @stages.compact_map(&.next_frame(@drawn)).min?
    end

    # Draws *frame* through the active groups into *target*, both *width* by
    # *height* pixels.
    def render(frame : GL::Framebuffer, target : UInt32, width : Int32, height : Int32,
               data : ShaderData, now : Float64) : Nil
      GL.disable(GL::SCISSOR_TEST)
      GL.disable(GL::BLEND)
      resize(width, height)
      stamp(pointerof(data), now)
      GL.bind_vertex_array(@vao)
      GL.viewport(0, 0, width, height)

      picture = @scratch[0]
      pass(@decode, picture.id, frame.texture)
      @stages.each_with_index do |stage, i|
        picture = draw(stage, i, picture, data, now) if stage.active?
      end
      pass(@encode, target, picture.texture)
      GL.bind_vertex_array(0)
    end

    def close : Nil
      free_targets
      @programs.each(&.delete)
      @programs.clear
      @stages.clear
      @params.delete
      GL.delete_vertex_arrays(1, pointerof(@vao))
      @vao = 0_u32
    end

    private def stamp(data : ShaderData*, now : Float64) : Nil
      started = @started ||= now
      last = @frames == 0 ? now : @drawn
      seconds = (now - started) / 1000
      data.value.viewport_size_pixels = StaticArray[@width.to_u32, @height.to_u32]
      data.value.timestamp = seconds.to_f32
      data.value.timestamp_seconds = seconds.to_u32
      data.value.timestamp_fraction = (seconds - seconds.floor).to_f32
      data.value.last_rendered_at = ((last - started) / 1000).to_f32
      data.value.time_since_last_render = ((now - last) / 1000).to_f32
      age = data.value.cursor_trail_age
      data.value.cursor_trail_change_time = Math.max(seconds - age, 0.0).to_f32 if age >= 0
      data.value.frame_counter = @frames
      @frames &+= 1
      @drawn = now
    end

    private def resize(width : Int32, height : Int32) : Nil
      return if width == @width && height == @height && !@scratch.empty?
      free_targets
      @width, @height = width, height
      # The picture so far, and two to alternate between.
      3.times { @scratch << Target.new(width, height) }
      @pipelines.each do |pipeline|
        @textures << pipeline.textures.to_h { |output| {output, Target.new(width, height)} }
      end
    end

    private def free_targets : Nil
      @scratch.each(&.delete)
      @scratch.clear
      @textures.each(&.each_value(&.delete))
      @textures.clear
    end

    # Draws *stage* over *picture* and returns the picture for the next one.
    private def draw(stage : Stage, index : Int32, picture : Target, data : ShaderData, now : Float64) : Target
      group = stage.group
      textures = @textures[stage.pipeline]
      region = Float4[group.x.to_f32, group.y.to_f32, group.width.to_f32, group.height.to_f32]
      covered = region == WHOLE
      size = StaticArray[@width.to_f32, @height.to_f32]
      progress = stage.progress(now).to_f32
      color = picture
      source = WHOLE

      stage.programs.each_with_index do |program, i|
        own = i == stage.programs.size - 1 ? textures[group.output]? : nil
        into = own || @scratch.find! { |t| t != picture && t != color }
        into.clear unless covered || group.output.persist? && own
        @params.update(ShaderParams.new(data, region, source, size, progress, index))
        bind(1, picture)
        {ShaderPipeline::Output::A, ShaderPipeline::Output::B, ShaderPipeline::Output::Persist}.each_with_index(2) do |output, unit|
          texture = textures[output]?
          # Reading what is being drawn into is undefined.
          bind(unit, texture && texture != into ? texture : picture)
        end
        scissor(group) unless covered
        pass(program, into.id, color.texture)
        GL.disable(GL::SCISSOR_TEST)
        color = into
        source = region
      end
      group.output.default? ? color : picture
    end

    private def scissor(group : ShaderPipeline::Group) : Nil
      left, bottom = (group.x * @width).round.to_i, (group.y * @height).round.to_i
      right = ((group.x + group.width) * @width).round.to_i
      top = ((group.y + group.height) * @height).round.to_i
      GL.enable(GL::SCISSOR_TEST)
      GL.scissor(left, bottom, right - left, top - bottom)
    end

    private def bind(unit : Int32, target : Target) : Nil
      GL.active_texture(GL::TEXTURE0 + unit)
      GL.bind_texture(GL::TEXTURE_2D, target.texture)
    end

    private def pass(program : GL::Program, target : UInt32, color : UInt32) : Nil
      GL.bind_framebuffer(GL::FRAMEBUFFER, target)
      GL.active_texture(GL::TEXTURE0)
      GL.bind_texture(GL::TEXTURE_2D, color)
      program.use
      GL.draw_arrays(GL::TRIANGLES, 0, 3)
    end
  end
end
