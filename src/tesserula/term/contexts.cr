module Tesserula
  class Terminal
    # Returns what a part of the output comes from: another machine, user or
    # program, as systemd marks it for terminals (OSC 3008). *name* is that of
    # a container or virtual machine; what is not known is nil.
    record Context, kind : Kind, name : String? = nil, user : String? = nil, hostname : String? = nil,
      directory : String? = nil, command_line : String? = nil do
      enum Kind
        Boot
        Container
        VirtualMachine
        # More privileges, as with sudo or run0.
        Elevate
        # Other privileges, not more.
        ChangePrivileges
        Subcontext
        # Another machine, as with ssh.
        Remote
        Shell
        Command
        App
        Service
        Session
      end
    end

    @contexts = [] of Context

    # Returns the contexts the output is in, the innermost last.
    def contexts : Array(Context)
      @contexts.dup
    end

    # Marks the cursor's row as the start of a context inside the ones there are
    # (OSC 3008 start), for `#scroll_to_context`. Emits `Event::ContextStarted`.
    #
    # ```
    # term.start_context(:remote, user: "root", hostname: "example.org")
    # term.write("...")
    # term.end_context(0)
    # ```
    def start_context(kind : Context::Kind, *, name : String? = nil, user : String? = nil, hostname : String? = nil,
                      directory : String? = nil, command_line : String? = nil) : Context
      start_context(Context.new(kind, name, user, hostname, directory, command_line))
    end

    # :ditto:
    def start_context(context : Context) : Context
      @contexts << context
      @screen.mark(RowFlags::ContextStart)
      touch
      emit Event::ContextStarted.new(context)
      context
    end

    # Ends the innermost context, with the *exit_code* of what ran in it when
    # known (OSC 3008 end); nothing when there is none. Emits
    # `Event::ContextEnded`.
    def end_context(exit_code : Int32? = nil) : Nil
      return unless context = @contexts.pop?
      emit Event::ContextEnded.new(context, exit_code)
    end

    # Runs the block in *context* and ends it, with any started inside and left
    # open.
    def in_context(context : Context, & : self ->) : Nil
      depth = @contexts.size
      start_context(context)
      begin
        yield self
      ensure
        while @contexts.size > depth
          end_context
        end
      end
    end

    # Scrolls the view to the *delta*th context start below its top, above it
    # when negative; returns whether there is one.
    def scroll_to_context(delta : Int32) : Bool
      scroll_to_row(delta, &.context_start?)
    end
  end
end
