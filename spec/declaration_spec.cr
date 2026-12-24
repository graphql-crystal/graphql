require "./spec_helper"

# Types and constants of these names also exist where the schema is put
# together. Each field must use the ones visible from its declaration.
module DeclarationFixture
  PAGE_SIZE = 100

  @[GraphQL::Enum(name: "ServerStatus")]
  enum Status
    Up
    Down
  end

  module Shop
    PAGE_SIZE   = 25
    DESCRIPTION = "What was ordered"

    @[GraphQL::Enum(name: "OrderStatus")]
    enum Status
      Open
      Closed
    end

    @[GraphQL::Interface]
    module Listed
      LIMIT = 5

      @[GraphQL::Field(description: DESCRIPTION)]
      def lines(limit : Int32 = LIMIT, size : Int32 = PAGE_SIZE, status : Status = Status::Open) : String
        "#{limit} #{size} #{status}"
      end
    end

    @[GraphQL::InputObject]
    class Filter < GraphQL::BaseInputObject
      getter text : String

      @[GraphQL::Field]
      def initialize(size : Int32 = PAGE_SIZE, status : Status = Status::Closed)
        @text = "#{size} #{status}"
      end
    end
  end

  # sees neither `Shop::Status` nor `Shop::PAGE_SIZE` by their short names
  @[GraphQL::Object]
  class Order < GraphQL::BaseObject
    include Shop::Listed

    @[GraphQL::Field]
    getter status = Status::Up
  end

  private PRIVATE_NAME = "hidden"

  @[GraphQL::Object]
  private class Secret < GraphQL::BaseObject
    @[GraphQL::Field]
    def name(name : String = PRIVATE_NAME) : String
      name
    end

    @[GraphQL::Field]
    private def whisper : String
      "psst"
    end

    @[GraphQL::Field]
    private getter code : Int32 = 7
  end

  @[GraphQL::Object]
  class Query < GraphQL::BaseQuery
    @limit = 3

    @[GraphQL::Field]
    def order : Order
      Order.new
    end

    @[GraphQL::Field]
    def filter(filter : Shop::Filter) : String
      filter.text
    end

    @[GraphQL::Field]
    def secret : Secret
      Secret.new
    end

    # a root type exists when the schema is made, so it may use its own state
    @[GraphQL::Field]
    def configured(limit : Int32 = @limit, name : String = default_name) : String
      "#{limit} #{name}"
    end

    private def default_name
      "root"
    end
  end
end

module FieldNamesFixture
  @[GraphQL::Interface]
  module Named
    @[GraphQL::Field]
    abstract def name : String
  end

  @[GraphQL::Object]
  class Animal < GraphQL::BaseObject
    include Named

    # implements the method of the interface
    @[GraphQL::Field]
    getter name : String = "Rex"

    @[GraphQL::Field]
    getter? tame = true

    @[GraphQL::Field]
    @legs = 4

    @[GraphQL::Field]
    def asleep? : Bool
      false
    end

    @[GraphQL::Field]
    def title(upper : Bool = false) : String
      upper ? name.upcase : name
    end
  end

  @[GraphQL::Object]
  class Dog < Animal
    # one field in Crystal, but a second one in GraphQL
    @[GraphQL::Field(name: "heading")]
    def title(upper : Bool = false, suffix : String = "!") : String
      super(upper) + suffix
    end
  end

  @[GraphQL::Object]
  class Query < GraphQL::BaseQuery
    @[GraphQL::Field]
    def animal : Animal
      Animal.new
    end

    @[GraphQL::Field]
    def dog : Dog
      Dog.new
    end

    @[GraphQL::Field]
    def range(in start : Int32, *, end stop : Int32, step : Int32 = 1) : String
      "#{start}..#{stop} #{step}"
    end
  end
end

describe "field declarations" do
  describe "scope" do
    schema = GraphQL::Schema.new(DeclarationFixture::Query.new)
    sdl = schema.document.to_s

    it "resolves types and constants where the field is declared" do
      sdl.should contain <<-SDL
        type Order implements Listed {
          "What was ordered"
          lines(limit: Int! = 5, size: Int! = 25, status: OrderStatus! = Open): String!
          status: ServerStatus!
        }
        SDL
      sdl.should contain "input Filter {\n  size: Int! = 25\n  status: OrderStatus! = Closed\n}"

      schema.execute(%({ order { lines status } filter(filter: {}) })).should eq (
        {"data" => {"order" => {"lines" => "5 25 Open", "status" => "Up"}, "filter" => "25 Closed"}}
      ).to_json
    end

    it "supports private types, methods and getters" do
      sdl.should contain %(type Secret {\n  code: Int!\n  name(name: String! = "hidden"): String!\n  whisper: String!\n})
      schema.execute("{ secret { name whisper code } }").should eq (
        {"data" => {"secret" => {"name" => "hidden", "whisper" => "psst", "code" => 7}}}
      ).to_json
    end

    it "evaluates default values of a root type on its instance" do
      sdl.should contain %(configured(limit: Int! = 3, name: String! = "root"): String!)
      schema.execute("{ configured }").should eq %({"data":{"configured":"3 root"}})
    end
  end

  describe "names" do
    schema = GraphQL::Schema.new(FieldNamesFixture::Query.new)
    sdl = schema.document.to_s

    it "lists a field once if it is declared several times" do
      sdl.should contain <<-SDL
        type Animal implements Named {
          asleep: Boolean!
          legs: Int!
          name: String!
          tame: Boolean!
          title(upper: Boolean! = false): String!
        }
        SDL
    end

    it "leaves out the question mark of a predicate" do
      schema.execute("{ animal { name asleep tame legs } }").should eq (
        {"data" => {"animal" => {"name" => "Rex", "asleep" => false, "tame" => true, "legs" => 4}}}
      ).to_json
    end

    it "keeps the arguments of an override apart that has another name" do
      schema.execute(%({ dog { heading(upper: true, suffix: "?") title(upper: true) } })).should eq (
        {"data" => {"dog" => {"heading" => "REX?", "title" => "REX!"}}}
      ).to_json
      schema.execute(%({ dog { title(suffix: "?") } }))
        .should contain "unknown argument suffix on field title"
    end

    it "accepts arguments named like keywords, and ones that must be named" do
      sdl.should contain "range(end: Int!, in: Int!, step: Int! = 1): String!"
      schema.execute("{ range(in: 1, end: 9) }").should eq %({"data":{"range":"1..9 1"}})
    end
  end
end
