require "./animation"
require "./compiler"

module Tesserula::Render
  # Holds custom shaders in the format of kitty: groups of Slang fragment
  # shaders that change the finished picture, and the events that run them.
  #
  # ```
  # window.shaders = [Tesserula::Render::ShaderPipeline.load("~/shaders/glow.pipeline")]
  # ```
  class ShaderPipeline
    # Raised for a pipeline or shader that cannot be read or compiled.
    class Error < Exception
    end

    # Names a texture that shaders write and read besides the picture.
    enum Output
      Default
      A
      B
      Persist
    end

    # Holds one shader, compiled to GLSL. *pointer_glsl* fills a grid with the
    # positions its `pointer_map` returns.
    record Shader, name : String, glsl : String, pointer_glsl : String?

    # Holds shaders that run together, each on the color of the one before.
    record Group, shaders : Array(Shader), timing : Timing, x : Float64, y : Float64,
      width : Float64, height : Float64, output : Output do
      # Returns whether the group covers the whole picture.
      def whole? : Bool
        x == 0.0 && y == 0.0 && width == 1.0 && height == 1.0 && output.default?
      end
    end

    # The events that hosts send. Others are of the form `user:NAME`.
    EVENTS = %w[pointer-left-button-press os-window-focus-in os-window-focus-out window-focus-in
      window-focus-out tab-change bell-in-window user-activity user-idle cursor-trail-move
      cursor-trail-stop command-start command-finish alternate-screen-enter alternate-screen-exit]

    MAX_GROUPS = 16

    getter name : String
    getter groups : Array(Group)
    # Returns the textures the pipeline declares.
    getter textures : Array(Output)

    # :nodoc:
    def initialize(@name : String, @groups : Array(Group), @textures : Array(Output))
    end

    # Returns the directories searched for a relative name: `shaders` in the
    # configuration directory of tesserula.
    def self.default_dirs : Array(::Path)
      config = ENV["XDG_CONFIG_HOME"]?.presence.try { |dir| ::Path.new(dir) } || ::Path.home / ".config"
      [config / "tesserula" / "shaders"]
    end

    # Returns the pipeline *name*, compiled: a `.pipeline` file, or a single
    # `.slang` shader, by path or by name in *dirs*. Needs `slangc`:
    # the one `SLANGC` names, one beside the program, the one a build
    # downloaded, or one on `PATH`. Raises `Error`.
    def self.load(name : String, dirs : Enumerable(::Path | String) = default_dirs) : ShaderPipeline
      dirs = dirs.map { |dir| ::Path.new(dir.to_s) }
      unless name.ends_with?(".slang")
        if path = find(name, dirs, ".pipeline")
          return Parser.new(path.to_s, File.read(path), [path.parent] + dirs).parse
        end
      end
      if find(name, dirs, ".slang")
        return parse("startgroup\nshaders #{name}\nendgroup", dirs, name)
      end
      raise Error.new("no shader pipeline #{name.inspect} in #{dirs.join(", ")}")
    rescue ex : File::Error
      raise Error.new("cannot read #{name}: #{ex.message}")
    end

    # Returns the pipeline written in *source*, compiled; its shaders are
    # found in *dirs*. Errors call it *name*.
    def self.parse(source : String, dirs : Enumerable(::Path | String) = default_dirs, name : String = "pipeline") : ShaderPipeline
      Parser.new(name, source, dirs.map { |dir| ::Path.new(dir.to_s) }.to_a).parse
    end

    # :nodoc:
    def self.find(name : String, dirs : Enumerable(::Path), extension : String) : ::Path?
      name = name.gsub(/\$(?:\{(\w+)\}|(\w+))/) { ENV[$1? || $2]? || $0 }
      path = ::Path.new(name).expand(home: true) if name.starts_with?('~') || name.starts_with?('/')
      (path ? [path] : dirs.map(&.join(name))).each do |base|
        {base, ::Path.new("#{base}#{extension}")}.each { |file| return file if File.file?(file) }
      end
      nil
    end

    # Returns whether an event named *event* starts, stops or toggles a group.
    def listens?(event : String) : Bool
      @groups.any? do |group|
        timing = group.timing
        {timing.start, timing.stop, timing.toggle}.any?(&.includes?(event))
      end
    end

    # A constant of a shader that the pipeline replaces.
    private record Var, type : String, name : String, value : String, line : Int32

    # Collects a group until its `endgroup`.
    private class Draft
      property timing = Timing.new
      property names = [] of String
      property vars = [] of Var
      property pos = {0.0, 0.0}
      property size = {1.0, 1.0}
      property output = Output::Default
      property? stops = false
      property? reverses = false
      getter line : Int32

      def initialize(@line : Int32)
      end
    end

    private class Parser
      VAR     = /\A((?:int|uint|float|double|bool)[234]?)\s+([A-Za-z_]\w*)\s*=?\s*(.+)\z/
      USER    = /\Auser:[A-Za-z0-9_.\-]{1,63}\z/
      DEFAULT = 15_000.0

      @line = 0
      @vars = [] of Var
      @used = Set(String).new
      @textures = [] of Output
      @groups = [] of Draft
      @draft : Draft? = nil

      def initialize(@name : String, @source : String, @dirs : Array(::Path))
      end

      def parse : ShaderPipeline
        @source.each_line do |text|
          @line += 1
          text = text.sub(/(\A|\s)#.*\z/, "").strip
          next if text.empty?
          key, _, rest = text.partition(/\s+/)
          (draft = @draft) ? group(draft, key, rest) : top(key, rest)
        end
        if draft = @draft
          @line = draft.line
          fail "startgroup without endgroup"
        end
        fail "no groups" if @groups.empty?
        last = @groups.last
        unless last.output.default? && last.pos == {0.0, 0.0} && last.size == {1.0, 1.0}
          @line = last.line
          fail "the last group must draw the whole picture"
        end
        groups = @groups.map { |draft| build(draft) }
        if unused = @vars.find { |var| !@used.includes?(var.name) }
          @line = unused.line
          fail "no shader has a constant #{unused.type} #{unused.name}"
        end
        ShaderPipeline.new(@name, groups, @textures)
      end

      private def fail(message : String) : NoReturn
        raise Error.new("#{@name}:#{@line}: #{message}")
      end

      private def top(key : String, rest : String) : Nil
        case key
        when "slot"     then fail "slot must be end" unless rest == "end"
        when "textures" then @textures = rest.split.map { |name| texture(name) }.uniq!
        when "var"      then @vars << var(rest)
        when "startgroup"
          fail "more than #{MAX_GROUPS} groups" if @groups.size == MAX_GROUPS
          @draft = Draft.new(@line)
        else fail "unknown directive #{key.inspect}"
        end
      end

      private def group(draft : Draft, key : String, rest : String) : Nil
        # A struct: changed in the copy, then stored.
        timing = draft.timing
        case key
        when "endgroup"
          finish(draft)
          return
        when "shaders"       then draft.names.concat(rest.split)
        when "var"           then draft.vars << var(rest)
        when "viewport_pos"  then draft.pos = pair(rest)
        when "viewport_size" then draft.size = pair(rest)
        when "output_texture"
          draft.output = rest == "default" ? Output::Default : texture(rest)
          fail "texture #{rest} is not declared" unless draft.output.default? || @textures.includes?(draft.output)
        when "attach"             then timing.attach = true
        when "animation_start"    then timing.start = events(rest)
        when "animation_toggle"   then timing.toggle = events(rest)
        when "animation_duration" then timing.duration = millis(rest)
        when "animation_step"     then timing.step = millis(rest)
        when "animation_loops"
          loops = rest.to_i?
          fail "animation_loops needs a positive number" unless loops && loops > 0
          timing.loops = loops
        when "animation_curve"
          begin
            timing.curve = Easing.parse(rest)
          rescue ex : ArgumentError
            fail ex.message.to_s
          end
        when "animation_reverse"
          draft.reverses = rest == "yes"
          timing.reverse = rest.in?("yes", "no") ? nil : millis(rest)
        when "animation_stop"
          draft.stops = true
          words = rest.split('|').map(&.strip)
          times, names = words.partition { |word| word.to_f? }
          names.delete("never")
          timing.stop_after = times.min_of? { |time| millis(time) }
          timing.stop = names.empty? ? names : events(names.join('|'))
        else fail "unknown directive #{key.inspect}"
        end
        draft.timing = timing
      end

      private def finish(draft : Draft) : Nil
        fail "a group without shaders" if draft.names.empty?
        timing = draft.timing
        fail "attach needs a group before it" if timing.attach? && @groups.empty?
        timing.stop_after = DEFAULT unless draft.stops? || timing.start.empty?
        timing.duration ||= timing.stop_after
        timing.reverse = timing.duration if draft.reverses?
        fail "animation_reverse yes needs animation_duration" if draft.reverses? && !timing.duration
        fail "animation_loops needs animation_reverse" if timing.loops > 1 && !timing.reverse
        draft.timing = timing
        @groups << draft
        @draft = nil
      end

      private def build(draft : Draft) : Group
        @line = draft.line
        # A variable of the group wins over one of the pipeline.
        vars = draft.vars + @vars.reject { |var| draft.vars.any? { |own| own.name == var.name } }
        shaders = draft.names.map do |name|
          path = ShaderPipeline.find(name, @dirs, ".slang") || fail("no shader #{name.inspect} in #{@dirs.join(", ")}")
          source = File.read(path)
          vars.each do |var|
            pattern = /^(\s*(?:public\s+)?static\s+const\s+)\w+\s+#{var.name}\s*=[^;]*;/m
            next unless source.matches?(pattern)
            @used << var.name
            source = source.sub(pattern) { "#{$1}#{var.type} #{var.name} = #{var.value};" }
          end
          pointer = ShaderCompiler.compile(source, path, :pointer) if source.matches?(/\bpublic\s+float2\s+pointer_map\s*\(/)
          Shader.new(path.stem, ShaderCompiler.compile(source, path), pointer)
        end
        if unused = draft.vars.find { |var| !@used.includes?(var.name) }
          @line = unused.line
          fail "no shader of the group has a constant #{unused.type} #{unused.name}"
        end
        Group.new(shaders, draft.timing, draft.pos[0], draft.pos[1], draft.size[0], draft.size[1], draft.output)
      end

      private def var(rest : String) : Var
        match = rest.match(VAR) || fail("var needs a type, a name and a value")
        Var.new(match[1], match[2], match[3].rstrip(';').strip, @line)
      end

      private def texture(name : String) : Output
        case name
        when "a"       then Output::A
        when "b"       then Output::B
        when "persist" then Output::Persist
        else                fail "unknown texture #{name.inspect}"
        end
      end

      private def events(rest : String) : Array(String)
        names = rest.split('|').map(&.strip)
        names.each do |name|
          fail "unknown event #{name.inspect}" unless EVENTS.includes?(name) || name.matches?(USER)
        end
        names
      end

      private def millis(text : String) : Float64
        time = text.to_f?
        fail "#{text.inspect} is not a time in milliseconds" unless time && time.finite? && time >= 0.0
        time
      end

      private def pair(rest : String) : {Float64, Float64}
        x, y = rest.split.map(&.to_f?).first(2) + [nil, nil]
        fail "needs two numbers" unless x && y && rest.split.size == 2
        {x, y}
      end
    end
  end
end
