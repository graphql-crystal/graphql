require "./spec_helper"

module SchemaTypesFixture
  @[GraphQL::Enum]
  enum Color
    Red
    Green
  end

  @[GraphQL::InputObject]
  class Point < GraphQL::BaseInputObject
    getter x : Int32

    @[GraphQL::Field]
    def initialize(@x : Int32)
    end
  end

  @[GraphQL::Object]
  class Cell < GraphQL::BaseObject
    @[GraphQL::Field]
    getter x = 1
  end

  @[GraphQL::Interface]
  module Node
    @[GraphQL::Field]
    abstract def id : String
  end

  # joins `Node` for everything that includes it
  @[GraphQL::Interface]
  module Entity
    include Node

    @[GraphQL::Field]
    abstract def name : String

    # the types that join do not mention this one
    @[GraphQL::Field]
    def label : String
      "#{name} (#{id})"
    end
  end

  @[GraphQL::Union]
  module Result
  end

  # not a GraphQL type itself
  module Searchable
    include Result
  end

  # comes before the types that join `Node` by way of `Entity`
  @[GraphQL::Object]
  class Address < GraphQL::BaseObject
    include Node

    @[GraphQL::Field]
    getter city = "Zagreb"

    def id : String
      "address"
    end
  end

  @[GraphQL::Object]
  class Person < GraphQL::BaseObject
    include Entity
    include Searchable

    @[GraphQL::Field]
    getter name : String

    @[GraphQL::Field]
    getter address = Address.new

    def initialize(@name)
    end

    @[GraphQL::Field]
    def id : String
      name.downcase
    end
  end

  # what a cache or an ORM might return in place of the type itself
  class CachedPerson < Person
  end

  @[GraphQL::Object]
  class Company < GraphQL::BaseObject
    include Entity
    include Result

    @[GraphQL::Field]
    def id : String
      "acme"
    end

    @[GraphQL::Field]
    def name : String
      "ACME"
    end
  end

  # interfaces that nothing implements yet
  @[GraphQL::Interface]
  module Plan
    include Node

    @[GraphQL::Field]
    abstract def deadline(calendar : String = "gregorian") : String
  end

  @[GraphQL::Interface]
  abstract class Shape < GraphQL::BaseObject
    @[GraphQL::Field]
    abstract def area : Float64
  end

  # shares a field with the types derived from it, but is not a type
  abstract class BaseQuery < GraphQL::BaseQuery
    @[GraphQL::Field]
    def version : String
      "1"
    end
  end

  @[GraphQL::Object]
  class Query < BaseQuery
    @[GraphQL::Field]
    def person : Person
      Person.new("Ann")
    end

    @[GraphQL::Field]
    def people : Array(Person)
      [Person.new("Ann"), CachedPerson.new("Bob")]
    end

    @[GraphQL::Field]
    def node : Node
      CachedPerson.new("Bob")
    end

    @[GraphQL::Field]
    def search : Array(Result)
      [Person.new("Ann"), Company.new] of Result
    end

    @[GraphQL::Field]
    def plans : Array(Plan)
      [] of Plan
    end

    @[GraphQL::Field]
    def shape : Shape?
    end

    @[GraphQL::Field]
    def board : Array(Array(Cell)?)
      [[Cell.new], nil]
    end

    @[GraphQL::Field]
    def paint(colors : Array(Color?), points : Array(Array(Point))) : Int32
      colors.size + points.sum(&.sum(&.x))
    end

    @[GraphQL::Field]
    def sum(ids : Array(GraphQL::Scalars::BigInt)) : String
      ids.sum(&.value).to_s
    end
  end

  class QueryWithoutAnnotation < Query
  end
end

module NameConflictFixture
  module Billing
    @[GraphQL::Object]
    class Item < GraphQL::BaseObject
      @[GraphQL::Field]
      getter price = 1
    end
  end

  module Shipping
    @[GraphQL::Object]
    class Item < GraphQL::BaseObject
      @[GraphQL::Field]
      getter weight = 2
    end
  end

  @[GraphQL::Object]
  class Query < GraphQL::BaseQuery
    @[GraphQL::Field]
    def billing : Billing::Item
      Billing::Item.new
    end

    @[GraphQL::Field]
    def shipping : Shipping::Item
      Shipping::Item.new
    end
  end
