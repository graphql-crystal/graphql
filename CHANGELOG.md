# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.10.0] - 2026-12-24

### Fixed

- Malformed queries can no longer raise anything but a syntax error in the
  response. A stray character near the start of a query raised `IndexError`
  out of `Schema#execute`, a non-ASCII digit `ArgumentError`, a schema
  definition without a query type `KeyError`, and a deeply nested list type
  such as `[[[...]]]` overflowed the stack and killed the process
- List defaults of variables, `query ($ids: [Int!] = [1, 2])`, work instead of
  raising `TypeCastError` out of `Schema#execute`
- Unicode escapes in strings stand for the character they name. `\u0041` used
  to come out as `0`. Surrogate pairs and `\u{1F600}` are supported
- Block strings follow the spec: common indentation and surrounding blank
  lines are removed, backslashes are literal, `\"""` is recognized next to the
  closing quotes, and `\r\n` line breaks are accepted
- Comments are accepted between any two tokens and may contain backslashes
- Queries with characters outside ASCII are parsed in linear instead of
  quadratic time. A 200 KB query took minutes
- Names and numbers consist of ASCII characters only, a number may not run
  into a name (`0xF`), fragments must be named, and float literals too large
  to represent are reported as such
- Descriptions of a schema definition are no longer attached to the next type;
  a leading `|` and `repeatable` are parsed
- Printing a document keeps fragment spreads without directives, which used to
  vanish, and variables inside input objects, which raised `TypeCastError`.
  Descriptions of input fields are printed once instead of twice, backslashes
  in descriptions are escaped, multi-line descriptions keep their indentation,
  and directives of an object type follow its `implements` clause as the
  grammar requires
- A fragment that spreads itself below a field, `fragment F on User { friends {
  ...F } }`, is reported as an error. It used to recurse until the stack
  overflowed, which kills the process
- `max_depth` applies to the query with its fragments expanded. Fragments that
  nest within the limit one by one could still overflow the stack together
- A fragment is applied to an object once, as the spec requires, however often
  it is spread. A query of a few hundred bytes could keep the server busy
  forever by spreading each fragment twice in the previous one. Counting an
  operation's fields for `max_complexity` had the same problem, and both now
  take time proportional to the size of the query
- An explicit `null`, literal or in a variable, reaches a nilable argument or
  input field as `nil`. The default value used to replace it, so clients had no
  way to unset a value. A variable the client leaves out still counts as not
  given, and the default applies
- `null` for a variable of a non-null type is rejected before execution
- Variables are filled in at any depth of a list. `[[$a]]` failed with "bad
  type for argument"
- Variables of fragments the operation does not use no longer fail the request
- Fields that share a response key but differ in name or arguments are reported
  as an error instead of silently answering with the first one
- WebSocket transport: subscriptions end when the connection does, whatever
  ended it. A message that was not a JSON object, a violation of the WebSocket
  protocol, an exception from the context block or a client leaving in the
  middle of a large response over TLS left every subscription of the connection
  running, and rendering events, until the process ended
- WebSocket transport: every operation runs in its own fiber. A slow query
  blocked the whole connection, including the replies to pings, and could be
  neither completed by the client nor noticed as a duplicate id
- WebSocket transport: reusing an id right after `complete` no longer ends the
  new subscription and leaks it, nothing is sent after `error`, messages that
  arrive after a close are not executed, and replies to WebSocket pings no
  longer mix with events that are being sent
- WebSocket transport: requests that cannot be executed are answered with
  `error` for every type of operation, payload fields of the wrong type and
  binary messages close the connection with 4400, text that is not UTF-8 closes
  it with 1007, and long close reasons are shortened to what a close frame can
  hold. `max_depth` of the context applies to subscriptions above 100 as well
- An exception that `handle_exception` lets bubble up while a subscription event
  is resolved is delivered as the error "subscription failed". It used to look
  like the normal end of the stream
- `Broadcast` drops closed subscribers when others subscribe. A topic nobody
  publishes to kept all of them
- Every type a field or argument uses is part of the schema. Those only used by
  an instance variable, in a nested list or in a list with nilable elements were
  missing, which also made introspection fail
- Types, constants and default values mean the same in the schema as in the
  declaration they are part of. They used to be looked up from the query type,
  so names from another module did not compile, or silently referred to something
  else of that name
