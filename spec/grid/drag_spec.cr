require "spec"
require "../../src/tesserula/grid"

private alias Grid = Tesserula::Grid

private class DropHost
  getter accepted = [] of {String?, Grid::DragAction, Grid::DragAction}
  getter reads = [] of String
  getter finished = [] of Grid::DragAction

  def attach(surface : Grid::Surface) : Nil
    surface.drop_host = {
      ->(m : String?, a : Grid::DragAction, p : Grid::DragAction) { @accepted << {m, a, p}; nil },
      ->(m : String, cb : Proc(Bytes?, Nil)) { @reads << m; cb.call("data:#{m}".to_slice); true },
      ->(a : Grid::DragAction) { @finished << a; nil },
    }
  end
end

describe "drag and drop" do
  it "accepts files or text for regions that leave the choice" do
    surface = Grid::Surface.new(10, 4)
    surface.root.add("a", 0, 0, 10, 4)
    host = DropHost.new
    host.attach(surface)
    surface.drag_over(1, 1, 0.5, 0.5, ["image/png", "text/plain", "text/uri-list"], Grid::DragAction::Copy)
    surface.drag_over(2, 1, 0.5, 0.5, ["image/png", "text/plain", "text/uri-list"], Grid::DragAction::Copy)
    host.accepted.should eq [{"text/uri-list", Grid::DragAction::Copy | Grid::DragAction::Move, Grid::DragAction::Copy}]
    surface.drop_offered(2, 1, 0.5, 0.5, ["image/png", "text/plain", "text/uri-list"]).should be_false
  end

  it "lets a region choose and keep a drop" do
    surface = Grid::Surface.new(10, 4)
    region = surface.root.add("a", 0, 0, 10, 4)
    host = DropHost.new
    host.attach(surface)
    seen = [] of {Int32, Int32, Bool}
    data = [] of String
    region.on(Grid::Event::DragOver) do |e|
      seen << {e.x, e.y, e.offer.left?}
      e.offer.accept("image/png", Grid::DragAction::Copy)
      e.stop
    end
    region.on(Grid::Event::DropOffered) do |e|
      o = e.offer
      o.keep
      o.read("image/png") { |b| data << String.new(b.not_nil!) }.should be_true
      o.finish(Grid::DragAction::Copy)
      o.read("image/png") { }.should be_false
    end
    surface.drag_over(3, 2, 0.5, 0.5, ["image/png"], Grid::DragAction::Copy | Grid::DragAction::Move)
    seen.should eq [{3, 2, false}]
    host.accepted.should eq [{"image/png", Grid::DragAction::Copy, Grid::DragAction::Copy}]
    surface.drop_offered(3, 2, 0.5, 0.5, ["image/png"]).should be_true
    data.should eq ["data:image/png"]
    host.finished.should eq [Grid::DragAction::Copy]
  end

  it "tells the region when the drag leaves" do
    surface = Grid::Surface.new(10, 4)
    region = surface.root.add("a", 0, 0, 10, 4)
    left = [] of Bool
    region.on(Grid::Event::DragOver) { |e| left << e.offer.left?; e.stop }
    surface.drag_over(1, 1, 0.5, 0.5, ["text/plain"], Grid::DragAction::Copy)
    surface.drag_leave
    left.should eq [false, true]
  end

  it "offers drags while a button is held" do
    surface = Grid::Surface.new(10, 4)
    surface.root.add("a", 0, 0, 10, 4)
    offered = [] of Array(String)
    hand = nil
    surface.drag_offerer = ->(m : Array(String), a : Grid::DragAction, cb : Proc(Grid::DragUpdate, Nil)) {
      offered << m
      hand = cb
      true
    }
    surface.offer_drag(["text/plain"]) { }.should be_false
    updates = [] of Grid::DragStatus
    sent = [] of Bytes?
    surface.press(1, 1, 0.5, 0.5, 1, Tesserula::Mods::None)
    surface.offer_drag(["text/plain"]) do |u|
      updates << u.status
      u.request.try &.reply("hi".to_slice)
    end.should be_true
    offered.should eq [["text/plain"]]
    request = Grid::DragRequest.new("text/plain") { |b| sent << b }
    hand.not_nil!.call(Grid::DragUpdate.new(Grid::DragStatus::Request, "text/plain", request: request))
    request.fail
    hand.not_nil!.call(Grid::DragUpdate.new(Grid::DragStatus::Finished))
    updates.should eq [Grid::DragStatus::Request, Grid::DragStatus::Finished]
    sent.should eq ["hi".to_slice]
  end
end
