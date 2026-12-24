require "./spec_helper"

module DefaultValueApi
  @[GraphQL::Enum]
  enum Color
    RED
    GREEN
  end

  @[GraphQL::InputObject]
  class GoalInput < GraphQL::BaseInputObject
    getter title : String
    getter milestones : Array(String)
    getter colors : Array(Color)

    @[GraphQL::Field]
    def initialize(@title : String, @milestones : Array(String) = [] of String, @colors : Array(Color) = [Color::RED])
    end
  end

  @[GraphQL::InputObject]
  class PageInput < GraphQL::BaseInputObject
    getter size : Int32

    @[GraphQL::Field]
    def initialize(@size : Int32 = 10)
    end
  end

  @[GraphQL::Object]
  class Query < GraphQL::BaseQuery
    @[GraphQL::Field]
    def literals(ratio : Float64 = 1, color : Color = :green, other : Color? = :red, ids : Array(String) = [] of String) : String
      "#{ratio} #{color} #{other} #{ids}"
    end

    @[GraphQL::Field]
    def scalars(id : GraphQL::Scalars::ID = GraphQL::Scalars::ID.new("a1"), small : Float32 = 0.1) : String
      "#{id.value} #{small}"
    end

    @[GraphQL::Field]
    def pages(page : PageInput = PageInput.new, pages : Array(PageInput) = [] of PageInput, max : Float64 = Float64::INFINITY) : String
      "#{page.size} #{pages.size} #{max}"
    end

    @[GraphQL::Field]
    def goal(input : GoalInput) : String
      "#{input.title}: #{input.milestones.join(",")} #{input.colors.join(",")}"
    end

    @[GraphQL::Field]
    def tags(tags : Array(String) = ["a", "b"]) : String
      tags.join(",")
    end
  end
end

describe "default values" do
  schema = GraphQL::Schema.new(DefaultValueApi::Query.new)

  it "renders array defaults in the schema" do
    document = schema.document.to_s
    document.should contain "milestones: [String!]! = []"
    document.should contain "colors: [Color!]! = [RED]"
    document.should contain %(tags(tags: [String!]! = ["a", "b"]): String!)
  end

  it "applies array defaults when the value is omitted" do
    schema.execute(%({ goal(input: {title: "t"}) tags })).should eq(
      {"data" => {"goal" => "t:  RED", "tags" => "a,b"}}.to_json
    )
  end

  it "converts literals to the declared type like a method call does" do
    schema.document.to_s.should contain(
      %(literals(color: Color! = GREEN, ids: [String!]! = [], other: Color = RED, ratio: Float! = 1.0): String!)
    )
    schema.execute(%({ literals })).should eq({"data" => {"literals" => "1.0 GREEN RED []"}}.to_json)
  end

  it "renders defaults of scalars" do
    schema.document.to_s.should contain %(scalars(id: ID! = "a1", small: Float! = 0.1): String!)
    schema.execute(%({ scalars })).should eq({"data" => {"scalars" => "a1 0.1"}}.to_json)
  end

  it "shows an argument as optional if GraphQL has no literal for its default" do
    schema.document.to_s.should contain "pages(max: Float, page: PageInput, pages: [PageInput!]! = []): String!"
    schema.execute(%({ pages })).should eq({"data" => {"pages" => "10 0 Infinity"}}.to_json)
    schema.execute(%({ pages(page: {size: 3}, max: 2) })).should eq({"data" => {"pages" => "3 0 2.0"}}.to_json)
  end

  it "uses provided values over array defaults" do
    schema.execute(%({ goal(input: {title: "t", milestones: ["m"], colors: [GREEN]}) tags(tags: ["x"]) })).should eq(
      {"data" => {"goal" => "t: m GREEN", "tags" => "x"}}.to_json
    )
  end
end
