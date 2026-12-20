#include <cmath>
#include <cstdint>
#include <cstring>
#include <string>
#include <type_traits>

#include "lua.h"
#include "lualib.h"

#include "primitives.h"

namespace ffi::cffi
{

const PrimitiveDef LIBFFI_PRIMITIVES[] = {
    {"void", ffi_type_void},
    {"char", ffi_type_schar},
    {"uchar", ffi_type_uchar},
    {"int", ffi_type_sint},
    {"uint", ffi_type_uint},

    {"uint8", ffi_type_uint8},
    {"int8", ffi_type_sint8},
    {"uint16", ffi_type_uint16},
    {"int16", ffi_type_sint16},
    {"uint32", ffi_type_uint32},
    {"int32", ffi_type_sint32},
    {"uint64", ffi_type_uint64},
    {"int64", ffi_type_sint64},
    {"float", ffi_type_float},
    {"double", ffi_type_double},

    {"pointer", ffi_type_pointer},
};
const size_t LIBFFI_PRIMITIVES_COUNT = sizeof(LIBFFI_PRIMITIVES) / sizeof(LIBFFI_PRIMITIVES[0]);

template<typename T>
static void pushInteger(lua_State* L, const ffi_arg* data)
{
    T value = 0;
    std::memcpy(&value, data, sizeof(value));
    lua_pushnumber(L, static_cast<double>(value));
}

// 64-bit integers do not fit a Luau number exactly, so they are read and written as 8-byte buffers.
static void push64(lua_State* L, const ffi_arg* data)
{
    std::memcpy(lua_newbuffer(L, 8), data, 8);
}

template<typename T>
static T check64(lua_State* L, int index)
{
    if (lua_isbuffer(L, index))
    {
        size_t length = 0;
        void* data = lua_tobuffer(L, index, &length);
        if (length < sizeof(T))
            luaL_error(L, "Expected a buffer of at least 8 bytes for a 64-bit integer");

        T value;
        std::memcpy(&value, data, sizeof(T));
        return value;
    }

    double number = luaL_checknumber(L, index);
    if (number != std::floor(number))
        luaL_error(L, "Expected an integer for a 64-bit integer, got %f", number);

    // 2^63 and 2^64 are exact doubles; the largest valid values are not, so compare against the bounds exclusively.
    const bool isSigned = std::is_signed_v<T>;
    const double lower = isSigned ? -9223372036854775808.0 : 0.0;
    const double upper = isSigned ? 9223372036854775808.0 : 18446744073709551616.0;
    if (number < lower || number >= upper)
        luaL_error(L, "Number %f is out of range for a 64-bit integer", number);

    return static_cast<T>(number);
}

int PrimitiveCType::deserialize(lua_State* L, const ffi_arg* data)
{
    switch (type.type)
    {
    case FFI_TYPE_VOID:
        return 0;
    case FFI_TYPE_INT:
        pushInteger<int>(L, data);
        return 1;
    case FFI_TYPE_SINT8:
        pushInteger<int8_t>(L, data);
        return 1;
    case FFI_TYPE_UINT8:
        pushInteger<uint8_t>(L, data);
        return 1;
    case FFI_TYPE_SINT16:
        pushInteger<int16_t>(L, data);
        return 1;
    case FFI_TYPE_UINT16:
        pushInteger<uint16_t>(L, data);
        return 1;
    case FFI_TYPE_SINT32:
        pushInteger<int32_t>(L, data);
        return 1;
    case FFI_TYPE_UINT32:
        pushInteger<uint32_t>(L, data);
        return 1;
    case FFI_TYPE_SINT64:
    case FFI_TYPE_UINT64:
        push64(L, data);
        return 1;
    case FFI_TYPE_FLOAT:
    {
        float value = 0.0f;
        std::memcpy(&value, data, sizeof(value));
        lua_pushnumber(L, value);
        return 1;
    }
    case FFI_TYPE_DOUBLE:
    {
        double value = 0.0;
        std::memcpy(&value, data, sizeof(value));
        lua_pushnumber(L, value);
        return 1;
    }
    case FFI_TYPE_POINTER:
    {
        void* ptr = nullptr;
        std::memcpy(&ptr, data, sizeof(ptr));
        lua_pushlightuserdata(L, ptr);
        return 1;
    }
    default:
        luaL_error(L, "Unsupported primitive type for deserialization");
        return 0;
    }
}

void PrimitiveCType::serialize(lua_State* L, int index, ffi_arg* to, CallState& state)
{
    switch (type.type)
    {
    case FFI_TYPE_VOID:
        return;
    case FFI_TYPE_INT:
    case FFI_TYPE_SINT8:
    case FFI_TYPE_SINT16:
    case FFI_TYPE_SINT32:
    {
        lua_Integer value = luaL_checkinteger(L, index);
        std::memcpy(to, &value, type.size); // Use type.size instead
        return;
    }
    case FFI_TYPE_UINT8:
    case FFI_TYPE_UINT16:
    case FFI_TYPE_UINT32:
    {
        uint32_t value = static_cast<uint32_t>(luaL_checknumber(L, index));
        std::memcpy(to, &value, type.size);
        return;
    }
    case FFI_TYPE_SINT64:
    {
        int64_t value = check64<int64_t>(L, index);
        std::memcpy(to, &value, sizeof(value));
        return;
    }
    case FFI_TYPE_UINT64:
    {
        uint64_t value = check64<uint64_t>(L, index);
        std::memcpy(to, &value, sizeof(value));
        return;
    }
    case FFI_TYPE_FLOAT:
    {
        float value = static_cast<float>(luaL_checknumber(L, index));
        std::memcpy(to, &value, sizeof(value));
        return;
    }
    case FFI_TYPE_DOUBLE:
    {
        double value = static_cast<double>(luaL_checknumber(L, index));
        std::memcpy(to, &value, sizeof(value));
        return;
    }
    case FFI_TYPE_POINTER:
    {
        void* pointerValue = nullptr;

        if (lua_isbuffer(L, index))
        {
            pointerValue = luaL_checkbuffer(L, index, nullptr);
        }
        else if (lua_type(L, index) == LUA_TSTRING)
        {
            if (!state.temporariesAllowed)
                luaL_error(L, "a string passed as a pointer only lives for one call");

            // copied, so C can neither write into nor keep a pointer to Luau's string
            size_t length = 0;
            const char* str = lua_tolstring(L, index, &length);
            pointerValue = state.create<std::string>(str, length)->data();
        }
        else if (lua_isnil(L, index))
        {
            pointerValue = nullptr;
        }
        else if (lua_islightuserdata(L, index))
        {
            pointerValue = lua_touserdata(L, index);
        }
        else
        {
            luaL_error(L, "Expected lightuserdata, buffer, string or nil for pointer type");
        }

        std::memcpy(to, &pointerValue, sizeof(pointerValue));

        return;
    }
    default:
        luaL_error(L, "Unsupported primitive type for serialization");
        return;
    }
}

} // namespace ffi::cffi
