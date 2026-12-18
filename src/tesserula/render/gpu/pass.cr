require "../gfx"
require "./shaders"

# A shader program and the uniform buffer of its parameters *T*, a
# `Shaders` block at `Shaders::PARAMS_BINDING`.
class Tesserula::Render::Pass(T)
  getter program : GL::Program

  # Raises `GL::Error` with the GL log when the program does not build.
  def initialize(vertex : String, fragment : String)
    @program = GL::Program.new(vertex: vertex, fragment: fragment)
    @params = GL::UniformBuffer(T).new(Shaders::PARAMS_BINDING)
  end

  # Makes the program current with *params*.
  def use(params : T) : Nil
    @program.use
    @params.update(params)
  end

  # Sets the parameters of the current program to *params*.
  def update(params : T) : Nil
    @params.update(params)
  end

  def delete : Nil
    @program.delete
    @params.delete
  end
end
