require "c/sys/epoll"
require "c/sys/eventfd"
require "../../src/tesserula"

# The file descriptors the embed watches, and its wakes, as one descriptor that
# Crystal's event loop can wait for.
class Poller
  EVENTS = {
    Tesserula::Grid::Ready::Read   => LibC::EPOLLIN,
    Tesserula::Grid::Ready::Write  => LibC::EPOLLOUT,
    Tesserula::Grid::Ready::Hangup => LibC::EPOLLHUP | LibC::EPOLLERR,
  }

  def initialize
    @epoll = LibC.epoll_create1(LibC::EPOLL_CLOEXEC)
    raise IO::Error.from_errno("epoll_create1") if @epoll < 0
    @waker = LibC.eventfd(0, LibC::EFD_CLOEXEC)
    raise IO::Error.from_errno("eventfd") if @waker < 0
    @io = IO::FileDescriptor.new(@epoll)
    watch(@waker, Tesserula::Grid::Ready::Read)
  end

  # Waits for *ready* on *fd* from now on; nil stops.
  def watch(fd : Int32, ready : Tesserula::Grid::Ready?) : Nil
    unless ready
      LibC.epoll_ctl(@epoll, LibC::EPOLL_CTL_DEL, fd, nil)
      return
    end
    event = LibC::EpollEvent.new
    event.events = EVENTS.sum(0_u32) { |flag, bits| ready.includes?(flag) ? bits : 0_u32 }
    event.data.fd = fd
    return if LibC.epoll_ctl(@epoll, LibC::EPOLL_CTL_MOD, fd, pointerof(event)) == 0
    return if LibC.epoll_ctl(@epoll, LibC::EPOLL_CTL_ADD, fd, pointerof(event)) == 0
    raise IO::Error.from_errno("epoll_ctl")
  end

  # Ends the current or the next `#wait`; any thread may call it.
  def wake : Nil
    one = 1_u64
    LibC.write(@waker, pointerof(one).as(Void*), sizeof(UInt64))
  end

  # Lets other fibers run until something is ready or *timeout* milliseconds
  # passed (nil: no limit).
  def wait(timeout : Int32?) : Nil
    return Fiber.yield if timeout == 0
    @io.read_timeout = timeout.try &.milliseconds
    Crystal::EventLoop.current.wait_readable(@io)
  rescue IO::TimeoutError
  end

  # Yields each watched descriptor that is ready, until none is.
  def each_ready(& : Int32, Tesserula::Grid::Ready ->) : Nil
    events = uninitialized LibC::EpollEvent[16]
    while (count = LibC.epoll_wait(@epoll, events.to_unsafe, events.size, 0)) > 0
      events.to_slice[0, count].each do |event|
        fd = event.data.fd
        next clear if fd == @waker
        ready = Tesserula::Grid::Ready::None
        EVENTS.each { |flag, bits| ready |= flag if event.events & bits != 0 }
        yield fd, ready
      end
    end
  end

  private def clear : Nil
    count = 0_u64
    LibC.read(@waker, pointerof(count).as(Void*), sizeof(UInt64))
  end
end
