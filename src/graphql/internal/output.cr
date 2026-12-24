require "../context"
require "../error"
require "../language"
require "../scalars"
require "../subscription"
require "./input"
require "./response"
require "./sequence"
require "./types"

# :nodoc:
module GraphQL::Internal
  # Output coercion: writes what a field resolved to as the type the field is
  # declared with.
  #
  # The methods return false if the value would have to be null although its
  # type does not allow that. Nothing of the value is written then, and the list
  # or object it belongs to fails as well, up to one that may be null.
  module Output
    # Writes what the block returns, the value of `field`, as a `T`. `names`
    # are the arguments the field takes.
    def self.field(type : T.class, names : Tuple, field : Language::Field, context : Context, response : Response, &) : Bool forall T
      value = begin
        check(T, names, field)
        yield
      rescue error
        return fail(T, error, field, context, response)
      end
      write(T, value, field, context, response)
    end

    # Turns what the block returns, the channel of a subscription field, into
    # a stream of responses.
    def self.stream(type : Channel(T).class, names : Tuple, field : Language::Field, context : Context, &) : Subscription forall T
      check(T, names, field)
      forward(yield, field, context)
    end

    private def self.forward(source : Channel(T), field : Language::Field, context : Context) : Subscription forall T
      responses = Channel(String).new

      spawn do
        loop do
          value = begin
            source.receive
          rescue Channel::ClosedError
            break
          end

          response = event(T, value, field, context)
          begin
            responses.send(response)
          rescue Channel::ClosedError
            break
          end
        end
      rescue error
        # The context let an exception bubble up, but nobody called this fiber.
        # The subscriber learns that the stream has failed, and the exception
        # is reported like any other that ends a fiber.
        failure = Error.new("subscription failed", field._alias || field.name, field)
        responses.send({"errors" => [failure]}.to_json) rescue nil
        raise error
      ensure
        source.close
        responses.close
      end

      # closing the channel also wakes the fiber
      Subscription.new(responses) { source.close }
    end

    private def self.event(type : T.class, value, field : Language::Field, context : Context) : String forall T
      key = field._alias || field.name
      response = Response.new
      response.document do
        response.write_byte('{'.ord.to_u8!)
        response.key(key)
        complete = write(T, value, field, context, response)
        response.write_byte('}'.ord.to_u8!)
        response.prefix_errors(0, key)
        complete
      end
      response.to_s
    end

    # Raises if the query uses `field` in a way its declaration rules out.
    private def self.check(type : T.class, names : Tuple, field : Language::Field) : Nil forall T
      if Types.composite?(T)
        raise TypeError.new("field #{field.name} must have a selection of subfields") if field.selections.empty?
      elsif !field.selections.empty?
        raise TypeError.new("field #{field.name} must not have a selection since its type has no subfields")
      end
      Input.check_arguments(field, names)
    end

    # Reports `error` as the reason why `field` has no value.
    def self.fail(type : T.class, error : ::Exception, field : Language::Field, context : Context, response : Response) : Bool forall T
      # what this raises is meant to leave `Schema#execute`
      if message = context.handle_exception(error)
        response.errors << Error.new(message, node: field)
      end

      {% if T.nilable? %}
        response.null
        true
      {% else %}
        false
      {% end %}
    end

    # Writes `value` as a `T`.
    def self.write(type : Array(T).class, values : Array, field : Language::Field, context : Context, response : Response, nullable : Bool = false) : Bool forall T
      composite = Types.composite?(T)
      # the application may change the list while it resolves the objects in it
      values = values.dup if composite
      Elements(T, typeof(values)).new(values, field, context).write(response, context, "[]", serial: !composite)
    end

    # :ditto:
    #
    # `nullable` is whether a scalar may turn out to be null when it is written.
    def self.write(type : T.class, value, field : Language::Field, context : Context, response : Response, nullable : Bool = false) : Bool forall T
      {% begin %}
        {% exact = T.subclasses.empty? ? (T.abstract? ? T.superclass.subclasses.find { |type| T <= type } : T) : T.subclasses.first.superclass %}
        {% if T.nilable? %}
          if value.nil? || !write(typeof(Types.some(T)), value, field, context, response, true)
            response.null
          end
          true
        {% elsif T == ::String %}
          response.string(value)
          true
        {% elsif T == ::Int32 %}
          response.int(value)
          true
        {% elsif T == ::Bool %}
          response.raw(value ? "true" : "false")
          true
        {% elsif T == ::Float64 || T == ::Float32 %}
          return fail(T, TypeError.new("Float cannot represent non-finite value"), field, context, response) unless value.finite?
          value.to_s(response)
          true
        {% elsif T < ::Enum %}
          name = Types.enum_name(T, value)
          return fail(T, TypeError.new("#{Types.name(T)} has no name for the value #{value.value}"), field, context, response) unless name
          response.string(name)
          true
        {% elsif T < ::GraphQL::ScalarType %}
          {% writers = T.methods.select { |method| method.name == "to_json" } %}
          {% if writers.empty? || !writers.all?(&.annotation(::GraphQL::Scalars::BuiltIn)) %}
            scalar(T, value, field, context, response, nullable)
          {% elsif T == ::GraphQL::Scalars::BigInt %}
            response.string(value.value.to_s)
            true
          {% else %}
            write(typeof(value.value), value.value, field, context, response)
          {% end %}
        {% elsif exact < ::GraphQL::ObjectType && !exact.annotation(::GraphQL::Interface) %}
          PlanFor(T).for(field).write(value, context, response)
        {% else %}
          return fail(T, TypeError.new("no serialization found for field #{field.name}"), field, context, response) unless value.is_a?(ObjectType)
          value._graphql_write(field, context, response)
        {% end %}
      {% end %}
    end

    # Writes a scalar by way of its own `to_json`.
    private def self.scalar(type : T.class, value, field : Language::Field, context : Context, response : Response, nullable : Bool) : Bool forall T
      start = response.bytesize
      begin
        response.json { |builder| value.to_json(builder) }
        return true if nullable || response.to_slice[start..] != "null".to_slice
        raise TypeError.new("#{Types.name(T)} must not be null")
      rescue error
        response.truncate(start)
        fail(T, error, field, context, response)
      end
    end

    # The elements of a list, written as `T`.
    private struct Elements(T, V)
      include Sequence

      def initialize(@values : V, @field : Language::Field, @context : Context)
      end

      def size : Int32
        @values.size
      end

      def waits?(index : Int32) : Bool
        true
      end

      def segment(index : Int32) : Int32
        index
      end

      def write_value(index : Int32, response : Response) : Bool
        Output.write(T, @values[index], @field, @context, response)
      end
    end
  end
end
