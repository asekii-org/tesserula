require "digest/sha256"
require "gfxutil/gl/slang_compiler"

module Tesserula::Render
  class ShaderPipeline
    # Turns the Slang source of a custom shader into GLSL while the program
    # runs, and keeps the result in the user's cache directory. The shaders of
    # the shard itself are compiled into the binary instead (`GL.slang`).
    #
    # :nodoc:
    module ShaderCompiler
      extend self

      # The function of the source to build a fragment shader around.
      enum Entry
        Fragment
        Pointer

        def source : String
          case self
          in .fragment? then FRAGMENT_ENTRY
          in .pointer?  then POINTER_ENTRY
          end
        end
      end

      TYPES_NAME     = "kitty_custom_shader_types"
      TYPES          = {{ read_file("#{__DIR__}/shaders/kitty_custom_shader_types.slang") }}
      PARAMS         = {{ read_file("#{__DIR__}/shaders/entry_params.slang") }}
      FRAGMENT_ENTRY = PARAMS + {{ read_file("#{__DIR__}/shaders/entry_fragment.slang") }}
      POINTER_ENTRY  = PARAMS + {{ read_file("#{__DIR__}/shaders/entry_pointer.slang") }}

      # Part of the cache's key: raise it when `portable` or the arguments of
      # the compiler change what a source turns into.
      REVISION = "1"

      IMPORT  = /^\s*(?:public\s+|__exported\s+)*(?:import|__include|implementing)\s+(?:"([^"]+)"|([\w.]+))\s*;/m
      INCLUDE = /^\s*#\s*include\s+"([^"]+)"/m

      # Slang writes Vulkan's names; OpenGL has its own.
      REWRITES = {
        "gl_VertexIndex - gl_BaseVertex"     => "gl_VertexID",
        "gl_InstanceIndex - gl_BaseInstance" => "gl_InstanceID",
      }
      VULKAN_ONLY = /\bgl_(?:VertexIndex|InstanceIndex|Base\w+)/

      # Returns the GLSL of *source*, the text of the file at *path* (which may
      # differ from the file, by the variables a pipeline sets). Raises
      # `ShaderPipeline::Error`.
      def compile(source : String, path : ::Path, entry : Entry = Entry::Fragment) : String
        text = source + entry.source
        compiler = self.compiler
        file = cache_dir / "#{key(compiler, text, path)}.glsl"
        return File.read(file) if File.file?(file)
        glsl = portable(run(compiler, text, path), path)
        store(file, glsl)
        glsl
      rescue error : File::Error | IO::Error
        raise Error.new("#{path}: #{error.message}")
      end

      private def compiler : String
        GfxUtil::GL::SlangCompiler.path
      rescue error : GfxUtil::GL::SlangCompiler::Error
        raise Error.new("custom shaders need the Slang compiler: #{error.message}")
      end

      private def cache_dir : ::Path
        base = ENV["XDG_CACHE_HOME"]?.presence || ::Path.home / ".cache"
        ::Path.new(base) / "tesserula" / "shaders"
      end

      private def run(compiler : String, text : String, path : ::Path) : String
        directory = ::Path.new(File.tempname("tesserula-shader"))
        Dir.mkdir(directory, 0o700)
        begin
          # The shader's own name, as messages show it.
          source = directory / path.basename
          File.write(directory / "#{TYPES_NAME}.slang", TYPES)
          File.write(source, text)
          output = IO::Memory.new
          errors = IO::Memory.new
          status = Process.run(compiler, {
            source.to_s, "-target", "glsl", "-profile", "glsl_430", "-line-directive-mode", "none",
            "-I", directory.to_s, "-I", path.dirname, "-entry", "tesserula_main",
          }, output: output, error: errors)
          unless status.success? && output.size > 0
            raise Error.new(errors.to_s.gsub(source.to_s, path.to_s).strip.presence || "#{path}: #{compiler} failed")
          end
          output.to_s
        ensure
          Dir.each_child(directory) { |name| File.delete?(directory / name) }
          Dir.delete(directory)
        end
      end

      private def portable(glsl : String, path : ::Path) : String
        REWRITES.each { |from, to| glsl = glsl.gsub(from, to) }
        glsl = glsl.sub(/^#version [^\n]*/) { "#version 430 core" }
        if name = glsl.match(VULKAN_ONLY)
          raise Error.new("#{path}: #{name[0]} is not available to a custom shader")
        end
        glsl
      end

      private def store(file : ::Path, glsl : String) : Nil
        Dir.mkdir_p(file.parent)
        partial = "#{file}.#{Process.pid}.#{Random.rand(UInt32)}"
        File.write(partial, glsl)
        File.rename(partial, file)
      rescue File::Error
        # Without a cache the shader is compiled again next time.
      end

      private def key(compiler : String, text : String, path : ::Path) : String
        info = File.info(compiler)
        digest = Digest::SHA256.new
        digest << compiler << "\0" << info.size.to_s << "\0" << info.modification_time.to_unix_ns.to_s << "\0"
        digest << REVISION << "\0" << TYPES << "\0" << text
        seen = Set(String).new
        add_imports(digest, text, ::Path.new(path.dirname), ::Path.new(path.dirname), seen)
        digest.hexfinal
      end

      # Adds what *text* imports, and what that imports, so that editing a
      # module compiles its users again.
      private def add_imports(digest : Digest, text : String, root : ::Path, directory : ::Path, seen : Set(String)) : Nil
        each_import(text) do |name|
          {directory, root}.each do |base|
            file = (base / name).normalize.to_s
            next unless File.file?(file) && seen.add?(file)
            content = File.read(file)
            digest << "\0" << file << "\0" << content
            add_imports(digest, content, root, ::Path.new(File.dirname(file)), seen)
          end
        end
      end

      private def each_import(text : String, & : String ->) : Nil
        text.scan(IMPORT) do |match|
          if quoted = match[1]?
            yield quoted
            yield "#{quoted}.slang"
          elsif name = match[2]?
            file = "#{name.gsub('.', '/')}.slang"
            yield file
            yield file.gsub('_', '-')
          end
        end
        text.scan(INCLUDE) { |match| yield match[1] }
      end
    end
  end
end
