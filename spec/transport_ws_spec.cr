require "./spec_helper"
require "http/server"
require "../src/graphql/transport/ws"

module TransportFixture
  # Lets the specs decide when a `gated` field resolves.
  GATE = Channel(Nil).new

  class_property executed = [] of String

  @[GraphQL::Object]
  class Query < GraphQL::BaseQuery
    @[GraphQL::Field]
    def ok : String
      "ok"
    end

    @[GraphQL::Field]
    def boom : String?
      raise "boom"
    end

    @[GraphQL::Field]
    def echo(n : Int32 = 1) : Int32
      n
    end

    @[GraphQL::Field]
    def gated : String
      GATE.receive
      "open"
    end
  end

  @[GraphQL::Object]
  class Mutation < GraphQL::BaseMutation
    @[GraphQL::Field]
    def record(text : String) : String
      TransportFixture.executed << text
      text
    end
  end

  # Lets exceptions bubble up instead of reporting them in the response.
  class RaisingContext < GraphQL::Context
    def handle_exception(ex : ::Exception) : String?
      raise ex
    end
  end
end

# Collects messages from a client socket and waits for them.
private class Client
  getter messages = [] of JSON::Any
  getter close_code : Int32? = nil
  getter close_reason = ""
  @socket : HTTP::WebSocket

  # Connects and completes the handshake.
  def self.ready(port : Int32) : Client
    client = new(port)
    client.send({type: "connection_init"})
    client.await(1)
    client
  end

  def initialize(port : Int32)
    @socket = HTTP::WebSocket.new("ws://127.0.0.1:#{port}/graphql")
    @socket.on_message { |m| @messages << JSON.parse(m) }
    @socket.on_close { |code, reason| @close_code, @close_reason = code.to_i, reason }
    spawn { @socket.run }
  end

  def send(message)
    @socket.send(message.to_json)
  end

  def send_raw(message : String | Bytes)
    @socket.send(message)
  end

  def subscribe(id : String, query : String, **payload)
    send({id: id, type: "subscribe", payload: payload.merge({query: query})})
  end

  # A ping in two frames, which the protocol does not allow.
  def send_broken_ping
    @socket.@ws.send("x".to_slice, HTTP::WebSocket::Protocol::Opcode::PING, HTTP::WebSocket::Protocol::Flags::None)
  end

  def types(id : String) : Array(String)
    @messages.select { |m| m["id"]? == id }.map(&.["type"].as_s)
  end

  # Polls up to two seconds, in 5 ms steps.
  def self.wait_until(&) : Nil
    400.times do
      return if yield
      sleep 5.milliseconds
    end
  end

  def await(count : Int32) : Array(JSON::Any)
    Client.wait_until { @messages.size >= count }
    @messages.size.should be >= count
    @messages
  end

  def await_close : Int32
    Client.wait_until { !@close_code.nil? }
    @close_code || raise("the socket did not close")
  end

  def close
    @socket.close
  end
end

# Serves `schema` on a port of its own.
private def serve(schema : GraphQL::Schema, &context : -> GraphQL::Context) : Int32
  server = HTTP::Server.new([
    HTTP::WebSocketHandler.new do |socket, _http|
      GraphQL::Transport::WebSocket.new(schema, socket) { context.call }
    end,
  ])
  port = server.bind_unused_port("127.0.0.1").port
  spawn { server.listen }
  port
end

# For fibers that are expected to end with an exception, which Crystal prints.
private def without_stderr(&)
  original = STDERR.dup
  File.open(File::NULL, "w") { |null| STDERR.reopen(null) }
  yield
ensure
  STDERR.reopen(original) if original
end

private MESSAGE_ADDED = "subscription { messageAdded { text } }"

