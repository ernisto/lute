#include <algorithm>
#include <cstring>
#include <memory>

#include "ffi.h"

#include "lua.h"
#include "lualib.h"

#include "lute/userdatas.h"

#include "ctypes.h"
#include "functions.h"

namespace ffi::cffi
{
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

    ffi_call(&cif, functionPointer, returnValue.get(), argPointers.data());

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

int CFunctionType::deserialize(lua_State* L, const ffi_arg* data)
{
    return CFunction{FFI_FN(*data), functionInfo}.pushCFunction(L, nullptr);
}

struct LuaClosureContext
{
    LuaClosureContext(lua_State* inL, int inFunctionRef, FunctionInfo* inFunctionInfo, CallState* inState)
        : L{inL}
        , functionRef{inFunctionRef}
        , functionInfo{inFunctionInfo}
        , state{inState}
    {
    }

    LuaClosureContext(const LuaClosureContext&) = delete;
    LuaClosureContext& operator=(const LuaClosureContext&) = delete;

    ~LuaClosureContext()
    {
        lua_unref(L, functionRef);
    }

    lua_State* L;
    int functionRef;
    FunctionInfo* functionInfo;
    CallState* state;
    ffi_cif cif;
};

struct TrampolineCall
{
    LuaClosureContext* context;
    void* ret;
    void** args;
};

// Runs under lua_pcall, so a Luau error never unwinds through the C frames between ffi_call and the callback.
static int trampolineBody(lua_State* L)
{
    auto* call = static_cast<TrampolineCall*>(lua_tolightuserdata(L, 1));
    FunctionInfo& info = *call->context->functionInfo;
    const int argCount = static_cast<int>(info.argumentTypes.size());
    const bool hasReturn = info.returnType->type.type != FFI_TYPE_VOID;

    luaL_checkstack(L, argCount + 1, nullptr);

    lua_getref(L, call->context->functionRef);
    for (int i = 0; i < argCount; ++i)
    {
        info.argumentTypes[i]->deserialize(L, static_cast<const ffi_arg*>(call->args[i]));
    }

    lua_call(L, argCount, hasReturn ? 1 : 0);

    if (hasReturn)
    {
        info.returnType->serialize(L, -1, static_cast<ffi_arg*>(call->ret), *call->context->state);
    }

    return 0;
}

static void closureTrampoline(ffi_cif* cif, void* ret, void** args, void* userdata)
{
    auto* context = static_cast<LuaClosureContext*>(userdata);
    CallState& state = *context->state;
    lua_State* L = context->L;

    std::memset(ret, 0, std::max(cif->rtype->size, sizeof(ffi_arg)));

    // After a callback fails, the C function still runs to completion; later callbacks return zero without running Luau.
    if (state.callbackErrorRef != LUA_NOREF)
        return;

    TrampolineCall call{context, ret, args};

    lua_pushcfunction(L, trampolineBody, "ffi callback");
    lua_pushlightuserdata(L, &call);
    if (lua_pcall(L, 1, 0, 0) != LUA_OK)
    {
        state.callbackErrorRef = lua_ref(L, -1);
        lua_pop(L, 1);
    }
}

void CFunctionType::serialize(lua_State* L, int index, ffi_arg* to, CallState& state)
{
    luaL_checktype(L, index, LUA_TFUNCTION);

    lua_pushvalue(L, index);
    int functionRef = lua_ref(L, -1);
    lua_pop(L, 1);

    auto* userData = state.create<LuaClosureContext>(L, functionRef, &functionInfo, &state);

    ffi_status status = ffi_prep_cif(
        &userData->cif, FFI_DEFAULT_ABI, functionInfo.argumentTypes.size(), &functionInfo.returnType->type, functionInfo.argumentTypePointers.get()
    );

    if (status != FFI_OK)
    {
        luaL_error(L, "Failed to prepare ffi_cif for closure");
    }

    void* boundFunction = nullptr;
    auto closure = state.create<std::unique_ptr<ffi_closure, decltype(&ffi_closure_free)>>(
        static_cast<ffi_closure*>(ffi_closure_alloc(sizeof(ffi_closure), &boundFunction)), ffi_closure_free
    );

    if (!*closure)
    {
        luaL_error(L, "Failed to allocate ffi_closure");
    }

    status = ffi_prep_closure_loc(closure->get(), &userData->cif, closureTrampoline, userData, boundFunction);

    if (status != FFI_OK)
    {
        luaL_error(L, "Failed to prepare ffi_closure");
    }

    std::memcpy(to, &boundFunction, sizeof(void*));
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