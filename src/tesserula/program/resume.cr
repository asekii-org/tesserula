require "./pty"
require "./rules"

# How programs come back after the app restarts: what they reported to be
# started with (`Resume::Records`), and whether to trust it (`Resume::Rules`).
module Tesserula::Resume
  # Returns how a program wants to be started again.
  #
  # *argv* is the command it reported; its first element is a bare command name
  # or an absolute path. It is only trusted through `Rules`, which rebuild the
  # command to run. *cwd* is the directory it reported, *owner_dir* the one it
  # had then. *first* is true for the first process on the terminal; other
  # programs ran from that one (a shell). *launch* is the command line it was
  # started with and *parent* the name of the process that started it, nil when
  # unknown. *start* is its start time (clock ticks since boot): a later process
  # of the same pid has another. *path* is the `PATH` it was started with.
  # *tried* is true once it was started again from this record.
  record Record, pid : Int32, time : Int64, argv : Array(String), cwd : String? = nil, owner_dir : String? = nil,
    first : Bool = false, start : UInt64? = nil, launch : Array(String)? = nil, parent : String? = nil,
    tried : Bool = false, path : String? = nil do
    include JSON::Serializable

    # Returns the directory to start it in.
    def directory : String?
      cwd || owner_dir
    end

    # Returns false when the program reported a *cwd* that no longer exists;
    # such a record must not be used.
    def resumable? : Bool
      cwd.try { |dir| Dir.exists?(dir) } != false
    end
  end

  # Returns why a record changed (`Records#on_change`).
  enum Change
    # The program reported it.
    Reported
    # The program took it back.
    Cleared
    # Its program ended.
    Ended
  end

  # Keeps what the programs of one terminal reported, while they run.
  #
  # ```
  # records = Tesserula::Resume::Records.new(program.pty.pid)
  # records.report(pid, ["claude", "--resume", id])
  # records.latest.try { |record| records.verdict(record).argv }
  # ```
  class Records
    # The most arguments a report may have.
    MAX_ARGUMENTS = 256

    # Returns the terminal's first process: reports from processes outside its
    # tree are refused. Nil takes them from any process of this user.
    property leader : Int32?
    # Returns the rules that say which records are trusted.
    property rules : Rules
    # Returns how long a record outlives its program, so those of a terminal
    # that shuts down are still there to save.
    property grace : Time::Span = 2.seconds

    @records = {} of Int32 => Record
    # When each program was first seen gone.
    @gone = {} of Int32 => Time::Instant
    @change_handlers = [] of Proc(Record, Change, Nil)

    def initialize(@leader : Int32? = nil, @rules : Rules = Rules.builtin)
    end

    # Calls *block* with each record that changes and why.
    def on_change(&block : Record, Change ->) : Nil
      @change_handlers << ->(record : Record, change : Change) { block.call(record, change); nil }
    end

    # Keeps that process *pid* wants to be started again as *argv*, in *cwd*, in
    # place of what it reported before. Returns false, dropping that too, when
    # the report is refused: no usable command, or a process that does not run
    # in this terminal.
    #
    # Make sure the report comes from *pid* before calling this.
    def report(pid : Int32, argv : Array(String), cwd : String? = nil) : Bool
      record = accept(pid, argv, cwd)
      clear(pid) unless record
      return false unless record
      @gone.delete(pid)
      @records[pid] = record
      changed(record, Change::Reported)
      true
    end

    # Drops the record of process *pid*.
    def clear(pid : Int32) : Nil
      @gone.delete(pid)
      @records.delete(pid).try { |record| changed(record, Change::Cleared) }
    end

    # Puts back *records* as they were, such as those an earlier image of this
    # process handed on with its programs; each replaces the record of its
    # process.
    def restore(records : Enumerable(Record)) : Nil
      records.each do |record|
        @gone.delete(record.pid)
        @records[record.pid] = record
      end
    end

    # Returns the records of programs still running. Read them before the
    # terminal's programs are stopped.
    def to_a : Array(Record)
      prune
      @records.values
    end

    # Returns the record to start the terminal's program again from, nil for
    # none: of several, the newest of those whose program no other one started.
    def latest : Record?
      records = to_a
      pids = records.map(&.pid).to_set
      outer = records.reject { |record| Resume.ancestor?(record.pid, pids) }
      outer.max_by?(&.time) || records.max_by?(&.time)
    end

    # Returns whether *record* may start its program again, and the command to
    # run, rebuilt from `#rules`.
    #
    # The command's program is an absolute path: the one reported, else its name
    # looked up in the record's `PATH`. It is refused when no executable is
    # there, and when it lies in the directory the program ran in, where
    # anything could have put it.
    def verdict(record : Record) : Verdict
      refusal = record.tried ? Refusal::AlreadyTried : Resume.root? ? Refusal::Root : nil
      return Verdict.new(nil, reason: refusal) if refusal
      verdict = @rules.check(record)
      return verdict unless argv = verdict.argv
      return Verdict.new(nil, verdict.rule, Refusal::DirMissing) unless record.resumable?
      program = executable(argv.first, record)
      return Verdict.new(nil, verdict.rule, Refusal::ProgramNotFound) unless program
      if (dir = record.directory) && inside?(program, dir)
        return Verdict.new(nil, verdict.rule, Refusal::ProgramInDir)
      end
      Verdict.new([program] + argv[1..], verdict.rule)
    end

    # Returns whether the foreground command line *argv*, run in *dir*, matches
    # a `detect` rule, and the command to run.
    def detect(argv : Array(String), dir : String?) : Verdict
      Resume.root? ? Verdict.new(nil, reason: Refusal::Root) : @rules.detect(argv, dir)
    end

    private def changed(record : Record, change : Change) : Nil
      @change_handlers.each &.call(record, change)
    end

    private def accept(pid : Int32, argv : Array(String), cwd : String?) : Record?
      return if argv.size > MAX_ARGUMENTS || argv.any?(&.includes?('\0'))
      return if cwd && !cwd.starts_with?('/')
      program = argv.first? || return
      return if program.empty? || program.starts_with?('-') || (program.includes?('/') && !program.starts_with?('/'))
      start = owned(pid) || return
      parent = Resume.stat(pid).try { |stat| Resume.name(stat.parent) }
      Record.new(pid, Time.utc.to_unix, argv, cwd, PTY.process_cwd(pid), pid == @leader, start, PTY.process_argv(pid),
        parent, path: Resume.variable(pid, "PATH"))
    end

    # The start time of *pid* when it runs as this user, below `#leader` and on
    # its line.
    private def owned(pid : Int32) : UInt64?
      stat = Resume.stat(pid) || return
      return unless File.info("/proc/#{pid}").owner_id == LibC.getuid.to_s
      leader = @leader || return stat.start
      return unless Resume.stat(leader).try(&.line) == stat.line
      stat.start if pid == leader || Resume.ancestor?(pid, Set{leader})
    rescue File::Error
      nil
    end

    # Drops the records of programs gone for longer than `#grace`.
    private def prune : Nil
      now = Time.instant
      ended = @records.values.select do |record|
        if Resume.stat(record.pid).try(&.start) == record.start
          @gone.delete(record.pid)
          next false
        end
        now - (@gone[record.pid] ||= now) >= @grace
      end
      ended.each do |record|
        @gone.delete(record.pid)
        @records.delete(record.pid)
        changed(record, Change::Ended)
      end
    end

    private def executable(name : String, record : Record) : String?
      reported = record.argv.first
      if name.starts_with?('/')
        name if Resume.executable?(name)
      elsif reported.starts_with?('/') && {File.basename(reported), Path[reported].stem}.includes?(name)
        reported if Resume.executable?(reported)
      elsif !name.includes?('/')
        (record.path || ENV["PATH"]?).try &.split(':').each do |dir|
          file = File.join(dir, name)
          return file if dir.starts_with?('/') && Resume.executable?(file)
        end
        nil
      end
    end

    # Whether the file *program* lies directly in *dir*.
    private def inside?(program : String, dir : String) : Bool
      real = File.realpath(dir) rescue dir
      {program, (File.realpath(program) rescue program)}.any? { |path| File.dirname(path).in?(dir, real) }
    end
  end

  # :nodoc:
  # What the kernel tells of a process: its parent, its start time and its
  # controlling line.
  record Stat, parent : Int32, start : UInt64, line : Int32

  # :nodoc:
  def self.stat(pid : Int32) : Stat?
    text = File.read("/proc/#{pid}/stat")
    # The name before it may hold anything, parentheses and blanks too.
    fields = text[(text.rindex(')') || return) + 2..].split(' ')
    Stat.new(fields[1].to_i, fields[19].to_u64, fields[4].to_i)
  rescue File::Error | IO::Error | ArgumentError | IndexError
    nil
  end

  # :nodoc:
  # Whether a process in *pids* started *pid*, or what started that.
  def self.ancestor?(pid : Int32, pids : Set(Int32)) : Bool
    64.times do
      pid = stat(pid).try(&.parent) || return false
      return false if pid <= 1
      return true if pids.includes?(pid)
    end
    false
  end

  # :nodoc:
  # The name *pid* goes by: of its command line, since node calls every
  # program `MainThread`, else the kernel's.
  def self.name(pid : Int32) : String?
    PTY.process_argv(pid).try { |argv| Rules.process_name(argv) } || File.read("/proc/#{pid}/comm").chomp
  rescue File::Error | IO::Error
    nil
  end

  # :nodoc:
  # Variable *name* of the environment *pid* was started with.
  def self.variable(pid : Int32, name : String) : String?
    File.read("/proc/#{pid}/environ").split('\0').find(&.starts_with?("#{name}=")).try(&.[name.size + 1..])
  rescue File::Error | IO::Error
    nil
  end

  # :nodoc:
  def self.executable?(path : String) : Bool
    File.file?(path) && File::Info.executable?(path)
  end

  # :nodoc:
  def self.root? : Bool
    LibC.getuid == 0
  end
end
