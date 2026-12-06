# Kasumi docs-ai rules

These add Kasumi specifics to the `write-ai-doc` skill.

- Most work is a slice of a larger entry. Prefer amending the entry that owns the area over opening a new topic.
- Keep [roadmap.md](roadmap.md) and [renderer gaps](002-rendering-engine/renderer-gaps.md) current in the same commit as the change. There is no status file; don't add one.
- Describe behavior in Kasumi's own terms. Don't name the reference application or analysis tooling the project began from.
- Don't cite untracked or ignored paths such as `build/`, `.build/` or `.local/`; write the observed result into the record instead.
- A feature's verification recipe and device quirks go in its entry; setup and tooling gotchas that span features go in `AGENTS.md`. The root README is public and holds no design history.
