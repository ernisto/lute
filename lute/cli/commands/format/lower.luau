--[[
	Lowers a Luau CST into a Doc, choosing the layouts StyLua would: one statement
	per line, single blank lines kept, comments kept where they were written, and
	groups (calls, tables, parameter lists, operator chains) that break only when
	they do not fit.
]]

const syntax = require("@std/syntax")

const doc = require("./doc")
const layout = require("./layout")
type Doc = doc.Doc

export type QuoteStyle = "AutoPreferDouble" | "AutoPreferSingle" | "ForceDouble" | "ForceSingle"
export type CallParentheses = "Always" | "NoSingleString" | "NoSingleTable" | "None" | "Input"
export type CollapseSimpleStatement = "Never" | "FunctionOnly" | "ConditionalOnly" | "Always"

export type Options = {
	read quoteStyle: QuoteStyle?,
	read callParentheses: CallParentheses?,
	read collapseSimpleStatement: CollapseSimpleStatement?,
	read sortRequires: boolean?,
	read indentWidth: number?,
}

-- Per-file lowering state: the options, and the tokens whose comments a
-- statement already printed outside its own groups.
type State = {
	quoteStyle: QuoteStyle,
	callParentheses: CallParentheses,
	collapseSimpleStatement: CollapseSimpleStatement,
	skipLeading: { [any]: true },
	skipTrailing: { [any]: true },
	source: string,
	lineOffsets: { number },
	-- Inside an interpolated string's braces, operators never break.
	interpolating: number,
	sortRequires: boolean,
	indentWidth: number,
}

local state: State

const concat = doc.concat
const group = doc.group
const indent = doc.indent

-- forward declarations
local expr: (node: any) -> Doc
local typeDoc: (node: any) -> Doc
local typePack: (node: any) -> Doc
local blockBody: (block: any, closing: any, collapseEmpty: boolean?) -> Doc
local firstToken: (node: any) -> any
local lastToken: (node: any) -> any
local collapsed: (head: Doc, opener: any, block: any, closing: any, kind: "function" | "conditional") -> Doc?

------------------------------------------------------------------------------
-- comments

const function isComment(trivia: any): boolean
	return trivia.tag == "comment" or trivia.tag == "blockcomment"
end

const function commentText(trivia: any): string
	-- Single-line comments keep no trailing whitespace.
	return if trivia.tag == "comment" then (string.gsub(trivia.text, "%s+$", "")) else trivia.text
end

const function hasComment(trivia: any): boolean
	for _, item in trivia do
		if isComment(item) then
			return true
		end
	end
	return false
end

-- Comments written before a token in the middle of a construct: each one ends
-- its line, which breaks every group around it.
const function leadingComments(token: any): Doc
	const parts: { Doc } = {}
	const trivia = token.leadingTrivia
	for index, item in trivia do
		if not isComment(item) then
			continue
		end
		table.insert(parts, commentText(item))
		local nextLine = token.location.beginLine
		for later = index + 1, #trivia do
			if isComment(trivia[later]) then
				nextLine = trivia[later].location.beginLine
				break
			end
		end
		if item.tag == "comment" or nextLine > item.location.endLine then
			table.insert(parts, doc.newline)
		else
			table.insert(parts, " ")
		end
	end
	return concat(parts)
end

-- Comments written after a token on its line. A line comment is deferred to the
-- end of the output line and, with `breakAfter`, breaks the groups around it,
-- so the code that followed it in the source still gets a line of its own.
const function trailingComments(token: any, breakAfter: boolean): Doc
	const parts: { Doc } = {}
	for _, item in token.trailingTrivia do
		if item.tag == "comment" then
			table.insert(parts, doc.suffix(` {commentText(item)}`))
			if breakAfter then
				table.insert(parts, doc.breakParent)
			end
		elseif item.tag == "blockcomment" then
			table.insert(parts, ` {item.text}`)
		end
	end
	return concat(parts)
end

-- A token, with `replacement` for its text when given, and its comments.
const function tok(token: any, replacement: string?): Doc
	if token == nil then
		return doc.none
	end
	return concat({
		if state.skipLeading[token] then doc.none else leadingComments(token),
		replacement or token.text,
		if state.skipTrailing[token] then doc.none else trailingComments(token, true),
	})
end

-- The comments of a token whose text is dropped, e.g. optional parentheses.
const function triviaOnly(token: any): Doc
	return if token == nil then doc.none else tok(token, "")
end

------------------------------------------------------------------------------
-- strings

const function quoteCounts(content: string): (number, number)
	local singles, doubles = 0, 0
	for char in string.gmatch(content, "['\"]") do
		if char == "'" then
			singles += 1
		else
			doubles += 1
		end
	end
	return singles, doubles
end

-- Rewrites the escapes in `content`, a quoted string body, for `quote`.
const function requote(content: string, quote: string): string
	const out: { string } = {}
	local index = 1
	while index <= #content do
		const char = string.sub(content, index, index)
		if char == "\\" then
			const escaped = string.sub(content, index + 1, index + 1)
			if (escaped == "'" or escaped == '"') and escaped ~= quote then
				table.insert(out, escaped)
			else
				table.insert(out, char .. escaped)
			end
			index += 2
		else
			table.insert(out, if char == quote then "\\" .. char else char)
			index += 1
		end
	end
	return table.concat(out)
end

const function quoteFor(content: string): string
	const style = state.quoteStyle
	if style == "ForceDouble" then
		return '"'
	elseif style == "ForceSingle" then
		return "'"
	end
	const singles, doubles = quoteCounts(content)
	if style == "AutoPreferSingle" then
		return if singles > doubles then '"' else "'"
	end
	return if doubles > singles then "'" else '"'
end

const function quoted(token: any): Doc
	const quote = quoteFor(token.text)
	return tok(token, quote .. requote(token.text, quote) .. quote)
end

const function stringDoc(node: any): Doc
	const token = node.value
	if node.quoteStyle == "block" then
		const equals = string.rep("=", node.blockDepth)
		return tok(token, `[{equals}[{token.text}]{equals}]`)
	elseif node.quoteStyle == "interp" then
		return tok(token, `\`{token.text}\``)
	end
	return quoted(token)
end

------------------------------------------------------------------------------
-- lists