- Objects join an interface or union by way of another module, too, and are
  listed once. An object of a subclass without annotation counts as the type it
  derives from: `__typename` returned the name of the subclass, and fragments did
  not apply to it
- A field that is declared to return an object type returns that type. If the
  resolver returned an object of a subclass that is a type of its own,
  `__typename` and fragments went by the subclass, which clients do not expect
  there. Interfaces and unions are for fields that return different types
- Abstract classes without annotation can be the base of root types and input
  objects, and root types can have subclasses
- A field declared more than once, by a getter and the interface it implements
  for example, is one field instead of a compile error or a duplicate in the
  schema. An override with a `name` of its own keeps its arguments apart from
  those of the original, and description and deprecation of an inherited field
  are those of the closest class that declares it
- Methods like `active?` and `getter? active` work as the field `active`.
  Arguments may be named like keywords and follow a bare `*`, and the context
  parameter may be nilable or accept several types of context
- Default values of every type compile and are printed: `[] of String`, `1` for
  a `Float64`, `:red` for an enum, scalars and input objects
- Two types with the same GraphQL name raise when the schema is created. Fields
  used to refer to either of them
- Declarations that cannot work are compile errors: unions of Crystal types,
  objects as arguments, input objects as results, channels outside of a
  subscription type and fields without one inside
- An exception without a message is reported under the name of its class. The
  field was null without any error
- An exception raised by `handle_exception` leaves `Schema#execute` directly. It
  used to be passed to `handle_exception` again for every enclosing object, which
  could turn it into an error. All errors go through `handle_exception` in the
  same way, whether fields are resolved one by one or concurrently
- Enum values are matched by their exact name first, and an unknown one is an
  error of the field. They are returned under the name in the schema even if the
  enum has its own `to_s`, and values without a name are an error
- Custom scalars accept booleans, lists and objects. One that writes `null` in
  a field that must not be null is an error. `ID` accepts integers of any size,
  and `Float32` works in both directions
- Arguments and input fields given twice are errors, and so are unknown arguments
  of `__typename`, `__schema` and `__type`. A client can no longer pass an
  argument under the name of the context parameter
- Introspection reports `isRepeatable`, a reason for `deprecated: true`, and
  directive locations as the enum `__DirectiveLocation`
- `max_concurrency` counts the fiber that called `execute`, so there is never one
  resolver more than it allows
- A string that is not valid UTF-8 no longer makes the whole response unreadable
- `Context#fragments` has the fragments of the current request only. It collected
  those of all requests if a context was used for several
- Errors keep their location when several threads resolve the same field

### Changed

- Responses are written into a single buffer, and what a selection set comes to
  is worked out once per type of object instead of for every object. The lexer
  is faster, `ID` arguments are no longer converted to JSON and back, and small
  queries allocate less. The benchmark reports 2 to 5 times the throughput and
  45 to 80 percent fewer bytes per request across its scenarios, on top of what
  the following entry says
- Fewer allocations per request: positions for error locations are derived
  on demand, nodes without arguments or directives share empty arrays, plain
  selection sets are resolved without an intermediate field map, requests
  without variables skip variable resolution, leaf fields and list elements
  allocate no error arrays, and sequential list elements no longer create a
  closure each. The benchmark reports 25 to 45 percent fewer bytes per request
  and 18 to 46 percent more throughput across its scenarios

## [0.9.4] - 2026-10-09

### Fixed

- Objects implementing several interfaces are printed as
  `implements A & B`, the syntax the spec has used since 2018 and the only
  one current graphql-js accepts. The parser accepts `&` too, and still
  accepts the old comma form

### Changed

- The library's built-in scalars (`ID`, `BigInt` and the rest) take the same
  direct write path as other leaves; only custom scalars are still buffered.
  About 10 to 20 percent more throughput on responses carrying ids

### Fixed

- An error that reaches the root of the response carries no empty `path`

### Added

- `bench/bench.cr`, an end-to-end benchmark with realistic scenarios and a
  `--compare` mode, so changes can be measured before and after

## [0.9.3] - 2026-10-09

### Changed

- Sequential execution, the default, writes scalar and enum values and lists
  of them straight into the response instead of rendering each field into
  its own buffer first. Object values keep the buffer so a failing non-null
  descendant can still discard partial output. Responses are byte-identical
  and about twice as fast to produce

