#include <cstdlib>
#include <cstring>
#include <string_view>
#include <utility>

#include "lua.h"
#include "lualib.h"

#include "lute/userdatas.h"

#include "ctypes.h"
#include "pointers.h"

namespace ffi::cffi
{

CPointer::CPointer(void* address, size_t size, Owner owner, std::optional<UserdataReference<CPointer>> parent)
    : address{address}
    , size{size}
    , owner{owner}
    , parent{std::move(parent)}
{
}

CPointer::~CPointer()
{
    if (owner == Owner::Owned)
        std::free(address);
}

bool CPointer::isFreed() const
{
    return owner == Owner::Freed || (parent && (*parent)->isFreed());
}

static CPointer* newPointer(
    lua_State* L,
    void* address,
    size_t size,
    CPointer::Owner owner,
    std::optional<UserdataReference<CPointer>> parent = std::nullopt
)
{
    return new (lua_newuserdatataggedwithmetatable(L, sizeof(CPointer), kCPointerTag)) CPointer{address, size, owner, std::move(parent)};
}

void pushPointer(lua_State* L, void* address)
{
    if (address)
        newPointer(L, address, 0, CPointer::Owner::Borrowed);
    else
        lua_pushnil(L);
}

static CPointer* checkLivePointer(lua_State* L, int index)
{
    auto* pointer = static_cast<CPointer*>(luaL_checkudata(L, index, CPointer::metatableName));
    if (pointer->isFreed())
        luaL_error(L, "pointer was freed");

    return pointer;
}

void* checkPointer(lua_State* L, int index)
{
    return checkLivePointer(L, index)->address;
}

/// Returns the address `offset` bytes into the pointer, checking bounds when the size is known.
static char* checkRange(lua_State* L, CPointer* pointer, int offset, size_t length)
{
    if (pointer->size != 0 && (offset < 0 || size_t(offset) + length > pointer->size))
        luaL_error(L, "access of %d bytes at offset %d is out of bounds for %d bytes", int(length), offset, int(pointer->size));

    return static_cast<char*>(pointer->address) + offset;
}

static int pointerRead(lua_State* L)
{
    CPointer* pointer = checkLivePointer(L, 1);
    auto* type = static_cast<CType*>(luaL_checkudata(L, 2, CType::metatableName));
    int offset = luaL_optinteger(L, 3, 0);

    char* data = checkRange(L, pointer, offset, type->type.size);
    return type->deserialize(L, data);
}

static int pointerWrite(lua_State* L)
{
    CPointer* pointer = checkLivePointer(L, 1);
    auto* type = static_cast<CType*>(luaL_checkudata(L, 2, CType::metatableName));
    int offset = luaL_optinteger(L, 4, 0);

    char* data = checkRange(L, pointer, offset, type->type.size);

    // the value outlives this call, so nothing may borrow memory freed when it returns
    CallState state;
    state.temporariesAllowed = false;
    type->serialize(L, 3, data, state);

    return 0;
}

static int pointerOffset(lua_State* L)
{
    CPointer* pointer = checkLivePointer(L, 1);
    int offset = luaL_checkinteger(L, 2);

    char* address = checkRange(L, pointer, offset, 0);
    size_t size = pointer->size != 0 ? pointer->size - offset : 0;

    newPointer(L, address, size, CPointer::Owner::Borrowed, UserdataReference<CPointer>{L, 1});

    return 1;
}

static int pointerString(lua_State* L)
{
    CPointer* pointer = checkLivePointer(L, 1);

    if (lua_isnoneornil(L, 2))
    {
        const char* str = static_cast<const char*>(pointer->address);
        lua_pushlstring(L, str, std::strlen(str));
        return 1;
    }

    int length = luaL_checkinteger(L, 2);
    lua_pushlstring(L, checkRange(L, pointer, 0, length), length);
    return 1;
}

static const luaL_Reg pointerMethods[] = {
    {"read", pointerRead},
    {"write", pointerWrite},
    {"offset", pointerOffset},
    {"string", pointerString},
    {nullptr, nullptr},
};

void openPointerType(lua_State* L)
{
    luaL_newmetatable(L, CPointer::metatableName);

    lua_createtable(L, 0, static_cast<int>(std::size(pointerMethods) - 1));
    luaL_register(L, nullptr, pointerMethods);
    lua_setreadonly(L, -1, 1);
    lua_setfield(L, -2, "__index");

    lua_pushcfunction(
        L,
        [](lua_State* L) -> int
        {
            auto* a = static_cast<CPointer*>(luaL_checkudata(L, 1, CPointer::metatableName));
            auto* b = static_cast<CPointer*>(luaL_checkudata(L, 2, CPointer::metatableName));
            lua_pushboolean(L, a->address == b->address);
            return 1;
        },
        "cpointer.__eq"
    );
    lua_setfield(L, -2, "__eq");

    lua_pushstring(L, CPointer::metatableName);
    lua_setfield(L, -2, "__type");

    lua_setuserdatametatable(L, kCPointerTag);

    lua_setuserdatadtor(
        L,
        kCPointerTag,
        [](lua_State* L, void* pointer)
        {
            static_cast<CPointer*>(pointer)->~CPointer();
        }
    );
}

int allocPointer(lua_State* L)
{
    int size = luaL_checkinteger(L, 1);
    if (size <= 0)
        luaL_argerror(L, 1, "size must be positive");

    void* address = std::calloc(size, 1);
    if (!address)
        luaL_error(L, "out of memory");

    newPointer(L, address, size, CPointer::Owner::Owned);
    return 1;
}

int freePointer(lua_State* L)
{
    auto* pointer = static_cast<CPointer*>(luaL_checkudata(L, 1, CPointer::metatableName));

    if (pointer->owner == CPointer::Owner::Freed)
        luaL_error(L, "pointer was already freed");

    if (pointer->owner != CPointer::Owner::Owned)
        luaL_error(L, "only memory from ffi.c.alloc can be freed");

    std::free(pointer->address);
    pointer->owner = CPointer::Owner::Freed;

    return 0;
}

} // namespace ffi::cffi