-- Items of a punctuated list joined by its separators, with `between` after
-- each separator (`" "` or a softspace).
const function punctuated(list: any, lowerItem: (any) -> Doc, between: Doc): Doc
	const parts: { Doc } = {}
	for index, item in list do
		if index > 1 then
			table.insert(parts, tok(list.separators[index - 1], ","))
			table.insert(parts, between)
		end
		table.insert(parts, lowerItem(item))
	end
	-- A trailing separator prints nothing but its comments.
	const extra = list.separators[#list]
	if extra ~= nil then
		table.insert(parts, triviaOnly(extra))
	end
	return concat(parts)
end

-- `items` joined with commas, flat, or one per line when they do not fit.
-- `items` one per line, each followed by a comma but the last.
const function expandedList(open: any, items: { Doc }, separators: { any }, close: any): Doc
	const joined: { Doc } = {}
	for index, item in items do
		if index > 1 then
			const separator = separators[index - 1]
			table.insert(joined, if separator then tok(separator, ",") else ",")
			table.insert(joined, doc.newline)
		end
		table.insert(joined, item)
	end
	return concat({ tok(open), indent(concat({ doc.newline, concat(joined) })), doc.newline, tok(close) })
end

const function delimited(open: any, items: { Doc }, separators: { any }, close: any): Doc
	if #items == 0 then
		return concat({ tok(open), tok(close) })
	end
	const joined: { Doc } = {}
	for index, item in items do
		if index > 1 then
			const separator = separators[index - 1]
			table.insert(joined, if separator then tok(separator, ",") else ",")
			table.insert(joined, doc.softspace)
		end
		table.insert(joined, item)
	end
	return group(concat({
		tok(open),
		indent(concat({ doc.softline, concat(joined) })),
		doc.softline,
		tok(close),
	}))
end

------------------------------------------------------------------------------
-- locals, attributes and generics

const function localDoc(node: any): Doc
	if node.annotation == nil then
		return tok(node.name)
	end
	return concat({ tok(node.name), tok(node.colon), " ", typeDoc(node.annotation) })
end

const function genericDoc(node: any): Doc
	-- Packs are told apart by their `...`; both kinds are tagged "generic".
	const parts: { Doc } = { tok(node.name) }
	if node.ellipsis ~= nil then
		table.insert(parts, tok(node.ellipsis))
	end
	if node.equals ~= nil then
		table.insert(parts, " ")
		table.insert(parts, tok(node.equals))
		table.insert(parts, " ")
		table.insert(parts, if node.ellipsis ~= nil then typePack(node.default) else typeDoc(node.default))
	end
	return concat(parts)
end

-- `<T, U...>`: generics and generic packs share one run of separators.
const function genericsDoc(open: any, generics: any, packs: any, close: any): Doc
	if open == nil then
		return doc.none
	end
	const items = {}
	const separators = {}
	for _, list in { generics, packs } do
		for _, item in list do
			table.insert(items, item)
		end
		for _, separator in list.separators do
			table.insert(separators, separator)
		end
	end
	const parts: { Doc } = { tok(open) }
	for index, item in items do
		if index > 1 then
			table.insert(parts, tok(separators[index - 1], ","))
			table.insert(parts, " ")
		end
		table.insert(parts, genericDoc(item))
	end
	for index = #items, #separators do
		table.insert(parts, triviaOnly(separators[index]))
	end
	table.insert(parts, tok(close))
	return concat(parts)
end

-- Attributes before a function; on a statement each takes its own line.
const function attributesDoc(attributes: any, ownLines: boolean?): Doc
	const parts: { Doc } = {}
	for _, attribute in attributes do
		table.insert(parts, tok(attribute.name))
		table.insert(parts, if ownLines then doc.newline else " ")
	end
	return concat(parts)
end

------------------------------------------------------------------------------
-- functions

const function parameterList(node: any, expanded: boolean?): Doc
	-- A method's `self` is implicit: it is never written in the source.
	const items: { Doc } = {}
	const separators = {}
	for _, parameter in node.parameters do
		table.insert(items, localDoc(parameter))
	end
	for _, separator in node.parameters.separators do
		table.insert(separators, separator)
	end
	if node.vararg ~= nil then
		local vararg = tok(node.vararg)
		if node.varargAnnotation ~= nil then
			vararg = concat({ vararg, tok(node.varargColon), " ", typePack(node.varargAnnotation) })
		end
		table.insert(items, vararg)
	end
	if expanded and #items > 0 then
		return expandedList(node.openParens, items, separators, node.closeParens)
	end
	-- A lone parameter typed as a table hugs the parentheses: `f(options: {`.
	const only = node.parameters[1]
	if #items == 1 and only and only.annotation and only.annotation.tag == "table" then
		return concat({ tok(node.openParens), items[1], tok(node.closeParens) })
	end
	return delimited(node.openParens, items, separators, node.closeParens)
end

-- Everything after the `function` keyword and name: generics, parameters,
-- return annotation, body and `end`.
const function functionRest(node: any): Doc
	const generics = genericsDoc(node.openGenerics, node.generics, node.genericPacks, node.closeGenerics)
	local head = concat({ generics, parameterList(node) })
	if node.returnAnnotation ~= nil then
		const returns = concat({ tok(node.returnSpecifier), " ", typePack(node.returnAnnotation) })
		const normal = concat({ head, returns })
		-- Break the parameters before the return type, when that is enough.
		const expanded = concat({ generics, parameterList(node, true), returns })
		head = doc.firstFitting({ normal, expanded, normal })
	end
	const opener = if node.returnAnnotation then lastToken(node.returnAnnotation) else node.closeParens
	return collapsed(head, opener, node.body, node.endKeyword, "function")
		or concat({ head, blockBody(node.body, node.endKeyword, true) })
end

const function functionExpr(node: any): Doc
	return concat({ attributesDoc(node.attributes), tok(node.functionKeyword), functionRest(node) })
end

------------------------------------------------------------------------------
-- tables

-- The line `token` starts on, counting the comments written before it.
const function startLine(token: any): number
	for _, item in token.leadingTrivia do
		if isComment(item) then
			return item.location.beginLine
		end
	end
	return token.location.beginLine
end

const function tableItem(item: any): Doc
	if item.kind == "list" then
		return expr(item.value)
	elseif item.kind == "record" then
		return concat({ tok(item.key), " ", tok(item.equals), " ", expr(item.value) })
	end
	return concat({
		tok(item.indexerOpen),
		expr(item.key),
		tok(item.indexerClose),
		" ",
		tok(item.equals),
		" ",
		expr(item.value),
	})
end

-- `{ a, b }` flat, or one entry per line with a trailing comma when broken.
-- Comments before the closing brace stay inside, at the entries' indentation.
const function braced(open: any, entries: { any }, lowerEntry: (any) -> Doc, close: any): Doc
	-- Comments before the closing brace, each on its own line.
	const commentLines: { Doc } = {}
	for _, item in close.leadingTrivia do
		if isComment(item) then
			table.insert(commentLines, doc.newline)
			table.insert(commentLines, commentText(item))
		end
	end
	const closeComments = concat(commentLines)
	state.skipLeading[close] = true
	if #entries == 0 then
		if #commentLines == 0 then
			return concat({ tok(open), tok(close) })
		end
		return concat({ tok(open), indent(closeComments), doc.newline, tok(close) })
	end

	const parts: { Doc } = {}
	for index, entry in entries do
		table.insert(parts, lowerEntry(entry))
		const separator = entry.separator
		if index < #entries then
			table.insert(parts, if separator then tok(separator, ",") else ",")
			-- A blank line between entries is kept when the table breaks.
			const nextStart = firstToken(entries[index + 1])
			const thisEnd = if separator then separator else lastToken(entry.value)
			if nextStart and thisEnd and startLine(nextStart) - thisEnd.location.endLine >= 2 then
				table.insert(parts, doc.choice({ broken = doc.newline }))
			end
			table.insert(parts, doc.softspace)
		elseif separator then
			table.insert(parts, doc.choice({ broken = tok(separator, ","), flat = triviaOnly(separator) }))
		else
			table.insert(parts, doc.choice({ broken = "," }))
		end
	end

	-- A table written with a line break after `{` stays expanded.
	const firstEntry = firstToken(entries[1])
	const expanded = firstEntry ~= nil and firstEntry.location.beginLine > open.location.endLine
	return group(concat({
		tok(open),
		indent(concat({ doc.softspace, concat(parts), closeComments })),
		doc.softspace,
		tok(close),
	}), { shouldBreak = expanded })
end

------------------------------------------------------------------------------
-- calls and index chains

-- Whether `node`'s only argument may drop its parentheses, by `callParentheses`.
const function dropsParentheses(node: any): boolean
	const mode = state.callParentheses
	if #node.arguments ~= 1 then
		return false
	end
	const argument = node.arguments[1]
	-- Backtick strings cannot be called without parentheses.
	const isString = argument.tag == "string" and argument.quoteStyle ~= "interp"
	const isTable = argument.tag == "table"
	if mode == "Input" then
		return node.openParens == nil
	elseif mode == "None" then
		return isString or isTable
	elseif mode == "NoSingleString" then
		return isString
	elseif mode == "NoSingleTable" then
		return isTable
	end
	return false
end

-- Whether `node` can break inside itself with its first line kept in place:
-- a table, a function, or a call whose last argument can.
const function isFunction(node: any): boolean
	return node.tag == "function" or (node.tag == "cast" and node.operand.tag == "function")
end

const function anyNode(node: any, visit: (any) -> boolean): boolean
	if visit(node) then
		return true
	end
	for key, child in node do
		if typeof(child) == "table" and key ~= "location" and key ~= "local" and key ~= "shadows" then
			if anyNode(child, visit) then
				return true
			end
		end
	end
	return false
end

const function isMultilineString(node: any): boolean
	return node.tag == "string" and string.find(node.value.text, "\n") ~= nil
end

-- A multi-line string among several arguments puts each on its own line.
const function mustBreakArguments(node: any): boolean
	if #node.arguments < 2 then
		return false
	end
	for _, argument in node.arguments do
		if isMultilineString(argument) then
			return true
		end
	end
	return false
end
const function huggable(node: any): boolean
	if node.tag == "table" or node.tag == "function" then
		return true
	elseif node.tag == "cast" then
		return node.operand.tag ~= "function" and huggable(node.operand)
	elseif node.tag == "group" then
		return node.expression.tag == "function" or node.expression.tag == "table"
	elseif node.tag ~= "call" then
		return false
	elseif #node.arguments == 0 then
		-- `(function() ... end)()`
		return node.func.tag == "group" and huggable(node.func)
	end
	for _, argument in node.arguments do
		if isFunction(argument) then
			return true
		end
	end
	return huggable(node.arguments[#node.arguments]) or mustBreakArguments(node)
end

-- A function behind a cast (`function() end :: any`) is not hugged.
const function hasFunctionArgument(node: any): boolean
	for _, argument in node.arguments do
		if argument.tag == "function" then
			return true
		end
	end
	return false
end

const function argumentsDoc(node: any, chained: boolean): Doc
	const arguments = node.arguments

	-- `f "x"` / `f {}`, unless something is chained onto the call.
	if not chained and dropsParentheses(node) then
		return concat({ triviaOnly(node.openParens), " ", expr(arguments[1]), triviaOnly(node.closeParens) })
	end

	const open = if node.openParens then tok(node.openParens) else "("
	-- Comments after `)` belong after the call, not inside its arguments.
	local closeComments: Doc = doc.none
	if node.closeParens and not state.skipTrailing[node.closeParens] then
		closeComments = trailingComments(node.closeParens, true)
		state.skipTrailing[node.closeParens] = true
	end
	const close = if node.closeParens then tok(node.closeParens) else ")"

	-- A comment before an argument puts each argument on its own line.
	for _, argument in arguments do
		const start = firstToken(argument)
		for _, item in if start then start.leadingTrivia else {} do
			if isComment(item) then
				return concat({
					open,
					indent(concat({ doc.newline, punctuated(arguments, expr, doc.newline) })),
					doc.newline,
					close,
					closeComments,
				})
			end
		end
	end

	-- When the last argument can break inside itself (`f(a, {`, `f(function()`,
	-- `f(g(`), the call stays on its line and only that argument breaks.
	const last: any = arguments[#arguments]
	local hasTable = false
	for _, argument: any in arguments do
		hasTable = hasTable or argument.tag == "table"
	end
	-- A call as the last of several arguments does not hug: they expand.
	const lastTag = if last then last.tag else nil
	const hugs = #arguments == 0
		or (huggable(last) and not (#arguments > 1 and lastTag == "call"))
		or hasFunctionArgument(node)
		or hasTable
		or (#arguments == 1 and (lastTag == "call" or lastTag == "cast") and huggable(last))
	if hugs then
		const hugged = concat({ open, punctuated(arguments, expr, " "), close, closeComments })
		const expanded = concat({
			open,
			indent(concat({ doc.newline, punctuated(arguments, expr, doc.newline) })),
			doc.newline,
			close,
			closeComments,
		})
		if #arguments > 1 and hasFunctionArgument(node) then
			-- Hug a function only while the call's first line fits.
			return doc.firstFitting({ hugged, expanded }, { firstLineOnly = true })
		elseif #arguments > 1 then
			-- Hug only while the call's first line fits; else one argument per line.
			return doc.firstFitting({ hugged, expanded }, { firstLineOnly = true })
		end
		return hugged
	end

	return concat({
		group(concat({
			open,
			indent(concat({ doc.softline, punctuated(arguments, expr, doc.softspace) })),
			doc.softline,
			close,
		}), { shouldBreak = mustBreakArguments(node) }),
		closeComments,
	})
end

-- One link of a call/index chain, without its receiver.
const function chainLink(node: any, chained: boolean): Doc
	if node.tag == "call" then
		return argumentsDoc(node, chained)
	elseif node.tag == "indexname" then
		return concat({ tok(node.accessor), tok(node.index) })
	elseif node.tag == "index" then
		return concat({ tok(node.openBrackets), expr(node.index), tok(node.closeBrackets) })
	end
	-- Explicit type arguments never break.
	const arguments = punctuated(node.typeArguments, function(item: any): Doc
		return if item.kind == "typepack" then typePack(item) else typeDoc(item)
	end, " ")
	return concat({
		tok(node.leftArrow1),
		tok(node.leftArrow2),
		layout.render(arguments, { width = math.huge }),
		tok(node.rightArrow1),
		tok(node.rightArrow2),
	})
end

const function receiverOf(node: any): any
	if node.tag == "call" then
		return node.func
	elseif node.tag == "indexname" or node.tag == "index" then
		return node.expression
	elseif node.tag == "instantiate" then
		return node.expr
	end
	return nil
end

const function isMethodAccess(link: any): boolean
	return link.tag == "indexname" and link.accessor.text == ":"
end

-- A chain such as `a.b:c(x):d(y)`. With two or more calls it hangs, one call
-- per line, when its first line does not fit; with three or more and a
-- function in any but the last call it always hangs, as StyLua does.
const function chainDoc(node: any): Doc
	const links = {}
	local base = node
	while receiverOf(base) ~= nil do
		table.insert(links, 1, base)
		base = receiverOf(base)
	end

	local calls = 0
	local innerFunction = false
	for index, link in links do
		if link.tag == "call" then
			calls += 1
			innerFunction = innerFunction or (index < #links and hasFunctionArgument(link))
		end
	end

	-- A comment inside the chain keeps it hung, one call per line.
	local chainCommented = false
	for _, link in links do
		if
			isMethodAccess(link)
			and (hasComment(link.accessor.leadingTrivia) or hasComment(link.accessor.trailingTrivia))
		then
			chainCommented = true
		end
		const linkEnd = if link.tag == "call" then link.closeParens else nil
		if linkEnd and hasComment(linkEnd.trailingTrivia) then
			chainCommented = true
		end
	end

	const head: { Doc } = { expr(base) }
	const flat: { Doc } = {}
	const hung: { Doc } = {}
	local current = head
	-- A base name no longer than an indent keeps its first call: `abc.find(c)`.
	const baseName = if base.tag == "global" then base.name elseif base.tag == "local" then base.token else nil
	const shortBase = baseName ~= nil and #baseName.text <= state.indentWidth
	for index, link in links do
		const nextLink = links[index + 1]
		-- Hang points are the accesses that are called: `.b(`, `:c(`.
		if
			calls >= 2
			and link.tag == "indexname"
			and nextLink
			and nextLink.tag == "call"
			and not (index == 1 and shortBase)
		then
			current = hung
			table.insert(hung, doc.softline)
		end
		-- Parentheses can only be dropped when nothing indexes the call's result.
		const lowered = chainLink(link, nextLink ~= nil and nextLink.tag ~= "call")
		table.insert(current, lowered)
		if current == hung then
			table.insert(flat, lowered)
		end
	end

	if #hung == 0 then
		return concat(head)
	end
	const forced = chainCommented or (calls >= 3 and innerFunction)
	const hanging = group(concat({ concat(head), indent(concat(hung)) }), { shouldBreak = forced })
	if forced then
		return hanging
	end
	return doc.firstFitting({ concat({ concat(head), concat(flat) }), hanging }, { firstLineOnly = true })
end

------------------------------------------------------------------------------
-- operators

const PRECEDENCE: { [string]: number } = {
	["or"] = 1,
	["and"] = 2,
	["<"] = 3,
	[">"] = 3,
	["<="] = 3,
	[">="] = 3,
	["~="] = 3,
	["=="] = 3,
	[".."] = 4,
	["+"] = 5,
	["-"] = 5,
	["*"] = 6,
	["/"] = 6,
	["//"] = 6,
	["%"] = 6,
	["^"] = 8,
}

const function isRightAssociative(operator: string): boolean
	return operator == ".." or operator == "^"
end

-- Flattens a run of same-precedence operators into operands and operators.
const function collectOperands(node: any, precedence: number, operands: { any }, operators: { any })
	if node.tag ~= "binary" or PRECEDENCE[node.operator.text] ~= precedence then
		table.insert(operands, node)
		return
	end
	if isRightAssociative(node.operator.text) then
		table.insert(operands, node.lhsOperand)
		table.insert(operators, node.operator)
		collectOperands(node.rhsOperand, precedence, operands, operators)
	else
		collectOperands(node.lhsOperand, precedence, operands, operators)
		table.insert(operators, node.operator)
		table.insert(operands, node.rhsOperand)
	end
end

-- `a + b + c` flat, or hung one operator per line, one level deeper per
-- precedence boundary.
local function binaryDoc(node: any, aligned: boolean?, forceBreak: boolean?, noHug: boolean?): Doc
	const operands, operators = {}, {}
	collectOperands(node, PRECEDENCE[node.operator.text], operands, operators)
	if state.interpolating > 0 then
		const flat: { Doc } = { expr(operands[1]) }
		for index, operator in operators do
			table.insert(flat, " ")
			table.insert(flat, tok(operator))
			table.insert(flat, " ")
			table.insert(flat, expr(operands[index + 1]))
		end
		return concat(flat)
	end
	-- `a and {`: a final table or function hugs its operator.
	const last = operands[#operands]
	-- StyLua treats an interpolated string as possibly multi-line, so a function
	-- containing one does not hug.
	const hugsFunction = last.tag == "function"
		and not anyNode(last, function(child: any): boolean
			return child.tag == "interpolatedstring"
		end)
	if #operands == 2 and ((last.tag == "table" and not noHug) or hugsFunction) then
		return concat({ expr(operands[1]), " ", tok(operators[1]), " ", expr(last) })
	end
	const rest: { Doc } = {}
	for index, operator in operators do
		table.insert(rest, doc.softspace)
		table.insert(rest, tok(operator))
		table.insert(rest, " ")
		table.insert(rest, expr(operands[index + 1]))
	end
	-- `(...) ~= nil`: after a bracketed first operand that has to break, the
	-- operator stays on its closing line.
	const head = operands[1]
	if #operands == 2 and not forceBreak and (head.tag == "group" or head.tag == "call") then
		const lhs = expr(head)
		const tail = concat({ tok(operators[1]), " ", expr(last) })
		const flat = group(concat({ lhs, indent(concat(rest)) }))
		const hung =
			concat({ lhs, if aligned then concat({ doc.newline, tail }) else indent(concat({ doc.newline, tail })) })
		return doc.firstFitting({ flat, hung, concat({ lhs, " ", tail }) }, { firstLineOnly = true })
	end
	-- A nested chain of another precedence hangs one level deeper.
	local first = expr(operands[1])
	if operands[1].tag == "binary" then
		first = indent(first)
	end
	-- `aligned` keeps the operators level with the first operand, as in a hung `if` condition.
	return group(
		concat({ first, if aligned then concat(rest) else indent(concat(rest)) }),
		{ shouldBreak = forceBreak }
	)
end

const function operandCount(node: any): number
	const operands, operators = {}, {}
	collectOperands(node, PRECEDENCE[node.operator.text], operands, operators)
	return #operands
end

const function unaryDoc(node: any): Doc
	const operator = node.operator.text
	if operator == "not" then
		return concat({ tok(node.operator), " ", expr(node.operand) })
	end
	-- `- -x` must not turn into a comment.
	const operandStart = firstToken(node.operand)
	const needsSpace = operator == "-" and operandStart ~= nil and string.sub(operandStart.text, 1, 1) == "-"
	return concat({ tok(node.operator), if needsSpace then " " else "", expr(node.operand) })
end

------------------------------------------------------------------------------
-- conditions

const function conditionDoc(node: any): Doc
	if node.localKeyword == nil then
		return expr(node.condition)
	end
	return concat({
		tok(node.localKeyword),
		" ",
		localDoc(node.conditionLocal),
		" ",
		tok(node.equals),
		" ",
		expr(node.condition),
	})
end

const function ifElseExpr(node: any): Doc
	if state.interpolating > 0 then
		const flat: { Doc } =
			{ tok(node.ifKeyword), " ", conditionDoc(node), " ", tok(node.thenKeyword), " ", expr(node.thenExpr) }
		for _, branch in node.elseifs do
			const parts: { Doc } = {
				" ",
				tok(branch.elseIfKeyword),
				" ",
				conditionDoc(branch),
				" ",
				tok(branch.thenKeyword),
				" ",
				expr(branch.thenExpr),
			}
			table.move(parts, 1, #parts, #flat + 1, flat)
		end
		const tail: { Doc } = { " ", tok(node.elseKeyword), " ", expr(node.elseExpr) }
		table.move(tail, 1, #tail, #flat + 1, flat)
		return concat(flat)
	end
	const rest: { Doc } = {
		doc.softspace,
		tok(node.thenKeyword),
		" ",
		expr(node.thenExpr),
	}
	for _, branch in node.elseifs do
		table.insert(rest, doc.softspace)
		table.insert(rest, tok(branch.elseIfKeyword))
		table.insert(rest, " ")
		table.insert(rest, conditionDoc(branch))
		table.insert(rest, " ")
		table.insert(rest, tok(branch.thenKeyword))
		table.insert(rest, " ")
		table.insert(rest, expr(branch.thenExpr))
	end
	table.insert(rest, doc.softspace)
	table.insert(rest, tok(node.elseKeyword))
	table.insert(rest, " ")
	table.insert(rest, expr(node.elseExpr))
	-- A broken condition hangs one level deeper than `then` and `else`. A chain
	-- of three or more operands also breaks whenever the expression does.
	local condition: Doc = indent(conditionDoc(node))
	if node.localKeyword == nil and node.condition.tag == "binary" and operandCount(node.condition) >= 3 then
		condition = doc.choice({ flat = condition, broken = indent(binaryDoc(node.condition, false, true)) })
	end
	return group(concat({ tok(node.ifKeyword), " ", condition, indent(concat(rest)) }))
end

------------------------------------------------------------------------------
-- expressions

const function interpolatedDoc(node: any): Doc
	const parts: { Doc } = {}
	for index, piece in node.strings do
		const opening = if index == 1 then "`" else "}"
		const closing = if index == #node.strings then "`" else "{"
		table.insert(parts, tok(piece, opening .. piece.text .. closing))
		if index < #node.strings then
			state.interpolating += 1
			table.insert(parts, expr(node.expressions[index]))
			state.interpolating -= 1
		end
	end
	return concat(parts)
end

function expr(node: any): Doc
	const tag = node.tag
	if tag == "nil" or tag == "boolean" or tag == "number" or tag == "vararg" or tag == "local" then
		return tok(node.token)
	elseif tag == "global" then
		return tok(node.name)
	elseif tag == "string" then
		return stringDoc(node)
	elseif tag == "group" then
		if node.expression.tag == "binary" then
			-- A parenthesised operator chain breaks inside its parentheses, one
			-- operand per line when there are three or more.
			local inner = binaryDoc(node.expression, true)
			if operandCount(node.expression) >= 3 then
				inner = doc.choice({ flat = inner, broken = binaryDoc(node.expression, true, true) })
			end
			return group(concat({
				tok(node.openParens),
				indent(concat({ doc.softline, inner })),
				doc.softline,
				tok(node.closeParens),
			}))
		end
		return concat({ tok(node.openParens), expr(node.expression), tok(node.closeParens) })
	elseif tag == "call" or tag == "indexname" or tag == "index" or tag == "instantiate" then
		return chainDoc(node)
	elseif tag == "function" then
		return functionExpr(node)
	elseif tag == "table" then
		return braced(node.openBrace, node.entries, tableItem, node.closeBrace)
	elseif tag == "unary" then
		return unaryDoc(node)
	elseif tag == "binary" then
		return binaryDoc(node)
	elseif tag == "interpolatedstring" then
		return interpolatedDoc(node)
	elseif tag == "cast" then
		return concat({ expr(node.operand), " ", tok(node.operator), " ", typeDoc(node.annotation) })
	elseif tag == "conditional" then
		return ifElseExpr(node)
	end
	error(`format: unsupported expression '{tag}'`)
end

------------------------------------------------------------------------------
-- types

const function typeParameter(item: any): Doc
	return if item.kind == "typepack" then typePack(item) else typeDoc(item)
end

const function tableTypeItem(item: any): Doc
	const parts: { Doc } = {}
	if item.access ~= nil then
		table.insert(parts, tok(item.access))
		table.insert(parts, " ")
	end
	if item.kind == "indexer" then
		table.insert(parts, tok(item.indexerOpen))
		table.insert(parts, typeDoc(item.key))
		table.insert(parts, tok(item.indexerClose))
	elseif item.indexerOpen ~= nil then
		table.insert(parts, tok(item.indexerOpen))
		table.insert(parts, quoted(item.key))
		table.insert(parts, tok(item.indexerClose))
	else
		table.insert(parts, tok(item.key))
	end
	table.insert(parts, tok(item.colon))
	table.insert(parts, " ")
	table.insert(parts, typeDoc(item.value))
	return concat(parts)
end

const function functionTypeParameter(item: any): Doc
	if item.name == nil then
		return typeDoc(item.type)
	end
	return concat({ tok(item.name), tok(item.colon), " ", typeDoc(item.type) })
end

const function functionType(node: any): Doc
	const items: { Doc } = {}
	const separators = {}
	for _, parameter in node.parameters do
		table.insert(items, functionTypeParameter(parameter))
	end
	for _, separator in node.parameters.separators do
		table.insert(separators, separator)
	end
	if node.vararg ~= nil then
		table.insert(items, typePack(node.vararg))
	end
	return concat({
		genericsDoc(node.openGenerics, node.generics, node.genericPacks, node.closeGenerics),
		delimited(node.openParens, items, separators, node.closeParens),
		" ",
		tok(node.returnArrow),
		" ",
		typePack(node.returnTypes),
	})
end

-- `A | B?` members; an optional `?` attaches to the member before it. With
-- `leadingBroken`, a broken list starts with its operator too.
const function memberParts(node: any, between: Doc, leadingBroken: boolean): Doc
	const operator = if node.tag == "union" then "|" else "&"
	const parts: { Doc } = {}
	if node.leading ~= nil then
		table.insert(parts, tok(node.leading, `{operator} `))
	elseif leadingBroken then
		table.insert(parts, doc.choice({ broken = `{operator} ` }))
	end
	local separatorIndex = 0
	for index, member in node.types do
		if member.tag == "optional" then
			table.insert(parts, tok(member.token))
			continue
		end
		if index > 1 then
			separatorIndex += 1
			table.insert(parts, between)
			table.insert(parts, tok(node.types.separators[separatorIndex], operator))
			table.insert(parts, " ")
		end
		table.insert(parts, typeDoc(member))
	end
	return concat(parts)
end

-- `A & B & {` or `{ ... } & A`: an intersection with a table at either end
-- hugs it.
const function huggedIntersection(node: any): boolean
	return node.tag == "intersection" and (node.types[#node.types].tag == "table" or node.types[1].tag == "table")
end

-- `T?` parses as a union of T and an optional marker.
const function isOptionalOnly(node: any): boolean
	for index, member in node.types do
		if index > 1 and member.tag ~= "optional" then
			return false
		end
	end
	return true
end

function typeDoc(node: any): Doc
	const tag = node.tag
	if tag == "reference" then
		const parts: { Doc } = {}
		if node.prefix ~= nil then
			table.insert(parts, tok(node.prefix))
			table.insert(parts, tok(node.prefixPoint))
		end
		table.insert(parts, tok(node.name))
		if node.openParameters ~= nil then
			table.insert(parts, tok(node.openParameters))
			table.insert(parts, punctuated(node.parameters, typeParameter, " "))
			table.insert(parts, tok(node.closeParameters))
		end
		return concat(parts)
	elseif tag == "boolean" or tag == "optional" then
		return tok(node.token)
	elseif tag == "string" then
		return stringDoc(node)
	elseif tag == "typeof" then
		return concat({ tok(node.typeof), tok(node.openParens), expr(node.expression), tok(node.closeParens) })
	elseif tag == "group" then
		return concat({ tok(node.openParens), typeDoc(node.type), tok(node.closeParens) })
	elseif tag == "union" or tag == "intersection" then
		if isOptionalOnly(node) or huggedIntersection(node) then
			return memberParts(node, " ", false)
		end
		return group(indent(memberParts(node, doc.softspace, false)))
	elseif tag == "array" then
		const inner: { Doc } = {}
		if node.access ~= nil then
			table.insert(inner, tok(node.access))
			table.insert(inner, " ")
		end
		table.insert(inner, typeDoc(node.type))
		return group(concat({
			tok(node.openBrace),
			indent(concat({ doc.softspace, concat(inner) })),
			doc.softspace,
			tok(node.closeBrace),
		}))
	elseif tag == "table" then
		return braced(node.openBrace, node.entries, tableTypeItem, node.closeBrace)
	elseif tag == "function" then
		return functionType(node)
	end
	error(`format: unsupported type '{tag}'`)
end

function typePack(node: any): Doc
	const tag = node.tag
	if tag == "explicit" then
		const parts: { Doc } = {}
		for index, item in node.types do
			if index > 1 then
				table.insert(parts, tok(node.types.separators[index - 1], ","))
				table.insert(parts, " ")
			end
			table.insert(parts, typeDoc(item))
		end
		if node.tailType ~= nil then
			if #node.types > 0 then
				const separator = node.types.separators[#node.types]
				table.insert(parts, if separator then tok(separator, ",") else ",")
				table.insert(parts, " ")
			end
			table.insert(parts, typePack(node.tailType))
		end
		if node.openParens == nil then
			return concat(parts)
		end
		if #parts <= 1 then
			return concat({ tok(node.openParens), concat(parts), tok(node.closeParens) })
		end
		-- A long list of types breaks one per line.
		for index, part in parts do
			if part == " " then
				parts[index] = doc.softspace
			end
		end
		return group(concat({
			tok(node.openParens),
			indent(concat({ doc.softline, concat(parts) })),
			doc.softline,
			tok(node.closeParens),
		}))
	elseif tag == "generic" then
		return concat({ tok(node.name), tok(node.ellipsis) })
	elseif tag == "variadic" then
		return concat({ tok(node.ellipsis), typeDoc(node.type) })
	end
	error(`format: unsupported type pack '{tag}'`)
end

------------------------------------------------------------------------------
-- first and last tokens, for moving a statement's comments outside it

const function attributeOr(func: any, fallback: any): any
	const attribute = func.attributes[1]
	return if attribute then attribute.name else fallback
end

function firstToken(node: any): any
	if node == nil then
		return nil
	elseif node.kind == "token" then
		return node
	elseif node.kind == "local" then
		return node.name
	elseif node.kind == "list" then
		return firstToken(node.value)
	elseif node.kind == "record" then
		return node.key
	elseif node.kind == "general" then
		return node.indexerOpen
	elseif node.kind == "indexer" or node.kind == "property" then
		return node.access or node.indexerOpen or node.key
	end
	const tag = node.tag
	if node.kind == "stat" then
		if tag == "do" then
			return node.doKeyword
		elseif tag == "conditional" then
			return node.ifKeyword
		elseif tag == "while" then
			return node.whileKeyword
		elseif tag == "repeat" then
			return node.repeatKeyword
		elseif tag == "break" or tag == "continue" then
			return node.token
		elseif tag == "return" then
			return node.returnKeyword
		elseif tag == "expression" then
			return firstToken(node.expression)
		elseif tag == "local" then
			return node.exportKeyword or node.localKeyword
		elseif tag == "const" then
			return node.exportKeyword or node.constKeyword
		elseif tag == "for" or tag == "forin" then
			return node.forKeyword
		elseif tag == "assign" then
			return firstToken(node.variables[1])
		elseif tag == "compoundassign" then
			return firstToken(node.variable)
		elseif tag == "function" then
			return attributeOr(node.func, node.func.functionKeyword)
		elseif tag == "localfunction" then
			return attributeOr(node.func, node.modifierKeyword)
		elseif tag == "typealias" then
			return node.export or node.typeToken
		elseif tag == "typefunction" then
			return node.export or node.type
		end
		return nil
	end
	if tag == "group" then
		return node.openParens
	elseif tag == "string" then
		return node.value
	elseif tag == "global" then
		return node.name
	elseif tag == "call" then
		return firstToken(node.func)
	elseif tag == "indexname" or tag == "index" then
		return firstToken(node.expression)
	elseif tag == "instantiate" then
		return firstToken(node.expr)
	elseif tag == "function" then
		return attributeOr(node, node.functionKeyword)
	elseif tag == "table" then
		return node.openBrace
	elseif tag == "unary" then
		return node.operator
	elseif tag == "binary" then
		return firstToken(node.lhsOperand)
	elseif tag == "interpolatedstring" then
		return node.strings[1]
	elseif tag == "cast" then
		return firstToken(node.operand)
	elseif tag == "conditional" then
		return node.ifKeyword
	end
	return node.token
end

const function lastOf(list: any): any
	return list[#list]
end

const function lastTypeToken(node: any): any
	const tag = node.tag
	if node.kind == "typepack" then
		if tag == "explicit" then
			return node.closeParens
				or (node.tailType and lastTypeToken(node.tailType))
				or lastTypeToken(lastOf(node.types))
		elseif tag == "generic" then
			return node.ellipsis
		end
		return lastTypeToken(node.type)
	end
	if tag == "reference" then
		return node.closeParameters or node.name
	elseif tag == "boolean" or tag == "optional" then
		return node.token
	elseif tag == "string" then
		return node.value
	elseif tag == "typeof" or tag == "group" then
		return node.closeParens
	elseif tag == "union" or tag == "intersection" then
		return lastTypeToken(lastOf(node.types))
	elseif tag == "array" or tag == "table" then
		return node.closeBrace
	elseif tag == "function" then
		return lastTypeToken(node.returnTypes)
	end
	return nil
end

function lastToken(node: any): any
	if node == nil then
		return nil
	elseif node.kind == "token" then
		return node
	elseif node.kind == "local" then
		return if node.annotation then lastTypeToken(node.annotation) else node.name
	elseif node.kind == "type" or node.kind == "typepack" then
		return lastTypeToken(node)
	end
	const tag = node.tag
	if node.kind == "stat" then
		if tag == "do" or tag == "conditional" or tag == "while" or tag == "for" or tag == "forin" then
			return node.endKeyword
		elseif tag == "repeat" then
			return lastToken(node.condition)
		elseif tag == "break" or tag == "continue" then
			return node.token
		elseif tag == "return" then
			return if #node.expressions > 0 then lastToken(lastOf(node.expressions)) else node.returnKeyword
		elseif tag == "expression" then
			return lastToken(node.expression)
		elseif tag == "local" or tag == "const" then
			return if #node.values > 0 then lastToken(lastOf(node.values)) else lastToken(lastOf(node.variables))
		elseif tag == "assign" then
			return lastToken(lastOf(node.values))
		elseif tag == "compoundassign" then
			return lastToken(node.value)
		elseif tag == "function" or tag == "localfunction" then
			return node.func.endKeyword
		elseif tag == "typealias" then
			return lastTypeToken(node.type)
		elseif tag == "typefunction" then
			return node.body.endKeyword
		end
		return nil
	end
	if tag == "group" then
		return node.closeParens
	elseif tag == "string" then
		return node.value
	elseif tag == "global" then
		return node.name
	elseif tag == "call" then
		return node.closeParens or lastToken(lastOf(node.arguments))
	elseif tag == "instantiate" then
		return node.rightArrow2
	elseif tag == "indexname" then
		return node.index
	elseif tag == "index" then
		return node.closeBrackets
	elseif tag == "function" then
		return node.endKeyword
	elseif tag == "table" then
		return node.closeBrace
	elseif tag == "unary" then
		return lastToken(node.operand)
	elseif tag == "binary" then
		return lastToken(node.rhsOperand)
	elseif tag == "interpolatedstring" then
		return lastOf(node.strings)
	elseif tag == "cast" then
		return lastTypeToken(node.annotation)
	elseif tag == "conditional" then
		return lastToken(node.elseExpr)
	end
	return node.token
end

------------------------------------------------------------------------------
-- statements

-- Whether `value` keeps its first line next to `=` rather than hanging onto
-- the next line, because it breaks inside itself instead.
-- Calls `visit` on every table under `node`, stopping when it returns true.
-- Locals are not followed back to their declarations.
const function containsFunction(node: any): boolean
	return anyNode(node, function(child: any): boolean
		return child.kind == "expr" and child.tag == "function"
	end)
end

const function breaksInside(value: any): boolean
	return value.tag == "binary" or value.tag == "conditional" or huggable(value)
end

-- `head values`, hanging the values on the next line when they do not fit
-- and the first does not break on its own; after one that does, the rest
-- continue on their own lines.
const function hanging(head: Doc, values: any, canHang: boolean): Doc
	const last = values[#values]
	if #values == 1 and canHang and last.tag == "binary" then
		-- `x = a and {` hangs the operator rather than hugging the table.
		return concat({ head, " ", binaryDoc(last, false, false, true) })
	elseif #values == 1 and (not canHang or containsFunction(last) or last.tag == "cast") then
		return concat({ head, " ", expr(last) })
	elseif
		#values == 1 and (last.tag == "interpolatedstring" or (last.tag == "string" and not isMultilineString(last)))
	then
		-- An interpolated string that does not fit always moves to the next line.
		const value = expr(last)
		return doc.firstFitting({
			concat({ head, " ", value }),
			concat({ head, indent(concat({ doc.newline, value })) }),
		})
	elseif #values == 1 and last.tag ~= "binary" and last.tag ~= "conditional" then
		-- On the line if it fits, else on the next line if it fits there, else
		-- broken in place.
		const value = expr(last)
		const inPlace = concat({ head, " ", value })
		return doc.firstFitting({ inPlace, concat({ head, indent(concat({ doc.newline, value })) }), inPlace })
	elseif #values > 1 and huggable(values[1]) and huggable(last) then
		return concat({ head, " ", punctuated(values, expr, " ") })
	elseif #values > 1 then
		const rest: { Doc } = {}
		for index = 2, #values do
			table.insert(rest, tok(values.separators[index - 1], ","))
			table.insert(rest, doc.softspace)
			table.insert(rest, expr(values[index]))
		end
		return concat({ head, " ", group(concat({ expr(values[1]), indent(concat(rest)) })) })
	elseif not breaksInside(values[1]) then
		return group(concat({ head, indent(concat({ doc.softspace, punctuated(values, expr, " ") })) }))
	end
	const rest: { Doc } = {}
	for index = 2, #values do
		table.insert(rest, tok(values.separators[index - 1], ","))
		table.insert(rest, doc.softspace)
		table.insert(rest, expr(values[index]))
	end
	return concat({ head, " ", group(concat({ expr(values[1]), indent(concat(rest)) })) })
end

const function assignment(head: Doc, equals: any, values: any): Doc
	return hanging(concat({ head, " ", tok(equals) }), values, true)
end

const function headedBody(head: { Doc }, body: any, closing: any): Doc
	table.insert(head, blockBody(body, closing))
	return concat(head)
end

-- `if cond then`, or with a long condition, `if`, the condition indented on
-- its own lines, and `then`.
const function lastOperand(node: any): any
	if node.tag == "binary" then
		return lastOperand(node.rhsOperand)
	elseif node.tag == "unary" then
		return lastOperand(node.operand)
	end
	return node
end

const function conditionHead(keyword: any?, node: any, closer: any): Doc
	local condition = conditionDoc(node)
	if node.localKeyword == nil and containsFunction(lastOperand(node.condition)) then
		-- `if not f(function()`: the condition breaks inside its last call.
		return concat({ if keyword then concat({ tok(keyword), " " }) else " ", condition, " ", tok(closer) })
	end
	if node.localKeyword == nil and node.condition.tag == "binary" then
		condition = binaryDoc(node.condition, true)
		if operandCount(node.condition) >= 3 then
			-- Once hung, a chain of three or more operands puts each on its own line.
			condition = doc.choice({ flat = condition, broken = binaryDoc(node.condition, true, true) })
		end
	end
	-- A comment after `then` trails the line rather than breaking the head.
	const closerComments = if state.skipTrailing[closer] then doc.none else trailingComments(closer, false)
	state.skipTrailing[closer] = true
	return concat({
		group(concat({
			if keyword then tok(keyword) else doc.none,
			indent(concat({ doc.softspace, condition })),
			doc.softspace,
			tok(closer),
		})),
		closerComments,
	})
end

const function ifStat(node: any): Doc
	const parts: { Doc } = { conditionHead(node.ifKeyword, node, node.thenKeyword) }
	const branches = node.elseifs
	if #branches == 0 and node.elseBlock == nil then
		const short = collapsed(concat(parts), node.thenKeyword, node.thenBlock, node.endKeyword, "conditional")
		if short then
			return short
		end
	end
	-- Each block closes on the keyword that follows it.
	const function closingAfter(index: number): any
		const nextBranch = branches[index + 1]
		return if nextBranch then nextBranch.elseIfKeyword else node.elseKeyword or node.endKeyword
	end
	table.insert(parts, blockBody(node.thenBlock, closingAfter(0)))
	for index, branch in branches do
		-- `elseif` itself was printed as the previous block's closing keyword.
		table.insert(parts, conditionHead(nil, branch, branch.thenKeyword))
		table.insert(parts, blockBody(branch.thenBlock, closingAfter(index)))
	end
	if node.elseBlock ~= nil then
		table.insert(parts, blockBody(node.elseBlock, node.endKeyword))
	end
	return concat(parts)
end

const function localStat(node: any, keyword: any): Doc
	const head = concat({
		if node.exportKeyword then concat({ tok(node.exportKeyword), " " }) else doc.none,
		tok(keyword),
		" ",
		punctuated(node.variables, localDoc, " "),
	})
	if node.equals == nil then
		return head
	end
	return assignment(head, node.equals, node.values)
end

const function typeAliasStat(node: any): Doc
	const head = concat({
		if node.export then concat({ tok(node.export), " " }) else doc.none,
		tok(node.typeToken),
		" ",
		tok(node.name),
		genericsDoc(node.openGenerics, node.generics, node.genericPacks, node.closeGenerics),
		" ",
		tok(node.equals),
	})
	const aliased = node.type
	if
		(aliased.tag == "union" or aliased.tag == "intersection")
		and not isOptionalOnly(aliased)
		and not huggedIntersection(aliased)
	then
		-- A long union hangs one `| member` per line.
		return group(concat({ head, indent(concat({ doc.softspace, memberParts(aliased, doc.softspace, false) })) }))
	end
	return concat({ head, " ", typeDoc(aliased) })
end

const function stat(node: any): Doc
	const tag = node.tag
	if tag == "do" then
		return headedBody({ tok(node.doKeyword) }, node.body, node.endKeyword)
	elseif tag == "conditional" then
		return ifStat(node)
	elseif tag == "while" then
		return headedBody(
			{ tok(node.whileKeyword), " ", conditionDoc(node), " ", tok(node.doKeyword) },
			node.body,
			node.endKeyword
		)
	elseif tag == "repeat" then
		return concat({ tok(node.repeatKeyword), blockBody(node.body, node.untilKeyword), " ", expr(node.condition) })
	elseif tag == "break" or tag == "continue" then
		return tok(node.token)
	elseif tag == "return" then
		if #node.expressions == 0 then
			return tok(node.returnKeyword)
		end
		return hanging(tok(node.returnKeyword), node.expressions, false)
	elseif tag == "expression" then
		return expr(node.expression)
	elseif tag == "local" then
		return localStat(node, node.localKeyword)
	elseif tag == "const" then
		return localStat(node, node.constKeyword)
	elseif tag == "for" then
		const head: { Doc } = {
			tok(node.forKeyword),
			" ",
			localDoc(node.variable),
			" ",
			tok(node.equals),
			" ",
			expr(node.from),
			tok(node.toComma, ","),
			" ",
			expr(node.to),
		}
		if node.step ~= nil then
			table.insert(head, tok(node.stepComma, ","))
			table.insert(head, " ")
			table.insert(head, expr(node.step))
		end
		table.insert(head, " ")
		table.insert(head, tok(node.doKeyword))
		return headedBody(head, node.body, node.endKeyword)
	elseif tag == "forin" then
		-- Like a long `if` condition, values that break hang between `in` and `do`.
		-- A comment after `do` trails the line rather than breaking the head.
		const doComments = trailingComments(node.doKeyword, false)
		state.skipTrailing[node.doKeyword] = true
		const head = group(concat({
			tok(node.forKeyword),
			" ",
			punctuated(node.variables, localDoc, " "),
			" ",
			tok(node.inKeyword),
			indent(concat({ doc.softspace, punctuated(node.values, expr, " ") })),
			doc.softspace,
			tok(node.doKeyword),
		}))
		return headedBody({ head, doComments }, node.body, node.endKeyword)
	elseif tag == "assign" then
		return assignment(punctuated(node.variables, expr, " "), node.equals, node.values)
	elseif tag == "compoundassign" then
		return concat({ expr(node.variable), " ", tok(node.operator), " ", expr(node.value) })
	elseif tag == "function" then
		return concat({
			attributesDoc(node.func.attributes, true),
			tok(node.func.functionKeyword),
			" ",
			expr(node.name),
			functionRest(node.func),
		})
	elseif tag == "localfunction" then
		const func = node.func
		return concat({
			attributesDoc(func.attributes, true),
			tok(node.modifierKeyword),
			" ",
			tok(func.functionKeyword),
			" ",
			tok(node.name.name),
			functionRest(func),
		})
	elseif tag == "typealias" then
		return typeAliasStat(node)
	elseif tag == "typefunction" then
		return concat({
			if node.export then concat({ tok(node.export), " " }) else doc.none,
			tok(node.type),
			" ",
			tok(node.body.functionKeyword),
			" ",
			tok(node.name),
			functionRest(node.body),
		})
	elseif tag == "block" then
		return blockBody(node, nil)
	end
	error(`format: unsupported statement '{tag}'`)
end

------------------------------------------------------------------------------
-- collapsed one-line blocks

const function hasCommentOrFunction(node: any): boolean
	return anyNode(node, function(child: any): boolean
		if child.kind == "token" then
			return hasComment(child.leadingTrivia) or hasComment(child.trailingTrivia)
		end
		return child.kind == "expr" and child.tag == "function"
	end)
end

const SIMPLE_STATEMENTS: { [string]: boolean } = table.freeze({
	["return"] = true,
	["break"] = true,
	["continue"] = true,
	["expression"] = true,
	["local"] = true,
	["assign"] = true,
} :: { [string]: boolean })

-- `head statement end` on one line when it fits, for a block holding a single
-- simple statement with no comments and no functions, as `collapseSimpleStatement` allows.
function collapsed(head: Doc, opener: any, block: any, closing: any, kind: "function" | "conditional"): Doc?
	const mode = state.collapseSimpleStatement
	if mode == "Never" or (mode == "FunctionOnly" and kind ~= "function") then
		return nil
	elseif mode == "ConditionalOnly" and kind ~= "conditional" then
		return nil
	end
	const statement = block.statements[1]
	if #block.statements ~= 1 or not SIMPLE_STATEMENTS[statement.tag] then
		return nil
	elseif statement.tag == "assign" and #statement.variables > 1 then
		return nil
	end
	if hasComment(closing.leadingTrivia) or hasCommentOrFunction(statement) then
		return nil
	end
	if hasComment(opener.trailingTrivia) then
		return nil
	end
	-- Every line must fit flat, but the head may span lines (a function in the
	-- condition) and still end in `then return end`.
	return doc.firstFitting({
		concat({ head, " ", stat(statement), " ", tok(closing) }),
		concat({ head, blockBody(block, closing) }),
	})
end

------------------------------------------------------------------------------
-- blocks

-- Comments before `token` laid out one per line at the current indentation,
-- keeping a blank line wherever the source had one. `prevLine` is the line the
-- previous code ended on; nil at the start of a block, where blanks are dropped.
const function leadingLines(token: any, prevLine: number?): { Doc }
	const parts: { Doc } = {}
	for _, item in token.leadingTrivia do
		if not isComment(item) then
			continue
		end
		if prevLine ~= nil and item.location.beginLine - prevLine >= 2 then
			table.insert(parts, doc.newline)
		end
		table.insert(parts, commentText(item))
		table.insert(parts, doc.newline)
		prevLine = item.location.endLine
	end
	if prevLine ~= nil and token.location.beginLine - prevLine >= 2 then
		table.insert(parts, doc.newline)
	end
	return parts
end

-- The line a statement's source ends on, counting comments trailing it.
const function endLine(token: any): number
	-- A multi-line string's location does not always reach its last line.
	local line =
		math.max(token.location.endLine, token.location.beginLine + select(2, string.gsub(token.text, "\n", "")))
	for _, item in token.trailingTrivia do
		if isComment(item) then
			line = item.location.endLine
		end
	end
	return line
end

-- The source text from the start of `first` to the end of `last`.
-- The source of `statement` from `first` through the comments trailing `last`.
-- It ends at the later of `last` and the statement: a quoted singleton type's
-- token location stops short of its quotes.
const function sourceBetween(first: any, last: any, statement: any): string
	const offsets = state.lineOffsets
	const function offset(location: any): number
		return offsets[location.endLine] + location.endColumn - 2
	end
	local to = math.max(offset(last.location), offset(statement.location))
	for _, item in last.trailingTrivia do
		if isComment(item) then
			to = math.max(to, offset(item.location))
		end
	end
	const from = offsets[first.location.beginLine] + first.location.beginColumn - 1
	return string.sub(state.source, from, to)
end

-- The `stylua: ignore` directive among the comments before `token`, if any:
-- "ignore" for the next statement, "start" or "end" for a range.
const function ignoreDirective(token: any): ("ignore" | "start" | "end")?
	local found: ("ignore" | "start" | "end")? = nil
	for _, item in token.leadingTrivia do
		if item.tag ~= "comment" then
			continue
		end
		const directive = string.match(item.text, "^%-%-+%s*stylua:%s*ignore%s*(%a*)%s*$")
		if directive == "" then
			found = "ignore"
		elseif directive == "start" or directive == "end" then
			found = directive
		end
	end
	return found
end

-- Statements that end in a keyword, which a following `(` cannot call.
const ENDS_WITH_KEYWORD: { [string]: boolean } = table.freeze({
	["do"] = true,
	["conditional"] = true,
	["while"] = true,
	["for"] = true,
	["forin"] = true,
	["function"] = true,
	["localfunction"] = true,
	["typefunction"] = true,
	["break"] = true,
	["continue"] = true,
	["return"] = true,
} :: { [string]: boolean })

-- The statements of `block`, one per line, each preceded by its leading
-- comments and followed by its trailing ones, both outside its groups.
-- Statements under a `-- stylua: ignore` comment keep their source text.
const function firstCommentOf(token: any): any?
	for _, item in token.leadingTrivia do
		if isComment(item) then
			return item
		end
	end
	return nil
end

-- The variable of `local name = require(...)`, else nil.
const function requireName(statement: any): string?
	if
		(statement.tag ~= "local" and statement.tag ~= "const")
		or #statement.variables ~= 1
		or #statement.values ~= 1
	then
		return nil
	end
	const value = statement.values[1]
	if value.tag ~= "call" or value.func.tag ~= "global" or value.func.name.text ~= "require" then
		return nil
	end
	return statement.variables[1].name.text
end

-- `statements` with each run of adjacent requires sorted by variable name, as
-- StyLua's `sort_requires` does. A blank line or a comment ends a run; the
-- run's leading comments stay at its top. Also returns, for each run's new
-- first statement, the token whose leading comments it prints.
const function sortRequires(statements: { any }): ({ any }, { [any]: any })
	const ordered = table.clone(statements)
	const leadFrom = {}
	local index = 1
	while index <= #ordered do
		local stop = index
		while requireName(ordered[index])
			and ordered[stop + 1]
			and requireName(ordered[stop + 1])
			and firstCommentOf(firstToken(ordered[stop + 1])) == nil
			and firstToken(ordered[stop + 1]).location.beginLine - endLine(lastToken(ordered[stop])) < 2 do
			stop += 1
		end
		if stop > index then
			const head = firstToken(ordered[index])
			const run = table.move(ordered, index, stop, 1, {})
			table.sort(run, function(a: any, b: any): boolean
				return (requireName(a) :: string) < (requireName(b) :: string)
			end)
			table.move(run, 1, #run, index, ordered)
			leadFrom[ordered[index]] = head
		end
		index = stop + 1
	end
	return ordered, leadFrom
end

const function statements(block: any): ({ Doc }, number?)
	const parts: { Doc } = {}
	local prevLine: number? = nil
	local ignoring = false
	local ordered, leadFrom = block.statements, {}
	const printedLead = {}
	if state.sortRequires then
		ordered, leadFrom = sortRequires(block.statements)
	end
	for index, statement in ordered do
		const first = firstToken(statement)
		const last = lastToken(statement)
		if index > 1 then
			table.insert(parts, doc.newline)
		end
		if first ~= nil then
			-- A sorted run's leading comments print once, at its top.
			const lead = leadFrom[statement] or first
			const comments = if printedLead[lead] then {} else leadingLines(lead, prevLine)
			for _, part in comments do
				table.insert(parts, part)
			end
			printedLead[lead] = true
			state.skipLeading[first] = true
		end
		if last ~= nil then
			state.skipTrailing[last] = true
		end
		const directive = if first then ignoreDirective(first) else nil
		if directive == "start" then
			ignoring = true
		elseif directive == "end" then
			ignoring = false
		end
		const ignored = first and last and (ignoring or directive == "ignore")
		if ignored then
			table.insert(parts, sourceBetween(first, last, statement))
		else
			table.insert(parts, stat(statement))
		end
		-- Without `;`, a next statement starting with `(` would call this one.
		const following = ordered[index + 1]
		const followingStart = if following then firstToken(following) else nil
		if followingStart and followingStart.text == "(" and not ENDS_WITH_KEYWORD[statement.tag] then
			table.insert(parts, ";")
		end
		if last ~= nil then
			if not ignored then
				table.insert(parts, trailingComments(last, false))
			end
			-- Sorted requires print out of source order.
			prevLine = math.max(prevLine or 0, endLine(last))
		end
	end
	return parts, prevLine
end

-- Leading lines of a closing token, without the blank line before the token.
const function closingComments(token: any, prevLine: number?): { Doc }
	const comments = leadingLines(token, prevLine)
	while #comments > 0 and comments[#comments] == doc.newline do
		table.remove(comments)
	end
	return comments
end

-- An indented block followed by `closing` (`end`, `else`, `until`, ...) on its
-- own line, with comments before `closing` kept in the block. An empty block
-- with no comments collapses to ` end` with `collapseEmpty` (functions), or
-- puts `closing` on the next line.
function blockBody(block: any, closing: any, collapseEmpty: boolean?): Doc
	const parts, prevLine = statements(block)
	if closing == nil then
		return concat(parts)
	end

	const comments = closingComments(closing, prevLine)
	state.skipLeading[closing] = true
	if #parts == 0 and #comments == 0 then
		return concat({ if collapseEmpty then " " else doc.newline, tok(closing) })
	end

	-- Comments before `else`/`elseif` written no deeper than the keyword stay
	-- at its level; before `end` they always belong to the block.
	const firstComment = firstCommentOf(closing)
	if
		#parts > 0
		and firstComment
		and (closing.text == "else" or closing.text == "elseif")
		and firstComment.location.beginColumn <= closing.location.beginColumn
	then
		return concat({
			indent(concat({ doc.newline, concat(parts) })),
			doc.newline,
			concat(comments),
			doc.newline,
			tok(closing),
		})
	end

	if #comments > 0 then
		if #parts > 0 then
			table.insert(parts, doc.newline)
		end
		for _, part in comments do
			table.insert(parts, part)
		end
	end
	return concat({ indent(concat({ doc.newline, concat(parts) })), doc.newline, tok(closing) })
end

------------------------------------------------------------------------------

const lowerLib = {}

function lowerLib.block(node: syntax.CstStatBlock): Doc
	return blockBody(node, nil)
end

function lowerLib.file(source: string, options: Options?): Doc
	state = {
		quoteStyle = if options and options.quoteStyle then options.quoteStyle else "AutoPreferDouble",
		callParentheses = if options and options.callParentheses then options.callParentheses else "Always",
		collapseSimpleStatement = if options and options.collapseSimpleStatement
			then options.collapseSimpleStatement
			else "Never",
		skipLeading = {},
		skipTrailing = {},
		source = source,
		lineOffsets = {},
		interpolating = 0,
		sortRequires = options ~= nil and options.sortRequires == true,
		indentWidth = if options and options.indentWidth then options.indentWidth else 4,
	}
	const parseResult = syntax.parse(source)
	state.lineOffsets = parseResult.lineOffsets
	const parts, prevLine = statements(parseResult.root)

	-- Comments after the last statement.
	const trailing = closingComments(parseResult.eof, prevLine)
	if #trailing > 0 and #parts > 0 then
		table.insert(parts, doc.newline)
	end
	for _, part in trailing do
		table.insert(parts, part)
	end
	return concat(parts)
end

return table.freeze(lowerLib)