end

describe "types of a schema" do
  schema = GraphQL::Schema.new(SchemaTypesFixture::Query.new)
  sdl = schema.document.to_s

  it "includes types wherever a field or argument uses them" do
    # as the type of an instance variable, in nested and nilable lists
    {"type Address implements Node {", "type Cell {", "enum Color {", "input Point {", "scalar BigInt"}.each do |definition|
      sdl.should contain definition
    end

    schema.execute(%({
      person { address { city } }
      board { x }
      paint(colors: [Red, null], points: [[{x: 1}], [{x: 2}, {x: 3}]])
      sum(ids: [1, "2"])
    })).should eq (
      {"data" => {"person" => {"address" => {"city" => "Zagreb"}}, "board" => [[{"x" => 1}], nil], "paint" => 8, "sum" => "3"}}
    ).to_json
  end

  it "answers an introspection query without errors" do
    JSON.parse(schema.execute(GraphQL::INTROSPECTION_QUERY))["errors"]?.should be_nil
  end

  it "finds interfaces and members joined through another module" do
    sdl.should contain "type Person implements Entity & Node {"
    sdl.should contain "union Result = Company | Person\n"

    schema.execute(%({ node { __typename id } search { ... on Node { id } } __type(name: "Node") { possibleTypes { name } } })).should eq (
      {"data" => {
        "node"   => {"__typename" => "Person", "id" => "bob"},
        "search" => [{"id" => "ann"}, {"id" => "acme"}],
        "__type" => {"possibleTypes" => [{"name" => "Address"}, {"name" => "Company"}, {"name" => "Person"}]},
      }}
    ).to_json
  end

  it "resolves the fields of an interface on every type that joins it" do
    sdl.should contain "interface Entity {\n  id: String!\n  label: String!\n  name: String!\n}"
    sdl.should contain "type Address implements Node {\n  city: String!\n  id: String!\n}"

    schema.execute(%({ person { label address { id } } search { ... on Entity { label } } })).should eq (
      {"data" => {
        "person" => {"label" => "Ann (ann)", "address" => {"id" => "address"}},
        "search" => [{"label" => "Ann (ann)"}, {"label" => "ACME (acme)"}],
      }}
    ).to_json
  end

  it "accepts interfaces that nothing implements" do
    sdl.should contain %(interface Plan {\n  deadline(calendar: String! = "gregorian"): String!\n  id: String!\n})
    sdl.should contain "interface Shape {\n  area: Float!\n}"

    schema.execute(%({ plans { deadline } shape { area } __type(name: "Shape") { possibleTypes { name } } })).should eq (
      {"data" => {"plans" => [] of String, "shape" => nil, "__type" => {"possibleTypes" => [] of String}}}
    ).to_json
  end

  it "treats an object of an unannotated subclass as one of the type it derives from" do
    schema.execute(%({ people { __typename ... on Person { name } } })).should eq (
      {"data" => {"people" => [{"__typename" => "Person", "name" => "Ann"}, {"__typename" => "Person", "name" => "Bob"}]}}
    ).to_json
  end

  it "lets root types inherit from an abstract class, and be inherited from" do
    sdl.should contain "  version: String!"
    schema.execute("{ version }").should eq %({"data":{"version":"1"}})

    subclass = GraphQL::Schema.new(SchemaTypesFixture::QueryWithoutAnnotation.new)
    subclass.document.to_s.should eq sdl
    subclass.execute("{ __typename version }").should eq %({"data":{"__typename":"Query","version":"1"}})
  end

  it "refuses two types with the same name" do
    expect_raises(GraphQL::TypeError, "NameConflictFixture::Billing::Item and NameConflictFixture::Shipping::Item are both named Item in GraphQL") do
      GraphQL::Schema.new(NameConflictFixture::Query.new)
    end
  end
end
