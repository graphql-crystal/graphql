require "./spec_helper"

describe "fragments" do
  schema = GraphQL::Schema.new(StarWars::Query.new)

  it "keeps fields in query order across fragment spreads" do
    schema.execute(%(
      {
        luke: human(id: "1000") { name }
        ...Leia
        han: human(id: "1002") { name }
      }
      fragment Leia on Query {
        leia: human(id: "1003") { name }
      }
    )).should eq (
      {
        "data" => {
          "luke" => {"name" => "Luke Skywalker"},
          "leia" => {"name" => "Leia Organa"},
          "han"  => {"name" => "Han Solo"},
        },
      }
    ).to_json
  end

  it "keeps fields in query order across inline fragments" do
    schema.execute(%(
      {
        luke: human(id: "1000") { name }
        ... { leia: human(id: "1003") { name } }
        han: human(id: "1002") { name }
      }
    )).should eq (
      {
        "data" => {
          "luke" => {"name" => "Luke Skywalker"},
          "leia" => {"name" => "Leia Organa"},
          "han"  => {"name" => "Han Solo"},
        },
      }
    ).to_json
  end

  it "merges fields with the same response key" do
    schema.execute(%(
      {
        ...Name
        human(id: "1000") { homePlanet }
      }
      fragment Name on Query {
        human(id: "1000") { name }
      }
    )).should eq (
      {
        "data" => {
          "human" => {"name" => "Luke Skywalker", "homePlanet" => "Tatooine"},
        },
      }
    ).to_json
  end

  it "merges any number of selections of a field, in order" do
    schema.execute(%(
      {
        human(id: "1000") { name }
        human(id: "1000") { id }
        ... { human(id: "1000") { name homePlanet } }
        han: human(id: "1002") { name }
        human(id: "1000") { __typename }
      }
    )).should eq (
      {
        "data" => {
          "human" => {"name" => "Luke Skywalker", "id" => "1000", "homePlanet" => "Tatooine", "__typename" => "Human"},
          "han"   => {"name" => "Han Solo"},
        },
      }
    ).to_json
  end

  it "keeps selections apart for objects of different types" do
    # the merged selection of `human` must not leak into the query itself
    schema.execute(%(
      {
        a: human(id: "1000") { ...F ...F ... on Human { name } }
        b: human(id: "1003") { ...F }
      }
      fragment F on Human { name homePlanet }
    )).should eq (
      {
        "data" => {
          "a" => {"name" => "Luke Skywalker", "homePlanet" => "Tatooine"},
          "b" => {"name" => "Leia Organa", "homePlanet" => "Alderaan"},
        },
      }
    ).to_json
  end

  it "merges fields no matter how many others are selected" do
    [15, 16, 17, 40].each do |count|
      keys = Array.new(count) { |i| "h#{i}" }
      names = keys.join(" ") { |key| %(#{key}: human(id: "1000") { name }) }
      planets = keys.reverse.join(" ") { |key| %(#{key}: human(id: "1000") { homePlanet }) }

      human = {"name" => "Luke Skywalker", "homePlanet" => "Tatooine"}
      schema.execute("{ #{names} #{planets} }").should eq({"data" => keys.to_h { |key| {key, human} }}.to_json)
    end
  end

  it "reports different fields that share a response key" do
    schema.execute(%(
      {
        x: human(id: "1000") { name }
        x: humans { name }
      }
    )).should eq (
      {
        "data"   => {"x" => {"name" => "Luke Skywalker"}},
        "errors" => [{
          "message"   => "fields with the response key x must have the same name and arguments",
          "locations" => [{"line" => 4, "column" => 9}],
          "path"      => ["x"],
        }],
      }
    ).to_json
  end

  it "reports a response key shared by a field with different arguments" do
    JSON.parse(schema.execute(%({ human(id: "1000") { name } human(id: "1002") { name } })))["errors"].size.should eq 1
    # equal values are the same argument, wherever they come from
    schema.execute(
      %(query ($id: String!) { human(id: "1000") { name } human(id: $id) { id } }),
      {"id" => JSON::Any.new("1000")}
    ).should eq ({"data" => {"human" => {"name" => "Luke Skywalker", "id" => "1000"}}}).to_json
  end

  it "skips fragment spreads with directives" do
    schema.execute(%(
      query ($skip: Boolean!) {
        luke: human(id: "1000") { name }
        ...Leia @skip(if: $skip)
      }
      fragment Leia on Query {
        leia: human(id: "1003") { name }
      }
    ), {"skip" => JSON::Any.new(true)}).should eq (
      {"data" => {"luke" => {"name" => "Luke Skywalker"}}}
    ).to_json
  end

  it "reports a fragment that spreads itself instead of recursing forever" do
    schema.execute(%(
      { ...Loop }
      fragment Loop on Query {
        luke: human(id: "1000") { name }
        ...Loop
      }
    )).should eq (
      {
        "data"   => {"luke" => {"name" => "Luke Skywalker"}},
        "errors" => [{"message" => "fragment Loop spreads itself", "locations" => [{"line" => 5, "column" => 9}], "path" => ["Loop"]}],
      }
    ).to_json
  end

  it "reports a cycle through several fragments" do
    schema.execute(%(
      { ...A }
      fragment A on Query { ...B }
      fragment B on Query { ...A }
    )).should eq (
      {
        "data"   => {} of String => String,
        "errors" => [{"message" => "fragment A spreads itself", "locations" => [{"line" => 4, "column" => 29}], "path" => ["A"]}],
      }
    ).to_json
  end

  it "allows the same fragment in sibling positions" do
    schema.execute(%(
      {
        luke: human(id: "1000") { ...Name }
        leia: human(id: "1003") { ...Name }
      }
      fragment Name on Human { name }
    )).should eq (
      {"data" => {"luke" => {"name" => "Luke Skywalker"}, "leia" => {"name" => "Leia Organa"}}}
    ).to_json
  end

  it "applies fragments whose type condition matches" do
    schema.execute(%(
      {
        luke: human(id: "1000") { ...Name ... on Human { homePlanet } }
      }
      fragment Name on Human { name }
    )).should eq (
      {"data" => {"luke" => {"name" => "Luke Skywalker", "homePlanet" => "Tatooine"}}}
    ).to_json
  end

  it "skips fragments whose type condition names another type" do
    schema.execute(%(
      {
        luke: human(id: "1000") { name ...Droid ... on Droid { primaryFunction } }
      }
      fragment Droid on Droid { primaryFunction }
    )).should eq (
      {"data" => {"luke" => {"name" => "Luke Skywalker"}}}
    ).to_json
  end

  it "leaves the fragments of the current request in the context" do
    context = GraphQL::Context.new
    2.times do
      schema.execute(%({ ...Luke } fragment Luke on Query { human(id: "1000") { name } }), context: context)
      context.fragments.map(&.name).should eq ["Luke"]
    end
  end

  it "reports unknown fragments" do
    schema.execute(%({ ...Missing })).should eq (
      {
        "data"   => {} of String => String,
        "errors" => [{"message" => "no fragment Missing", "locations" => [{"line" => 1, "column" => 3}], "path" => ["Missing"]}],
      }
    ).to_json
  end
end
