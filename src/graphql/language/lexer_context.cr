require "./block_string"
require "./token"

# Splits a document into tokens, one `next_token` call at a time.
#
# It works on bytes. Everything the grammar gives a meaning to is ASCII, and
# looking up a character by index takes linear time as soon as a `String`
# holds a single multi-byte character. Token positions are byte offsets.
#
# Whitespace, commas and comments may appear between any two tokens and mean
# nothing, so they are skipped here and the parser never sees them.
class GraphQL::Language::LexerContext
  # Offset of the byte to look at next.
  @position : Int32

  def initialize(@source : String, start_position : Int32 = 0)
    @position = start_position.clamp(0, @source.bytesize)
  end

  def next_token : Token
    skip_ignored

    char = current
    if kind = punctuator(char)
      punctuation(kind, 1)
    elsif name_start?(char)
      read_name
    elsif char == '"'
      peek(1) == '"' && peek(2) == '"' ? read_block_string : read_string
    elsif char == '-' || digit?(char)
      read_number
    elsif char == '.' && peek(1) == '.' && peek(2) == '.'
      punctuation(Token::Kind::SPREAD, 3)
    elsif eof?
      Token.new(Token::Kind::EOF, nil, @position, @position)
    else
      unexpected_character
    end
  end

  # The kind of token `char` is on its own, if any.
  private def punctuator(char : Char) : Token::Kind?
    case char
    when '{' then Token::Kind::BRACE_L
    when '}' then Token::Kind::BRACE_R
    when '(' then Token::Kind::PAREN_L
    when ')' then Token::Kind::PAREN_R
    when ':' then Token::Kind::COLON
    when '$' then Token::Kind::DOLLAR
    when '!' then Token::Kind::BANG
    when '[' then Token::Kind::BRACKET_L
    when ']' then Token::Kind::BRACKET_R
    when '=' then Token::Kind::EQUALS
    when '@' then Token::Kind::AT
    when '|' then Token::Kind::PIPE
    when '&' then Token::Kind::AMP
    end
  end

  # The byte at the current position as a character, NUL at the end of the
  # source: a `String` is always followed by a zero byte. Bytes of multi-byte
  # characters come out as characters the grammar has no use for.
  private def current : Char
    @source.to_unsafe[@position].unsafe_chr
  end

  # Like `current`, `offset` bytes ahead. Only valid while everything before
  # it is known not to be the end of the source.
  private def peek(offset : Int32) : Char
    @source.to_unsafe[@position + offset].unsafe_chr
  end

  private def eof? : Bool
    @position >= @source.bytesize
  end

  private def name_start?(char : Char) : Bool
    'a' <= char <= 'z' || 'A' <= char <= 'Z' || char == '_'
  end

  private def name_part?(char : Char) : Bool
    name_start?(char) || digit?(char)
  end

  private def digit?(char : Char) : Bool
    '0' <= char <= '9'
  end

  # The part of the source from `start` to the current position.
  private def text_from(start : Int32) : String
    String.new(@source.to_unsafe + start, @position - start)
  end

  private def punctuation(kind : Token::Kind, size : Int32) : Token
    start = @position
    @position += size
    Token.new(kind, nil, start, @position)
  end

  private def skip_ignored : Nil
    loop do
      case current
      when ' ', ',', '\n', '\t', '\r'
        @position += 1
      when '#'
        until eof? || current.in?('\n', '\r')
          @position += 1
        end
      when '\u{EF}'
        # the first byte of a byte order mark, U+FEFF
        return unless peek(1) == '\u{BB}' && peek(2) == '\u{BF}'
        @position += 3
      else
        return
      end
    end
  end

  private def read_name : Token
    start = @position
    @position += 1
    while name_part?(current)
      @position += 1
    end

    # names are ASCII, so the number of characters is known
    size = @position - start
    Token.new(Token::Kind::NAME, String.new(@source.to_unsafe + start, size, size), start, @position)
  end

  private def read_number : Token
    start = @position
    kind = Token::Kind::INT

    @position += 1 if current == '-'
    if current == '0'
      @position += 1
      raise ParserError.new("Invalid number, unexpected digit after 0: \"#{current}\"") if digit?(current)
    else
      skip_digits
    end

    if current == '.'
      kind = Token::Kind::FLOAT
      @position += 1
      skip_digits
    end

    if current.in?('e', 'E')
      kind = Token::Kind::FLOAT
      @position += 1
      @position += 1 if current.in?('+', '-')
      skip_digits
    end

    # `0xF` and `1.2.3` are not a number followed by something else
    raise ParserError.new("Invalid number, expected digit but got: #{describe_current}") if current == '.' || name_start?(current)

    Token.new(kind, text_from(start), start, @position)
  end

  # Skips one or more digits.
  private def skip_digits : Nil
    raise ParserError.new("Invalid number, expected digit but got: #{describe_current}") unless digit?(current)
    while digit?(current)
      @position += 1
    end
  end

  private def read_string : Token
    start = @position
    @position += 1
    chunk_start = @position
    unescaped = nil

    loop do
      case char = current
      when '"'
        break
      when '\\'
        unescaped ||= String::Builder.new
        unescaped << text_from(chunk_start)
        @position += 1
        read_escape(unescaped)
        chunk_start = @position
      when '\n', '\r'
        raise ParserError.new("Unterminated string.")
      else
        check_string_character(char)
        @position += 1
      end
    end

    value = text_from(chunk_start)
    if unescaped
      unescaped << value
      value = unescaped.to_s
    end
    @position += 1

    Token.new(Token::Kind::STRING, value, start, @position)
  end

  # Reads one escape sequence. The backslash has been consumed.
  private def read_escape(io : IO) : Nil
    case char = current
    when '"', '\\', '/' then io << char
    when 'b'            then io << '\b'
    when 'f'            then io << '\f'
    when 'n'            then io << '\n'
    when 'r'            then io << '\r'
    when 't'            then io << '\t'
    when 'u'            then return io << read_unicode_escape
    else
      raise ParserError.new("Unterminated string.") if eof?
      raise ParserError.new("Invalid character escape sequence: \\#{character}.")
    end
    @position += 1
  end

  # Reads `uXXXX`, a surrogate pair of two of those, or `u{X...}`.
  private def read_unicode_escape : Char
    start = @position
    if peek(1) == '{'
      @position += 2
      code = read_hex_digits(start, 1..8)
      invalid_unicode_escape(start, including_current: true) unless current == '}'
      @position += 1
    else
      @position += 1
      code = read_hex_digits(start, 4..4)

      if 0xD800 <= code <= 0xDBFF && current == '\\' && peek(1) == 'u'
        @position += 2
        low = read_hex_digits(start, 4..4)
        invalid_unicode_escape(start) unless 0xDC00 <= low <= 0xDFFF
        code = 0x10000_u32 + ((code - 0xD800) << 10) + (low - 0xDC00)
      end
    end

    # half of a surrogate pair stands for no character
    invalid_unicode_escape(start) if 0xD800 <= code <= 0xDFFF || code > Char::MAX_CODEPOINT
    code.unsafe_chr
  end

  private def read_hex_digits(escape_start : Int32, count : Range(Int32, Int32)) : UInt32
    value = 0_u32
    digits = 0
    while digits < count.end && (digit = current.to_i?(16))
      value = value * 16 + digit
      digits += 1
      @position += 1
    end
    invalid_unicode_escape(escape_start, including_current: true) if digits < count.begin
    value
  end

  private def invalid_unicode_escape(start : Int32, including_current : Bool = false) : NoReturn
    @position += character.bytesize if including_current && !eof?
    raise ParserError.new("Invalid character escape sequence: \\#{text_from(start)}.")
  end

  private def read_block_string : Token
    start = @position
    @position += 3
    content_start = @position
    escaped = false

    loop do
      case char = current
      when '"'
        break if peek(1) == '"' && peek(2) == '"'
      when '\\'
        # the only escape sequence of block strings
        if peek(1) == '"' && peek(2) == '"' && peek(3) == '"'
          escaped = true
          @position += 3
        end
      when '\n', '\r'
        # part of the value
      else
        check_string_character(char)
      end
      @position += 1
    end

    value = text_from(content_start)
    value = value.gsub(%q(\"""), %(""")) if escaped
    @position += 3

    Token.new(Token::Kind::BLOCK_STRING, BlockString.value(value), start, @position)
  end

  # Raises unless `char`, the current one, may appear in a string literal.
  private def check_string_character(char : Char) : Nil
    return if char >= ' ' || char == '\t'
    raise ParserError.new("Unterminated string.") if eof?
    raise ParserError.new("Invalid character within String: #{escaped(char)}.")
  end

  private def unexpected_character : NoReturn
    char = character
    raise ParserError.new("Invalid character \"#{escaped(char)}\".") if char.ord < 0x20
    raise ParserError.new("Unexpected character '#{char}' at #{@source.byte_index_to_char_index(@position)} near #{excerpt(@position)}")
  end

  # The whole character at the current position, which may be several bytes.
  private def character : Char
    Char::Reader.new(@source, @position).current_char
  end

  private def describe_current : String
    eof? ? "<EOF>" : "\"#{character}\""
  end

  private def escaped(char : Char) : String
    "\\u#{char.ord.to_s(16).rjust(4, '0')}"
  end

  # The text around a byte offset, for error messages.
  def excerpt(position : Int32) : String
    before = @source.byte_slice(0, position)
    before = before[-15..] if before.size > 15
    before + @source.byte_slice(position)[0, 15]
  end
end
