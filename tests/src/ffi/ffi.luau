local args = { ... }
local libraryPath = args[2]

local c = require("@lute/ffi").c

local intCallback = c.fn(c.int)(c.int)

local lib = c.load(libraryPath, {
	call_int_callback = c.fn(c.int)(intCallback, c.int),
	call_guarded = c.fn(c.int)(intCallback, c.int),
	string_length = c.fn(c.int)(c.pointer),
	uppercase_in_place = c.fn(c.void)(c.pointer),
	store_callback = c.fn(c.void)(intCallback),
	call_stored_callback = c.fn(c.int)(c.int),
})

local function expectError(expected: string, f: (...any) -> ...any, ...: any)
	local ok, err = pcall(f, ...)
	assert(not ok, `expected an error containing "{expected}"`)
	assert(string.find(tostring(err), expected, 1, true), `expected an error containing "{expected}", got "{err}"`)
end

-- callbacks
local doubled = lib.call_int_callback(function(x)
	return x * 2
end, 20)
assert(doubled == 41)

expectError("callback failed", lib.call_int_callback, function()
	error("callback failed")
end, 1)

expectError("number expected", lib.call_int_callback, function()
	return "not a number"
end, 1)

local afterFailure = lib.call_int_callback(function(x)
	return x
end, 1)
assert(afterFailure == 2, "a call after a failed callback still works")

expectError("callback failed", lib.call_guarded, function()
	error("callback failed")
end, 1)

local guarded = lib.call_guarded(function(x)
	return x
end, 5)
assert(guarded == 5, "the C function finishes even when its callback fails")

-- strings and nil as pointers
assert(lib.string_length("hello") == 5)
assert(lib.string_length(nil) == -1)

local text = "abc"
lib.uppercase_in_place(text)
assert(text == "abc", "C writes to a copy, not to the Luau string")

-- long-lived closures
local double = c.closure(intCallback, function(x)
	return x * 2
end)
assert(double(4) == 8, "a closure can be called from Luau")

lib.store_callback(double)
assert(lib.call_stored_callback(21) == 42, "C can call a stored closure after the call that took it returned")

local failing = c.closure(intCallback, function()
	error("stored callback failed")
end)
lib.store_callback(failing)
expectError("stored callback failed", lib.call_stored_callback, 1)

local voidCallback = c.closure(c.fn(c.void)(c.int), function() end)
expectError("does not match", lib.store_callback, voidCallback)

lib.store_callback(nil)
