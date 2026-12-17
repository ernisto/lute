local types = require("@lint")
local parseIgnores = require("../lib/parseIgnores")
local path = require("@std/path")
local syntax = require("@std/syntax")

export type RuleConfig = types.RuleConfig
export type LintConfigData = types.LintConfigData
export type LintConfigOverride = types.LintConfigOverride
export type LintConfigOverrides = types.LintConfigOverrides

export type ResolvedFileConfig = RuleConfigData & {
	ignoreData: parseIgnores.GitignoreData?,
	rules: { types.LintRule },
}

export type ResolvedOverride = RuleConfigData & {
	ignoreData: parseIgnores.GitignoreData?,
	-- directory that paths and within are relative to
	location: string,
	paths: { parseIgnores.Glob },
	-- paths of every enclosing override; the file must match one glob from each
	within: { { parseIgnores.Glob } },
	rules: { types.LintRule },
}

export type LintConfig = types.LintConfig

-- A config with everything it extends applied, so its list and table fields are always present
export type ComposedConfig = {
	ignores: { string },
	globals: types.GlobalsConfig,
	rulepaths: { path.Pathlike },
	ruleconfigs: { [string]: RuleConfig? },
	rules: { types.LintRule },
	overrides: { ComposedOverride },
	-- Each rule in `rules` by name, with where it was declared, for duplicate-name errors
	ruleSources: { [string]: { rule: types.LintRule, source: string } },
}

export type ComposedOverride = ComposedConfig & { paths: { string } }

export type RuleConfigurations = { [string]: RuleConfig }

export type RuleIgnores = { [string]: parseIgnores.GitignoreData }

export type RuleConfigData = {
	globals: types.GlobalsConfig,
	ruleConfigs: RuleConfigurations,
	ruleIgnores: RuleIgnores,
}

export type GlobalRuleConfigData = RuleConfigData & {
	overrides: { ResolvedOverride },
}

export type fix = {
	location: syntax.Span,
	replacement: string,
}

return {}
