require "./canvas"

module Tesserula::Render
  class SpriteCanvas
    # {first, last} code point of each declaration.
    private SPRITES = [] of Nil

    # Declares the drawing of *codes*, a code point or a range. The block is
    # the body of a method and takes the offset from the first code point.
    private macro sprite(codes, &block)
      {% first = codes.is_a?(RangeLiteral) ? codes.begin : codes %}
      {% last = codes.is_a?(RangeLiteral) ? codes.end : codes %}
      {% SPRITES << {first, last} %}
      private def sprite_{{first}}({{(block.args[0] || "_i").id}} : Int32) : Nil
        {{block.body}}
      end
    end

    # Declares one code point from *first* on per entry of the literal
    # *table*. The block takes the entry, a tuple spread over several
    # parameters.
    private macro sprites(first, table, &block)
      private TABLE_{{first}} = { {{table.splat}} }
      sprite({{first}}..{{first + table.size - 1}}) do |%index|
        {{block.args.splat}} = TABLE_{{first}}[%index]
        {{block.body}}
      end
    end

    macro finished
      {% sorted = SPRITES.sort_by { |s| s[0] } %}
      {% runs = [] of Nil %}
      {% for s in sorted %}
        {% if runs.empty? || s[0] > runs.last[1] + 1 %}
          {% runs << s %}
        {% elsif s[0] <= runs.last[1] %}
          {% raise "sprite #{s[0]} is declared twice" %}
        {% else %}
          {% runs[runs.size - 1] = {runs.last[0], s[1]} %}
        {% end %}
      {% end %}

      # Whether a sprite draws *cp*.
      def self.covers?(cp : UInt32) : Bool
        return false if cp < {{runs[0][0]}}
        case cp
        when {{runs.map { |r| "#{r[0]}..#{r[1]}".id }.splat}} then true
        else                                                       false
        end
      end

      # Draws *cp* over what is there; false when no sprite does.
      private def plot(cp : UInt32) : Bool
        case cp
        {% for s in sorted %}
        when {{s[0]}}..{{s[1]}} then sprite_{{s[0]}}((cp - {{s[0]}}).to_i32)
        {% end %}
        else return false
        end
        true
      end
    end
  end
end
