# Domain Docs

How engineering skills should consume this repo's domain documentation.

## Before exploring, read these

- **`GLOSSARY.md`** at the repository root, or **`GLOSSARY-MAP.md`** if present; the map points to context-specific glossaries.
- **`docs/adr/`** for decisions relevant to the area being changed.

If these files don't exist yet, proceed without flagging their absence. Create them when domain terms or architectural decisions are actually resolved.

## File structure

This is a single-context repository:

```text
/
├── GLOSSARY.md
└── docs/adr/
```

## Use the glossary's vocabulary

Use established glossary terms in issue titles, refactor proposals, hypotheses, and test names. If a needed term is missing, note the gap rather than inventing a synonym.

## Flag ADR conflicts

If proposed work conflicts with an existing ADR, identify the ADR and explain the conflict rather than silently overriding it.
