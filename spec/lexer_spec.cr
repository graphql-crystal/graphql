require "./spec_helper"

module LexerFixture
  alias Kind = GraphQL::Language::Token::Kind

  @[GraphQL::Object]
  class Query < GraphQL::BaseQuery
    @[GraphQL::Field]
    def ok : String
      "ok"
    end

    @[GraphQL::Field]
    def echo(s : String) : String
      s
    end

    @[GraphQL::Field]
    def boom(s : String) : String?
      raise s
    end
  end
end

private def tokens(source : String) : Array({GraphQL::Language::Token::Kind, String?})
  lexer = GraphQL::Language::Lexer.new.tokens(source)
  result = [] of {GraphQL::Language::Token::Kind, String?}
  loop do
    token = lexer.next_token
    break if token.kind.eof?
    result << {token.kind, token.value}
  end
  result
end

private def string(literal : String) : String?
  tokens(literal).should_not be_empty
  tokens(literal).size.should eq 1
  tokens(literal).first[1]
end

private def expect_error(message : String, source : String)
  expect_raises(GraphQL::ParserError, message) { tokens(source) }
end

describe GraphQL::Language::Lexer do
  schema = GraphQL::Schema.new(LexerFixture::Query.new)

  describe "ignored tokens" do
    it "allows comments between any two tokens" do
      schema.execute("# a\nquery # b\nQ # c\n($s: String = \"x\" # d\n) # e\n{ # f\n echo # g\n ( # h\n s # i\n : # j\n $s # k\n ) # l\n } # m").should eq (
        {"data" => {"echo" => "x"}}
      ).to_json
    end

    it "does not interpret what a comment says" do
      schema.execute("{ ok # C:\\dir \"\"\" \" \\\n}").should eq ({"data" => {"ok" => "ok"}}).to_json
    end

    it "skips commas, all line breaks and byte order marks" do
      tokens("\u{FEFF}a,,\r\n\tb\u{FEFF}\rc # d").map(&.[1]).should eq ["a", "b", "c"]
    end

    it "treats a document of nothing but a comment as empty" do
      schema.execute("# hi").should eq ({"errors" => [{"message" => "query does not contain an operation"}]}).to_json
    end
  end

  describe "names" do
    it "are ASCII" do
      tokens("_a1 B").map(&.[1]).should eq ["_a1", "B"]
      expect_error "Unexpected character 'é' at 2 near { é }", "{ é }"
    end
  end

  describe "numbers" do
    it "reads integers and floats" do
      tokens("0 -0 123 -4 1.5 0.5 -1.5e3 1E-2 1e+2").should eq [
        {LexerFixture::Kind::INT, "0"}, {LexerFixture::Kind::INT, "-0"}, {LexerFixture::Kind::INT, "123"}, {LexerFixture::Kind::INT, "-4"},
        {LexerFixture::Kind::FLOAT, "1.5"}, {LexerFixture::Kind::FLOAT, "0.5"}, {LexerFixture::Kind::FLOAT, "-1.5e3"}, {LexerFixture::Kind::FLOAT, "1E-2"}, {LexerFixture::Kind::FLOAT, "1e+2"},
      ]
    end

    it "rejects malformed numbers" do
      expect_error "Invalid number, unexpected digit after 0", "01"
      expect_error %(expected digit but got: "x"), "0x1F"
      expect_error %(expected digit but got: "a"), "1a"
      expect_error %(expected digit but got: "_"), "1_000"
      expect_error %(expected digit but got: "."), "1.2.3"
      expect_error "expected digit but got: \")\"", "1.)"
      expect_error "expected digit but got: <EOF>", "-"
      expect_error "expected digit but got: <EOF>", "1e"
    end

    it "only knows ASCII digits" do
      expect_error "Unexpected character '٣'", "٣"
      expect_error "Unexpected character '²'", "²"
    end
  end

  describe "strings" do
    it "resolves escape sequences" do
      string(%q("\" \\ \/ \b \f \n \r \t")).should eq "\" \\ / \b \f \n \r \t"
    end

    it "resolves unicode escapes, surrogate pairs and braced escapes" do
      string(%q("\u0041\u00e9\u20AC")).should eq "Aé€"
      string(%q("a\uD83D\uDE00b")).should eq "a😀b"
      string(%q("\u{41}\u{1F600}")).should eq "A😀"
    end

    it "rejects escapes that stand for no character" do
      expect_error "Invalid character escape sequence: \\uD83D.", %q("\uD83D")
      expect_error "Invalid character escape sequence: \\uD83D\\u0041.", %q("\uD83D\u0041")
      expect_error "Invalid character escape sequence: \\uDE00.", %q("\uDE00")
      expect_error "Invalid character escape sequence: \\u{110000}.", %q("\u{110000}")
      expect_error "Invalid character escape sequence: \\u{FFFFFFFF}.", %q("\u{FFFFFFFF}")
      expect_error "Invalid character escape sequence: \\u00G.", %q("\u00G0")
      expect_error "Invalid character escape sequence: \\u{}.", %q("\u{}")
      expect_error "Invalid character escape sequence: \\d.", %q("\d")
    end

    it "rejects unterminated strings and control characters" do
      expect_error "Unterminated string.", %("abc)
      expect_error "Unterminated string.", %("abc\n")
      expect_error "Unterminated string.", %("abc\\)
      expect_error "Unterminated string.", %("""abc"")
      expect_error "Invalid character within String: \\u0001.", %("a\u0001")
      string(%("a\tb")).should eq "a\tb"
    end

    it "tells string and block string tokens apart" do
      tokens(%("a" """b""" "" """""")).should eq [
        {LexerFixture::Kind::STRING, "a"},
        {LexerFixture::Kind::BLOCK_STRING, "b"},
        {LexerFixture::Kind::STRING, ""},
        {LexerFixture::Kind::BLOCK_STRING, ""},
      ]
    end
  end

  describe "block strings" do
    it "removes common indentation and blank lines at the ends" do
      string(%("""\n\n    Hello,\n      World!\n\n    Yours,\n      GraphQL.\n  \n""")).should eq "Hello,\n  World!\n\nYours,\n  GraphQL."
    end

    it "leaves the indentation of the first line alone" do
      string(%("""  a\n    b\n   c""")).should eq "  a\n b\nc"
    end

    it "takes backslashes literally" do
      string(%q("""C:\dir\new \u0041""")).should eq %q(C:\dir\new \u0041)
    end

    it "knows one escape sequence" do
      string(%q("""a \""" b""")).should eq %(a """ b)
      string(%q("""a \"""""")).should eq %(a """)
    end

    it "normalizes line breaks" do
      string(%("""a\r\nb\rc\nd""")).should eq "a\nb\nc\nd"
    end

    it "passes text that is not valid UTF-8 through" do
      string(%("""\n  a\xff\n  b""")).should eq "a\xff\nb"
    end
  end

  describe "positions" do
    it "reports columns in characters, whatever their size in bytes" do
      schema.execute(%({ echo(s: "é😀") b: boom(s: "no") })).should eq (
        {
          "data"   => {"echo" => "é😀", "b" => nil},
          "errors" => [{"message" => "no", "locations" => [{"line" => 1, "column" => 17}], "path" => ["b"]}],
        }
      ).to_json
    end

    it "counts every kind of line break once" do
      schema.execute("{\r\n ok\r\r\n  boom(s: \"no\")\n}").should eq (
        {
          "data"   => {"ok" => "ok", "boom" => nil},
          "errors" => [{"message" => "no", "locations" => [{"line" => 4, "column" => 3}], "path" => ["boom"]}],
        }
      ).to_json
    end
  end

  it "takes linear time for documents with multi-byte characters" do
    # took minutes when every token was looked up by character index
    query = %({ echo(s: "é") }\n) + "fragment F on Query { ok }\n" * 20_000
    Time.measure { GraphQL::Language.parse(query) }.should be < 5.seconds
  end
end
