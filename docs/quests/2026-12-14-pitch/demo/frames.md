# Frame rename review

**TL;DR** Propose a core bp3 skill /frame-review for every managed host and self, never dev-only.

Owner revision 2. Quest 2026-12-15-frame-review, bp3, default, minor, inherit alpha. No prerequisites, no new runtime, CLI or database. Deliver instructions only for local review. Read two native Excalidraw scenes; don't read screenshots or run an agent. Matching captions by similarity was rejected because they can refer to different frames.

## frame.1 · Report rename

**TL;DR** Report old and new frame name iff a continuing active frame has the same ID and a changed name.

node-frame-1-report-rename, code/micro. Add skills/frame-review/SKILL.md and core registration in src/skills/skills.ml, never dev. Update test/unit/test_skills.ml. Reuse the repo's skill setup and verify explicit catalog membership. Input two saved scenes; compare active frames by ID only, reject missing or duplicate IDs before reporting, output frame ID and old/new names, different IDs mean removal/addition. No writes or network. Exercise same-ID rename alongside other edits, same name with a changed ID, and duplicate-ID rejection. Done when host sees the skill, no unowned behavior, examples pass and make check-full passes. Trace FRAME-1. Research existing catalog, no stack change; one micro node: waive external research.
