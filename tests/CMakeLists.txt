add_executable(Lute.Test)

target_sources(Lute.Test PRIVATE
    src/doctest.h
    src/main.cpp

    src/luteprojectroot.h
    src/luteprojectroot.cpp

    src/ffi.test.cpp
    src/modulepath.test.cpp
    src/require.test.cpp)

set_target_properties(Lute.Test PROPERTIES OUTPUT_NAME lute-tests)
target_compile_features(Lute.Test PUBLIC cxx_std_17)
target_link_libraries(Lute.Test PRIVATE Lute.CLI.lib Lute.Require Lute.Runtime Luau.CLI.lib)
target_compile_options(Lute.Test PRIVATE ${LUTE_OPTIONS})

add_library(Lute.Test.FFISample SHARED src/ffi/sample.c)
set_target_properties(Lute.Test.FFISample PROPERTIES OUTPUT_NAME ffisample)
add_dependencies(Lute.Test Lute.Test.FFISample)
target_compile_definitions(Lute.Test PRIVATE LUTE_FFI_SAMPLE_PATH="$<TARGET_FILE:Lute.Test.FFISample>")
