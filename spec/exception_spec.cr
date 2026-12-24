require "./spec_helper"

module ExceptionFixture
  class Unauthorized < Exception
  end

  @[GraphQL::Object]
  class Node < GraphQL::BaseObject
    @[GraphQL::Field]
    def child : Node?
      Node.new
    end

    @[GraphQL::Field]
    def children : Array(Node)
      [Node.new, Node.new]
    end

    @[GraphQL::Field]
    def secret : String
      raise Unauthorized.new
    end

    @[GraphQL::Field]
    def nan : Float64
      Float64::NAN
    end
  end

  @[GraphQL::Object]
  class Query < GraphQL::BaseQuery
    @[GraphQL::Field]
    def err : String?
      raise "foo"
    end

    @[GraphQL::Field]
    def node : Node?
      Node.new
    end
  end

  class SilentContext < GraphQL::Context
    def handle_exception(ex : Exception) : String?
    end
  end

  # remembers what it was called with and raises something else
  class RaisingContext < GraphQL::Context
    getter exceptions = [] of Exception

    def handle_exception(ex : Exception) : String?
      exceptions << ex
      raise "service unavailable"
    end
  end

  class Context < GraphQL::Context
    def handle_exception(ex : Exception) : String?
      "handled"
    end
  end
end

describe Exception do
  it "handles exception" do
    GraphQL::Schema.new(ExceptionFixture::Query.new).execute(
      %(
        {
          err
        }
      ),
      context: ExceptionFixture::Context.new
    ).should eq (
      {
        "data"   => {"err" => nil},
        "errors" => [
          {
            "message"   => "handled",
            "locations" => [{"line" => 3, "column" => 11}],
            "path"      => ["err"],
          },
        ],
      }
    ).to_json
  end

  schema = GraphQL::Schema.new(ExceptionFixture::Query.new)

  # sequential and concurrent
  {0, 8}.each do |max_concurrency|
    it "reports an exception without a message by its class (#{max_concurrency} fibers)" do
      context = GraphQL::Context.new
      context.max_concurrency = max_concurrency
      schema.execute("{ node { child { secret } } }", context: context).should eq (
        {
          "data"   => {"node" => {"child" => nil}},
          "errors" => [{"message" => "ExceptionFixture::Unauthorized", "locations" => [{"line" => 1, "column" => 18}], "path" => ["node", "child", "secret"]}],
        }
      ).to_json
    end

    it "does not report what the context returns no message for (#{max_concurrency} fibers)" do
      context = ExceptionFixture::SilentContext.new
      context.max_concurrency = max_concurrency
      schema.execute("{ err node { secret } }", context: context).should eq %({"data":{"err":null,"node":null}})
    end

    it "passes every error to the context, also those of the library (#{max_concurrency} fibers)" do
      context = ExceptionFixture::Context.new
      context.max_concurrency = max_concurrency
      response = JSON.parse(schema.execute("{ node { nan } err { x } nope }", context: context))
      response["data"].should eq({"node" => nil, "err" => nil, "nope" => nil})
      response["errors"].as_a.map(&.["message"]).should eq ["handled", "handled", "handled"]
    end

    it "lets an exception of the context out of execute at once (#{max_concurrency} fibers)" do
      context = ExceptionFixture::RaisingContext.new
      context.max_concurrency = max_concurrency
      expect_raises(Exception, "service unavailable") do
        schema.execute("{ node { child { child { secret } } } }", context: context)
      end
      context.exceptions.map(&.class).should eq [ExceptionFixture::Unauthorized]
    end
  end
end
