require "../gfx"
require "./shared"

# :nodoc:
# A host's GL context (a desktop_kit canvas's, an embedding program's) and
# the objects its renderers share, for every pane that draws with it. Each
# pane takes it with `#acquire` and gives it back with `#release`; the
# last one frees the shared objects. The host's proc makes the context
# current, and the context itself stays the host's.
class Tesserula::Render::Context
  @shared : Shared? = nil
  @users = 0
  getter? closed = false

  # A host's context, made current by *bind*.
  def initialize(@bind : -> Nil)
  end

  def make_current : Nil
    @bind.call
  end

  # Submits the GL commands so far.
  def flush : Nil
    GL.flush
  end

  # Counts one more pane drawing with the context.
  def acquire : self
    @users += 1
    self
  end

  # The programs and glyph caches of the context's renderers; made on
  # first use, so the context must be current.
  def shared : Shared
    @shared ||= Shared.new
  end

  # A pane stops drawing with the context, while the context is current;
  # with the last pane the shared objects go.
  def release : Nil
    @users -= 1
    return if @users > 0
    @shared.try(&.close)
    @shared = nil
    @closed = true
  end
end
