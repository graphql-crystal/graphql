require "big"
require "json"
require "../error"
require "../language"
require "./types"

# :nodoc:
module GraphQL::Internal
  # Input coercion: turns the arguments of a request into Crystal values.
  module Input
    # The argument called `name` as a `T`. Yields for the value to use when
    # the request does not provide one, or gives null for a type that does
    # not allow it.
    def self.argument(type : T.class, arguments : Array(Language::Argument), name : String, & : -> T) : T forall T
      argument = arguments.find { |a| a.name == name }
      if argument && !argument.omitted?
        value = argument.value
        return convert(T, value, name) if Types.nilable?(T) || !value.nil?
      end
      yield
    end

    # The value of an argument that has neither a value nor a default.
    def self.missing(type : T.class, message : String) : T forall T
      {% if T.nilable? %}
        nil
      {% else %}
        raise TypeError.new(message)
      {% end %}
    end

    # Raises if `field` has arguments other than `names`, or one of them twice.
    def self.check_arguments(field : Language::Field, names : Tuple) : Nil
      each_with_problem(field.arguments, names) do |problem, name|
        raise TypeError.new("#{problem} argument #{name} on field #{field.name}")
      end
    end

    # Raises if `value` has fields other than `names`, or one of them twice.
    def self.check_fields(value : Language::InputObject, names : Tuple, type_name : String) : Nil
      each_with_problem(value.arguments, names) do |problem, name|
        raise TypeError.new("#{problem} field #{name} on input object #{type_name}")
      end
    end

    private def self.each_with_problem(arguments : Array(Language::Argument), names : Tuple, & : String, String -> NoReturn) : Nil
      arguments.each_with_index do |argument, i|
        name = argument.name
        yield "unknown", name unless names.includes?(name)
        i.times { |j| yield "duplicate", name if arguments[j].name == name }
      end
    end

    # Converts a value from the request to the type `T`. `name` is the
    # argument or input field it was given for.
    def self.convert(type : Array(T).class, value : Language::ArgumentValue, name : String) : Array(T) forall T
      case value
      when Array
        Array(T).new(value.size) { |i| convert(T, value[i], name) }
      when Nil
        raise TypeError.new("bad type for argument #{name}")
      else
        # a single value stands for a list of one element
        [convert(T, value, name)] of T
      end
    end

    # :ditto:
    def self.convert(type : T.class, value : Language::ArgumentValue, name : String) : T forall T
      {% begin %}
        {% exact = T.subclasses.empty? ? (T.abstract? ? T.superclass.subclasses.find { |type| T <= type } : T) : T.subclasses.first.superclass %}
        {% if T.nilable? %}
          return value.nil? ? nil : convert(typeof(Types.some(T)), value, name)
        {% elsif T == ::Int32 %}
          case value
          when Int32
            return value
          when ::BigInt
            raise TypeError.new("Int cannot represent non 32-bit signed integer value: #{value}")
          end
        {% elsif T == ::Float64 || T == ::Float32 %}
          case value
          when Float64, Int32, ::BigInt
            return T.new(value)
          end
        {% elsif T == ::String || T == ::Bool %}
          return value if value.is_a?(T)
        {% elsif exact.annotation(::GraphQL::Enum) %}
          member = case value
                   when Language::AEnum then value.name
                   when String          then value
                   end
          if member
            return Types.enum_value(T, member) || raise TypeError.new("Unknown enum #{Types.name(T)} value: #{member}")
          end
        {% elsif exact.annotation(::GraphQL::InputObject) %}
          return T._graphql_new(value) if value.is_a?(Language::InputObject)
        {% elsif T < ::GraphQL::ScalarType && T.name.starts_with?("GraphQL::Scalars::") %}
          {% if T == ::GraphQL::Scalars::ID && T.class.methods.select { |method| method.name == "from_json" }.all?(&.annotation(::GraphQL::Scalars::BuiltIn)) %}
            case value
            when String          then return T.new(value)
            when Int32, ::BigInt then return T.new(value.to_s)
            end
          {% end %}
          case value
          when String, Int32, Float64, Bool, ::BigInt
            return T.from_json(json(value))
          end
        {% elsif T < ::GraphQL::ScalarType %}
          return T.from_json(json(value)) unless value.nil?
        {% else %}
          {% raise "GraphQL: #{T} is not a GraphQL input type" %}
        {% end %}
        raise TypeError.new("bad type for argument #{name}")
      {% end %}
    end

    # The JSON form of a value, which scalars are parsed from.
    private def self.json(value : Language::ArgumentValue) : String
      JSON.build { |builder| write_json(builder, value) }
    end

    private def self.write_json(builder : JSON::Builder, value : Language::ArgumentValue) : Nil
      case value
      when String        then builder.string(value)
      when Int32, BigInt then builder.number(value)
      when Float64       then builder.number(value)
      when Bool          then builder.bool(value)
      when Language::AEnum
        builder.string(value.name)
      when Language::InputObject
        builder.object do
          value.arguments.each do |field|
            builder.field(field.name) { write_json(builder, field.value) } unless field.omitted?
          end
        end
      when Array
        builder.array { value.each { |element| write_json(builder, element) } }
      when Hash
        builder.object do
          value.each { |key, element| builder.field(key) { write_json(builder, element) } }
        end
      else
        # nil, or a variable without a value
        builder.null
      end
    end
  end
end
