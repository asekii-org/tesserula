require "log"

module Tesserula::Grid
  # :nodoc:
  Log = ::Log.for("tesserula.grid")

  # Returns a value an action takes as an argument or returns as its result.
  alias Arg = Nil | Bool | Int64 | Float64 | String | Array(Arg) | Hash(String, Arg)

  # Returns the arguments of an action, by name.
  alias Args = Hash(String, Arg)

  # Returns *value* as an `Arg`: integers become `Int64`, floats `Float64`,
  # symbols strings, arrays and hashes are converted item by item, and
  # anything else becomes nil.
  def self.arg(value : Nil | Bool | String) : Arg
    value
  end

  # :ditto:
  def self.arg(value : Int) : Arg
    value.to_i64
  end

  # :ditto:
  def self.arg(value : Float) : Arg
    value.to_f64
  end

  # :ditto:
  def self.arg(value : Symbol) : Arg
    value.to_s
  end

  # :ditto:
  def self.arg(value : Array) : Arg
    Array(Arg).new(value.size) { |i| arg(value[i]) }
  end

  # :ditto:
  def self.arg(value : Hash) : Arg
    h = Args.new
    value.each { |k, v| h[k.to_s] = arg(v) }
    h
  end

  # :ditto:
  def self.arg(value) : Arg
    nil
  end

  # Returns *args* as `Args`.
  def self.args(args : NamedTuple | Hash) : Args
    h = Args.new
    args.each { |k, v| h[k.to_s] = arg(v) }
    h
  end

  # Raised when an action is unknown, gets wrong arguments or nests too deep.
  class ActionError < ArgumentError
  end

  # Returns a named command keys are bound to, made by `Surface#action` or
  # `Region#action`.
  class Action
    # Returns the most actions that may run inside one another.
    MAX_DEPTH = 16

    # Returns what made an action run.
    enum Origin
      # A key binding.
      Key
      # A pick in a command palette.
      Palette
      # A host program's call of `Surface#perform`.
      Api
      # A script's call.
      Script
    end

    # Returns the type an argument must have.
    enum ArgType
      String
      Number
      Integer
      Boolean
      Object
      Array
      Any

      # Returns true when *value* has this type.
      def accepts?(value : Arg) : Bool
        case self
        in .string?  then value.is_a?(::String)
        in .number?  then value.is_a?(Int64) || value.is_a?(Float64)
        in .integer? then value.is_a?(Int64) || (value.is_a?(Float64) && value == value.round)
        in .boolean? then value.is_a?(Bool)
        in .object?  then value.is_a?(Hash)
        in .array?   then value.is_a?(::Array)
        in .any?     then true
        end
      end
    end

    # Returns an argument an action declares: its name, type and whether
    # it may be left out.
    record Param, name : String, type : ArgType, optional : Bool do
      # Returns the declaration as written: `ratio?` for an optional one.
      def to_s(io : IO) : Nil
        io << name
        io << '?' if optional
      end
    end

    # Returns what an action is performed with: the surface, the region it
    # was looked up from (nil: none), the action, its arguments, the key
    # that triggered it and what made it run.
    record Context, surface : Surface, region : Region?, action : Action, args : Args,
      key : KeyEvent?, origin : Origin do
      # Returns the argument *name*, or nil.
      def [](name : String) : Arg
        args[name]?
      end
    end

    getter name : String
    # Returns the name shown in palettes and help screens.
    getter title : String
    # Returns the description shown in palettes and help screens.
    getter description : String
    # Returns the group palettes list the action under.
    getter category : String
    # Returns more words a palette finds the action by.
    getter keywords : Array(String)
    # Returns the declared arguments; nil when any are taken.
    getter params : Array(Param)?
    # Returns true when a held key runs the action again on each repeat.
    getter? repeats : Bool

    # :nodoc:
    def initialize(@name : String, @description : String, @title : String, @category : String,
                   @keywords : Array(String), @params : Array(Param)?, @repeats : Bool,
                   @block : Proc(Context, Arg))
    end

    # Returns the parameters declared by *args*, a hash of names to types
    # (`string`, `number`, `integer`, `boolean`, `object`, `array`, `any`),
    # with a trailing `?` marking optional ones.
    #
    # Raises `ActionError` for an unknown type.
    def self.params(args : Hash(String, String)) : Array(Param)
      args.map do |name, type|
        optional = type.ends_with?('?')
        t = optional ? type[0...-1] : type
        kind = ArgType.parse?(t) || raise ActionError.new("argument #{name.inspect} has unknown type #{type.inspect}")
        Param.new(name, kind, optional)
      end
    end

    # Returns *args* when the action takes them.
    #
    # Raises `ActionError` for an undeclared, missing or mistyped argument.
    def check(args : Args) : Args
      return args unless params = @params
      args.each do |key, value|
        next if (p = params.find(&.name.== key)) && (value.nil? || p.type.accepts?(value))
        raise ActionError.new("argument #{key.inspect} of #{@name} must be #{p.type.to_s.downcase}") if p
        takes = params.empty? ? "no arguments" : params.join(", ")
        raise ActionError.new("no argument named #{key.inspect}; the action takes #{takes}")
      end
      params.each do |p|
        next if p.optional || !args[p.name]?.nil?
        raise ActionError.new("#{@name} needs the argument #{p.name.inspect}")
      end
      args
    end

    # :nodoc:
    def call(context : Context) : Arg
      @block.call(context)
    end
  end

  # Returns a key binding: the *keys* as written (`ctrl+s`, `g g`), the
  # action they perform and its arguments, or the function they call
  # instead, which returns true when it handled the key.
  record Binding, keys : String, action : String?, args : Args = Args.new,
    function : Proc(KeyEvent, Bool)? = nil do
    # Returns true for a binding that blocks its keys (`Mode#block`): it
    # has neither action nor function.
    def blocks? : Bool
      action.nil? && function.nil?
    end

    # :nodoc:
    # Whether *other* is this binding, its keys written either way.
    def same_as?(other : Binding) : Bool
      action == other.action && args == other.args && function == other.function &&
        keys == Gestures.canonical(other.keys)
    end
  end

  # Returns a key that continues the key sequence under way
  # (`Surface#key_hints?`): *keys* as a binding names it, and the *title*
  # of what it does; nil when more keys follow it.
  record KeyHint, keys : String, title : String?

  # Returns a named set of key bindings that is active while it is on the
  # surface's mode stack (`Surface#push_mode`).
  #
  # An exclusive mode lets only its own bindings act: other keys do nothing.
  class Mode
    getter name : String
    # Returns true when only the mode's bindings act while it is active.
    getter? exclusive : Bool = false

    # :nodoc:
    getter keymap = Keymap.new

    # :nodoc:
    def initialize(@name : String)
    end

    # Sets whether only the mode's bindings act while it is active.
    def exclusive=(exclusive : Bool) : Bool
      @keymap.touch unless exclusive == @exclusive
      @exclusive = exclusive
    end

    # Binds *keys* to *action* while the mode is active; *args* are passed
    # to the action.
    def bind(keys : String, action : String, **args) : self
      bind(keys, action, Grid.args(args))
    end

    # :ditto:
    def bind(keys : String, action : String, args : Args) : self
      @keymap.bind(Binding.new(keys, action, args))
      self
    end

    # Binds *keys* to *block* while the mode is active, before the bindings
    # of the keys made earlier; a block returning false passes the key on.
    def bind(keys : String, &block : KeyEvent -> Bool) : self
      @keymap.bind(Binding.new(keys, nil, function: block))
      self
    end

    # Removes the bindings of *keys*; returns how many there were.
    def unbind(keys : String) : Int32
      @keymap.unbind(keys)
    end

    # Makes *keys* do nothing while the mode is active: they reach the
    # program instead of the bindings of the surface and of other modes.
    # Binding *keys* in the mode again ends that.
    def block(keys : String) : self
      @keymap.block(keys)
      self
    end

    # Removes the bindings of *keys* to *action*; returns how many.
    def unbind(keys : String, action : String) : Int32
      @keymap.unbind(keys, &.action.== action)
    end

    # Removes the bindings equal to *binding*; returns how many.
    def unbind(binding : Binding) : Int32
      @keymap.unbind(binding.keys, &.same_as?(binding))
    end

    # Returns the bindings of the mode, in the order they were made.
    def bindings : Array(Binding)
      @keymap.bindings
    end
  end

  # :nodoc:
  # Key sequences and combos bound to actions.
  class Keymap
    @sequences = Gestures::KeySequences(String).new
    @list = [] of Binding

    # Returns a number that grows with each change to the bindings.
    getter version = 0_u64

    # Binds an action, replacing the bindings of the same keys, or stacks
    # a function on them. A binding whose keys begin those of another, or
    # the other way round, would hide one of them: the new one wins.
    # Returns the bindings it displaced that way.
    def bind(binding : Binding) : Array(Binding)
      keys = Gestures.canonical(binding.keys)
      binding = binding.copy_with(keys: keys)
      steps = keys.split(' ')
      displaced = @list.select { |b| Keymap.overlap?(b.keys.split(' '), steps) }
      @list.reject! { |b| b.keys == keys } if binding.action || binding.function.nil?
      @list.reject! { |b| displaced.includes?(b) }
      @list << binding
      if displaced.empty?
        @sequences.bind(keys, keys)
      else
        rebuild
      end
      touch
      displaced
    end

    # Makes *keys* do nothing here and reach the program: a binding with
    # neither action nor function stops the search through the keymaps.
    def block(keys : String) : Array(Binding)
      bind(Binding.new(keys, nil))
    end

    # Whether one list of steps begins the other, longer one.
    protected def self.overlap?(a : Array(String), b : Array(String)) : Bool
      a.size != b.size && a[0, b.size] == b[0, a.size]
    end

    # Counts a change that `#version` reflects.
    def touch : Nil
      @version &+= 1
    end

    # Removes the bindings of *keys* that match *block*; returns how many.
    def unbind(keys : String, & : Binding -> Bool) : Int32
      keys = Gestures.canonical(keys)
      n = @list.size
      @list.reject! { |b| b.keys == keys && yield b }
      removed = n - @list.size
      if removed > 0
        rebuild
        touch
      end
      removed
    end

    def unbind(keys : String) : Int32
      unbind(keys) { true }
    end

    def bindings : Array(Binding)
      @list.dup
    end

    # Returns the bindings of *keys*, newest first.
    def bindings_of(keys : String) : Array(Binding)
      keys = Gestures.canonical(keys)
      @list.select(&.keys.== keys).reverse!
    end

    def binds?(keys : String) : Bool
      keys = Gestures.canonical(keys)
      @list.any?(&.keys.== keys)
    end

    # Repeats act as presses unless a sequence is under way, so held keys
    # can repeat their action; returns the keys that matched. A sequence
    # waits *timeout* milliseconds for its next key, nil for the default.
    def feed(ev : KeyEvent, now : Float64, timeout : Float64? = nil) : String?
      ev = ev.copy_with(action: KeyAction::Press) if ev.action.repeat? && !pending?
      timeout ? @sequences.feed(ev, now, timeout) : @sequences.feed(ev, now)
    end

    def pending? : Bool
      @sequences.pending?
    end

    # Returns the combos pressed of the sequence under way.
    def path : Array(Gestures::Combo)
      @sequences.path
    end

    # Returns the combos that continue the sequence under way, each with
    # the keys of the binding it completes or nil when more keys follow.
    def next_steps : Array({Gestures::Combo, String?})
      @sequences.next_steps
    end

    def reset : Nil
      @sequences.reset
    end

    private def rebuild : Nil
      @sequences = Gestures::KeySequences(String).new
      @list.each { |b| @sequences.bind(b.keys, b.keys) }
    end
  end

  # :nodoc:
  # Named actions held by a surface or a region.
  module ActionScope
    @action_table : Hash(String, Action)? = nil
    @action_version = 0_u64

    # :nodoc:
    #
    # Returns a number that grows each time an action is added or removed
    # here.
    def action_version : UInt64
      @action_version
    end

    # Adds the action *name* that keys can be bound to, described by
    # *description*, replacing one of that name with a warning.
    #
    # *title* is shown in palettes (default: *name*), *category* groups it
    # there and *keywords* help find it. *args* declares the arguments it
    # takes as names to types (`{"file" => "string", "ratio" => "number?"}`);
    # without it any are taken. With *repeats*, a held key runs it again on
    # each repeat. The block's result is the action's result, see
    # `Surface#perform`; a key's action returning `false` declines the key.
    def action(name : String, description : String = "", *, title : String? = nil,
               category : String = "Actions", keywords : Array(String) = [] of String,
               args : Hash(String, String)? = nil, repeats : Bool = false,
               &block : Action::Context -> T) : Action forall T
      add_action(Action.new(name, description, title || name, category, keywords,
        args.try { |a| Action.params(a) }, repeats, ->(c : Action::Context) { Grid.arg(block.call(c)).as(Arg) }))
    end

    # Adds *action*, replacing one of its name with a warning.
    def add_action(action : Action) : Action
      table = @action_table ||= {} of String => Action
      Grid::Log.warn { "action #{action.name.inspect} redefined" } if table.has_key?(action.name)
      @action_version &+= 1
      table[action.name] = action
    end

    # Removes the action *name* and returns it, or nil.
    def remove_action(name : String) : Action?
      @action_table.try(&.delete(name)).tap { |gone| @action_version &+= 1 if gone }
    end

    # Returns the actions added here, in the order they were added.
    def own_actions : Array(Action)
      @action_table.try(&.values) || [] of Action
    end

    # Returns the action *name* added here, or nil.
    def own_action?(name : String) : Action?
      @action_table.try &.[name]?
    end
  end
end
