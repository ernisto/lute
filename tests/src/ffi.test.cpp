#include "Luau/FileUtils.h"
#include "doctest.h"

#include "lute/climain.h"

#include "lutefixture.h"
#include "luteprojectroot.h"

#include <string>
#include <vector>

TEST_CASE_FIXTURE(LuteFixture, "ffi_c")
{
    std::string script = joinPaths(getLuteProjectRootAbsolute(), "tests/src/ffi/ffi.luau");
    std::string library = LUTE_FFI_SAMPLE_PATH;

    char executablePlaceholder[] = "lute";
    std::vector<char*> argv = {executablePlaceholder, script.data(), library.data()};

    CHECK_EQ(cliMain(static_cast<int>(argv.size()), argv.data(), getReporter()), 0);
}
