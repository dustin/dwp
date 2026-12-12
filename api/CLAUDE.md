# Haskell style (dwp-api)

- Use `pure`, never `return`.
- Prefer functional purity and immutability: keep rules in pure functions and
  leave the effects to say what happens.
- Every top-level function has a type signature.
- No reexports: a module exports only what it defines.
- Prefer `where` over `let`.
- Prefer `LambdaCase` (`\case`) to a variable that is only there to be cased on.
- Introduce no new compiler warnings: the package builds clean with `-Wall`.