describe GraphQL::Transport::WebSocket do
  schema = GraphQL::Schema.new(SubscriptionFixture::Query.new, SubscriptionFixture::Mutation.new, SubscriptionFixture::Subscription.new)
  # Subprotocol negotiation (`HTTP::WebSocketHandler.new([PROTOCOL])`) needs
  # Crystal 1.20; the handler is created without it so the suite runs on the
  # oldest supported compiler. The client here does not request one.
  server = HTTP::Server.new([
    HTTP::WebSocketHandler.new do |socket, _http|
      GraphQL::Transport::WebSocket.new(schema, socket)
    end,
  ])
  port = server.bind_unused_port("127.0.0.1").port
  spawn { server.listen }

  it "acknowledges the connection and answers pings" do
    client = Client.new(port)
    client.send({type: "connection_init"})
    client.send({type: "ping"})
    messages = client.await(2)
    messages[0]["type"].should eq "connection_ack"
    messages[1]["type"].should eq "pong"
    client.close
  end

  it "streams a subscription and completes when the source closes" do
    client = Client.new(port)
    client.send({type: "connection_init"})
    client.send({id: "1", type: "subscribe", payload: {query: "subscription { countdown(from: 2) }"}})
    messages = client.await(4)
    messages[1].should eq JSON.parse(%({"id":"1","type":"next","payload":{"data":{"countdown":2}}}))
    messages[2].should eq JSON.parse(%({"id":"1","type":"next","payload":{"data":{"countdown":1}}}))
    messages[3].should eq JSON.parse(%({"id":"1","type":"complete"}))
    client.close
  end

  it "executes queries and mutations once" do
    client = Client.new(port)
    client.send({type: "connection_init"})
    client.send({id: "q", type: "subscribe", payload: {query: "{ ok }"}})
    messages = client.await(3)
    messages[1].should eq JSON.parse(%({"id":"q","type":"next","payload":{"data":{"ok":"ok"}}}))
    messages[2].should eq JSON.parse(%({"id":"q","type":"complete"}))
    client.close
  end

  it "stops a subscription when the client completes it" do
    before = SubscriptionFixture::MESSAGES.size

    client = Client.new(port)
    client.send({type: "connection_init"})
    client.send({id: "s", type: "subscribe", payload: {query: "subscription { messageAdded { text } }"}})
    client.await(1)
    Client.wait_until { SubscriptionFixture::MESSAGES.size == before + 1 }
    SubscriptionFixture::MESSAGES.size.should eq before + 1

    client.send({id: "s", type: "complete"})
    Client.wait_until { SubscriptionFixture::MESSAGES.size == before }
    SubscriptionFixture::MESSAGES.size.should eq before

    schema.execute(%(mutation { post(text: "after") }))
    sleep 20.milliseconds
    client.messages.map(&.["type"]).should eq ["connection_ack"]
    client.close
  end

  it "reports a subscription that cannot start as an error message" do
    client = Client.new(port)
    client.send({type: "connection_init"})
    client.send({id: "e", type: "subscribe", payload: {query: "subscription { countdown }"}})
    messages = client.await(2)
    messages[1]["type"].should eq "error"
    messages[1]["payload"][0]["message"].should eq "missing required argument from"
    client.close
  end

  it "closes the socket when subscribing before connection_init" do
    client = Client.new(port)
    client.send({id: "1", type: "subscribe", payload: {query: "{ ok }"}})
    client.await_close.should eq 4401
  end

  it "closes the socket on a duplicate subscription id" do
    client = Client.new(port)
    client.send({type: "connection_init"})
    client.send({id: "d", type: "subscribe", payload: {query: "subscription { messageAdded { text } }"}})
    client.send({id: "d", type: "subscribe", payload: {query: "subscription { messageAdded { text } }"}})
    client.await_close.should eq 4409
  end

  it "ends every subscription when a message is malformed" do
    {
      "[]", "1", "null", "{",
      %({"type":"nope"}),
      %({"type":"complete"}),
      %({"type":"subscribe","payload":{"query":"{ ok }"}}),
      %({"id":"x","type":"subscribe"}),
      %({"id":"x","type":"subscribe","payload":null}),
      %({"id":"x","type":"subscribe","payload":"x"}),
      %({"id":"x","type":"subscribe","payload":{"query":1}}),
      %({"id":"x","type":"subscribe","payload":{"query":"{ ok }","variables":[1]}}),
      %({"id":"x","type":"subscribe","payload":{"query":"{ ok }","operationName":1}}),
      %({"type":"ping"}).to_slice,
    }.each do |message|
      before = SubscriptionFixture::MESSAGES.size
      client = Client.ready(port)
      client.subscribe("a", MESSAGE_ADDED)
      client.subscribe("b", MESSAGE_ADDED)
      Client.wait_until { SubscriptionFixture::MESSAGES.size == before + 2 }
      client.send_raw(message)
      client.await_close.should eq 4400
      Client.wait_until { SubscriptionFixture::MESSAGES.size == before }
      SubscriptionFixture::MESSAGES.size.should eq before
    end
  end

  it "rejects text that is not UTF-8" do
    client = Client.ready(port)
    client.send_raw(String.new(%({"type":"ping","payload":{"a":"\xE9"}}).to_slice))
    client.await_close.should eq 1007
  end

  it "ends every subscription when the client violates the WebSocket protocol" do
    before = SubscriptionFixture::MESSAGES.size
    client = Client.ready(port)
    client.subscribe("a", MESSAGE_ADDED)
    Client.wait_until { SubscriptionFixture::MESSAGES.size == before + 1 }
    client.send_broken_ping
    client.close
    Client.wait_until { SubscriptionFixture::MESSAGES.size == before }
    SubscriptionFixture::MESSAGES.size.should eq before
  end

  it "accepts null in place of variables and operation name" do
    client = Client.ready(port)
    client.subscribe("1", "{ ok }", variables: nil, operationName: nil)
    client.await(3)[1]["payload"].should eq JSON.parse(%({"data":{"ok":"ok"}}))
    client.close
  end

  it "sends nothing after an error" do
    client = Client.ready(port)
    client.subscribe("e", "subscription { countdown }")
    client.subscribe("q", "{ ok")
    client.subscribe("v", "query ($a: Int!) { ok }")
    client.subscribe("last", "{ ok }")
    client.await(6)
    client.types("e").should eq ["error"]
    # requests that cannot be executed are errors for queries as well
    client.types("q").should eq ["error"]
    client.types("v").should eq ["error"]
    client.types("last").should eq ["next", "complete"]
    # and the id can be used again
    client.subscribe("e", "{ ok }")
    client.await(8)
    client.types("e").should eq ["error", "next", "complete"]
    client.close
  end

  it "keeps a new subscription apart from a completed one with the same id" do
    before = SubscriptionFixture::MESSAGES.size
    client = Client.ready(port)
    client.subscribe("1", MESSAGE_ADDED)
    Client.wait_until { SubscriptionFixture::MESSAGES.size == before + 1 }

    20.times do
      client.send({id: "1", type: "complete"})
      client.subscribe("1", MESSAGE_ADDED)
    end
    client.send({type: "ping"})
    client.await(2)
    Client.wait_until { SubscriptionFixture::MESSAGES.size == before + 1 }

    schema.execute(%(mutation { post(text: "hi") }))
    client.await(3)
    client.types("1").should eq ["next"]
    client.close
    Client.wait_until { SubscriptionFixture::MESSAGES.size == before }
    SubscriptionFixture::MESSAGES.size.should eq before
  end

  it "keeps the reason of a close within the limit of the protocol" do
    client = Client.ready(port)
    2.times { client.subscribe("é" * 200, MESSAGE_ADDED) }
    client.await_close.should eq 4409
    client.close_reason.should start_with "Subscriber for éé"
    client.close_reason.bytesize.should be <= 123
    client.close_reason.valid_encoding?.should be_true
  end

  it "serves other messages while an operation runs" do
    port = serve(GraphQL::Schema.new(TransportFixture::Query.new)) { GraphQL::Context.new }
    client = Client.ready(port)
    client.subscribe("slow", "{ gated }")
    client.send({type: "ping"})
    client.subscribe("fast", "{ ok }")
    client.await(4).map(&.["type"]).should eq ["connection_ack", "pong", "next", "complete"]
    TransportFixture::GATE.send(nil)
    client.await(6)
    client.types("slow").should eq ["next", "complete"]

    # the client loses interest: the result is not sent
    client.subscribe("dropped", "{ gated }")
    client.send({id: "dropped", type: "complete"})
    client.send({type: "ping"})
    client.await(7)
    TransportFixture::GATE.send(nil)
    client.subscribe("fast", "{ ok }")
    client.await(9)
    client.types("dropped").should be_empty

    # an id is taken as long as its operation runs, whatever its type
    client.subscribe("slow", "{ gated }")
    client.subscribe("slow", "{ ok }")
    client.await_close.should eq 4409
    TransportFixture::GATE.send(nil)
  end

  it "answers any number of queries sent at once" do
    port = serve(GraphQL::Schema.new(TransportFixture::Query.new)) { GraphQL::Context.new }
    client = Client.ready(port)
    count = GraphQL::Transport::WebSocket::MAX_EXECUTING * 3
    count.times { |i| client.subscribe(i.to_s, "query ($n: Int!) { echo(n: $n) }", variables: {n: i}) }
    messages = client.await(1 + 2 * count)
    messages.compact_map { |m| m.dig?("payload", "data", "echo").try(&.as_i) }.sort!.should eq (0...count).to_a
    client.close
  end

  it "does not execute messages that arrive after the connection was closed" do
    TransportFixture.executed.clear
    port = serve(GraphQL::Schema.new(TransportFixture::Query.new, TransportFixture::Mutation.new)) { GraphQL::Context.new }
    client = Client.ready(port)
    client.subscribe("before", %(mutation { record(text: "before") }))
    client.await(3)
    client.send({type: "nope"})
    client.subscribe("after", %(mutation { record(text: "after") }))
    client.await_close.should eq 4400
    sleep 20.milliseconds
    TransportFixture.executed.should eq ["before"]
  end

  it "closes the connection when an operation lets an exception escape" do
    without_stderr do
      before = SubscriptionFixture::MESSAGES.size
      contexts = 0
      port = serve(schema) { (contexts += 1) > 1 ? raise("no context") : GraphQL::Context.new }
      client = Client.ready(port)
      client.subscribe("s", MESSAGE_ADDED)
      Client.wait_until { SubscriptionFixture::MESSAGES.size == before + 1 }
      client.subscribe("q", "{ ok }")
      client.await_close.should eq 4500
      Client.wait_until { SubscriptionFixture::MESSAGES.size == before }
      SubscriptionFixture::MESSAGES.size.should eq before

      port = serve(GraphQL::Schema.new(TransportFixture::Query.new)) { TransportFixture::RaisingContext.new }
      client = Client.ready(port)
      client.subscribe("q", "{ boom }")
      client.await_close.should eq 4500
    end
  end

  it "allows subscriptions as deep as the context does" do
    port = serve(schema) do
      context = GraphQL::Context.new
      context.max_depth = 300
      context
    end
    client = Client.ready(port)
    client.subscribe("1", "subscription { " + "... { " * 150 + "countdown(from: 1)" + " }" * 150 + " }")
    client.await(3)[1]["payload"].should eq JSON.parse(%({"data":{"countdown":1}}))
    client.close
  end
end
