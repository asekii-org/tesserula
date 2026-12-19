module Tesserula::Grid
  # :nodoc:
  # The host's side of the clipboard (`Embed#on_clipboard`).
  record ClipboardHost, write : Proc(Hash(String, Bytes), Bool, Nil), read : Proc(String, Bool, Proc(Bytes?, Nil), Nil),
    types : Proc(Bool, Proc(Array(String), Nil), Nil)

  # Returns what a drag and drop does with the data: copy it, move it or
  # ask the user.
  @[Flags]
  enum DragAction
    Copy = 1
    Move = 2
    Ask  = 4
  end

  # Returns how a drag out of the surface (`Surface#offer_drag`) goes.
  enum DragStatus
    # The target under the pointer would take `DragUpdate#mime` (nil: none).
    Target
    # The target chose `DragUpdate#action`.
    Action
    # The user dropped; requests and `Finished` follow.
    Dropped
    # The target wants the data as `DragUpdate#mime`: answer `DragUpdate#request`.
    Request
    # The target took the data; the drag is over.
    Finished
    # The drag ended without a drop.
    Cancelled
  end

  # Returns news of a drag out of the surface (`Surface#offer_drag`).
  record DragUpdate, status : DragStatus, mime : String? = nil, action : DragAction = DragAction::None,
    request : DragRequest? = nil

  # Returns a drop target's request for the dragged data as `#mime`;
  # answer it once, with `#reply` or `#fail`, now or later.
  class DragRequest
    getter mime : String
    @answered = false

    # :nodoc:
    # *answer* gets the data, nil on failure, once.
    def initialize(@mime : String, &@answer : Bytes? ->)
    end

    # Sends *data* to the drop target.
    def reply(data : Bytes) : Nil
      answer(data)
    end

    # Tells the drop target the data is not available.
    def fail : Nil
      answer(nil)
    end

    private def answer(data : Bytes?) : Nil
      return if @answered
      @answered = true
      @answer.call(data)
    end
  end

  # Returns data another program drags over or drops on the surface,
  # offered as the MIME types `#mimes`.
  #
  # While it is dragged over (`Event::DragOver`), `#accept` tells the
  # source what a drop would take; a region that handles the event calls
  # `Event#stop`, or the surface accepts files and text for it. On the
  # drop (`Event::DropOffered`), `#keep` holds the data for `#read`, ended
  # by `#finish`; a drop nobody keeps arrives as files or text in
  # `Event::Dropped`.
  class DropOffer
    getter mimes : Array(String)
    # Returns the actions the source allows.
    getter actions : DragAction
    getter? dropped = false
    getter? kept = false
    getter? finished = false
    # Returns whether the drag left the surface without a drop.
    getter? left = false
    @accepted : {String?, DragAction, DragAction}? = nil

    # :nodoc:
    def initialize(@surface : Surface, @mimes : Array(String), @actions : DragAction)
    end

    # Tells the source that a drop here would take *mime* (nil: nothing)
    # with one of *actions*, *preferred* first. Ignored after the drop.
    def accept(mime : String?, actions : DragAction = DragAction::Copy | DragAction::Move,
               preferred : DragAction = DragAction::Copy) : Nil
      return if @dropped || @left
      value = {mime, actions, preferred}
      return if value == @accepted
      @accepted = value
      @surface.drop_accept(mime, actions, preferred)
    end

    # Holds the dropped data for `#read` until `#finish`; call it from a
    # handler of `Event::DropOffered`.
    def keep : Nil
      @kept = true if @dropped && !@finished
    end

    # Reads the dropped data as *mime*, calling *block* with it (nil on
    # failure) once it arrives, from a later `Embed` call. Returns false
    # when the drop is not kept or finished.
    def read(mime : String, &block : Bytes? ->) : Bool
      return false unless @kept && !@finished
      @surface.drop_read(mime, block)
    end

    # Ends a kept drop, telling the source the *action* taken
    # (`DragAction::None`: cancelled).
    def finish(action : DragAction = DragAction::Copy) : Nil
      return if @finished || !@kept
      @finished = true
      @surface.drop_finish(action)
    end

    # The type the surface accepts for regions that leave the choice:
    # files, else text.
    protected def default_mime : String?
      @mimes.find { |m| m == "text/uri-list" } || TEXT_MIMES.find { |m| @mimes.includes?(m) }
    end

    protected def drop : Nil
      @dropped = true
    end

    protected def leave : Nil
      @left = true
    end

    private TEXT_MIMES = {"text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING"}
  end
end
