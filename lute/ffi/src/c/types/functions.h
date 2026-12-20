#pragma once

#include <cstddef>
#include <memory>
#include <thread>
#include <vector>

#include "ffi.h"
#include "ctypes.h"
#include "lute/ref.h"

namespace ffi::cffi
{

struct FunctionInfo
{
    FunctionInfo(std::vector<UserdataReference<CType>> argTypes, UserdataReference<CType> retType)
        : argumentTypes{std::move(argTypes)}
        , returnType{std::move(retType)}
    {
        argumentTypePointers = std::make_unique<ffi_type*[]>(argumentTypes.size() + 1);
        for (size_t i = 0; i < argumentTypes.size(); ++i)
        {
            argumentTypePointers[i] = &argumentTypes[i]->type;
        }
        argumentTypePointers[argumentTypes.size()] = nullptr;
    }

    FunctionInfo(const FunctionInfo& other)
        : FunctionInfo(other.argumentTypes, other.returnType) {};
    FunctionInfo& operator=(const FunctionInfo& other)
    {
        if (this != &other)
        {
            std::vector<UserdataReference<CType>> newArgTypes;
            for (const auto& argType : other.argumentTypes)
            {
                newArgTypes.push_back(argType);
            }
            UserdataReference<CType> newRetType = other.returnType;

            argumentTypes = std::move(newArgTypes);
            returnType = std::move(newRetType);

            argumentTypePointers = std::make_unique<ffi_type*[]>(argumentTypes.size() + 1);
            for (size_t i = 0; i < argumentTypes.size(); ++i)
            {
                argumentTypePointers[i] = &argumentTypes[i]->type;
            }
            argumentTypePointers[argumentTypes.size()] = nullptr;
        }
        return *this;
    };

    FunctionInfo(FunctionInfo&&) = default;
    FunctionInfo& operator=(FunctionInfo&&) = default;

    std::vector<UserdataReference<CType>> argumentTypes;
    UserdataReference<CType> returnType;
    std::unique_ptr<ffi_type*[]> argumentTypePointers;
};

class CFunctionType;

class CFunction
{
public:
    CFunction(void (*functionPointer)(), FunctionInfo functionInfo);

    ~CFunction();

    int luaCall(lua_State* L);
    int pushCFunction(lua_State* L, const char* name);

private:
    void (*functionPointer)();
    ffi_cif cif;

    FunctionInfo functionInfo;
    /// storage for argument values during a call
    std::vector<std::unique_ptr<ffi_arg[]>> argumentValues;
    /// storage for return value during a call
    std::unique_ptr<ffi_arg[]> returnValue;
};

/// A Luau function exposed to C through a libffi closure.
class LuaClosure
{
public:
    LuaClosure(lua_State* L, int functionRef, FunctionInfo functionInfo);
    ~LuaClosure();

    LuaClosure(const LuaClosure&) = delete;
    LuaClosure& operator=(const LuaClosure&) = delete;

    /// Creates the C entry point in `code`. Raises a Luau error on failure.
    void prepare(lua_State* L);

    /// State the function is referenced from, and run on when C calls it outside an FFI call.
    lua_State* L;
    int functionRef;
    FunctionInfo functionInfo;
    std::thread::id thread;

    ffi_cif cif;
    ffi_closure* closure = nullptr;
    void* code = nullptr;
};

int newCClosure(lua_State* L);

class CFunctionType : public CType
{
public:
    CFunctionType(FunctionInfo functionInfo)
        : functionInfo{std::move(functionInfo)}
    {
        type = ffi_type_pointer;
    }

    int deserialize(lua_State* L, const ffi_arg* data) override;
    void serialize(lua_State* L, int index, ffi_arg* to, CallState& state) override;
    bool isSymbolPointer() const override { return true; }

    FunctionInfo functionInfo;
};

} // namespace ffi::cffi