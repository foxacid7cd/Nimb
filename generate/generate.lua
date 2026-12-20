-- SPDX-License-Identifier: MIT

-- Generates Nimb's Swift bindings for the Neovim API, from the API metadata of
-- the nvim running it, or of a JSON file:
--   nvim --clean -l generate/generate.lua OUTPUT_DIR [API_INFO_JSON]

local acronyms = { ID = true, IDX = true, RPC = true, UI = true, URL = true, UUID = true }

local function camel_case(name, capitalized)
  local words = {}
  for word in name:gmatch "[^_]+" do
    word = word:sub(1, 1):lower() .. word:sub(2)
    if #words > 0 or capitalized then
      word = acronyms[word:upper()] and word:upper() or word:sub(1, 1):upper() .. word:sub(2):lower()
    end
    words[#words + 1] = word
  end
  return table.concat(words)
end

local function literal(text) return '"' .. text:gsub('[\\"]', "\\%0") .. '"' end

-- Value types

---Bindings for a Buffer, Window or Tabpage, which travel as msgpack ext values.
local function reference_type(name, signature, bound_name)
  local reference = "References." .. name
  return {
    signature = signature,
    value_encoder = { ".ext(type: " .. reference .. ".type, data: ", ".data)" },
    value_decoder = function(expr, bound)
      local raw = "raw" .. bound_name(bound)
      return ("case let .ext(%sType, %sData) = %s,\nlet %s = %s(type: %sType, data: %sData)"):format(
        raw,
        raw,
        expr,
        bound,
        reference,
        raw,
        raw
      )
    end,
    element_encoder = ".ext(type: " .. reference .. ".type, data: $0.data)",
    element_decoder = "$0.ext.flatMap { " .. reference .. "(type: $0.type, data: $0.data) }",
  }
end

local function element_reference_type(name)
  if name == "Buffer" or name == "Window" or name == "Tabpage" then
    return reference_type(name, "References." .. name, function(bound) return bound end)
  end
end

---grid_line's cell array, retyped so it is decoded once off the wire.
local raw_cell_runs = {
  signature = "RawCellRuns",
  value_encoder = { ".array(", ".asValues)" },
  value_decoder = function(expr, bound) return ("let %s = RawCellRuns(%s)"):format(bound, expr) end,
  element_encoder = "$0",
  element_decoder = "$0",
}

local scalars = {
  Integer = { "integer", "Int" },
  LuaRef = { "integer", "Int" },
  Float = { "float", "Double" },
  String = { "string", "String" },
  Boolean = { "boolean", "Bool" },
  -- Neovim renamed this to "Dict" for functions, while ui_events kept "Dictionary".
  Dict = { "dictionary", "[Value: Value]" },
  Dictionary = { "dictionary", "[Value: Value]" },
}

---Resolves a type of the metadata, such as "ArrayOf(Integer, 2)", to the Swift
---type it is bound as.
local function resolve(raw, custom)
  if custom then return { kind = "custom", custom = custom, signature = custom.signature } end
  -- The fixed length of ArrayOf(T, N) is dropped, since it would take a tuple.
  -- Object elements stay untyped, as [Value] already says.
  local element = raw:match "^ArrayOf%(%s*([^,%)]-)%s*[,%)]"
  if element and element ~= "Object" then
    element = resolve(element, element_reference_type(element))
    return { kind = "array_of", element = element, signature = "[" .. element.signature .. "]" }
  elseif vim.startswith(raw, "Array") then
    return { kind = "array", signature = "[Value]" }
  elseif scalars[raw] then
    return { kind = scalars[raw][1], signature = scalars[raw][2] }
  elseif raw == "void" then
    return { kind = "void", signature = "Void" }
  end
  return { kind = "value", signature = "Value" }
end

---Turns one element into a Value, given $0.
local function element_encoder(type)
  if type.kind == "custom" then
    return type.custom.element_encoder
  elseif type.kind == "array_of" then
    return ".array($0.map { " .. element_encoder(type.element) .. " })"
  elseif type.kind == "value" or type.kind == "void" then
    return "$0"
  end
  return "." .. type.kind .. "($0)"
end

---Recovers one element from a Value, given $0, or nil.
local function element_decoder(type)
  if type.kind == "custom" then
    return type.custom.element_decoder
  elseif type.kind == "array_of" then
    return "Value.decodeArray($0, { " .. element_decoder(type.element) .. " })"
  elseif type.kind == "value" or type.kind == "void" then
    return "$0"
  end
  return "$0." .. type.kind
end

local function encode(type, expr)
  if type.kind == "custom" then
    return type.custom.value_encoder[1] .. expr .. type.custom.value_encoder[2]
  elseif type.kind == "array_of" then
    return (".array(%s.map { %s })"):format(expr, element_encoder(type.element))
  elseif type.kind == "value" or type.kind == "void" then
    return expr
  end
  return (".%s(%s)"):format(type.kind, expr)
end

---A condition that binds name to the decoded expr.
local function decode(type, expr, name)
  if type.kind == "custom" then
    return type.custom.value_decoder(expr, name)
  elseif type.kind == "array_of" then
    return ("let %s = Value.decodeArray(%s, { %s })"):format(name, expr, element_decoder(type.element))
  elseif type.kind == "value" or type.kind == "void" then
    return expr
  end
  return ("case let .%s(%s) = %s"):format(type.kind, name, expr)
end

-- Metadata

local function sorted_by_id(dictionary)
  local list = {}
  for name, entry in pairs(dictionary) do
    list[#list + 1] = { name = name, id = entry.id }
  end
  table.sort(list, function(a, b) return a.id < b.id end)
  return list
end

local function parameters(raw_parameters, types)
  local result = {}
  for _, raw in ipairs(raw_parameters) do
    local raw_type, name = raw[1], raw[2]
    if type(raw_type) == "string" and type(name) == "string" then
      local custom
      for _, reference in ipairs(types) do
        if reference.name == raw_type then
          name = reference.name:sub(1, 1):lower() .. reference.name:sub(2) .. "ID"
          custom = reference_type(
            reference.name,
            "References." .. reference.name,
            function(bound) return bound:sub(1, 1):upper() .. bound:sub(2) end
          )
        end
      end
      -- api-contract lets clients omit opts.
      local default = name == "opts" and (raw_type == "Dict" or raw_type == "Dictionary") and "[:]" or nil
      result[#result + 1] = { name = camel_case(name, false), type = resolve(raw_type, custom), default = default }
    end
  end
  return result
end

local function load_metadata(info)
  local types = sorted_by_id(info.types)
  local metadata = { types = types, error_types = sorted_by_id(info.error_types), functions = {}, ui_events = {} }
  for _, raw in ipairs(info.functions) do
    assert(type(raw.method) == "boolean" and type(raw.since) == "number", "Could not parse function " .. raw.name)
    if not raw.deprecated_since then
      metadata.functions[#metadata.functions + 1] = {
        name = raw.name,
        parameters = parameters(raw.parameters, types),
        return_type = resolve(raw.return_type),
      }
    end
  end
  for _, raw in ipairs(info.ui_events) do
    local event = { name = raw.name, parameters = parameters(raw.parameters, types) }
    if raw.name == "grid_line" then
      for _, parameter in ipairs(event.parameters) do
        if parameter.name == "data" then parameter.type = resolve(nil, raw_cell_runs) end
      end
    end
    metadata.ui_events[#metadata.ui_events + 1] = event
  end
  metadata.ui_options = info.ui_options
  return metadata
end

-- Swift source

local function source()
  local lines, depth = {}, 0
  local self = {}
  function self.line(text)
    for line in ((text or "") .. "\n"):gmatch "(.-)\n" do
      lines[#lines + 1] = line == "" and "" or ("  "):rep(depth) .. line
    end
  end
  function self.indent() depth = depth + 1 end
  function self.dedent() depth = depth - 1 end
  function self.open(text)
    self.line(text .. " {")
    self.indent()
  end
  function self.close()
    self.dedent()
    self.line "}"
  end
  function self.text()
    return "// Generated from Neovim's API metadata by generate/generate.lua.\n\n" .. table.concat(lines, "\n") .. "\n"
  end
  return self
end

local function names(list, format)
  local result = {}
  for _, parameter in ipairs(list) do
    result[#result + 1] = format(parameter)
  end
  return table.concat(result, ", ")
end

local function declaration(parameter)
  return parameter.name .. ": " .. parameter.type.signature .. (parameter.default and " = " .. parameter.default or "")
end

-- Stored properties and the public memberwise init, which @PublicInit would otherwise expand.
local function memberwise(s, list)
  for _, parameter in ipairs(list) do
    s.line(("public var %s: %s"):format(parameter.name, parameter.type.signature))
  end
  if #list > 0 then s.line() end
  if #list == 0 then
    s.line "public init() {}"
    return
  end
  s.open(("public init(%s)"):format(names(list, declaration)))
  for _, parameter in ipairs(list) do
    s.line(("self.%s = %s"):format(parameter.name, parameter.name))
  end
  s.close()
end

local files = {}

function files.APIFunctions(metadata)
  local s = source()
  s.line "import NimbCore"
  s.line()
  s.open "public enum APIFunctions"
  for index, fn in ipairs(metadata.functions) do
    if index > 1 then s.line() end
    s.open(("public struct %s: APIFunction"):format(camel_case(fn.name, true)))
    s.line("public static let method = " .. literal(fn.name))
    s.line()
    memberwise(s, fn.parameters)
    s.line()
    s.open "public var parameters: [Value]"
    s.line(("return [%s]"):format(names(fn.parameters, function(p) return encode(p.type, p.name) end)))
    s.close()
    if fn.return_type.kind == "void" or fn.return_type.kind == "value" then
      s.line()
      s.line("public typealias Success = " .. fn.return_type.signature)
    else
      s.line()
      s.open(("public static func decodeSuccess(from raw: Value) throws -> %s"):format(fn.return_type.signature))
      s.open(("guard %s else"):format(decode(fn.return_type, "raw", "value")))
      s.line 'throw Failure("failed decoding success return value", raw)'
      s.close()
      s.line "return value"
      s.close()
    end
    s.close()
  end
  s.close()
  s.line()
  s.open "public extension API"
  for index, fn in ipairs(metadata.functions) do
    if index > 1 then s.line() end
    if fn.return_type.kind ~= "void" then s.line "@discardableResult" end
    local signature = names(fn.parameters, declaration)
    s.open(("func %s(%s) async throws -> %s"):format(camel_case(fn.name, false), signature, fn.return_type.signature))
    s.line(
      ("try await call(APIFunctions.%s(%s))"):format(
        camel_case(fn.name, true),
        names(fn.parameters, function(p) return p.name .. ": " .. p.name end)
      )
    )
    s.close()
  end
  s.close()
  return s.text()
end

function files.UIEvent(metadata)
  local s = source()
  s.line "import NimbCore"
  s.line()
  s.open "public enum UIEvent: Sendable, Equatable"
  for _, event in ipairs(metadata.ui_events) do
    if #event.parameters > 0 then
      s.line(("case %s([%s])"):format(camel_case(event.name, false), camel_case(event.name, true)))
    else
      s.line("case " .. camel_case(event.name, false))
    end
  end
  for _, event in ipairs(metadata.ui_events) do
    if #event.parameters > 0 then
      s.line()
      s.open(("public struct %s: Sendable, Hashable"):format(camel_case(event.name, true)))
      memberwise(s, event.parameters)
      s.close()
    end
  end
  s.close()
  s.line()
  s.open "public extension Array<UIEvent>"
  s.open "init(rawRedrawNotificationParameters: some Sequence<Value>) throws"
  s.line "var accumulator = [UIEvent]()"
  s.open "for rawParameter in rawRedrawNotificationParameters"
  s.open "guard case let .array(rawParameter) = rawParameter else"
  s.line 'throw Failure("redraw batch is not an array", rawParameter)'
  s.close()
  s.open "guard case let .string(uiEventName) = rawParameter.first else"
  s.line 'throw Failure("redraw batch has no event name", rawParameter.first as Any)'
  s.close()
  s.open "switch uiEventName"
  for _, event in ipairs(metadata.ui_events) do
    local case = camel_case(event.name, false)
    local failure = ("throw Failure(%s, rawUIEvent)"):format(literal("invalid " .. event.name .. " event"))
    s.line(("case %s:"):format(literal(event.name)))
    s.indent()
    if #event.parameters > 0 then
      s.line(("var localAccumulator = [UIEvent.%s]()"):format(camel_case(event.name, true)))
    end
    s.open "for rawUIEvent in rawParameter.dropFirst()"
    if #event.parameters == 0 then
      s.open "guard case .array = rawUIEvent else"
    else
      s.open "guard case let .array(rawUIEventParameters) = rawUIEvent else"
    end
    s.line(failure)
    s.close()
    -- Parameters a newer Neovim appends are ignored, as ui-events asks.
    local conditions = { "rawUIEventParameters.count >= " .. #event.parameters }
    if #event.parameters == 0 then conditions = {} end
    for index, parameter in ipairs(event.parameters) do
      if parameter.type.kind ~= "value" then
        conditions[#conditions + 1] =
          decode(parameter.type, ("rawUIEventParameters[%d]"):format(index - 1), parameter.name)
      end
    end
    if #conditions == 1 then
      s.open(("guard %s else"):format(conditions[1]))
    elseif #conditions > 1 then
      s.line "guard"
      s.indent()
      s.line(table.concat(conditions, ",\n"))
      s.dedent()
      s.open "else"
    end
    if #conditions > 0 then
      s.line(failure)
      s.close()
    end
    for index, parameter in ipairs(event.parameters) do
      if parameter.type.kind == "value" then
        s.line(("let %s = rawUIEventParameters[%d]"):format(parameter.name, index - 1))
      end
    end
    if #event.parameters > 0 then
      s.line(
        ("localAccumulator.append(.init(%s))"):format(
          names(event.parameters, function(p) return p.name .. ": " .. p.name end)
        )
      )
    else
      s.line(("accumulator.append(.%s)"):format(case))
    end
    s.close()
    if #event.parameters > 0 then s.line(("accumulator.append(.%s(localAccumulator))"):format(case)) end
    s.dedent()
  end
  s.line "default:"
  s.line "  // An event of a newer Neovim."
  s.line "  continue"
  s.close()
  s.close()
  s.line "self = accumulator"
  s.close()
  s.close()
  return s.text()
end

function files.References(metadata)
  local s = source()
  s.line "import Foundation"
  s.line()
  s.open "public enum References"
  for index, reference in ipairs(metadata.types) do
    if index > 1 then s.line() end
    s.open(("public struct %s: Sendable, Hashable"):format(reference.name))
    s.line(("public static let type: Int8 = %d"):format(reference.id))
    s.line "public static let current = Self(data: .init([0]))"
    s.line()
    s.line "public var data: Data"
    s.line()
    s.open "public init(data: Data)"
    s.line "self.data = data"
    s.close()
    s.line()
    s.open "public init?(type: Int8, data: Data)"
    s.open(("guard type == References.%s.type else"):format(reference.name))
    s.line "return nil"
    s.close()
    s.line "self = .init(data: data)"
    s.close()
    s.close()
  end
  s.close()
  return s.text()
end

function files.UIOption(metadata)
  local s = source()
  s.open "public enum UIOption: String"
  for _, option in ipairs(metadata.ui_options) do
    s.line(("case %s = %s"):format(camel_case(option, false), literal(option)))
  end
  s.close()
  return s.text()
end

function files.APIError(metadata)
  local s = source()
  s.open "public enum APIError: Int, Sendable, Hashable"
  for _, error_type in ipairs(metadata.error_types) do
    s.line(("case %s = %d"):format(camel_case(error_type.name, false), error_type.id))
  end
  s.close()
  return s.text()
end

-- Main

local output, json = _G.arg[1], _G.arg[2]
assert(output, "usage: nvim --clean -l generate/generate.lua OUTPUT_DIR [API_INFO_JSON]")
local info
if json then
  local handle = assert(io.open(json))
  info = vim.json.decode(handle:read "*a")
  handle:close()
else
  info = vim.fn.api_info()
end
local metadata = load_metadata(info)
vim.fn.mkdir(output, "p")
for _, name in ipairs { "APIError", "APIFunctions", "References", "UIEvent", "UIOption" } do
  local handle = assert(io.open(output .. "/" .. name .. ".swift", "w"))
  handle:write(files[name](metadata))
  handle:close()
end