### Fixed

- A resolver returning NaN or an infinity produces an error for that field
  instead of invalid JSON

### Changed

- Ameba lint runs in CI with the configuration in `.ameba.yml`, and the code
  base passes it. Parser errors that used to be nil assertions on malformed
  input are now raised as `ParserError` with a message

- CI runs the suite on Crystal 1.4.1, the oldest supported compiler, as well
  as on the latest release. The transport spec no longer depends on standard
  library additions newer than the floor

## [0.9.2] - 2026-10-09

### Fixed

- Queries nesting selection sets, lists or input objects more than
  `Context#max_depth` levels (100 by default) are rejected while parsing.
  Before, a query a few thousand levels deep overflowed the stack and killed
  the process

### Changed

- `GraphQL::Language.parse` takes a `max_depth` argument. The unused
  `Parser#max_nesting` property is gone

## [0.9.1] - 2026-10-09

### Added

- Introspection covers the October 2021 spec: `__Schema.description`,
  `__Type.specifiedByURL`, `__Type.isOneOf`, `__Directive.isRepeatable`,
  `__InputValue.isDeprecated` and `deprecationReason`, and the
  `includeDeprecated` argument on `args` and `inputFields`. The introspection
  query generated by current graphql-js, Apollo and GraphiQL with every option
  enabled now succeeds; before, its unknown arguments nulled the whole
  response
- `deprecated` in a field's `arguments` option deprecates an argument or
  input object field
- `values` on `GraphQL::Enum` sets descriptions and deprecations of enum
  members
- `specified_by_url` on `GraphQL::Scalar`
- `@specifiedBy` is listed among the schema's directives, and `@deprecated`
  reports its spec locations and default reason

## [0.9.0] - 2026-10-09

### Added

