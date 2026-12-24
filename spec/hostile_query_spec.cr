require "./spec_helper"

module HostileQueryFixture
  # An object that contains itself, so nothing but the query ends the response.
  @[GraphQL::Object]
  class Node < GraphQL::BaseObject
    @[GraphQL::Field]
    def name : String
      "node"
    end

    @[GraphQL::Field]
    def child : Node?
      self
    end

    @[GraphQL::Field]
    def children : Array(Node)
      [self, self]
    end
  end

  @[GraphQL::Object]
  class Query < GraphQL::BaseQuery
    @[GraphQL::Field]
    def node : Node
      Node.new
    end

    @[GraphQL::Field]
    def ok : String
      "ok"
    end
  end
end

# Queries that are small, or quick to parse, but expand to something huge.
describe "hostile queries" do
  schema = GraphQL::Schema.new(HostileQueryFixture::Query.new)

  it "reports a fragment that spreads itself below a field" do
    schema.execute(%(
      { node { ...Loop } }
      fragment Loop on Node {
        name
        child { ...Loop }
      }
    )).should eq (
      {
        "data"   => {"node" => {"name" => "node", "child" => {} of String => String}},
        "errors" => [{"message" => "fragment Loop spreads itself", "locations" => [{"line" => 5, "column" => 17}], "path" => ["node", "child", "Loop"]}],
      }
    ).to_json
  end

  it "reports a cycle below fields for every object it was selected on" do
    schema.execute(%(
      { node { ...A } }
      fragment A on Node { children { name ...B } }
      fragment B on Node { child { ...A } }
    )).should eq (
      {
        "data"   => {"node" => {"children" => Array.new(2) { {"name" => "node", "child" => {} of String => String} }}},
        "errors" => [0, 1].map do |i|
          {"message" => "fragment A spreads itself", "locations" => [{"line" => 4, "column" => 36}], "path" => ["node", "children", i, "child", "A"]}
        end,
      }
    ).to_json
  end

  it "follows a fragment once however often it is spread" do
    # 2 ** 40 fields if every spread were followed
    query = String.build do |io|
      io << "{ ...F0 }"
      40.times { |i| io << " fragment F" << i << " on Query { ...F" << i + 1 << " ...F" << i + 1 << " }" }
      io << " fragment F40 on Query { ok }"
    end

    ctx = GraphQL::Context.new
    schema.execute(query, context: ctx).should eq ({"data" => {"ok" => "ok"}}).to_json
    ctx.complexity.should eq Int32::MAX
  end

  it "merges repeated fields without following their fragments twice" do
    query = String.build do |io|
      io << "{ node { ...F0 } }"
      40.times { |i| io << " fragment F" << i << " on Node { child { ...F" << i + 1 << " } child { ...F" << i + 1 << " } }" }
      io << " fragment F40 on Node { name }"
    end

    response = %({"data":{"node":) + %({"child":) * 40 + %({"name":"node"}) + "}" * 40 + "}}"
    schema.execute(query).should eq response
  end

  it "rejects by complexity what expands exponentially, without expanding it" do
    query = String.build do |io|
      io << "{ node { ...F0 } }"
      40.times { |i| io << " fragment F" << i << " on Node { a: child { ...F" << i + 1 << " } b: child { ...F" << i + 1 << " } }" }
      io << " fragment F40 on Node { name }"
    end

    ctx = GraphQL::Context.new
    ctx.max_complexity = 1000
    schema.execute(query, context: ctx).should eq (
      {"errors" => [{"message" => "operation complexity #{Int32::MAX} exceeds the maximum of 1000"}]}
    ).to_json
  end

  it "counts the nesting of expanded fragments toward the depth" do
    query = String.build do |io|
      io << "{ node { ...F0 } }"
      3_000.times { |i| io << " fragment F" << i << " on Node { " << "child { " * 90 << "...F" << i + 1 << " }" * 90 << " }" }
      io << " fragment F3000 on Node { name }"
    end
    schema.execute(query).should eq ({"errors" => [{"message" => "query nesting depth exceeds 100"}]}).to_json

    # a spread counts like the inline fragment it stands for
    {"{ node { ...F } } fragment F on Node { child { name } }", "{ node { ... on Node { child { name } } } }"}.each do |same|
      ctx = GraphQL::Context.new
      ctx.max_depth = 4
      schema.execute(same, context: ctx).should eq ({"data" => {"node" => {"child" => {"name" => "node"}}}}).to_json
      ctx = GraphQL::Context.new
      ctx.max_depth = 3
      schema.execute(same, context: ctx).should eq ({"errors" => [{"message" => "query nesting depth exceeds 3"}]}).to_json
    end
  end

  it "checks the depth of a fragment wherever it is spread" do
    # the first spread fits, the second one does not
    query = "{ node { ...F child { child { ...F } } } } fragment F on Node { child { child { name } } }"
    ctx = GraphQL::Context.new
    ctx.max_depth = 6
    schema.execute(query, context: ctx).should eq ({"errors" => [{"message" => "query nesting depth exceeds 6"}]}).to_json
    ctx = GraphQL::Context.new
    ctx.max_depth = 7
    JSON.parse(schema.execute(query, context: ctx))["errors"]?.should be_nil
  end

  it "survives long chains of fragments" do
    query = String.build do |io|
      io << "{ ...F0 }"
      50_000.times { |i| io << " fragment F" << i << " on Query { ...F" << i + 1 << " }" }
      io << " fragment F50000 on Query { ok }"
    end
    schema.execute(query).should eq ({"errors" => [{"message" => "query nesting depth exceeds 100"}]}).to_json
  end

  it "takes time proportional to the number of selections" do
    aliases = "{ " + (0...20_000).join(" ") { |i| "a#{i}: ok" } + " }"
    JSON.parse(schema.execute(aliases))["data"].as_h.size.should eq 20_000

    repeats = "{ " + (0...20_000).join(" ") { |i| "node { a#{i}: name }" } + " }"
    JSON.parse(schema.execute(repeats))["data"]["node"].as_h.size.should eq 20_000
  end

  it "compares the arguments of repeated fields in any order" do
    arguments = Array.new(20_000) { |i| "a#{i}: 1" }
    started = Time.utc
    schema.execute("{ ok(#{arguments.join(" ")}) ok(#{arguments.reverse.join(" ")}) }")
      .should contain "unknown argument a0 on field ok"
    # quadratic, it takes several seconds
    (Time.utc - started).should be < 1.second
  end
end
