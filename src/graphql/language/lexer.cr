require "./token"
require "./lexer_context"

class GraphQL::Language::Lexer
  # The token at or after `start_position`, a byte offset.
  def lex(source : String, start_position : Int32 = 0) : Token
    tokens(source, start_position).next_token
  end

  # All tokens at or after `start_position`, one `next_token` call at a time.
  def tokens(source : String, start_position : Int32 = 0) : LexerContext
    LexerContext.new(source, start_position)
  end

  def self.lex(source : String) : Token
    new.lex(source)
  end
end
