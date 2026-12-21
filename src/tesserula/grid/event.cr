module Tesserula::Grid
  # Returns the kind of device scrolling comes from.
  enum ScrollSource
    Unknown
    Wheel
    # A finger on a touchpad.
    Finger
    # A device that scrolls without steps, such as a trackpoint or a knob.
    Continuous
    # Sideways clicks of a wheel.
    WheelTilt
  end

  # Returns where scrolling is in a gesture; `None` for devices without
  # gestures, such as wheels.
  enum ScrollPhase
    None
    Began
    Continued
    Ended
    Cancelled
    # Fingers rest on the touchpad: a gesture may begin.
    MayBegin
  end

  # Returns what the windowing system says of scrolling beyond its deltas:
  # the device (*source*), where it is in a gesture (*phase*), whether it is
  # *momentum* after the fingers left and whether the deltas are *inverted*
  # against the device's movement (natural scrolling).
  struct ScrollDetail
    getter source : ScrollSource
    getter phase : ScrollPhase
    getter? momentum : Bool
    getter? inverted : Bool

    def initialize(@source : ScrollSource = ScrollSource::Unknown, @phase : ScrollPhase = ScrollPhase::None,
                   @momentum : Bool = false, @inverted : Bool = false)
    end
  end

  # Returns something that happened to a region: input, focus or a resize.
  #
  # An event goes to its `#target` first, then to the target's ancestors
  # up to the surface's root, unless a handler calls `#stop`. `Enter`,
  # `Leave`, `Focus`, `Blur`, `Activate`, `Deactivate` and `Resize` go to
  # their target only.
  #
  # ```
  # list.on(Event::Click) do |ev|
  #   open(ev.tag) if ev.count == 2
  #   ev.stop
  # end
  # ```
  abstract class Event
    # Returns the region the event goes to first.
    getter target : Region

    # Returns the region whose handlers run now.
    getter current : Region

    getter? stopped = false

    # :nodoc:
    def initialize(@target : Region)
      @current = @target
    end

    # Keeps the event from the ancestors of `#current`.
    def stop : Nil
      @stopped = true
    end

    # Returns whether a handler kept the event to itself.
    getter? claimed = false

    # Keeps the event from the handlers after the one that calls it and from
    # the ancestors of `#current`. Unlike `#stop`, it lets a key go on to type
    # its text.
    def claim : Nil
      @claimed = true
    end

    protected def current=(@current : Region)
    end

    protected def bubbles? : Bool
      true
    end

    # Returns a key press, repeat or release, before key bindings see it.
    class Key < Event
      getter key : KeyEvent

      # :nodoc:
      def initialize(target : Region, @key : KeyEvent)
        super(target)
      end

      def mods : Mods
        @key.mods
      end
    end

    # A key no binding took, releases included: what a region that passes
    # keys on (a terminal) handles. `Text` follows for typed text unless it
    # is stopped.
    class Input < Event
      getter key : KeyEvent

      # :nodoc:
      def initialize(target : Region, @key : KeyEvent)
        super(target)
      end

      def mods : Mods
        @key.mods
      end
    end

    # Returns text typed or committed by an input method.
    class Text < Event
      getter text : String

      # :nodoc:
      def initialize(target : Region, @text : String)
        super(target)
      end
    end

    # Returns the text an input method is composing (empty: done) and the
    # cursor's byte offset in it.
    class Preedit < Event
      getter text : String
      getter cursor : Int32

      # :nodoc:
      def initialize(target : Region, @text : String, @cursor : Int32)
        super(target)
      end
    end

    # Returns text pasted from the clipboard, after `Surface#paste`.
    class Paste < Event
      getter text : String

      # :nodoc:
      def initialize(target : Region, @text : String)
        super(target)
      end
    end

    # Returns a pointer event over a cell.
    #
    # `#x` and `#y` are the cell in `#current`'s content; `#col` and `#row`
    # the cell of the surface.
    abstract class Pointer < Event
      getter col : Int32
      getter row : Int32
      # Returns where in the cell the pointer is, from 0.0 to 1.0 across.
      getter px : Float64
      # Returns where in the cell the pointer is, from 0.0 to 1.0 down.
      getter py : Float64
      getter mods : Mods
      # Returns the tag of the cell under the pointer (0: none).
      getter tag : UInt32

      # :nodoc:
      def initialize(target : Region, @col : Int32, @row : Int32, @px : Float64, @py : Float64, @mods : Mods,
                     @tag : UInt32)
        super(target)
      end

      def x : Int32
        @col - current.screen_x + current.scroll_x
      end

      def y : Int32
        (@row + @py - current.screen_y + current.shown_lift).floor.to_i + current.scroll_y
      end
    end

    # Returns a button press: *button* 1 left, 2 middle, 3 right.
    class Press < Pointer
      getter button : Int32

      # :nodoc:
      def initialize(target, col, row, px, py, mods, tag, @button : Int32)
        super(target, col, row, px, py, mods, tag)
      end
    end

    # Returns a button release, sent to the region that got the press.
    class Release < Pointer
      getter button : Int32

      # :nodoc:
      def initialize(target, col, row, px, py, mods, tag, @button : Int32)
        super(target, col, row, px, py, mods, tag)
      end
    end

    # Returns a press and release on one region, the *count*th in a row
    # (2: a double click).
    class Click < Pointer
      getter button : Int32
      getter count : Int32

      # :nodoc:
      def initialize(target, col, row, px, py, mods, tag, @button : Int32, @count : Int32)
        super(target, col, row, px, py, mods, tag)
      end
    end

    # Returns pointer motion; *button* is the button held (0: none), and
    # while one is held the motion goes to the region that got the press.
    # `#outside?` is true when a held button drags the pointer out of the
    # surface; the cell is then the nearest one on the edge.
    class Motion < Pointer
      getter button : Int32
      getter? outside : Bool

      # :nodoc:
      def initialize(target, col, row, px, py, mods, tag, @button : Int32, @outside : Bool = false)
        super(target, col, row, px, py, mods, tag)
      end
    end

    # Returns the pointer entering a region.
    class Enter < Pointer
      protected def bubbles? : Bool
        false
      end
    end

    # Returns the pointer leaving a region.
    class Leave < Pointer
      protected def bubbles? : Bool
        false
      end
    end

    # Returns wheel or touchpad scrolling, in rows (*dy*, down positive)
    # and columns (*dx*, right positive).
    class Scroll < Pointer
      getter dx : Float64
      getter dy : Float64
      # Returns whether the deltas come in pixels' worth, as from a
      # touchpad, rather than in wheel clicks.
      getter? precise : Bool
      # Returns whether the fingers left the touchpad: the gesture's last
      # event, which moves nothing.
      getter? ended : Bool
      # Returns the device and the gesture, as far as the windowing system
      # says; events that only change the phase move nothing.
      getter detail : ScrollDetail

      # :nodoc:
      def initialize(target, col, row, px, py, mods, tag, @dx : Float64, @dy : Float64, @precise : Bool = false,
                     @ended : Bool = false, @detail : ScrollDetail = ScrollDetail.new)
        super(target, col, row, px, py, mods, tag)
      end
    end

    # Returns files or text dropped from another program at a cell: the
    # files' *paths* (none for text) and the *text* (nil for files).
    class Dropped < Pointer
      getter paths : Array(String)
      getter text : String?

      # :nodoc:
      def initialize(target, col, row, px, py, mods, tag, @paths : Array(String), @text : String?)
        super(target, col, row, px, py, mods, tag)
      end
    end

    # Returns data another program drags over the region, or away from it
    # when `#offer` has `DropOffer#left?` set. Call `DropOffer#accept` and
    # `#stop` to choose what a drop would take; otherwise the surface
    # accepts files and text.
    class DragOver < Pointer
      getter offer : DropOffer

      # :nodoc:
      def initialize(target, col, row, px, py, mods, tag, @offer : DropOffer)
        super(target, col, row, px, py, mods, tag)
      end
    end

    # Returns data another program dropped on the region, before it is
    # read. Call `DropOffer#keep` to read it with `DropOffer#read`;
    # otherwise it arrives as files or text in a `Dropped` event.
    class DropOffered < Pointer
      getter offer : DropOffer

      # :nodoc:
      def initialize(target, col, row, px, py, mods, tag, @offer : DropOffer)
        super(target, col, row, px, py, mods, tag)
      end
    end

    # Returns a region getting the keyboard focus.
    class Focus < Event
      protected def bubbles? : Bool
        false
      end
    end

    # Returns a region losing the keyboard focus.
    class Blur < Event
      protected def bubbles? : Bool
        false
      end
    end

    # Returns the focused region when its window gains the focus.
    class Activate < Event
      protected def bubbles? : Bool
        false
      end
    end

    # Returns the focused region when its window loses the focus.
    class Deactivate < Event
      protected def bubbles? : Bool
        false
      end
    end

    # Returns a region's new size in cells.
    class Resize < Event
      getter width : Int32
      getter height : Int32

      # :nodoc:
      def initialize(target : Region, @width : Int32, @height : Int32)
        super(target)
      end

      protected def bubbles? : Bool
        false
      end
    end
  end
end
