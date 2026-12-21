#pragma once

#include <cstddef>
#include <optional>

#include "lua.h"

#include "lute/ref.h"

namespace ffi::cffi
{

/// A C address seen from Luau. Tracks who owns the memory so a freed pointer raises an error instead of crashing.
class CPointer
{
public:
    static constexpr const char* metatableName = "cpointer";

    enum class Owner
    {
        /// Memory owned by C. Never freed from Luau.
        Borrowed,
        /// Memory from ffi.c.alloc. Freed by ffi.c.free or when garbage collected.
        Owned,
        /// Memory from ffi.c.alloc that ffi.c.free already released.
        Freed,
    };

    CPointer(void* address, size_t size, Owner owner, std::optional<UserdataReference<CPointer>> parent = std::nullopt);
    ~CPointer();

    bool isFreed() const;

    void* address;
    /// Size of the memory in bytes, or 0 when unknown.
    size_t size;
    Owner owner;
    /// Pointer this one was offset from, kept alive and checked for frees.
    std::optional<UserdataReference<CPointer>> parent;
};

/// Pushes a borrowed pointer, or nil for NULL.
void pushPointer(lua_State* L, void* address);

/// Returns the address of a pointer argument. Raises a Luau error if it was freed.
void* checkPointer(lua_State* L, int index);

void openPointerType(lua_State* L);

int allocPointer(lua_State* L);
int freePointer(lua_State* L);

} // namespace ffi::cffi
