#include "ffi.h"

#include "lute/userdatas.h"

#include "constants.h"

namespace ffi::cffi
{

int CConstant::deserialize(lua_State* L, const ffi_arg* data)
{
    return innerType->deserialize(L, data);
}

void CConstant::serialize(lua_State* L, int index, ffi_arg* to, CallState& state)
{
    innerType->serialize(L, index, to, state);
}

int newCConstant(lua_State* L)
{
    UserdataReference<CType> inner{L, -1};

    new (lua_newuserdatataggedwithmetatable(L, sizeof(CConstant), kCTypeTag)) CConstant{std::move(inner)};

    return 1;
}

} // namespace ffi::cffi