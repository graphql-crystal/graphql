struct GraphQL::Language::Token
  enum Kind
    BANG
    DOLLAR
    PAREN_L
    PAREN_R
    SPREAD
    COLON
    EQUALS
    AT
    BRACKET_L
    BRACKET_R
    BRACE_L
    PIPE
    BRACE_R
    NAME
    INT
    FLOAT
    STRING
    BLOCK_STRING
    AMP
    EOF
  end

  getter kind : Kind

  # Byte offsets of the token in the source.
  getter start_position : Int32
  getter end_position : Int32

  # The name, number or string the token stands for; nil for punctuation.
  getter value : String?

  def initialize(@kind : Kind, @value : String?, @start_position : Int32, @end_position : Int32)
  end

  def self.get_token_kind_description(kind : Kind) : String
    case kind
    in .bang?         then "!"
    in .dollar?       then "$"
    in .paren_l?      then "("
    in .paren_r?      then ")"
    in .spread?       then "..."
    in .colon?        then ":"
    in .equals?       then "="
    in .at?           then "@"
    in .bracket_l?    then "["
    in .bracket_r?    then "]"
    in .brace_l?      then "{"
    in .pipe?         then "|"
    in .brace_r?      then "}"
    in .name?         then "Name"
    in .int?          then "Int"
    in .float?        then "Float"
    in .string?       then "String"
    in .block_string? then "BlockString"
    in .amp?          then "&"
    in .eof?          then "EOF"
    end
  end
end
