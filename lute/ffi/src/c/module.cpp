#include <string_view>
#include <vector>

#include "lua.h"
#include "lualib.h"

#include "lute/ffi.h"
#include "lute/userdatas.h"

#include "ctypes.h"
#include "library.h"
#include "types/functions.h"
#include "types/pointers.h"
#include "types/primitives.h"

namespace ffi::cffi
{

const luaL_Reg cffiLib[] = {
    {"fn", ffi::cffi::newCFunction},
    {"load", ffi::cffi::loadLibrary},
    {"struct", ffi::cffi::newCStruct},
    {"const", ffi::cffi::newCConstant},
    {"closure", ffi::cffi::newCClosure},
    {"alloc", ffi::cffi::allocPointer},
    {"free", ffi::cffi::freePointer},
    {NULL, NULL}
};

template<typename T>
void dtor_userdata(lua_State* L, void* ptr)
{
    static_cast<T*>(ptr)->~T();
}

static void openTypes(lua_State* L)
{
    {
        luaL_newmetatable(L, "ctype");

        lua_pushcfunction(
            L,
            [](lua_State* L) -> int
            {
                auto* ctype = static_cast<CType*>(luaL_checkudata(L, 1, "ctype"));
                std::string_view key = luaL_checkstring(L, 2);

                if (key == "size")
                {
                    lua_pushinteger(L, ctype->type.size);
                    return 1;
                }

                return 0;
            },
            "ctype.__index"
        );
        lua_setfield(L, -2, "__index");

        lua_pushstring(L, "ctype");
        lua_setfield(L, -2, "__type");

        lua_setuserdatametatable(L, kCTypeTag);
    }

    {
        luaL_newmetatable(L, "cclosure");

        // calling a closure from Luau calls its Luau function directly
        lua_pushcfunction(
            L,
            [](lua_State* L) -> int
            {
                auto* closure = static_cast<LuaClosure*>(lua_touserdatatagged(L, 1, kCClosureTag));
                lua_getref(L, closure->functionRef);
                lua_replace(L, 1);
                lua_call(L, lua_gettop(L) - 1, LUA_MULTRET);
                return lua_gettop(L);
            },
            "cclosure.__call"
        );
        lua_setfield(L, -2, "__call");

        lua_pushstring(L, "cclosure");
        lua_setfield(L, -2, "__type");

        lua_setuserdatametatable(L, kCClosureTag);
    }

    openPointerType(L);

    lua_setuserdatadtor(L, kCTypeTag, dtor_userdata<CType>);
    lua_setuserdatadtor(L, kCClosureTag, dtor_userdata<LuaClosure>);
    lua_setuserdatadtor(L, kCFunctionTag, dtor_userdata<CFunction>);
}
} // namespace ffi::cffi

int ffi::luaopen_cffi(lua_State* L)
{
    using namespace ffi::cffi;

    cffi::openTypes(L);

    lua_createtable(L, 0, std::size(cffiLib) + LIBFFI_PRIMITIVES_COUNT);

    luaL_register(L, nullptr, cffiLib);

    for (size_t i = 0; i < LIBFFI_PRIMITIVES_COUNT; ++i)
    {
        const auto& ct = LIBFFI_PRIMITIVES[i];
        new (lua_newuserdatataggedwithmetatable(L, sizeof(PrimitiveCType), kCTypeTag)) PrimitiveCType(ct.value);
        lua_setfield(L, -2, ct.name);
    }

    lua_setreadonly(L, -1, 1);

    return 1;
}
