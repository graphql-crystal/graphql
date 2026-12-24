require "./spec_helper"

module VariablesFixture
  @[GraphQL::Object]
  class Query < GraphQL::BaseQuery
    @[GraphQL::Field]
    def greet(name : String?) : String
      "hello #{name || "nobody"}"
    end

    @[GraphQL::Field]
    def double(n : Int32) : Int32
      n * 2
    end

    @[GraphQL::Field]
    def limit(n : Int32? = 10) : String
      n.inspect
    end

    @[GraphQL::Field]
    def step(n : Int32 = 10) : Int32
      n
    end

    @[GraphQL::Field]
    def matrix(rows : Array(Array(Int32?))) : String
      rows.inspect
    end

    @[GraphQL::Field]
    def filter(filter : Filter) : String
      "#{filter.limit.inspect} #{filter.ids.inspect}"
    end
  end

  @[GraphQL::InputObject]
  class Filter < GraphQL::BaseInputObject
    getter limit : Int32?
    getter ids : Array(Int32)?

    @[GraphQL::Field]
    def initialize(@limit : Int32? = 10, @ids : Array(Int32)? = nil)
    end
  end
end

describe "variables" do
  schema = GraphQL::Schema.new(VariablesFixture::Query.new)

  it "applies the default value from the variable definition" do
    schema.execute(%(query ($name: String = "default") { greet(name: $name) })).should eq (
      {"data" => {"greet" => "hello default"}}
    ).to_json
  end

  it "prefers the provided value over the default" do
    schema.execute(
      %(query ($name: String = "default") { greet(name: $name) }),
      {"name" => JSON::Any.new("sent")}
    ).should eq ({"data" => {"greet" => "hello sent"}}).to_json
  end

  it "treats an omitted nullable variable as null" do
    schema.execute(%(query ($name: String) { greet(name: $name) })).should eq (
      {"data" => {"greet" => "hello nobody"}}
    ).to_json
    schema.execute(%(query ($name: String) { greet(name: $name) }), {} of String => JSON::Any).should eq (
      {"data" => {"greet" => "hello nobody"}}
    ).to_json
  end

  it "accepts an explicit null variable" do
    schema.execute(
      %(query ($name: String) { greet(name: $name) }),
      {"name" => JSON::Any.new(nil)}
    ).should eq ({"data" => {"greet" => "hello nobody"}}).to_json
  end

  it "accepts a null literal for a nullable argument" do
    schema.execute(%({ greet(name: null) })).should eq (
      {"data" => {"greet" => "hello nobody"}}
    ).to_json
  end

  it "rejects an omitted non-null variable" do
    schema.execute(%(query ($n: Int!) { double(n: $n) })).should eq (
      {"errors" => [{"message" => "missing required variable n"}]}
    ).to_json
  end

  it "rejects a null literal for a non-null argument" do
    schema.execute(%({ double(n: null) })).should eq (
      {
        "data"   => nil,
        "errors" => [{"message" => "missing required argument n", "locations" => [{"line" => 1, "column" => 3}], "path" => ["double"]}],
      }
    ).to_json
  end

  it "rejects an integer variable outside the 32-bit range" do
    schema.execute(
      %(query ($n: Int!) { double(n: $n) }),
      {"n" => JSON::Any.new(99_999_999_999_i64)}
    ).should eq (
      {
        "data"   => nil,
        "errors" => [{"message" => "Int cannot represent non 32-bit signed integer value: 99999999999", "locations" => [{"line" => 1, "column" => 20}], "path" => ["double"]}],
      }
    ).to_json
  end

  it "still resolves variables the operation does not declare" do
    schema.execute(%({ double(n: $n) }), {"n" => JSON::Any.new(21_i64)}).should eq (
      {"data" => {"double" => 42}}
    ).to_json
  end

  it "fills in variables at any depth of a list or an input object" do
    schema.execute(
      %(query ($a: Int!, $ids: [Int!]) { matrix(rows: [[1, $a], [$a]]) filter(filter: {ids: [2, $a]}) other: filter(filter: {ids: $ids}) }),
      {"a" => JSON::Any.new(7_i64), "ids" => JSON.parse("[8, 9]")}
    ).should eq (
      {"data" => {"matrix" => "[[1, 7], [7]]", "filter" => "10 [2, 7]", "other" => "10 [8, 9]"}}
    ).to_json
  end

  it "applies an argument's default when its variable is omitted" do
    schema.execute(%(query ($n: Int) { limit(n: $n) step(n: $n) filter(filter: {limit: $n}) })).should eq (
      {"data" => {"limit" => "10", "step" => 10, "filter" => "10 nil"}}
    ).to_json
  end

  it "does not apply a default in place of null" do
    expected = {"data" => {"limit" => "nil", "filter" => "nil nil"}}.to_json
    schema.execute(%({ limit(n: null) filter(filter: {limit: null}) })).should eq expected
    schema.execute(
      %(query ($n: Int) { limit(n: $n) filter(filter: {limit: $n}) }), {"n" => JSON::Any.new(nil)}
    ).should eq expected
    schema.execute(%(query ($n: Int = null) { limit(n: $n) filter(filter: {limit: $n}) })).should eq expected
    # the client's null also wins over the default in the query
    schema.execute(
      %(query ($n: Int = 3) { limit(n: $n) filter(filter: {limit: $n}) }), {"n" => JSON::Any.new(nil)}
    ).should eq expected
  end

  it "treats an omitted variable in a list as null" do
    schema.execute(%(query ($n: Int) { matrix(rows: [[1, $n]]) })).should eq (
      {"data" => {"matrix" => "[[1, nil]]"}}
    ).to_json
  end

  it "rejects null for a non-null variable" do
    expected = {"errors" => [{"message" => "variable n must not be null"}]}.to_json
    schema.execute(%(query ($n: Int!) { limit(n: $n) }), {"n" => JSON::Any.new(nil)}).should eq expected
    schema.execute(%(query ($n: Int! = 5) { limit(n: $n) }), {"n" => JSON::Any.new(nil)}).should eq expected
  end

  it "ignores variables of fragments and operations that do not run" do
    schema.execute(%(
      query A { greet(name: "a") }
      query B($name: String!) { ...F }
      fragment F on Query { greet(name: $name) }
    ), operation_name: "A").should eq ({"data" => {"greet" => "hello a"}}).to_json
  end

  it "reports a variable that is neither declared nor sent, once" do
    schema.execute(%({ a: greet(name: $name) b: greet(name: $name) })).should eq (
      {"errors" => [{"message" => "missing variable name"}]}
    ).to_json
  end
end
