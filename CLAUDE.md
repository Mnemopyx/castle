# Castle: notes for working sessions

An AssemblyScript compiler in Zig, its runner over Wasmtime, a prompt and a language server. [README.md](README.md) has what is in, what is not, and how it is checked. Graven and zparades depend on it by commit; it imports nothing of theirs.

## Working with Mnemopyx

- **Always "Mnemopyx":** the owner's only name in code, comments, docs, commits, pull requests and issues, whatever name their account shows.
- Never put model identifiers in files or commits.
- **asc is authoritative** (Mnemopyx, 2026-12-24): Castle does what asc 0.28.21 does, mistakes included. Where asc looks wrong, copy it. Never edit `src/castle/std`.
- Ordinary AssemblyScript stays ordinary: whatever Castle adds is opt-in.

## Building and checking

Zig 0.17.0. Behind a proxy Zig cannot fetch: with Graven checked out beside, `python3 ../graven/scripts/zig-prefetch.py --root .` caches the packages.

```sh
zig build test -Dtest-filter=resolve      # the tests about what changed
zig build                                 # castle, castle-compile
zig build asc -Doptimize=ReleaseSafe -- <built asc package> 400       # against asc (needs node)
zig build damage -Doptimize=ReleaseSafe -- 20 1 /tmp/last.ts bench/asc/cases.txt
```

To change Castle with a program that uses it: `zig build --fork=../castle` there.

## Git

Work on `main`. Never force-push; merge in what others pushed first.
