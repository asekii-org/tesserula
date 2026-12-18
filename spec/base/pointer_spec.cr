require "spec"
require "../../src/tesserula/base"

describe Tesserula::PointerShape do
  it "round-trips CSS names" do
    Tesserula::PointerShape.values.each do |shape|
      Tesserula::PointerShape.parse_css?(shape.css).should eq shape
    end
    Tesserula::PointerShape::ColResize.css.should eq "col-resize"
    Tesserula::PointerShape.parse_css?("nope").should be_nil
  end

  it "falls back to supported shapes" do
    supported = Set{Tesserula::PointerShape::Pointer, Tesserula::PointerShape::Default}
    Tesserula::PointerShape::Grabbing.resolve(supported).should eq Tesserula::PointerShape::Pointer
    Tesserula::PointerShape::ColResize.resolve(supported).should eq Tesserula::PointerShape::Default
    Tesserula::PointerShape::Text.resolve(Set(Tesserula::PointerShape).new).should be_nil
  end
end
