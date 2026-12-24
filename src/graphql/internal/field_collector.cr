require "../error"
require "../language"

# :nodoc:
module GraphQL::Internal
  # Collects the fields a selection set selects on one object in query order,
  # following the fragments that apply to the object's type. Selections that
  # share a response key become one field, as the spec's CollectFields and
  # MergeSelectionSets require.
  class FieldCollector
    # Up to this many fields, comparing the keys of all of them takes less time
    # than an index.
    private MAX_UNINDEXED = 16

    getter fields = [] of Language::Field

    # Response key => index in `fields`, if there are many.
    @positions : Hash(String, Int32)?

    # Fields made from several selections. They are copies, because the nodes
    # belong to the query and are resolved again for every other object.
    @merged : Set(String)?

    # Every fragment is applied once, however often it is spread.
    @visited : Set(String)?

    # `abstract_types` are the interfaces and unions of the type `type`.
    def initialize(@type : String, @abstract_types : Array(String), @errors : Array(Error))
    end

    def collect(selections : Array(Language::Selection)) : Nil
      selections.each do |selection|
        case selection
        when Language::Field
          key = selection._alias || selection.name
          add(key, selection) unless skip?(selection, selection.directives, key)
        when Language::FragmentSpread
          spread(selection) unless skip?(selection, selection.directives, selection.name)
        when Language::InlineFragment
          next if skip?(selection, selection.directives, nil)
          collect(selection.selections) if applies_to?(selection.type)
        end
      end
    end

    private def spread(selection : Language::FragmentSpread) : Nil
      name = selection.name
      if (fragment = selection.fragment).nil?
        @errors << Error.new("no fragment #{name}", name, selection)
      elsif selection.recursive?
        @errors << Error.new("fragment #{name} spreads itself", name, selection)
      elsif (@visited ||= Set(String).new).add?(name)
        collect(fragment.selections) if applies_to?(fragment.type)
      end
    end

    private def add(key : String, selection : Language::Field) : Nil
      position = position(key)
      if position.nil?
        @positions.try &.[]=(key, @fields.size)
        @fields << selection
        return
      end

      field = @fields[position]
      unless same_value?(field, selection)
        @errors << Error.new("fields with the response key #{key} must have the same name and arguments", key, selection)
        return
      end

      return if selection.selections.empty?

      if (@merged ||= Set(String).new).add?(key)
        field = field.dup
        field.selections = field.selections.dup
        field._graphql_plan = nil
        @fields[position] = field
      end
      field.selections.concat(selection.selections)
    end

    # The index in `fields` of the one with the response key `key`.
    private def position(key : String) : Int32?
      if @fields.size <= MAX_UNINDEXED
        return @fields.index { |field| (field._alias || field.name) == key }
      end

      positions = @positions ||= @fields.each_with_index.to_h { |field, i| {field._alias || field.name, i} }
      positions[key]?
    end

    # Evaluates `@skip` and `@include` on a selection. A malformed directive
    # (the spec requires `if: Boolean!`) is reported under `path` and the
    # selection is skipped.
    private def skip?(selection : Language::Selection, directives : Array(Language::Directive), path : String?) : Bool
      skip = false

      directives.each do |directive|
        name = directive.name
        argument = directive.arguments.find { |a| a.name == "if" }
        value = argument.try &.value

        if name != "skip" && name != "include"
          message = "unknown directive @#{name}"
        elsif argument.nil?
          message = "directive @#{name} requires argument if"
        elsif value.is_a?(Bool)
          skip ||= name == "skip" ? value : !value
          next
        else
          message = "argument if of directive @#{name} must be a Boolean"
        end

        @errors << (path ? Error.new(message, path, selection) : Error.new(message, node: selection))
        return true
      end

      skip
    end

    # A fragment applies to objects of the type it was declared on, and to
    # objects implementing that interface or belonging to that union. An
    # absent condition (`... { }`) always applies.
    private def applies_to?(condition : Language::Type?) : Bool
      case condition
      when Nil                then true
      when Language::TypeName then condition.name == @type || @abstract_types.includes?(condition.name)
      else                         false
      end
    end

    private def same_value?(a : Language::Field, b : Language::Field) : Bool
      a.name == b.name && same_values?(a.arguments, b.arguments)
    end

    # Whether two lists of arguments say the same, in whatever order.
    private def same_values?(a : Array(Language::Argument), b : Array(Language::Argument)) : Bool
      return false unless a.size == b.size
      by_name = nil
      a.each_with_index do |argument, i|
        # nearly always in the same order
        other = b[i]
        unless other.name == argument.name
          by_name ||= b.index_by(&.name)
          other = by_name[argument.name]?
        end
        return false unless other && same_value?(argument.value, other.value)
      end
      true
    end

    private def same_value?(a : Language::ArgumentValue, b : Language::ArgumentValue) : Bool
      case a
      when Language::InputObject
        b.is_a?(Language::InputObject) && same_values?(a.arguments, b.arguments)
      when Array
        return false unless b.is_a?(Array) && a.size == b.size
        a.each_with_index { |element, i| return false unless same_value?(element, b[i]) }
        true
      else
        a == b
      end
    end
  end
end
