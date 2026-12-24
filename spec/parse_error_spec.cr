require "./spec_helper"

describe "parse errors" do
  schema = GraphQL::Schema.new(StarWars::Query.new)

  it "returns syntax errors in the response instead of raising" do
    schema.execute(%[{ human(id: "1000" }]).should eq ( # ameba:disable Style/PercentLiteralDelimiters
{"errors" => [{"message" => "Expected Name, found BRACE_R "}]}
      ).to_json
  end

  it "returns lexer errors in the response instead of raising" do
    schema.execute(%({ human(id: "1000) { name } })).should eq (
      {"errors" => [{"message" => "Unterminated string."}]}
    ).to_json
  end

  it "rejects unsupported operation types" do
    schema.execute(%(subscription { human(id: "1000") { name } })).should eq (
      {"errors" => [{"message" => "subscription operations must be started with Schema#subscribe"}]}
    ).to_json
  end

  it "returns errors at the very start of a query in the response" do
    schema.execute("{ ? }").should eq (
      {"errors" => [{"message" => "Unexpected character '?' at 2 near { ? }"}]}
    ).to_json
    schema.execute("{a(b:)}").should eq (
      {"errors" => [{"message" => "Unexpected PAREN_R at 5 near {a(b:)}"}]}
    ).to_json
  end

  it "reports type definitions it cannot read" do
    schema.execute("schema { mutation: M }").should eq (
      {"errors" => [{"message" => "Expected the schema definition to name a query type"}]}
    ).to_json
  end

  it "reports numbers no Float can hold" do
    schema.execute("{ human(id: 1e999) { name } }").should eq (
      {"errors" => [{"message" => "Float cannot represent value: 1e999"}]}
    ).to_json
  end

  it "raises nothing but ParserError, however a document is damaged" do
    source = <<-'GRAPHQL'
      # comment
      query Q($a: [Int!] = [1], $b: In = {a: "x\u0041\uD83D\uDE00", b: null}) @d(x: 1.5e3) {
        a: f(s: "é", e: E, t: true, v: $a, o: {l: [$a]}) { ...F ... on T { x } }
        b(s: """ block \""" """, i: -12345678901234567890)
      }
      fragment F on T { a }
      schema { query: Q } "d" type A implements B & C { "f" x(a: Int = 1): [Int!]! @x }
      union U = A | B enum E { A } input I { a: Int = 1 } directive @a(x: Int) on FIELD
      GRAPHQL
    GraphQL::Language.parse(source)

    damaged = [] of String
    chars = source.chars
    (0..chars.size).each do |i|
      before, after = chars[0, i].join, chars[i..].join
      damaged << before << after << before + after.lchop
      {"\"", "\\", "{", "}", "(", "[", ":", "$", ".", "-", "0", "e", "#", "٣", "\xff", "\0"}.each { |insert| damaged << before + insert + after }
    end

    damaged.each do |document|
      GraphQL::Language.parse(document)
    rescue GraphQL::ParserError
      # as it should be
    end
  end
end
