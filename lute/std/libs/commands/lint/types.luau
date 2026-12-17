local path = require("@std/path")
local syntax = require("@std/syntax")

export type severity = "error" | "warning" | "info" | "hint"
export type tag = "unnecessary" | "deprecated"

export type LintViolation = {
	lintname: string,
	location: syntax.Span,
	message: string,
	severity: severity,
	sourcepath: path.Path?,
	suggestedfix: {
		read location: syntax.Span?, -- if nil, applies to whole violation location
		read fix: string,
	}?,
	target: string?, -- Additional information on the violation (e.g link to docs)
	tags: { tag }?,
}

export type GlobalsConfig = { [string]: unknown }
export type RuleOptions = { [string]: unknown }

export type RuleContext = {
	globals: GlobalsConfig,
	options: RuleOptions,
	eof: syntax.CstEof,
}

export type LintRule = {
	read lint: (cst: syntax.CstStatBlock, sourcepath: path.Path?, context: RuleContext) -> { LintViolation },
	read name: string,
}

--- Per rule settings of a lint config's `ruleconfigs`.
export type RuleConfig = {
	ignores: { string }?, -- globs of paths exempt from the rule
	severity: severity?,
	off: boolean?, -- false re-enables a rule an earlier config turned off
	options: RuleOptions?, -- passed to the rule as `context.options`
	suppressible: boolean?, -- false makes suppression comments not apply to the rule
}

--- A lint config: `lute.lint` of a `.config.luau`, or a config another one extends.
export type LintConfigData = {
	name: string?, -- identifies this config in errors
	-- configs applied before this one, in order: a config table (usually from require) or a require-style path
	extends: { string | LintConfigData }?,
	rules: { LintRule }?, -- rule implementations, e.g. require("./rules/noFoo")
	ignores: { string }?, -- globs/paths to ignore as we walk lintee files
	globals: GlobalsConfig?, -- globals to pass down to all rules via context
	rulepaths: { path.Pathlike }?, -- paths to local rules to use
	ruleconfigs: {
		[string]: RuleConfig?,
	}?,
}

--- Settings that apply only to the files matching `paths`.
export type LintConfigOverride = {
	paths: { string },
	overrides: { LintConfigOverride }?, -- apply only to files that also match this override's paths
} & LintConfigData

export type LintConfigOverrides = { LintConfigOverride }

export type LintConfig = LintConfigData & { overrides: LintConfigOverrides? }

return {}
