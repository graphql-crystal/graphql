require "json"
require "../error"
require "../language"
require "../scalar_type"
require "../scalars"
require "./types"
require "./variables"

# :nodoc:
module GraphQL::Internal
  # Describes the root type `R` of a schema and every type it leads to.
  #
  # Each field is described by a method that `Fields` generates where the
  # field is declared. The method asks for the types it refers to, and a type
  # is described when it is first asked for.
  class SchemaBuilder(R)
    getter definitions = [] of Language::TypeDefinition

    # `owners` has the names of all types of the schema so far, and which
    # Crystal type each one stands for.
    def initialize(@owners : Hash(String, String))
    end

    # The type of a field.
    def output(type : T.class) : Language::Type forall T
      {% if T.nilable? %}
        nullable_output(typeof(Types.some(T)))
      {% else %}
        Language::NonNullType.new(of_type: nullable_output(T))
      {% end %}
    end

    # The type of a subscription field, which returns a channel of its values.
    def output(type : Channel(T).class) : Language::Type forall T
      output(T)
    end

    # The type of an argument or input field.
    def input(type : T.class) : Language::Type forall T
      {% if T.nilable? %}
        nullable_input(typeof(Types.some(T)))
      {% else %}
        Language::NonNullType.new(of_type: nullable_input(T))
      {% end %}
    end

    # An argument or input field without a default value.
    def argument(type : T.class, name : String, description : String?, deprecated : String | Bool?) : Language::InputValueDefinition forall T
      input_value(name, input(T), nil, description, deprecated)
    end

    # One with a default value. A default that GraphQL has no literal for, such
    # as infinity, is left out and shows as a nullable type instead, because
    # what matters to clients is that they may omit the argument.
    def argument(type : T.class, name : String, description : String?, deprecated : String | Bool?, default) : Language::InputValueDefinition forall T
      input_type = input(T)
      literal = begin
        literal(default)
      rescue NoLiteral
        input_type = input_type.of_type if input_type.is_a?(Language::NonNullType)
        nil
      end
      input_value(name, input_type, literal, description, deprecated)
    end

    private def input_value(name : String, type : Language::Type, default : Language::FValue, description : String?, deprecated : String | Bool?) : Language::InputValueDefinition
      Language::InputValueDefinition.new(
        name: name,
        type: type,
        default_value: default,
        directives: deprecation(deprecated),
        description: description,
      )
    end

    def field(name : String, arguments : Array(Language::InputValueDefinition), type : Language::Type, description : String?, deprecated : String | Bool?) : Language::FieldDefinition
      Language::FieldDefinition.new(
        name: name,
        arguments: arguments.sort_by!(&.name),
        type: type,
        directives: deprecation(deprecated),
        description: description,
      )
    end

    # The `@deprecated` directive for the `deprecated` value of an annotation,
    # the reason or just `true`.
    def deprecation(reason : String | Bool?) : Array(Language::Directive)
      return [] of Language::Directive unless reason
      arguments = reason.is_a?(String) ? [Language::Argument.new("reason", reason)] : [] of Language::Argument
      [Language::Directive.new(name: "deprecated", arguments: arguments)]
    end

    # The fields of an object type or interface. Those of the root type are
    # described by its instance `root`, so that default values may refer to
    # its instance variables and methods.
    def fields(type : T.class, root : Root = nil) : Array(Language::FieldDefinition) forall T, Root
      fields = {} of String => Language::FieldDefinition

      {% begin %}
        {%
          exact = T.subclasses.empty? ? (T.abstract? ? T.superclass.subclasses.find { |type| T <= type } : T) : T.subclasses.first.superclass
          implemented = [] of Nil
          required = [] of Nil
          ([exact] + exact.ancestors).each do |owner|
            owner.methods.each do |method|
              if info = method.annotation(::GraphQL::Internal::Fields::Resolver)
                if info[:stream] && !(exact < ::GraphQL::SubscriptionType)
                  raise "GraphQL: the field #{info[0].id} of #{T} returns a Channel, which only the fields of a subscription type may"
                elsif !info[:stream] && exact < ::GraphQL::SubscriptionType
                  raise "GraphQL: the field #{info[0].id} of #{T} must return a Channel, since it belongs to a subscription type"
                end
                (info[:abstract] ? required : implemented) << [info[0], owner]
              end
            end
          end
          if exact < ::GraphQL::SubscriptionType && (variable = exact.instance_vars.find(&.annotation(::GraphQL::Field)))
            raise "GraphQL: @#{variable.name} of #{T} cannot be a field, since those of a subscription type must return a Channel"
          end
        %}
        # A type's own fields come first, so they win over inherited ones.
        {% for field in implemented + [nil] + required %}
          {% if field %}
            fields[{{ field[0] }}] ||=
              {% if Root != Nil %} root
              {% elsif field[1].module? %} ::{{ field[1].name }}
              {% else %} T
              {% end %}._graphql_define_{{ field[0].id }}(self)
          {% elsif !T.module? %}
            T._graphql_define_variables(self, fields)
          {% end %}
        {% end %}
      {% end %}

      fields.values.sort_by!(&.name)
    end

    # A reference to the named type `T`, which is described unless it has been.
    def define(type : T.class) : Language::TypeName forall T
      define(T) { R._graphql_definition(T, self) }
    end

    # :ditto:
    def define(type : T.class, & : -> Language::TypeDefinition) : Language::TypeName forall T
      name, owner = Types.identity(T)

      if (known = @owners[name]?).nil?
        # before describing it, since its fields may lead back to it
        @owners[name] = owner
        @definitions << yield
      elsif known != owner && !{{ T < ::GraphQL::ScalarType }}
        raise TypeError.new("#{known} and #{owner} are both named #{name} in GraphQL")
      end

      Language::TypeName.new(name: name)
    end

    private def nullable_output(type : Array(T).class) : Language::Type forall T
      Language::ListType.new(of_type: output(T))
    end

    private def nullable_output(type : T.class) : Language::Type forall T
      {% begin %}
        {% exact = T.subclasses.empty? ? (T.abstract? ? T.superclass.subclasses.find { |type| T <= type } : T) : T.subclasses.first.superclass %}
        {% if exact.annotation(::GraphQL::Object) && !(T < ::GraphQL::ObjectType) %}
          {% raise "GraphQL: #{T} must inherit GraphQL::BaseObject" %}
        {% elsif exact.annotation(::GraphQL::Object) || exact.annotation(::GraphQL::Interface) || exact.annotation(::GraphQL::Union) %}
          define(T)
        {% elsif exact.annotation(::GraphQL::InputObject) %}
          {% raise "GraphQL: #{T} is an input object, which fields cannot return" %}
        {% else %}
          leaf(T)
        {% end %}
      {% end %}
    end

    private def nullable_input(type : Array(T).class) : Language::Type forall T
      Language::ListType.new(of_type: input(T))
    end

    private def nullable_input(type : T.class) : Language::Type forall T
      {% begin %}
        {% exact = T.subclasses.empty? ? (T.abstract? ? T.superclass.subclasses.find { |type| T <= type } : T) : T.subclasses.first.superclass %}
        {% if exact.annotation(::GraphQL::InputObject) %}
          define(T)
        {% elsif exact.annotation(::GraphQL::Object) || exact.annotation(::GraphQL::Interface) || exact.annotation(::GraphQL::Union) %}
          {% raise "GraphQL: #{T} cannot be an argument, use a GraphQL::InputObject" %}
        {% else %}
          leaf(T)
        {% end %}
      {% end %}
    end

    # Scalars and enums, which can be input and output.
    private def leaf(type : T.class) : Language::Type forall T
      {% if T == ::String %}
        define(Scalars::String)
      {% elsif T == ::Int32 %}
        define(Scalars::Int)
      {% elsif T == ::Float64 || T == ::Float32 %}
        define(Scalars::Float)
      {% elsif T == ::Bool %}
        define(Scalars::Boolean)
      {% elsif T.annotation(::GraphQL::Scalar) && !(T < ::GraphQL::ScalarType) %}
        {% raise "GraphQL: #{T} must inherit GraphQL::BaseScalar or include GraphQL::ScalarType" %}
      {% elsif T.annotation(::GraphQL::Enum) || T.annotation(::GraphQL::Scalar) %}
        define(T)
      {% elsif T.union_types.size > 1 %}
        {% raise "GraphQL: #{T} is not a GraphQL type. Objects of different types need a GraphQL::Union" %}
      {% else %}
        {% raise "GraphQL: #{(T == NoReturn ? Nil : T).id} is not a GraphQL type" %}
      {% end %}
    end

    private class NoLiteral < ::Exception
    end

    # The literal for a default value.
    private def literal(value) : Language::FValue
      case value
      when Nil, ::String, ::Int32, ::Bool
        value
      when ::Float64, ::Float32
        raise NoLiteral.new unless value.finite?
        # by way of a string, since 0.1_f32.to_f64 is 0.10000000149011612
        value.is_a?(::Float32) ? value.to_s.to_f64 : value
      when ::Enum
        Language::AEnum.new(name: Types.enum_name(typeof(value), value) || raise NoLiteral.new)
      when ::Array
        value.map { |element| literal(element).as(Language::FValue) }
      when ScalarType
        Variables.to_fvalue(JSON.parse(JSON.build { |builder| value.to_json(builder) }))
      else
        raise NoLiteral.new
      end
    end
  end
end
