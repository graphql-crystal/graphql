require "../error"
require "../language"
require "./variables"

# :nodoc:
module GraphQL::Internal
  # Gets an operation ready to run in one pass over the selections it
  # reaches: fills in variables, counts the selected fields, limits how deep
  # they nest, and finds the fragment spreads that would recurse forever.
  #
  # Every fragment is looked at once, no matter how often it is spread, so the
  # time this takes is proportional to the size of the query even if the
  # query expands to something far larger.
  class Preparation
    # Raised when the expanded query nests deeper than allowed.
    class TooDeep < ::Exception
    end

    # What a selection set selects with its fragments expanded.
    private record Extent, fields : Int64, depth : Int32

    private NOTHING = Extent.new(0_i64, 0)

    # The extent of each fragment seen so far, nil while it is being measured.
    @extents : Hash(String, Extent?)?

    # Without `variables` the selections are known not to refer to any.
    def initialize(@fragments : Hash(String, Language::FragmentDefinition), @variables : Variables?, @max_depth : Int32)
    end

    # Prepares `operation` and returns the number of fields it selects, at
    # most `Int32::MAX`. Raises `TooDeep` if it nests too deep.
    def run(operation : Language::OperationDefinition) : Int32
      substitute(operation.directives)
      walk(operation.selections, 1).fields.to_i32
    end

    # `level` is the depth of `selections` itself. A fragment spread counts as
    # one level, like the inline fragment that could take its place.
    private def walk(selections : Array(Language::Selection), level : Int32) : Extent
      raise TooDeep.new if level > @max_depth

      fields = 0_i64
      depth = 1

      selections.each do |selection|
        inner = case selection
                when Language::Field
                  fields += 1
                  @variables.try &.substitute(selection.arguments)
                  substitute(selection.directives)
                  selection.selections.empty? ? NOTHING : walk(selection.selections, level + 1)
                when Language::InlineFragment
                  substitute(selection.directives)
                  walk(selection.selections, level + 1)
                when Language::FragmentSpread
                  substitute(selection.directives)
                  expand(selection, level + 1)
                else
                  NOTHING
                end
        # the number of fields can grow exponentially with the query's size
        fields = Math.min(fields + inner.fields, Int32::MAX.to_i64)
        depth = Math.max(depth, inner.depth + 1)
      end

      Extent.new(fields, depth)
    end

    private def expand(spread : Language::FragmentSpread, level : Int32) : Extent
      return NOTHING unless fragment = @fragments[spread.name]?
      spread.fragment = fragment

      extents = @extents ||= {} of String => Extent?
      extent = extents.fetch(spread.name) do
        extents[spread.name] = nil
        extents[spread.name] = walk(fragment.selections, level)
      end

      if extent.nil?
        # this spread is part of the very fragment it names
        spread.recursive = true
        return NOTHING
      end

      raise TooDeep.new if level + extent.depth - 1 > @max_depth
      extent
    end

    private def substitute(directives : Array(Language::Directive)) : Nil
      return unless variables = @variables
      directives.each { |directive| variables.substitute(directive.arguments) }
    end
  end
end
