local path = require("@std/path")
local process = require("@std/process")
local test = require("@std/test")

local lutePath = path.format(process.execPath())

test.suite("LuteTypeCheck", function(suite)
	suite:case("usesNewSolver", function(assert)
		local testFilePath = path.format(path.join("tests", "src", "staticrequires", "newsolver.luau"))

		local result = process.run({ lutePath, "check", testFilePath })
		assert.eq(result.exitcode, 0)
	end)

	suite:case("threadCount", function(assert)
		local testFilePath = path.format(path.join("tests", "src", "staticrequires", "newsolver.luau"))

		local result = process.run({ lutePath, "check", "-j1", testFilePath })
		assert.eq(result.exitcode, 0)
	end)

	suite:case("invalidThreadCount", function(assert)
		local testFilePath = path.format(path.join("tests", "src", "staticrequires", "newsolver.luau"))

		for _, flag in { "-j", "-j0", "-j-1", "-jfour", "-j4x" } do
			local result = process.run({ lutePath, "check", flag, testFilePath })
			assert.eq(result.exitcode, 1)
			assert.strContains(result.stderr, "expects a positive thread count")
		end
	end)

	suite:case("definitionFlag", function(assert)
		local testFilePath =
			path.format(path.join("tests", "src", "typecheck", "definitions_success", "user_code.luau"))
		local definitionPath = path.format(path.join("tests", "src", "typecheck", "definitions", "globals.d.luau"))

		assert.eq(process.run({ lutePath, "check", testFilePath }).exitcode, 1)
		assert.eq(process.run({ lutePath, "check", "--definition", definitionPath, testFilePath }).exitcode, 0)
		assert.eq(process.run({ lutePath, "check", `--definition={definitionPath}`, testFilePath }).exitcode, 0)
	end)

	suite:case("definitionFlagNeedsPath", function(assert)
		local result = process.run({ lutePath, "check", "--definition" })
		assert.eq(result.exitcode, 1)
		assert.strContains(result.stderr, "expects a path")
	end)

	suite:case("fflags", function(assert)
		local testFilePath = path.format(path.join("tests", "src", "staticrequires", "newsolver.luau"))

		local result = process.run({ lutePath, "check", "--fflags=NotARealFlag", testFilePath })
		assert.eq(result.exitcode, 0)
		assert.strContains(result.stderr, "unrecognized flag 'NotARealFlag'")
	end)
end)
