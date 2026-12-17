const test = require("@std/test")

const layout = require("@commands/format/layout")
const lower = require("@commands/format/lower")
const syntax = require("@std/syntax")

test.suite("FormatLower", function(suite)
	suite:case("file keeps eof comments", function(assert)
		const rendered = layout.render(lower.file("const x = 1\n-- eof\n"))
		assert.eq(rendered, "const x = 1\n-- eof")
	end)

	suite:case("block keeps one blank line between statements", function(assert)
		const parsed = syntax.parse("const x = 1\n\n\n\nreturn x\n")
		assert.eq(layout.render(lower.block(parsed.root)), "const x = 1\n\nreturn x")
	end)
end)