- Subscriptions: a `GraphQL::BaseSubscription` type whose fields return a
  `Channel`, `Schema#subscribe` returning a `GraphQL::Subscription` that
  yields response documents,
  `GraphQL::Broadcast` for publishing to many subscribers, and
  `GraphQL::Transport::WebSocket` implementing the `graphql-transport-ws`
  protocol, loaded with `require "graphql/transport/ws"` (graphql-crystal/graphql#4)
- Introspection reports `subscriptionType`

### Changed

- Running a subscription through `Schema#execute` reports "subscription
  operations must be started with Schema#subscribe"

## [0.8.0] - 2026-10-09

### Added

- Interfaces: annotate an abstract class or module with `GraphQL::Interface`
  and inherit from or include it. Fields may return the interface, fragments
  with a type condition select implementation-specific fields, and
  introspection reports `interfaces` and `possibleTypes` (graphql-crystal/graphql#28)
- Unions: annotate a module with `GraphQL::Union` and include it in the
  member objects (graphql-crystal/graphql#29)
- The `__type(name:)` introspection meta-field, which was missing

### Fixed

- A field overridden in a subclass is listed once in the schema instead of
  once per definition

- Errors raised while resolving a field carry `locations` with the line and
  column of that field in the query, as the spec requires. Fragment errors
  point at the spread

### Changed

- Request-level errors, such as a missing variable or a syntax error, no
  longer carry an empty `path`. The spec reserves `path` for field errors

## [0.7.2] - 2026-10-09

### Fixed

- Argument and input object field names overridden through the `arguments`
  option of `GraphQL::Field` are now honored at execution time. Before, the
  schema advertised the override but the resolver only looked up the Crystal
  name, so renamed arguments were never found
- Unknown arguments on a field and unknown fields on an input object are
  reported instead of being silently dropped
- Unknown directives on a selection are reported instead of being ignored
- A selection set on a scalar or enum field, and a missing selection set on
  an object field, are reported instead of being ignored
- A query without any operation reports "query does not contain an
  operation" instead of complaining about multiple operations

## [0.7.1] - 2026-10-09

### Fixed

- Errors inside list arguments name the argument instead of always saying
  "argument name"
- A single value passed where a list is expected is coerced to a one-element
  list, as the spec requires
- List arguments with nullable elements, such as `Array(String?)`, accept
  `null` elements instead of failing with a type cast error
- Integer literals and variables outside the 32-bit range reach custom
  scalars such as `BigInt` instead of being rejected by the parser. `Int`
  arguments still reject them, now at the argument with its path
- `BigInt` arguments accept integer literals as well as strings
- Input object constructors with untyped arguments fail to compile with
  "args must have type restriction" instead of an internal macro error

## [0.7.0] - 2026-10-09

### Changed

- Fields whose resolver raises are now `null` in the response instead of
  being left out. When the field is non-null, the null propagates to the
  nearest nullable ancestor, up to `"data": null`, as the spec requires.
  Lists behave the same way per element

### Fixed

- Integer literals outside the 32-bit range are rejected with
  "Int cannot represent non 32-bit signed integer value" instead of being
  reported as a missing argument
- `ID` arguments accept integer literals and variables, as the scalar's
  description already promised
- Fields returning lists with nullable elements, such as `Array(Thing?)`,
  no longer fail to compile

## [0.6.0] - 2026-10-09

### Added

- `Context#max_complexity` rejects operations that select more fields than
  allowed, counted statically with fragments expanded, before any resolver
  runs. `Context#complexity` reports the count. Both properties existed since
  the first release but were never read

### Fixed

- Inline fragments and fragment spreads whose type condition names a
  different type are skipped instead of resolving their fields against the
  wrong object and reporting "Field is not defined"

## [0.5.3] - 2026-10-09

### Fixed

- A fragment that spreads itself, directly or through other fragments, now
  returns a "fragment X spreads itself" error. Previously it recursed until
  the process died of a stack overflow
- `@skip` and `@include` with a missing `if` argument, a non-boolean value,
  or a null variable now return an error for that selection instead of
  raising a `TypeCastError` out of `Schema#execute`

## [0.5.2] - 2026-10-09

### Fixed

- Nullable variables may be omitted or set to `null`, and defaults declared in
  the operation (`query ($n: Int = 1)`) are applied. Previously every omitted
  variable failed the whole request with "missing variable"
- `null` literals and `null` variable values are accepted for nullable
  arguments instead of failing with "bad type for argument"
- Omitting a non-null variable now reports "missing required variable", and a
  variable whose value cannot be converted reports the conversion error
  instead of "missing variable"
- Syntax errors in a query are returned in the `errors` array instead of
  raising `GraphQL::ParserError` out of `Schema#execute`
- Unsupported operation types such as `subscription` return an error instead
  of an empty response
- Error paths for list elements no longer repeat the field name
  (`["items", 0, "items", "boom"]` is now `["items", 0, "boom"]`), and nested
  lists include every index
- Root mutation fields are resolved serially even when `max_concurrency` is
  set, as the spec requires. Nested fields still run concurrently
- Fields selected through fragment spreads and inline fragments keep their
  position in the response, and fields sharing a response key are merged
  instead of emitting duplicate keys

## [0.5.1] - 2026-10-09

### Fixed

- Array and array-of-enum default values on field arguments and input object
  fields no longer fail to compile (graphql-crystal/graphql#39)

## [0.5.0] - 2026-10-09

### Added

- Concurrent resolution of fields and array elements, opt-in via
  `Context#max_concurrency`
- `Context#in_flight` reports how many resolver fibers are still running
- Unhandled exceptions raised from `Context#handle_exception` now bubble up
  through `Schema#execute` instead of being swallowed
- Directives are now parsed on schema definitions

### Fixed

- Resolver fibers no longer leak when a sibling field or array element raises
  an exception that bubbles up (graphql-crystal/graphql#48, graphql-crystal/graphql#52)
- Output object types that are only referenced implicitly, such as the element
  type of a nested array, are now generated in the schema (graphql-crystal/graphql#41)
- Introspection now includes fields inherited from parent classes
- Block strings containing `"` characters are now lexed correctly
- Quotes in descriptions are escaped in the generated schema
- "Field is not defined" errors now name the field

### Changed

- Fields and array elements are resolved sequentially unless
  `Context#max_concurrency` is set. Earlier unreleased builds spawned one fiber
  per field and array element with no limit
- CI no longer runs on a schedule, and now checks formatting

## [0.4.0] - 2022-03-29

### Added

- Base classes
- Custom exception handler on `Context`
- BigInt scalar
- Instance vars support

### Fixed

- Fixed enums in input objects
- Arrays can now be nested
- Array members are now marked as non-null unless nilable

### Changed

- Removed implicit Int64 conversion
