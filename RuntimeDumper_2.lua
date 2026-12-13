local Dumper = {}
Dumper.VERSION = "2.0.0"

local unpack_fn = table.unpack or unpack
local events = {}
local event_count = 0
local last_clock = os.clock()

local config = {
    prefix = "[DUMPER]",
    output_file = "RuntimeDump.log",
    source_prefix = "captured_source_",
    max_depth = 10,
    max_items = 1000,
    max_string = 50000,
    max_events = 5000,
    include_metatable = false,
    console_output = true,
    file_output = true,
}

local function safe_tostring(value)
    local ok, result = pcall(tostring, value)
    return ok and result or "<tostring error>"
end

local function emit(line)
    line = safe_tostring(line)

    if config.console_output then
        if type(warn) == "function" then
            pcall(warn, line)
        elseif type(print) == "function" then
            pcall(print, line)
        end
    end

    if config.file_output then
        if type(writefile) == "function" then
            pcall(function()
                local previous = ""

                if type(isfile) == "function"
                    and type(readfile) == "function"
                    and isfile(config.output_file) then
                    previous = readfile(config.output_file) or ""
                end

                writefile(config.output_file, previous .. line .. "\n")
            end)
        elseif io and type(io.open) == "function" then
            pcall(function()
                local file = io.open(config.output_file, "a")
                if file then
                    file:write(line, "\n")
                    file:close()
                end
            end)
        end
    end
end

