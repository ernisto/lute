#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <thread>

#include "ffi.h"

#include "lua.h"
#include "lualib.h"

#include "lute/userdatas.h"

#include "ctypes.h"
#include "functions.h"

namespace ffi::cffi
{

struct ActiveCall
{
    lua_State* L;
    CallState* state;
};

/// The innermost FFI call running on this thread, if any.
static thread_local ActiveCall* activeCall = nullptr;

CFunction::CFunction(void (*functionPointer)(), FunctionInfo info)
    : functionPointer{functionPointer}
    , functionInfo{std::move(info)}
{
    const size_t argCount = functionInfo.argumentTypes.size();

    argumentValues.reserve(argCount);
    for (size_t i = 0; i < argCount; ++i)
    {
        argumentValues.push_back(
            std::make_unique<ffi_arg[]>(ffiArgSlotsForSize(functionInfo.argumentTypes[i]->type.size))
        );
    }

    returnValue = std::make_unique<ffi_arg[]>(ffiArgSlotsForSize(functionInfo.returnType->type.size));

    ffi_prep_cif(&cif, FFI_DEFAULT_ABI, static_cast<unsigned int>(argCount), &functionInfo.returnType->type, functionInfo.argumentTypePointers.get());
}

CFunction::~CFunction()
{
    // vector handles cleanup automatically
}

int CFunction::luaCall(lua_State* L)
{
    CallState state;
    const size_t argCount = functionInfo.argumentTypes.size();

    for (size_t i = 0; i < argCount; ++i)
    {
        functionInfo.argumentTypes[i]->serialize(L, static_cast<int>(i + 1), argumentValues[i].get(), state);
    }

    // Create temporary array of pointers for ffi_call
    std::vector<void*> argPointers;
    argPointers.reserve(argCount);
    for (size_t i = 0; i < argCount; ++i)
    {
        argPointers.push_back(argumentValues[i].get());
    }

    ActiveCall call{L, &state};
    ActiveCall* outerCall = activeCall;
    activeCall = &call;

    ffi_call(&cif, functionPointer, returnValue.get(), argPointers.data());

    activeCall = outerCall;

    if (state.callbackErrorRef != LUA_NOREF)
    {
        lua_getref(L, state.callbackErrorRef);
        lua_unref(L, state.callbackErrorRef);
        lua_error(L);
    }

    return functionInfo.returnType->deserialize(L, returnValue.get());
}

static int call(lua_State* L)
{
    auto* cfunc = static_cast<CFunction*>(lua_touserdatatagged(L, lua_upvalueindex(1), kCFunctionTag));
    return cfunc->luaCall(L);
}

int CFunction::pushCFunction(lua_State* L, const char* name)
{
    new (lua_newuserdatatagged(L, sizeof(CFunction), kCFunctionTag)) CFunction{functionPointer, std::move(functionInfo)};

    lua_pushcclosure(L, call, name, 1);
    return 1;
}

int CFunctionType::deserialize(lua_State* L, const void* data)
{
    void (*function)() = nullptr;
    std::memcpy(&function, data, sizeof(function));
    return CFunction{function, functionInfo}.pushCFunction(L, nullptr);
}

struct TrampolineCall
{
    LuaClosure* closure;
    void* ret;
    void** args;
    CallState* state;
};

// Runs under lua_pcall, so a Luau error never unwinds through the C frames between ffi_call and the callback.
static int trampolineBody(lua_State* L)
{
    auto* call = static_cast<TrampolineCall*>(lua_tolightuserdata(L, 1));
    FunctionInfo& info = call->closure->functionInfo;
    const int argCount = static_cast<int>(info.argumentTypes.size());
    const bool hasReturn = info.returnType->type.type != FFI_TYPE_VOID;

    luaL_checkstack(L, argCount + 1, nullptr);

    lua_getref(L, call->closure->functionRef);
    for (int i = 0; i < argCount; ++i)
    {
        info.argumentTypes[i]->deserialize(L, call->args[i]);
    }

    lua_call(L, argCount, hasReturn ? 1 : 0);

    if (hasReturn)
    {
        info.returnType->serialize(L, -1, call->ret, *call->state);
    }

    return 0;
}

static void closureTrampoline(ffi_cif* cif, void* ret, void** args, void* userdata)
{
    auto* closure = static_cast<LuaClosure*>(userdata);

    if (std::this_thread::get_id() != closure->thread)
    {
        fprintf(stderr, "ffi: a Luau callback was called from a thread other than the one that created it\n");
        std::abort();
    }

    std::memset(ret, 0, std::max(cif->rtype->size, sizeof(ffi_arg)));

    // C may call a closure outside any FFI call, e.g. from an event loop. Nothing outlives the callback then.
    CallState detachedState;
    detachedState.temporariesAllowed = false;

    CallState& state = activeCall ? *activeCall->state : detachedState;
    lua_State* L = activeCall ? activeCall->L : closure->L;

    // After a callback fails, the C function still runs to completion; later callbacks return zero without running Luau.
    if (state.callbackErrorRef != LUA_NOREF)
        return;

    if (!lua_checkstack(L, 2))
    {
        fprintf(stderr, "ffi: stack overflow calling a Luau callback\n");
        return;
    }

    TrampolineCall call{closure, ret, args, &state};

    lua_pushcfunction(L, trampolineBody, "ffi callback");
    lua_pushlightuserdata(L, &call);
    if (lua_pcall(L, 1, 0, 0) == LUA_OK)
        return;

    if (activeCall)
    {
        state.callbackErrorRef = lua_ref(L, -1);
    }
    else
    {
        const char* message = lua_tostring(L, -1);
        fprintf(stderr, "ffi callback error: %s\n", message ? message : "(error object is not a string)");
    }

    lua_pop(L, 1);
}

LuaClosure::LuaClosure(lua_State* L, int functionRef, FunctionInfo info)
    : L{L}
    , functionRef{functionRef}
    , functionInfo{std::move(info)}
    , thread{std::this_thread::get_id()}
{
}

LuaClosure::~LuaClosure()
{
    if (closure)
        ffi_closure_free(closure);

    if (!luteClosingState)
        lua_unref(L, functionRef);
}

void LuaClosure::prepare(lua_State* L)
{
    ffi_status status = ffi_prep_cif(
        &cif,
        FFI_DEFAULT_ABI,
        static_cast<unsigned int>(functionInfo.argumentTypes.size()),
        &functionInfo.returnType->type,
        functionInfo.argumentTypePointers.get()
    );

    if (status != FFI_OK)
        luaL_error(L, "Failed to prepare ffi_cif for closure");

    closure = static_cast<ffi_closure*>(ffi_closure_alloc(sizeof(ffi_closure), &code));

    if (!closure)
        luaL_error(L, "Failed to allocate ffi_closure");

    if (ffi_prep_closure_loc(closure, &cif, closureTrampoline, this, code) != FFI_OK)
        luaL_error(L, "Failed to prepare ffi_closure");
}

static bool sameSignature(const FunctionInfo& a, const FunctionInfo& b)
{
    auto same = [](const UserdataReference<CType>& x, const UserdataReference<CType>& y)
    {
        return x->type.type == y->type.type && x->type.size == y->type.size;
    };

    if (a.argumentTypes.size() != b.argumentTypes.size() || !same(a.returnType, b.returnType))
        return false;

    for (size_t i = 0; i < a.argumentTypes.size(); ++i)
    {
        if (!same(a.argumentTypes[i], b.argumentTypes[i]))
            return false;
    }

    return true;
}

void CFunctionType::serialize(lua_State* L, int index, void* to, CallState& state)
{
    void* code = nullptr;

    if (lua_isnil(L, index))
    {
        code = nullptr;
    }
    else if (auto* closure = static_cast<LuaClosure*>(lua_touserdatatagged(L, index, kCClosureTag)))
    {
        if (!sameSignature(closure->functionInfo, functionInfo))
            luaL_error(L, "closure signature does not match the function type");

        code = closure->code;
    }
    else
    {
        luaL_checktype(L, index, LUA_TFUNCTION);

        if (!state.temporariesAllowed)
            luaL_error(L, "a Luau function passed as a callback only lives for one call; use ffi.c.closure");

        lua_pushvalue(L, index);
        int functionRef = lua_ref(L, -1);
        lua_pop(L, 1);

        auto* temporary = state.create<LuaClosure>(L, functionRef, functionInfo);
        temporary->prepare(L);
        code = temporary->code;
    }

    std::memcpy(to, &code, sizeof(void*));
}

int newCClosure(lua_State* L)
{
    auto* type = dynamic_cast<CFunctionType*>(static_cast<CType*>(luaL_checkudata(L, 1, "ctype")));
    if (!type)
        luaL_argerror(L, 1, "expected a function type");

    luaL_checktype(L, 2, LUA_TFUNCTION);

    lua_pushvalue(L, 2);
    int functionRef = lua_ref(L, -1);
    lua_pop(L, 1);

    auto* closure = new (lua_newuserdatataggedwithmetatable(L, sizeof(LuaClosure), kCClosureTag))
        LuaClosure{lua_mainthread(L), functionRef, type->functionInfo};
    closure->prepare(L);

    return 1;
}

static int cFunctionIncomplete(lua_State* L)
{
    int argCount = lua_gettop(L);
    std::vector<UserdataReference<CType>> collectedTypes;

    for (int i = 0; i < argCount; ++i)
    {
        collectedTypes.push_back(UserdataReference<CType>{L, 1 + i});
    }

    auto returnType = UserdataReference<CType>{L, lua_upvalueindex(1)};

    new (lua_newuserdatataggedwithmetatable(L, sizeof(CFunctionType), kCTypeTag))
        CFunctionType{FunctionInfo{std::move(collectedTypes), std::move(returnType)}};

    return 1;
}

int newCFunction(lua_State* L)
{
    luaL_checkudata(L, 1, "ctype");

    lua_pushcclosure(L, cFunctionIncomplete, "cfunctionbuilder", 1);

    return 1;
}


} // namespace ffi::cffi