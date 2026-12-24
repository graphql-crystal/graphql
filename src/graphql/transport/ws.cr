require "http/web_socket"
require "../../graphql"

class HTTP::WebSocket
  # :nodoc:
  # Called when `run` is over, for whatever reason. `on_close` does not cover
  # the cases in which the standard library itself ends the connection: a peer
  # that violates the WebSocket protocol, and a callback that raises.
  def _graphql_on_finish(&@_graphql_on_finish : ->)
  end

  def run : Nil
    previous_def
  ensure
    @_graphql_on_finish.try &.call
  end
end

module GraphQL::Transport
  # Serves a schema over a WebSocket with the `graphql-transport-ws`
  # protocol used by graphql-ws, Apollo Client, urql and Relay. Not
  # required by `require "graphql"`; load it with
  # `require "graphql/transport/ws"`.
  #
  # Hand each accepted socket to a new instance. The block builds the
  # `GraphQL::Context` for every operation on the connection:
  #
  # ```
  # handler = HTTP::WebSocketHandler.new([GraphQL::Transport::WebSocket::PROTOCOL]) do |socket, http|
  #   GraphQL::Transport::WebSocket.new(schema, socket) { MyContext.new(http.request) }
  # end
  # ```
  #
  # Subscriptions stream until the client sends `complete` or disconnects.
  # Queries and mutations sent over the socket are executed once and
  # answered with `next` and `complete`. Every operation runs in its own
  # fiber, so a slow one does not hold up the others.
  #
  # An exception that escapes an operation, because the block or
  # `Context#handle_exception` raised it, closes the connection with code 4500.
  class WebSocket
    PROTOCOL = "graphql-transport-ws"

    # What writing to a connection that is gone raises.
    {% if flag?(:without_openssl) %}
      private alias Disconnected = IO::Error
    {% else %}
      private alias Disconnected = IO::Error | OpenSSL::SSL::Error
    {% end %}

    # How many operations of one connection may execute at the same time, not
    # counting subscriptions that have started. The connection is not read
    # while there is no room, so a client cannot ask for results faster than
    # it accepts them.
    MAX_EXECUTING = 100

    # An operation the client started and that has not ended yet.
    private class Operation
      getter id : String
      property subscription : GraphQL::Subscription?

      def initialize(@id)
      end

      def message(type : String, payload : String? = nil) : String
        String.build do |io|
          io << %({"id":)
          @id.to_json(io)
          io << %(,"type":") << type << '"'
          io << %(,"payload":) << payload if payload
          io << '}'
        end
      end
    end

    @acked = false

    def initialize(@schema : GraphQL::Schema, @socket : HTTP::WebSocket, &@context : -> GraphQL::Context)
      @operations = {} of String => Operation
      # guards `@operations`, never held while waiting for anything else
      @state = Mutex.new
      # held while writing to the socket
      @write = Mutex.new
      @executing = Channel(Nil).new(MAX_EXECUTING)

      @socket.on_message { |message| handle(message) }
      @socket.on_binary { fail(4400, "Invalid message") }
      # the socket answers by itself after this returns, in between messages
      @socket.on_ping { @write.synchronize { } }
      @socket.on_close { close_all }
      @socket._graphql_on_finish { close_all }
    end

    def self.new(schema : GraphQL::Schema, socket : HTTP::WebSocket)
      new(schema, socket) { GraphQL::Context.new }
    end

    private def handle(raw : String) : Nil
      # after a close, messages keep coming in until the peer closes as well
      return if @socket.closed?
      return fail(1007, "Invalid UTF-8") unless raw.valid_encoding?

      message = parse(raw) || return fail(4400, "Invalid message")
      type = message["type"]?.try(&.as_s?)

      case type
      when "connection_init"
        return fail(4429, "Too many initialisation requests") if @acked
        @acked = true
        write { @socket.send(%({"type":"connection_ack"})) }
      when "ping"
        write { @socket.send(%({"type":"pong"})) }
      when "pong"
        # keep-alive reply, nothing to do
      when "subscribe"
        return fail(4401, "Unauthorized") unless @acked
        subscribe(message)
      when "complete"
        id = message["id"]?.try(&.as_s?) || return fail(4400, "Missing id")
        @state.synchronize { @operations.delete(id) }.try &.subscription.try &.close
      else
        fail(4400, "Unknown message type #{type.inspect}")
      end
    end

    private def parse(raw : String) : Hash(String, JSON::Any)?
      JSON.parse(raw).as_h?
    rescue JSON::ParseException
      nil
    end

    private def subscribe(message : Hash(String, JSON::Any)) : Nil
      id = message["id"]?.try(&.as_s?) || return fail(4400, "Missing id")
      payload = message["payload"]?.try(&.as_h?) || return fail(4400, "Missing payload")
      query = payload["query"]?.try(&.as_s?) || return fail(4400, "Missing query")
      variables = optional(payload, "variables")
      return fail(4400, "Invalid variables") if variables && !variables.as_h?
      operation_name = optional(payload, "operationName")
      return fail(4400, "Invalid operationName") if operation_name && !operation_name.as_s?

      operation = Operation.new(id)
      added = @state.synchronize do
        next false if @operations.has_key?(id)
        @operations[id] = operation
        true
      end
      return fail(4409, "Subscriber for #{id} already exists") unless added

      @executing.send(nil)
      spawn { run(operation, query, variables.try(&.as_h?), operation_name.try(&.as_s?)) }
    end

    # A value of the payload that clients may send as null as well as omit.
    private def optional(payload : Hash(String, JSON::Any), name : String) : JSON::Any?
      value = payload[name]?
      value unless value && value.raw.nil?
    end

    private def run(operation : Operation, query : String, variables : Hash(String, JSON::Any)?, operation_name : String?) : Nil
      subscription = begin
        execute(operation, query, variables, operation_name)
      ensure
        @executing.receive
      end

      stream(operation, subscription) if subscription
    rescue ex
      fail(4500, "Internal server error")
      raise ex
    end

    # Answers a query or a mutation. Returns the subscription if the request
    # started one.
    private def execute(operation : Operation, query : String, variables : Hash(String, JSON::Any)?, operation_name : String?) : GraphQL::Subscription?
      case result = @schema._graphql_run(query, variables, operation_name, @context.call)
      when GraphQL::Subscription
        return result
      when String
        reply(operation, "next", result)
        reply(operation, "complete")
      else
        reply(operation, "error", result.to_json)
      end
      nil
    end

    private def stream(operation : Operation, subscription : GraphQL::Subscription) : Nil
      started = @state.synchronize do
        operation.subscription = subscription
        active?(operation)
      end
      # completed by the client, or the connection is gone, while it started
      return subscription.close unless started

      while response = subscription.receive?
        if response.starts_with?(%({"errors":))
          # the stream has failed, as opposed to one event
          reply(operation, "error", response[%({"errors":).size..-2])
        else
          reply(operation, "next", response)
        end
      end

      reply(operation, "complete")
    end

    # Sends a message about `operation` unless it has ended. Any type but
    # `next` ends it, and frees its id for the client to use again.
    private def reply(operation : Operation, type : String, payload : String? = nil) : Nil
      write do
        active = @state.synchronize do
          active?(operation).tap { |yes| @operations.delete(operation.id) if yes && type != "next" }
        end
        @socket.send(operation.message(type, payload)) if active
      end
    end

    # Whether `operation` has not ended; its id may belong to another one by
    # now. Called with `@state` locked.
    private def active?(operation : Operation) : Bool
      @operations[operation.id]?.same?(operation)
    end

    private def write(&) : Nil
      @write.synchronize { yield }
    rescue Disconnected
      close_all
    end

    private def fail(code : Int32, reason : String) : Nil
      close_all
      # a close frame has room for a reason of 123 bytes
      write { @socket.close(code, reason.byte_slice(0, 123).scrub("")) }
    end

    private def close_all : Nil
      operations = @state.synchronize do
        @operations.values.tap { @operations.clear }
      end
      operations.each &.subscription.try &.close
    end
  end
end