local function push_event(kind, payload)
    event_count = event_count + 1

    local event = {
        index = event_count,
        timestamp = os.clock(),
        kind = kind,
        payload = payload,
    }

    events[#events + 1] = event

    if #events > config.max_events then
        table.remove(events, 1)
    end

    return event
end

local function sorted_keys(tbl)
    local keys = {}

    for key in pairs(tbl) do
        keys[#keys + 1] = key
    end

    table.sort(keys, function(a, b)
        local ta, tb = type(a), type(b)

        if ta ~= tb then
            return ta < tb
        end

        if ta == "number" or ta == "string" then
            return a < b
        end

        return safe_tostring(a) < safe_tostring(b)
    end)

    return keys
end

local function serialize(value, state, depth)
    local value_type = type(value)

    if value_type == "nil" then
        return "nil"
    end

    if value_type == "boolean" or value_type == "number" then
        return safe_tostring(value)
    end

    if value_type == "string" then
        local text = value

        if #text > config.max_string then
            text = text:sub(1, config.max_string)
                .. "...<truncated:" .. #value .. ">"
        end

        return string.format("%q", text)
    end

    if value_type == "function" then
        local info = ""

        if debug and debug.getinfo then
            local ok, result = pcall(debug.getinfo, value, "Sln")

            if ok and result then
                info = " " .. safe_tostring(result.short_src or result.source)

                if result.linedefined then
                    info = info .. ":" .. result.linedefined
                end
            end
        end

        return "<function" .. info .. ">"
    end

    if value_type ~= "table" then
        return "<" .. value_type .. ":" .. safe_tostring(value) .. ">"
    end

    if state.seen[value] then
        return "<cycle:" .. state.seen[value] .. ">"
    end

    if depth >= config.max_depth then
        return "{...<max-depth>}"
    end

    state.next_id = state.next_id + 1

    local table_id = "table#" .. state.next_id
    state.seen[value] = table_id

    local parts = {
        "{ -- " .. table_id
    }

    local keys = sorted_keys(value)
    local limit = math.min(#keys, config.max_items)

    for i = 1, limit do
        local key = keys[i]
        local key_text

        if type(key) == "string" and key:match("^[%a_][%w_]*$") then
            key_text = key
        else
            key_text = "[" .. serialize(key, state, depth + 1) .. "]"
        end

        local item = serialize(value[key], state, depth + 1)

        parts[#parts + 1] =
            string.rep("  ", depth + 1)
            .. key_text .. " = " .. item .. ","
    end

    if #keys > limit then
        parts[#parts + 1] =
            "...<" .. (#keys - limit) .. " more entries>"
    end

    if config.include_metatable then
        local mt = getmetatable(value)

        if mt then
            parts[#parts + 1] =
                "<metatable> = "
                .. serialize(mt, state, depth + 1)
        end
    end

    parts[#parts + 1] = string.rep("  ", depth) .. "}"

    return table.concat(parts, "\n")
end

function Dumper.format(value)
    return serialize(value, {
        seen = {},
        next_id = 0,
    }, 0)
end

function Dumper.configure(options)
    if type(options) ~= "table" then
        return false
    end

    for key, value in pairs(options) do
        if config[key] ~= nil then
            config[key] = value
        end
    end

    return true
end

function Dumper.getconfig()
    local result = {}

    for key, value in pairs(config) do
        result[key] = value
    end

    return result
end

function Dumper.log(...)
    local args = {}

    for i = 1, select("#", ...) do
        args[#args + 1] = Dumper.format(select(i, ...))
    end

    local line = config.prefix .. " " .. table.concat(args, "\t")

    push_event("log", line)
    emit(line)

    return line
end

function Dumper.dump(...)
    return Dumper.log(...)
end

function Dumper.inspect(value)
    local result = Dumper.format(value)

    push_event("inspect", result)
    emit(result)

    return result
end

function Dumper.traceback(message, level)
    local trace = "<traceback unavailable>"

    if debug and debug.traceback then
        local ok, result = pcall(
            debug.traceback,
            safe_tostring(message or ""),
            (level or 1) + 1
        )

        if ok then
            trace = result
        end
    end

    push_event("traceback", trace)
    emit(trace)

    return trace
end

function Dumper.time(...)
    local now = os.clock()
    local elapsed = now - last_clock

    last_clock = now

    if select("#", ...) > 0 then
        Dumper.log(
            string.format("elapsed %.6f seconds", elapsed),
            ...
        )
    end

    return elapsed
end

function Dumper.mark(label, ...)
    local values = {}

    for i = 1, select("#", ...) do
        values[i] = select(i, ...)
    end

    local payload = {
        label = safe_tostring(label or "mark"),
        values = values,
    }

    push_event("mark", payload)
    Dumper.log("[MARK]", payload.label, unpack_fn(values))

    return payload
end

function Dumper.getevents()
    local result = {}

    for i, event in ipairs(events) do
        result[i] = event
    end

    return result
end

function Dumper.export_log()
    local lines = {}

    for _, event in ipairs(events) do
        lines[#lines + 1] =
            "[" .. event.index .. "] "
            .. safe_tostring(event.kind)
            .. " "
            .. Dumper.format(event.payload)
    end

    return table.concat(lines, "\n")
end

function Dumper.clear()
    events = {}
    event_count = 0
    last_clock = os.clock()

    if config.file_output then
        if type(writefile) == "function" then
            pcall(writefile, config.output_file, "")
        elseif io and io.open then
            pcall(function()
                local file = io.open(config.output_file, "w")

                if file then
                    file:close()
                end
            end)
        end
    end

    return true
end

function Dumper.save_source(source, label)
    if type(source) ~= "string" then
        return false, "invalid source"
    end

    local index = event_count + 1

    local safe_label = safe_tostring(label or "source")
        :gsub("[^%w_%-]", "_")

    local filename =
        config.source_prefix
        .. string.format("%04d", index)
        .. "_"
        .. safe_label
        .. ".lua"

    local ok, err = pcall(function()
        if type(writefile) == "function" then
            writefile(filename, source)
        elseif io and io.open then
            local file = assert(io.open(filename, "w"))

            file:write(source)
            file:close()
        else
            error("file writer unavailable")
        end
    end)

    push_event("source", {
        filename = filename,
        length = #source,
        saved = ok,
        error = ok and nil or safe_tostring(err),
    })

    Dumper.log(
        "source capture",
        filename,
        #source,
        ok and "saved" or err
    )

    return ok, ok and filename or err
end

function Dumper.wrap_loader(loader, label)
    assert(type(loader) == "function", "invalid loader")

    return function(source, ...)
        if type(source) == "string" then
            Dumper.save_source(source, label or "loadstring")
            Dumper.traceback("loader invoked", 2)
        end

        local results = {
            pcall(loader, source, ...)
        }

        if not results[1] then
            Dumper.log("loader error", results[2])
            error(results[2], 0)
        end

        return unpack_fn(results, 2, #results)
    end
end

function Dumper.hook_loader()
    if type(loadstring) ~= "function" then
        return false, "loadstring unavailable"
    end

    if type(hookfunction) == "function"
        and type(newcclosure) == "function" then

        local original

        local ok, result = pcall(function()
            original = hookfunction(
                loadstring,
                newcclosure(function(source, ...)
                    if type(source) == "string" then
                        Dumper.save_source(
                            source,
                            "hooked_loadstring"
                        )

                        Dumper.traceback(
                            "loadstring invoked",
                            2
                        )
                    end

                    return original(source, ...)
                end)
            )
        end)

        if not ok then
            return false, safe_tostring(result)
        end

        return true
    end

    loadstring = Dumper.wrap_loader(
        loadstring,
        "wrapped_loadstring"
    )

    return true
end

function Dumper.reset_timer()
    last_clock = os.clock()
end

setmetatable(Dumper, {
    __call = function(_, ...)
        return Dumper.log(...)
    end
})

Dumper.log("Runtime Dumper initialized", Dumper.VERSION)

return Dumper
