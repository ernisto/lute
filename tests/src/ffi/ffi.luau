local args = { ... }
local libraryPath = args[2]

local c = require("@lute/ffi").c

local intCallback = c.fn(c.int)(c.int)

local Point = c.struct({ { tag = c.char }, { x = c.int }, { y = c.int } })

local lib = c.load(libraryPath, {
	call_int_callback = c.fn(c.int)(intCallback, c.int),
	call_guarded = c.fn(c.int)(intCallback, c.int),
	string_length = c.fn(c.int)(c.pointer),
	uppercase_in_place = c.fn(c.void)(c.pointer),
	store_callback = c.fn(c.void)(intCallback),
	call_stored_callback = c.fn(c.int)(c.int),
	add_int64 = c.fn(c.int64)(c.int64, c.int64),
	max_uint64 = c.fn(c.uint64)(),
	point_sum = c.fn(c.int)(Point),
	make_point = c.fn(Point)(c.char, c.int, c.int),
	greeting = c.fn(c.pointer)(),
	null_pointer = c.fn(c.pointer)(),
	same_pointer = c.fn(c.pointer)(c.pointer),
	fill_ints = c.fn(c.void)(c.pointer, c.int),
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

-- 64-bit integers: numbers or 8-byte buffers in, 8-byte buffers out
local function int64Value(b: buffer): number
	return buffer.readi32(b, 4) * 2 ^ 32 + buffer.readu32(b, 0)
end

local sum = lib.add_int64(2 ^ 40, -1)
assert(buffer.len(sum) == 8)
assert(int64Value(sum) == 2 ^ 40 - 1)

local big = buffer.create(8)
buffer.writeu32(big, 0, 0xFFFFFFFF)
buffer.writeu32(big, 4, 0x7FFFFFFF) -- 2^63 - 1, not exact as a number
local back = lib.add_int64(big, 0)
assert(buffer.readu32(back, 0) == 0xFFFFFFFF and buffer.readu32(back, 4) == 0x7FFFFFFF)

local max = lib.max_uint64()
assert(buffer.readu32(max, 0) == 0xFFFFFFFF and buffer.readu32(max, 4) == 0xFFFFFFFF)

expectError("out of range", lib.add_int64, 2 ^ 63, 0)
expectError("integer", lib.add_int64, 0.5, 0)

-- structs: tables in and out, or a buffer of the struct's exact size in
assert(Point.size == 12)
assert(lib.point_sum({ tag = 1, x = 20, y = 300 }) == 321)

local made = lib.make_point(-1, 2, 3)
assert(made.tag == -1 and made.x == 2 and made.y == 3)

local packed = buffer.create(Point.size)
buffer.writei8(packed, 0, 1)
buffer.writei32(packed, 4, 20)
buffer.writei32(packed, 8, 300)
assert(lib.point_sum(packed) == 321)

expectError("12 bytes", lib.point_sum, buffer.create(8))

-- pointers
assert(lib.greeting():string() == "hello from c")
assert(lib.greeting():string(5) == "hello")
assert(lib.null_pointer() == nil)

local ints = c.alloc(4 * 4)
lib.fill_ints(ints, 4)
assert(ints:read(c.int, 12) == 30)

ints:write(c.int, 7)
assert(ints:read(c.int) == 7)
assert(lib.same_pointer(ints) == ints)

local second = ints:offset(4)
assert(second:read(c.int) == 10)

expectError("out of bounds", ints.read, ints, c.int, 16)
expectError("out of bounds", second.read, second, c.int, 12)
expectError("only lives for one call", ints.write, ints, c.pointer, "text")

c.free(ints)
expectError("freed", ints.read, ints, c.int)
expectError("freed", second.read, second, c.int)
expectError("freed", lib.fill_ints, ints, 1)
expectError("freed", c.free, ints)
expectError("ffi.c.alloc", c.free, lib.greeting())
