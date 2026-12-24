require "../error"
require "./token"

class GraphQL::Language::ParserContext
  # Shared by every node without arguments, directives, selections or
  # variables; never mutated after parsing.
  EMPTY_ARGUMENTS            = [] of Language::Argument
  EMPTY_DIRECTIVES           = [] of Language::Directive
  EMPTY_SELECTIONS           = [] of Language::Selection
  EMPTY_VARIABLE_DEFINITIONS = [] of Language::VariableDefinition

  @tokens : LexerContext
  @current_token : Token
  @depth = 0

  def initialize(@source : String, lexer : Language::Lexer, @max_depth : Int32 = Language::DEFAULT_MAX_DEPTH)
    @tokens = lexer.tokens(@source)
    @current_token = @tokens.next_token
  end

  # Tracks how deeply selection sets, lists, list types and input objects
  # nest, so a hostile query cannot exhaust the stack of the recursive descent
  # here or of the walks that run on the document afterwards.
  private def nested(&)
    @depth += 1
    raise ParserError.new("query nesting depth exceeds #{@max_depth}") if @depth > @max_depth
    yield
  ensure
    @depth -= 1
  end

  def parse
    parse_document
  end

  private def advance
    @current_token = @tokens.next_token
  end

  private def advance_through_colon_and_parse_type
    expect(Token::Kind::COLON)
    parse_type
  end

  # Zero or more items between `open` and `close`, each parsed by the block.
  private def any(open : Token::Kind, close : Token::Kind, & : -> T) : Array(T) forall T
    expect(open)

    nodes = [] of T
    while !skip(close)
      nodes.push(yield)
    end

    nodes
  end

  private def create_field(start : Int32, name : String, f_alias) : Language::Field
    Language::Field.new(
      name: name,
      _alias: f_alias,
      arguments: parse_arguments,
      directives: parse_directives,
      selections: peek(Token::Kind::BRACE_L) ? parse_selection_set : EMPTY_SELECTIONS,
      source: @source,
      start: start,
    )
  end

  private def create_graphql_fragment_spread(start)
    Language::FragmentSpread.new(
      parse_fragment_name,
      parse_directives,
      source: @source,
      start: start,
    )
  end

  private def create_inline_fragment(start)
    Language::InlineFragment.new(
      get_type_condition,
      parse_directives,
      parse_selection_set,
      source: @source,
      start: start,
    )
  end

  private def create_operation_definition(start, operation, name)
    Language::OperationDefinition.new(
      operation_type: operation,
      name: name,
      variables: parse_variable_definitions,
      directives: parse_directives,
      selections: parse_selection_set,
      source: @source,
      start: start,
    )
  end

  private def create_operation_definition(start)
    Language::OperationDefinition.new(
      operation_type: "query",
      name: nil,
      variables: EMPTY_VARIABLE_DEFINITIONS,
      directives: EMPTY_DIRECTIVES,
      selections: parse_selection_set,
      source: @source,
      start: start,
    )
  end

  private def expect(kind)
    if @current_token.kind == kind
      advance
    else
      raise ParserError.new("Expected #{Token.get_token_kind_description(kind)}, found #{@current_token.kind} #{@current_token.value}")
    end
  end

  private def expect_colon_and_parse_value_literal(is_constant)
    expect(Token::Kind::COLON)
    parse_value_literal(is_constant)
  end

  private def expect_keyword(keyword)
    token = @current_token
    if token.kind == Token::Kind::NAME && token.value == keyword
      advance
      return
    end

    raise ParserError.new("Expected \"#{keyword}\", found Name \"#{token.value}\"")
  end

  private def expect_on_keyword_and_parse_named_type
    expect_keyword("on")
    parse_named_type
  end

  private def get_default_constant_value
    default_value : Language::ArgumentValue?
    if skip(Token::Kind::EQUALS)
      default_value = parse_constant_value
    end

    default_value
  end

  private def get_name : String?
    get_name! if peek(Token::Kind::NAME)
  end

  private def get_name! : String
    name = @current_token.value
    expect(Token::Kind::NAME)
    name || raise ParserError.new("Expected Name")
  end

  private def get_type_condition
    return unless peek_keyword("on")

    advance
    parse_named_type
  end

  # One or more items between `open` and `close`, each parsed by the block.
  private def many(open : Token::Kind, close : Token::Kind, & : -> T) : Array(T) forall T
    expect(open)

    nodes = [yield]
    while !skip(close)
      nodes.push(yield)
    end

    nodes
  end

  private def parse_argument
    Language::Argument.new(
      name: get_name!,
      value: expect_colon_and_parse_value_literal(false),
    )
  end

  private def parse_argument_defs
    if !peek(Token::Kind::PAREN_L)
      return [] of Language::InputValueDefinition
    end

    many(Token::Kind::PAREN_L, Token::Kind::PAREN_R) { parse_input_value_def }
  end

  private def parse_arguments
    peek(Token::Kind::PAREN_L) ? many(Token::Kind::PAREN_L, Token::Kind::PAREN_R) { parse_argument } : EMPTY_ARGUMENTS
  end

  private def parse_constant_value : Language::ArgumentValue
    parse_value_literal(true)
  end

  private def parse_definition
    description = parse_description

    if peek(Token::Kind::BRACE_L)
      return parse_operation_definition
    end

    if peek(Token::Kind::NAME)
      definition = parse_named_definition(description)
      if !definition.nil?
        return definition
      end
    end

    raise ParserError.new("Unexpected #{@current_token.kind} '#{@current_token.value}' at #{@current_token.start_position},#{@current_token.end_position}")
  end

  private def parse_definitions : Array(Language::Definition)
    definitions = [] of Language::Definition
    until peek(Token::Kind::EOF)
      definitions.push(parse_definition)
    end
    definitions
  end

  private def parse_description : String?
    return unless peek(Token::Kind::STRING) || peek(Token::Kind::BLOCK_STRING)

    parse_string
  end

  private def parse_directive
    expect(Token::Kind::AT)
    Language::Directive.new(
      name: get_name!,
      arguments: parse_arguments,
    )
  end

  private def parse_directive_definition(description)
    expect_keyword("directive")
    expect(Token::Kind::AT)

    name = get_name!
    args = parse_argument_defs
    advance if repeatable = peek_keyword("repeatable")

    expect_keyword("on")
    locations = parse_directive_locations

    definition = Language::DirectiveDefinition.new(
      name: name,
      arguments: args,
      locations: locations,
      description: description
    )
    definition.repeatable = repeatable
    definition
  end

  private def parse_directive_locations
    locations = [] of String

    skip(Token::Kind::PIPE)
    loop do
      locations.push(get_name!)
      break unless skip(Token::Kind::PIPE)
    end

    locations
  end

  private def parse_directives
    return EMPTY_DIRECTIVES unless peek(Token::Kind::AT)

    directives = [] of Language::Directive
    while peek(Token::Kind::AT)
      directives.push(parse_directive)
    end

    directives
  end

  private def parse_document
    Language::Document.new(parse_definitions)
  end

  private def parse_enum_type_definition(description)
    expect_keyword("enum")

    Language::EnumTypeDefinition.new(
      name: get_name!,
      directives: parse_directives,
      fvalues: many(Token::Kind::BRACE_L, Token::Kind::BRACE_R) { parse_enum_value_definition },
      description: description,
    )
  end

  private def parse_enum_value_definition
    description = parse_description

    Language::EnumValueDefinition.new(
      name: get_name!,
      directives: parse_directives,
      selection: nil,
      description: description,
    )
  end

  private def parse_field_definition
    description = parse_description
    name = get_name!
    args = parse_argument_defs
    expect(Token::Kind::COLON)

    Language::FieldDefinition.new(
      name: name,
      arguments: args,
      type: parse_type,
      directives: parse_directives,
      description: description,
    )
  end

  private def parse_field_selection
    start = @current_token.start_position
    name_or_alias = get_name!

    if skip(Token::Kind::COLON)
      create_field(start, get_name!, name_or_alias)
    else
      create_field(start, name_or_alias, nil)
    end
  end

  private def parse_float : Float64
    literal = token_value
    advance
    literal.to_f64? || raise ParserError.new("Float cannot represent value: #{literal}")
  end

  private def parse_fragment
    start = @current_token.start_position
    expect(Token::Kind::SPREAD)

    if peek(Token::Kind::NAME) && !peek_keyword("on")
      return create_graphql_fragment_spread(start)
    end

    create_inline_fragment(start)
  end

  private def parse_fragment_definition
    expect_keyword("fragment")

    Language::FragmentDefinition.new(
      name: parse_fragment_name,
      type: expect_on_keyword_and_parse_named_type,
      directives: parse_directives,
      selections: parse_selection_set,
    )
  end

  private def parse_fragment_name : String
    raise ParserError.new("Expected fragment name, found \"on\"") if peek_keyword("on")

    get_name!
  end

  # `implements A & B` per the current spec; the pre-2018 `implements A, B`
  # form still parses because commas are insignificant.
  private def parse_implements_interfaces
    types = [] of String
    if peek_keyword("implements")
      advance
      skip(Token::Kind::AMP)

      loop do
        types.push(get_name!)
        break unless skip(Token::Kind::AMP) || peek(Token::Kind::NAME)
      end
    end

    types
  end

  private def parse_input_object_type_definition(description)
    expect_keyword("input")

    Language::InputObjectTypeDefinition.new(
      name: get_name!,
      directives: parse_directives(),
      fields: any(Token::Kind::BRACE_L, Token::Kind::BRACE_R) { parse_input_value_def },
      description: description,
    )
  end

  private def parse_input_value_def
    description = parse_description
    name = get_name!
    expect(Token::Kind::COLON)
    Language::InputValueDefinition.new(
      name: name,
      type: parse_type,
      default_value: Language.to_fvalue(get_default_constant_value),
      directives: parse_directives,
      description: description,
    )
  end

  private def parse_int : Int32 | BigInt
    literal = token_value
    advance
    literal.to_i32? || BigInt.new(literal)
  end

  private def parse_interface_type_definition(description)
    expect_keyword("interface")

    Language::InterfaceTypeDefinition.new(
      name: get_name!,
      directives: parse_directives,
      fields: any(Token::Kind::BRACE_L, Token::Kind::BRACE_R) { parse_field_definition },
      description: description,
    )
  end

  private def parse_list(is_constant) : Language::ArgumentValue
    nested do
      any(Token::Kind::BRACKET_L, Token::Kind::BRACKET_R) do
        is_constant ? parse_constant_value : parse_value_value
      end
    end
  end

  private def parse_named_definition(description)
    case @current_token.value
    when "query", "mutation", "subscription"
      parse_operation_definition
    when "fragment"
      parse_fragment_definition
    when "schema"
      parse_schema_definition
    when "scalar"
      parse_scalar_type_definition(description)
    when "type"
      parse_object_type_definition(description)
    when "interface"
      parse_interface_type_definition(description)
    when "union"
      parse_union_type_definition(description)
    when "enum"
      parse_enum_type_definition(description)
    when "input"
      parse_input_object_type_definition(description)
      # when "extend"
      #   parse_type_extension_definition
    when "directive"
      parse_directive_definition(description)
    end
  end

  private def parse_named_type : Language::TypeName
    Language::TypeName.new(name: get_name!)
  end

  private def parse_name_value : Language::ArgumentValue
    case name = get_name!
    when "true"  then true
    when "false" then false
    when "null"  then nil
    else              Language::AEnum.new(name: name)
    end
  end

  private def parse_object(is_constant)
    Language::InputObject.new(arguments: parse_object_fields(is_constant))
  end

  private def parse_object_field(is_constant)
    Language::Argument.new(
      name: get_name!,
      value: expect_colon_and_parse_value_literal(is_constant)
    )
  end

  private def parse_object_fields(is_constant)
    fields = [] of Language::Argument

    nested do
      expect(Token::Kind::BRACE_L)
      while !skip(Token::Kind::BRACE_R)
        fields.push(parse_object_field(is_constant))
      end
    end

    fields
  end

  private def parse_object_type_definition(description)
    expect_keyword("type")

    Language::ObjectTypeDefinition.new(
      name: get_name!,
      description: description,
      interfaces: parse_implements_interfaces,
      directives: parse_directives,
      fields: any(Token::Kind::BRACE_L, Token::Kind::BRACE_R) { parse_field_definition },
    )
  end

  private def parse_operation_definition
    start = @current_token.start_position

    if peek(Token::Kind::BRACE_L)
      return create_operation_definition(start)
    end

    create_operation_definition(start, get_name!, get_name)
  end

  private def parse_operation_type_definition : {String, String}
    operation = get_name!
    expect(Token::Kind::COLON)

    {operation, get_name!}
  end

  private def parse_scalar_type_definition(description)
    expect_keyword("scalar")
    name = get_name!
    directives = parse_directives

    Language::ScalarTypeDefinition.new(
      name: name,
      directives: directives,
      description: description,
    )
  end

  private def parse_schema_definition
    expect_keyword("schema")
    directives = parse_directives
    definitions = many(Token::Kind::BRACE_L, Token::Kind::BRACE_R) { parse_operation_type_definition }.to_h

    Language::SchemaDefinition.new(
      query: definitions["query"]? || raise(ParserError.new("Expected the schema definition to name a query type")),
      mutation: definitions["mutation"]?,
      subscription: definitions["subscription"]?,
      directives: directives,
    )
  end

  private def parse_selection
    peek(Token::Kind::SPREAD) ? parse_fragment : parse_field_selection
  end

  private def parse_selection_set
    nested { many(Token::Kind::BRACE_L, Token::Kind::BRACE_R) { parse_selection } }
  end

  private def parse_string : String
    value = token_value
    advance
    value
  end

  private def parse_type
    if skip(Token::Kind::BRACKET_L)
      inner = nested { parse_type }
      expect(Token::Kind::BRACKET_R)
      type = Language::ListType.new(of_type: inner)
    else
      type = parse_named_type
    end

    if skip(Token::Kind::BANG)
      return Language::NonNullType.new(of_type: type)
    end

    type
  end

  # private def parse_type_extension_definition
  #   comment = get_comment
  #   start = @current_token.start_position
  #   expect_keyword("extend")
  #   definition = parse_object_type_definition

  #   Language::TypeExtensionDefinition.new(
  #     definition: definition,
  #   )
  # end

  private def parse_union_members
    members = [] of Language::TypeName

    skip(Token::Kind::PIPE)
    loop do
      members.push(Language::TypeName.new(name: parse_named_type.name))
      break unless skip(Token::Kind::PIPE)
    end

    members
  end

  private def parse_union_type_definition(description)
    expect_keyword("union")
    name = get_name!
    directives = parse_directives
    expect(Token::Kind::EQUALS)
    types = parse_union_members

    Language::UnionTypeDefinition.new(
      name: name,
      directives: directives,
      types: types,
      description: description,
    )
  end

  private def parse_value_literal(is_constant) : Language::ArgumentValue
    token = @current_token

    case token.kind
    when Token::Kind::BRACKET_L
      return parse_list(is_constant)
    when Token::Kind::BRACE_L
      return parse_object(is_constant)
    when Token::Kind::INT
      return parse_int
    when Token::Kind::FLOAT
      return parse_float
    when Token::Kind::STRING, Token::Kind::BLOCK_STRING
      return parse_string
    when Token::Kind::NAME
      return parse_name_value
    when Token::Kind::DOLLAR
      return parse_variable if !is_constant
    end

    raise ParserError.new("Unexpected #{@current_token.kind} at #{@current_token.start_position} near #{@tokens.excerpt(@current_token.start_position)}")
  end

  private def parse_value_value : Language::ArgumentValue
    parse_value_literal(false)
  end

  private def parse_variable
    expect(Token::Kind::DOLLAR)

    Language::VariableIdentifier.new(name: get_name!)
  end

  private def parse_variable_definition : Language::VariableDefinition
    name = parse_variable.name
    type = advance_through_colon_and_parse_type
    has_default = peek(Token::Kind::EQUALS)
    default_value = Language.to_fvalue(get_default_constant_value)

    definition = Language::VariableDefinition.new(name, type, default_value)
    definition.null_default = has_default && default_value.nil?
    definition
  end

  private def parse_variable_definitions : Array(Language::VariableDefinition)
    if peek(Token::Kind::PAREN_L)
      many(Token::Kind::PAREN_L, Token::Kind::PAREN_R) { parse_variable_definition }
    else
      EMPTY_VARIABLE_DEFINITIONS
    end
  end

  private def peek(kind)
    @current_token.kind == kind
  end

  # Whether the current token is the name `keyword`, not a string saying so.
  private def peek_keyword(keyword : String) : Bool
    peek(Token::Kind::NAME) && @current_token.value == keyword
  end

  private def skip(kind)
    is_current_token_matching = @current_token.kind == kind
    advance if is_current_token_matching
    is_current_token_matching
  end

  # The text of the current token, which must be a name or a literal.
  private def token_value : String
    @current_token.value || raise ParserError.new("Unexpected #{@current_token.kind}")
  end
end
