# A terminal window running a program, the user's shell by default.
#
#   crystal run examples/shell.cr
#   crystal run examples/shell.cr -- htop
#   SHADERS=./rain.pipeline crystal run examples/shell.cr
#
# The wheel scrolls the history, the mouse selects, ctrl+shift+c copies,
# ctrl+shift+v pastes, ctrl+shift+f searches. The window closes when the
# program ends.
require "../src/tesserula/window"
require "../src/tesserula/vt/runner"

surface = Tesserula::Grid::Surface.new(100, 30)
view = Tesserula::Terminal::View.new(surface.root)
window = Tesserula::Window.new(surface, title: "shell", cells: {100, 30})
window.serve(view)
if shaders = ENV["SHADERS"]?
  window.shaders = shaders.split.map { |name| Tesserula::Render::ShaderPipeline.load(name) }
end

runner = Tesserula::VT::Runner.new(view)
runner.program.on_exit { window.close }
runner.start(ARGV.empty? ? nil : ARGV)

surface.root.focus
window.run
