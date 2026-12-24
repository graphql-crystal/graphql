require "../context"
require "../error"
require "../language"
require "./field_collector"
require "./output"
require "./plan"
require "./response"
require "./sequence"
require "./types"

# :nodoc:
module GraphQL::Internal
  # The `Plan` for objects of the type `T`.
  class PlanFor(T) < Plan
    # A field to resolve, and how. `resolver` writes its value, see `Output`.
    # `waits` is whether the application takes part in that, in which case it
    # may block the fiber.
    record Entry(T), key : String, field : Language::Field, waits : Bool, resolver : Proc(T, Language::Field, Context, Response, Bool)

    getter entries : Array(Entry(T))
    @errors = [] of Error

    # The plan for the selection set of `field`.
    def self.for(field : Language::Field) : PlanFor(T)
      plan = first = field._graphql_plan
      while plan
        return plan if plan.is_a?(PlanFor(T))
        plan = plan.other
      end
      # If another thread does the same, one of the plans may be lost. That
      # costs making it again.
      field._graphql_plan = new(field.selections, first)
    end

    def initialize(selections : Array(Language::Selection), other : Plan? = nil)
      super(other)
      collector = FieldCollector.new(Types.name(T), Types.abstract_names(T), @errors)
      collector.collect(selections)
      @entries = collector.fields.map { |field| entry(field) }
    end

    # Writes the selected fields of `object`, as an object of the type `T`.
    # Returns false without writing anything if one of them must not be null
    # but is.
    def write(object : T, context : Context, response : Response, serial : Bool = false) : Bool
      # each object reports what is wrong with the selections
      @errors.each { |error| response.errors << error.dup }
      Fields(T).new(object, @entries, context).write(response, context, "{}", serial)
    end

    private def entry(field : Language::Field) : Entry(T)
      {% begin %}
        {%
          exact = T.subclasses.empty? ? (T.abstract? ? T.superclass.subclasses.find { |type| T <= type } : T) : T.subclasses.first.superclass
          members = {} of Nil => Nil
          required = {} of Nil => Nil
          ([exact] + exact.ancestors).each do |owner|
            owner.methods.each do |method|
              info = method.annotation(::GraphQL::Internal::Fields::Resolver)
              if info && !info[:stream]
                list = info[:abstract] ? required : members
                list[info[0]] = method if list[info[0]] == nil
              end
            end
          end
          # same order of precedence as in `SchemaBuilder#fields`
          exact.instance_vars.each do |variable|
            if info = variable.annotation(::GraphQL::Field)
              name = info["name"] || variable.name.stringify.camelcase(lower: true)
              members[name] = variable if members[name] == nil
            end
          end
          required.each { |name, method| members[name] = method if members[name] == nil }
        %}

        case field.name
        {% for name, member in members %}
        when {{ name }}
          {% if member.is_a?(MetaVar) %}
            {% type = "typeof(Types.some(T).@#{member.name})".id %}
            entry(field, waits: Types.composite?({{ type }})) do |object, field, context, response|
              Output.field({{ type }}, Tuple.new, field, context, response) { object._graphql_read({ {{ member.name }}: nil }) }
            end
          {% else %}
            entry(field, waits: true) do |object, field, context, response|
              object._graphql_resolve_{{ name.id }}(field, context, response)
            end
          {% end %}
        {% end %}
        when "__typename"
          entry(field, waits: false) do |_, field, context, response|
            Output.field(String, Tuple.new, field, context, response) { Types.name(T) }
          end
        {% if exact < ::GraphQL::QueryType %}
        when "__schema"
          entry(field, waits: false) do |_, field, context, response|
            Output.field(Introspection::Schema, Tuple.new, field, context, response) { Introspection::Schema.new(context) }
          end
        when "__type"
          entry(field, waits: false) do |_, field, context, response|
            Output.field(Introspection::Type?, {"name"}, field, context, response) do
              name = Input.argument(String, field.arguments, "name") { Input.missing(String, "missing required argument name") }
              Introspection::Types.new(context)[name]?
            end
          end
        {% end %}
        else
          entry(field, waits: false) do |_, field, context, response|
            # counts as a field that may be null
            Output.fail(Nil, TypeError.new("Field is not defined: #{field.name}"), field, context, response)
          end
        end
      {% end %}
    end

    private def entry(field : Language::Field, waits : Bool, &resolver : T, Language::Field, Context, Response -> Bool) : Entry(T)
      Entry(T).new(field._alias || field.name, field, waits, resolver)
    end

    # The fields of one object.
    private struct Fields(T)
      include Sequence

      def initialize(@object : T, @entries : Array(PlanFor::Entry(T)), @context : Context)
      end

      def size : Int32
        @entries.size
      end

      def waits?(index : Int32) : Bool
        @entries[index].waits
      end

      def segment(index : Int32) : String
        @entries[index].key
      end

      def write_value(index : Int32, response : Response) : Bool
        entry = @entries[index]
        response.key(entry.key)
        entry.resolver.call(@object, entry.field, @context, response)
      end
    end
  end
end
