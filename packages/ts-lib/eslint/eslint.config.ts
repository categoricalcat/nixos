// Repo-wide flat config, shipped inside the eslint-env derivation (the
// wrapper passes --config). jiti loads this TypeScript file; plugin imports
// resolve against the derivation's node_modules — the repo root never needs
// a node_modules. treefmt runs Prettier, then `eslint --fix`.
// eslint-config-prettier (last entry) keeps the rulesets above out of
// Prettier's way; what eslint still fixes (block padding, import order) is
// applied by `nix fmt`.
import js from "@eslint/js";
import stylistic from "@stylistic/eslint-plugin";
import prettierConfig from "eslint-config-prettier";
import perfectionist from "eslint-plugin-perfectionist";
import sonarjs from "eslint-plugin-sonarjs";
import unicorn from "eslint-plugin-unicorn";
import globals from "globals";
import tseslint from "typescript-eslint";

export default tseslint.config(
  js.configs.recommended,
  tseslint.configs.recommended,
  unicorn.configs.recommended,
  sonarjs.configs.recommended,
  {
    files: ["**/*.js"],
    languageOptions: {
      globals: { ...globals.browser },
    },
  },
  {
    rules: {
      // Functional error and resource handling: lift failures into explicit
      // Result values and use cleanup combinators instead of imperative try
      // blocks.
      "no-restricted-syntax": [
        "error",
        {
          message:
            "Do not use try blocks; handle errors as explicit values and use cleanup combinators instead.",
          selector: "TryStatement",
        },
      ],
      // Conflicts with perfectionist/sort-classes (public before private),
      // which treefmt auto-fixes.
      "unicorn/consistent-class-member-order": "off",
      // null is load-bearing: JSON-RPC encodes it on the wire, and DOM APIs
      // (querySelector, getElementById) return it.
      "unicorn/no-null": "off",
    },
  },
  // The @stylistic recommended preset (registers the plugin too). Prettier
  // owns formatting (treefmt), so prettierConfig (last entry) strips every
  // formatting rule in the preset; what survives is the non-formatting core
  // (spaced-comment, lines-between-class-members, ...) plus the padding rule
  // below, which the preset omits.
  stylistic.configs.recommended,
  {
    rules: {
      // Fights Prettier on trailing-comma wraps (eslint-config-prettier
      // predates the rule): Prettier breaks before `)`, list-style forbids
      // it. Prettier wins.
      "@stylistic/list-style": "off",
      // Blank lines around multiline blocks and multiline declarations;
      // single-line guard clauses (if (...) throw ...) stay dense.
      // Prettier-safe: eslint-config-prettier never touches this rule and
      // Prettier keeps single blank lines.
      "@stylistic/padding-line-between-statements": [
        "error",
        {
          blankLine: "always",
          next: [
            "multiline-block-like",
            "multiline-const",
            "multiline-export",
            "multiline-let",
          ],
          prev: "*",
        },
        {
          blankLine: "always",
          next: "*",
          prev: [
            "multiline-block-like",
            "multiline-const",
            "multiline-export",
            "multiline-let",
          ],
        },
      ],
    },
  },
  perfectionist.configs["recommended-natural"],
  {
    files: ["**/*.test.ts"],
    rules: {
      // expectToolError, expectToolErrors, and assertNoFailures are the
      // assertions. Untyped lint does not follow those imports, so this rule
      // reports every helper-based node:test as empty.
      "sonarjs/assertions-in-tests": "off",
    },
  },
  prettierConfig,
  {
    rules: {
      // Keep single-line guards (if (x) return y;) dense while requiring
      // braces on multiline control statements so block padding applies and
      // dangling bodies cannot hide. Placed after prettierConfig, which
      // otherwise turns `curly` off; monotonic with Prettier (Prettier never
      // removes braces).
      curly: ["error", "multi-line", "consistent"],
    },
  },
);
