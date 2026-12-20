#include <cstring>

#include "ffi.h"

#include "lua.h"
#include "lualib.h"

#include "lute/userdatas.h"

#include "structs.h"

namespace ffi::cffi
{

int newCStruct(lua_State* L)
{
    luaL_checktype(L, 1, LUA_TTABLE);

    std::vector<std::pair<std::string, UserdataReference<CType>>> fields;

    size_t fieldCount = lua_objlen(L, 1);

    for (size_t i = 0; i < fieldCount; i++)
    {
        if (lua_rawgeti(L, 1, i + 1) != LUA_TTABLE)
        {
            luaL_error(L, "Expected field definition table at index %zu", i + 1);
        }

        lua_pushnil(L);
        if (lua_next(L, -2) == 0)
        {
            luaL_error(L, "Expected one field in field definition table at index %zu", i + 1);
        }

        if (lua_type(L, -2) != LUA_TSTRING)
        {
            luaL_error(L, "Expected string for field name at index %zu", i + 1);
        }
        std::string fieldName = lua_tostring(L, -2);

        if (lua_type(L, -1) != LUA_TUSERDATA)
        {
            luaL_error(L, "Expected userdata for field type at index %zu", i + 1);
        }
        auto fieldType = UserdataReference<CType>{L, -1};
        lua_pop(L, 1);

        if (lua_next(L, -2) != 0)
        {
            luaL_error(L, "Expected one field in field definition table at index %zu", i + 1);
        }
        lua_pop(L, 1);

        fields.emplace_back(std::move(fieldName), std::move(fieldType));
    }


    new (lua_newuserdatataggedwithmetatable(L, sizeof(StructCType), kCTypeTag)) StructCType{fields};

    return 1;
}

int StructCType::deserialize(lua_State* L, const ffi_arg* data)
{
    const size_t fieldsCount = fields.size();

    lua_createtable(L, 0, static_cast<int>(fieldsCount));

    for (size_t i = 0; i < fieldsCount; i++)
    {
        auto& [name, type] = fields[i];
        type->deserialize(L, reinterpret_cast<const ffi_arg*>(reinterpret_cast<const char*>(data) + elementOffsets[i]));
        lua_setfield(L, -2, name.c_str());
    }

    return 1;
}

void StructCType::serialize(lua_State* L, int index, ffi_arg* to, CallState& state)
{
    if (lua_isbuffer(L, index))
    {
        size_t length = 0;
        void* data = lua_tobuffer(L, index, &length);
        if (length != type.size)
            luaL_error(L, "Expected a buffer of %d bytes for the struct, got %d bytes", int(type.size), int(length));

        std::memcpy(to, data, length);
        return;
    }

    luaL_checktype(L, index, LUA_TTABLE);

    const size_t fieldsCount = fields.size();

    for (size_t i = 0; i < fieldsCount; i++)
    {
        auto& [name, type] = fields[i];
        lua_getfield(L, index, name.c_str());
        type->serialize(L, -1, reinterpret_cast<ffi_arg*>(reinterpret_cast<char*>(to) + elementOffsets[i]), state);
        lua_pop(L, 1);
    }
}
} // namespace ffi::cffi