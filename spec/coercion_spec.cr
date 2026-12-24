require "./spec_helper"

module CoercionFixture
  # Any JSON value
  @[GraphQL::Scalar(name: "JSON")]
  record Json, value : JSON::Any do
    include GraphQL::ScalarType

    def self.from_json(string_or_io)
      new(JSON.parse(string_or_io))
    end

    def to_json(builder)
      value.to_json(builder)
    end
  end

  @[GraphQL::Enum]
  enum Mode
    Read
    ReadOnly
    READ # ameba:disable Lint/EnumMemberNameConflict
  end

  @[GraphQL::Enum]
  @[Flags]
  enum Permission
    View
    Edit
  end

  @[GraphQL::Object]
  class Query < GraphQL::BaseQuery
    @[GraphQL::Field]
    def id(id : GraphQL::Scalars::ID) : String
      id.value
    end

    @[GraphQL::Field]
    def int(n : Int32) : Int32
      n
    end

    @[GraphQL::Field]
    def float(f : Float64) : Float64
      f
    end

    @[GraphQL::Field]
    def big(b : GraphQL::Scalars::BigInt) : String
      b.value.to_s
    end

    @[GraphQL::Field]
    def strings(list : Array(String)) : String
      list.join(",")
    end

    @[GraphQL::Field]
    def maybe_strings(list : Array(String?)) : String
      list.map(&.inspect).join(",")
    end

    @[GraphQL::Field]
    def small(f : Float32) : Float32
      f
    end

    @[GraphQL::Field]
    def json(value : Json) : Json
      value
    end

    @[GraphQL::Field]
    def maybe_json(value : Json?) : Json?
      value
    end

    @[GraphQL::Field]
    def mode(mode : Mode) : Mode
      mode
    end

    @[GraphQL::Field]
    def permission(value : Int32) : Permission?
      Permission.new(value)
    end

    @[GraphQL::Field]
    def matrix(rows : Array(Array(Int32))) : Int32
      rows.sum(&.sum)
    end
  end
end

