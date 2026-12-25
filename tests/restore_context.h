// Host-side Defold context shared by the iOS and Android restore tests.
#pragma once

static dmExtension::Params params;

static void Lua(const char* code)
{
    if (luaL_dostring(params.m_L, code)) {
        fprintf(stderr, "%s\n%s\n", code, lua_tostring(params.m_L, -1));
        abort();
    }
    assert(lua_gettop(params.m_L) == 0);
}

// Give the listener and the completion separate Defold script contexts.
struct Instance {
    int ref;
    bool valid;
};

static int ContextRef(lua_State* L) {
    lua_pushinteger(L, ((Instance*)lua_touserdata(L, 1))->ref);
    return 1;
}

static int IsValid(lua_State* L) {
    lua_pushboolean(L, ((Instance*)lua_touserdata(L, 1))->valid);
    return 1;
}

static Instance* NewInstance(const char* name)
{
    lua_State* L = params.m_L;
    Instance* instance = (Instance*)lua_newuserdata(L, sizeof(Instance));
    lua_newtable(L);
    instance->ref = luaL_ref(L, LUA_REGISTRYINDEX);
    instance->valid = true;
    lua_newtable(L);
    lua_pushcfunction(L, ContextRef);
    lua_setfield(L, -2, dmScript::META_GET_INSTANCE_CONTEXT_TABLE_REF);
    lua_pushcfunction(L, ContextRef);
    lua_setfield(L, -2, dmScript::META_GET_UNIQUE_SCRIPT_ID);
    lua_pushcfunction(L, IsValid);
    lua_setfield(L, -2, dmScript::META_TABLE_IS_VALID);
    lua_setmetatable(L, -2);
    lua_setglobal(L, name);
    return instance;
}

static void Use(const char* name)
{
    lua_getglobal(params.m_L, name);
    dmScript::SetInstance(params.m_L);
}

static void Update() {
    UpdateIAP(&params);
    assert(lua_gettop(params.m_L) == 0);
}

static void PrepareRestore(Instance*& ui, Instance*& player)
{
    Lua(R"(
        assert(iap.RESTORE_CALLBACK_SUPPORTED == true and not iap.APPLE_RESTORE_RESULTS)
        events = {}
        function record(event) table.insert(events, event) end
        function expect(expected)
            local actual = table.concat(events, ",")
            assert(actual == expected, "expected [" .. expected .. "], got [" .. actual .. "]")
            events = {}
        end
        function listener(self, t, err)
            assert(self == player and err == nil)
            if t.state == iap.TRANS_STATE_RESTORED then
                assert(t.original_trans.ident == t.ident)
            end
            record(t.ident)
        end
        function done(...)
            local self, count, err = ...
            assert(self == ui and select("#", ...) == 3)
            if err then
                assert(count == nil and type(err.error) == "string" and #err.error > 0)
                assert(err.reason == iap.REASON_USER_CANCELED or err.reason == iap.REASON_UNSPECIFIED)
                record(err.reason == iap.REASON_USER_CANCELED and "cancel" or "error")
            else
                assert(type(count) == "number" and err == nil)
                record("ok" .. count)
            end
        end
        assert(not pcall(iap.restore, done)) -- no script instance
    )");
    ui = NewInstance("ui");
    player = NewInstance("player");
    Use("ui");
    ui->valid = false;
    Lua("assert(not pcall(iap.restore, done))");
    ui->valid = true;
    Lua("assert(not pcall(iap.restore, true))");
    const int contextRef = ui->ref;
    ui->ref = LUA_NOREF;
    Lua("assert(not pcall(iap.restore, done))");
    ui->ref = contextRef;
}

static void RunTest(const char* config, void (*test)())
{
    assert(dmConfigFile::LoadFromBuffer(config, strlen(config), 0, 0, &params.m_ConfigFile) == dmConfigFile::RESULT_OK);
    dmScript::ContextParams settings = {};
    settings.m_ConfigFile = params.m_ConfigFile;
    dmScript::HContext context = dmScript::NewContext(settings);
    dmScript::Initialize(context);
    params.m_L = dmScript::GetLuaState(context);
    InitializeIAP(&params);
    test();
    FinalizeIAP(&params);
    dmScript::Finalize(context);
    dmScript::DeleteContext(context);
    dmConfigFile::Delete(params.m_ConfigFile);
}
