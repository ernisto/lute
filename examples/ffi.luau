local c = require("@lute/ffi").c

-- memory from ffi.c.alloc is owned by Luau until ffi.c.free releases it
local pointer = c.alloc(8)

pointer:write(c.int32, 2)
pointer:write(c.int32, 3, 4)

print(pointer:read(c.int32) + pointer:read(c.int32, 4)) -- 5

c.free(pointer)