describe "input coercion" do
  schema = GraphQL::Schema.new(CoercionFixture::Query.new)

  it "accepts an integer literal for ID" do
    schema.execute(%({ id(id: 4) })).should eq ({"data" => {"id" => "4"}}).to_json
  end

  it "accepts an integer variable for ID" do
    schema.execute(%(query ($id: ID!) { id(id: $id) }), {"id" => JSON::Any.new(4_i64)}).should eq (
      {"data" => {"id" => "4"}}
    ).to_json
  end

  it "accepts a string for ID" do
    schema.execute(%({ id(id: "abc") })).should eq ({"data" => {"id" => "abc"}}).to_json
  end

  it "rejects an integer literal outside the 32-bit range for Int" do
    schema.execute(%({ int(n: 99999999999) })).should eq (
      {
        "data"   => nil,
        "errors" => [{"message" => "Int cannot represent non 32-bit signed integer value: 99999999999", "locations" => [{"line" => 1, "column" => 3}], "path" => ["int"]}],
      }
    ).to_json
  end

  it "widens a large integer literal to Float" do
    schema.execute(%({ float(f: 99999999999) })).should eq ({"data" => {"float" => 99999999999.0}}).to_json
  end

  it "passes large integer literals to BigInt" do
    schema.execute(%({ big(b: 123456789012345678901234567890) })).should eq (
      {"data" => {"big" => "123456789012345678901234567890"}}
    ).to_json
  end

  it "passes large integer variables to BigInt" do
    schema.execute(%(query ($b: BigInt!) { big(b: $b) }), {"b" => JSON::Any.new(99_999_999_999_i64)}).should eq (
      {"data" => {"big" => "99999999999"}}
    ).to_json
  end

  it "still accepts strings for BigInt" do
    schema.execute(%({ big(b: "123456789012345678901234567890") })).should eq (
      {"data" => {"big" => "123456789012345678901234567890"}}
    ).to_json
  end

  it "coerces a single value to a one-element list" do
    schema.execute(%({ strings(list: "one") })).should eq ({"data" => {"strings" => "one"}}).to_json
    schema.execute(%({ matrix(rows: 5) })).should eq ({"data" => {"matrix" => 5}}).to_json
  end

  it "names the argument when a list element has the wrong type" do
    schema.execute(%({ strings(list: ["a", 1]) })).should eq (
      {
        "data"   => nil,
        "errors" => [{"message" => "bad type for argument list", "locations" => [{"line" => 1, "column" => 3}], "path" => ["strings"]}],
      }
    ).to_json
  end

  it "rejects null elements in a list of non-null values" do
    schema.execute(%({ strings(list: ["a", null]) })).should eq (
      {
        "data"   => nil,
        "errors" => [{"message" => "bad type for argument list", "locations" => [{"line" => 1, "column" => 3}], "path" => ["strings"]}],
      }
    ).to_json
  end

  it "accepts null elements in a list of nullable values" do
    schema.execute(%({ maybeStrings(list: ["a", null]) })).should eq (
      {"data" => {"maybeStrings" => %("a",nil)}}
    ).to_json
    schema.execute(%(query ($l: [String]!) { maybeStrings(list: $l) }), {"l" => JSON.parse(%(["a", null]))}).should eq (
      {"data" => {"maybeStrings" => %("a",nil)}}
    ).to_json
  end

  it "accepts an integer of any size for ID" do
    schema.execute(%({ id(id: 123456789012345678901234567890) })).should eq (
      {"data" => {"id" => "123456789012345678901234567890"}}
    ).to_json
    schema.execute(%({ id(id: 1.5) })).should contain "ID must be a String or an Int"
  end

  it "supports Float32 without making up digits" do
    schema.document.to_s.should contain "small(f: Float!): Float!"
    schema.execute(%({ small(f: 0.1) other: small(f: 2) })).should eq %({"data":{"small":0.1,"other":2.0}})
  end

  it "passes every kind of value to a custom scalar" do
    schema.execute(%({
      a: json(value: true)
      b: json(value: [1, "x", null, 2.5])
      c: json(value: {a: {b: [RED]}, c: 99999999999})
    })).should eq %({"data":{"a":true,"b":[1,"x",null,2.5],"c":{"a":{"b":["RED"]},"c":99999999999}}})

    schema.execute(
      %(query ($v: JSON!, $n: Int, $omitted: Int) { json(value: $v) nested: json(value: {n: $n, o: $omitted}) }),
      {"v" => JSON.parse(%({"a": [true, {"b": null}]})), "n" => JSON::Any.new(1_i64)}
    ).should eq %({"data":{"json":{"a":[true,{"b":null}]},"nested":{"n":1}}})
  end

  it "does not accept a null that a scalar writes for a field that must not be null" do
    schema.execute(%({ maybeJson(value: [null]) none: maybeJson(value: null) })).should eq %({"data":{"maybeJson":[null],"none":null}})

    value = {"v" => JSON.parse(%({"a": null}))}
    schema.execute(%(query ($v: JSON!) { json(value: $v) }), value).should eq %({"data":{"json":{"a":null}}})
  end

  it "prefers the enum value of the exact name" do
    schema.execute(%({ a: mode(mode: Read) b: mode(mode: READ) c: mode(mode: ReadOnly) d: mode(mode: read_only) })).should eq (
      {"data" => {"a" => "Read", "b" => "READ", "c" => "ReadOnly", "d" => "ReadOnly"}}
    ).to_json
    schema.execute(%({ mode(mode: Write) })).should eq (
      {
        "data"   => nil,
        "errors" => [{"message" => "Unknown enum Mode value: Write", "locations" => [{"line" => 1, "column" => 3}], "path" => ["mode"]}],
      }
    ).to_json
  end

  it "reports enum values the schema has no name for" do
    schema.execute(%({ a: permission(value: 1) b: permission(value: 3) c: permission(value: 8) })).should eq (
      {
        "data"   => {"a" => "View", "b" => "All", "c" => nil},
        "errors" => [{"message" => "Permission has no name for the value 8", "locations" => [{"line" => 1, "column" => 51}], "path" => ["c"]}],
      }
    ).to_json
  end
end
