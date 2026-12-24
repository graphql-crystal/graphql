require "./spec_helper"

describe GraphQL::Language do
  it "parses and generates query schema" do
    schema = {{ read_file("spec/fixtures/query.graphql") }}.strip
    schema.should eq GraphQL::Language.parse(schema).to_s
  end

  it "parses and generates mutation schema" do
    schema = {{ read_file("spec/fixtures/mutation.graphql") }}.strip
    schema.should eq GraphQL::Language.parse(schema).to_s
  end

  it "parses block string with quote" do
    schema = %(
      """
      Description with quote "
      """
      scalar Foo
    )
    GraphQL::Language.parse(schema)
  end
end

describe "implements" do
  it "prints and parses the current syntax and accepts the legacy one" do
    sdl = "type Thing implements Named & Timestamped {\n  name: String!\n}"
    GraphQL::Language.parse(sdl).to_s.should eq sdl
    GraphQL::Language.parse("type Thing implements & Named & Timestamped { name: String! }").to_s.should eq sdl
    GraphQL::Language.parse("type Thing implements Named, Timestamped { name: String! }").to_s.should eq sdl
  end
end

private def round_trip(source : String) : String
  document = GraphQL::Language.parse(source)
  printed = document.to_s
  GraphQL::Language.parse(printed).should eq document
  printed
end

private def description_of(description : String) : String
  GraphQL::Language::Document.new([
    GraphQL::Language::ScalarTypeDefinition.new(name: "S", description: description, directives: [] of GraphQL::Language::Directive),
  ]).to_s
end

describe GraphQL::Language::Generation do
  it "prints queries" do
    query = <<-GRAPHQL
      query Q($a: Int = 1, $l: [[Int!]] = [[1], []], $n: Int = null) @d(x: 1.5) {
        a: f(s: "x\\"y\\\\z", i: {x: $a, l: [$a, [E, {y: null}]]}) {
          ...F
          ...G @skip(if: true)
          ... on T {
            b
          }
          ... @include(if: $a) {
            c
          }
        }
      }

      fragment F on T {
        d
      }
      GRAPHQL
    round_trip(query).should eq query
  end

  it "prints type definitions" do
    sdl = <<-GRAPHQL
      schema @s {
        query: Q
        mutation: M
      }

      type A implements B & C @key(fields: "id") {
        "a field"
        x(
          "an argument"
          a: Int = 1
          b: [String!]! = ["a"]
        ): Int! @deprecated(reason: "no")
        y: [A]
      }

      input I {
        "first"
        a: Int = 1

        "second"
        b: I = {a: 2}
      }

      directive @a(x: Int = 1) repeatable on FIELD | QUERY
      GRAPHQL
    round_trip(sdl).should eq sdl
  end

  it "escapes descriptions" do
    description_of(%q(C:\new "dir")).should eq %q("C:\\new \"dir\"") + "\nscalar S"
    round_trip(description_of(%q(C:\new "dir")))
    round_trip(description_of("bell \u0007\nend"))
  end

  it "prints multi-line descriptions as block strings that keep their layout" do
    description_of("a\n  b\n\n\"\"\" c\\").should eq %("""\na\n  b\n\n\\""" c\\\n"""\nscalar S)
    round_trip(description_of("a\n  b\n\n\"\"\" c\\"))
    # as written in an annotation, indented along with the code
    description_of("\n    Some\n      text\n  ").should eq %("""\nSome\n  text\n"""\nscalar S)
    description_of("\none line\n").should eq %("one line"\nscalar S)
  end
end

describe GraphQL::Language::ASTNode do
  it "compares nodes by value, whatever their position" do
    a = GraphQL::Language.parse("{ a(b: [1, {c: $d}]) { ...F } }")
    b = GraphQL::Language.parse("query {\n  a(b: [1, {c: $d}]) { ...F }\n}")
    a.should eq b
    a.hash.should eq b.hash
    a.should_not eq GraphQL::Language.parse("{ a(b: [1, {c: $e}]) { ...F } }")
  end

  it "includes inherited attributes and the kind of node" do
    GraphQL::Language.parse("scalar A").should_not eq GraphQL::Language.parse("scalar B")
    type = GraphQL::Language::TypeName.new(name: "T")
    GraphQL::Language::ListType.new(of_type: type).should_not eq GraphQL::Language::NonNullType.new(of_type: type)
  end
end

describe GraphQL::Language::Parser do
  it "accepts a leading pipe in unions and directive locations" do
    GraphQL::Language.parse("union U = | A | B").to_s.should eq "union U = A | B"
    GraphQL::Language.parse("directive @d on | FIELD | QUERY").to_s.should eq "directive @d on FIELD | QUERY"
  end

  it "attaches a description to the definition it precedes" do
    GraphQL::Language.parse(%("about the schema" schema { query: Q } type T { x: Int })).to_s.should eq "schema {\n  query: Q\n}\n\ntype T {\n  x: Int\n}"
  end

  it "gives fragments a name" do
    ["fragment on T { a }", "fragment on on T { a }"].each do |query|
      expect_raises(GraphQL::ParserError, %(Expected fragment name, found "on")) { GraphQL::Language.parse(query) }
    end
  end
end
